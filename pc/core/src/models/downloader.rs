//! Downloads one URL into a `.part` file with blocking `reqwest` (rustls). HTTPS only, and every redirect must be
//! HTTPS too. Resumes with an HTTP Range request when the `.part` file already has bytes.

use super::manager::CancelToken;
use super::manifest::ModelError;
use reqwest::blocking::Client;
use reqwest::redirect::Policy;
use reqwest::StatusCode;
use std::fs::{self, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

/// One request may run this long; a longer download continues with a Range request (see `Downloader::download`).
const ATTEMPT_SECONDS: u64 = 180;
/// How many times one download may continue after a timeout or broken connection that still made progress.
const MAX_RESUMES: usize = 200;

/// Called with (bytes on disk so far, total size if known). Throttled to about 10 times a second.
pub(crate) type ProgressFn<'a> = dyn FnMut(u64, Option<u64>) + 'a;

pub(crate) struct Downloader {
    pub part: PathBuf,
    pub expected_bytes: Option<u64>,
    pub allow_insecure_loopback: bool,
    pub cancel: CancelToken,
    /// True when this download continued an existing `.part` file.
    pub resumed: bool,
}

/// HTTPS, or (only when allowed for tests) plain HTTP to this machine.
fn is_allowed(url: &reqwest::Url, allow_insecure_loopback: bool) -> bool {
    match url.scheme() {
        "https" => true,
        "http" => {
            allow_insecure_loopback
                && match url.host() {
                    Some(url::Host::Domain(d)) => d.eq_ignore_ascii_case("localhost"),
                    Some(url::Host::Ipv4(a)) => a.is_loopback(),
                    Some(url::Host::Ipv6(a)) => a.is_loopback(),
                    None => false,
                }
        }
        _ => false,
    }
}

impl Downloader {
    pub fn new(part: PathBuf, expected_bytes: Option<u64>, allow_insecure_loopback: bool, cancel: CancelToken) -> Self {
        Downloader { part, expected_bytes, allow_insecure_loopback, cancel, resumed: false }
    }

    /// Downloads `url` into the `.part` file, appending if it already has content.
    ///
    /// The blocking `reqwest` client has no "no data for N seconds" timeout, only a total one per request. So each
    /// request gets a window of [`ATTEMPT_SECONDS`]; when it runs out (or the connection drops) and the file grew,
    /// the download simply resumes with a Range request, up to [`MAX_RESUMES`] times. A stalled connection is
    /// therefore cut within that window instead of hanging forever.
    pub fn download(&mut self, id: &str, url: &str, progress: &mut ProgressFn<'_>) -> Result<(), ModelError> {
        let mut resumes = 0;
        loop {
            let before = fs::symlink_metadata(&self.part).map(|m| m.len()).unwrap_or(0);
            let was_resumed = self.resumed;
            match self.download_once(id, url, progress) {
                Err(e @ ModelError::Network(_)) if resumes < MAX_RESUMES && !self.cancel.is_cancelled() => {
                    let after = fs::symlink_metadata(&self.part).map(|m| m.len()).unwrap_or(0);
                    if after <= before {
                        return Err(e); // no progress in this attempt: a real failure
                    }
                    resumes += 1;
                    self.resumed = was_resumed || before > 0 || after > 0;
                }
                other => return other,
            }
        }
    }

    fn download_once(&mut self, id: &str, url: &str, progress: &mut ProgressFn<'_>) -> Result<(), ModelError> {
        let url = reqwest::Url::parse(url).map_err(|_| ModelError::InsecureUrl(id.to_string()))?;
        if !is_allowed(&url, self.allow_insecure_loopback) {
            return Err(ModelError::InsecureUrl(id.to_string()));
        }
        // A `.part` that is a symlink (or anything but a plain file) is never written through: remove it first.
        if fs::symlink_metadata(&self.part).is_ok_and(|m| !m.is_file()) {
            let _ = fs::remove_file(&self.part);
        }
        let mut offset = fs::symlink_metadata(&self.part).map(|m| if m.is_file() { m.len() } else { 0 }).unwrap_or(0);
        if let Some(expected) = self.expected_bytes {
            if offset > expected {
                let _ = fs::remove_file(&self.part);
                offset = 0;
            }
            if offset == expected {
                progress(offset, Some(expected));
                return Ok(()); // already complete, the caller verifies it
            }
        }

        let insecure_redirect = Arc::new(AtomicBool::new(false));
        let flag = insecure_redirect.clone();
        let allow = self.allow_insecure_loopback;
        let client = Client::builder()
            .redirect(Policy::custom(move |attempt| {
                if attempt.previous().len() >= 10 {
                    attempt.error("too many redirects")
                } else if !is_allowed(attempt.url(), allow) {
                    flag.store(true, Ordering::SeqCst);
                    attempt.error("insecure redirect")
                } else {
                    attempt.follow()
                }
            }))
            .connect_timeout(Duration::from_secs(30))
            .timeout(Duration::from_secs(ATTEMPT_SECONDS))
            .build()
            .map_err(net_err)?;

        let mut req = client.get(url).header(reqwest::header::CACHE_CONTROL, "no-cache");
        if offset > 0 {
            req = req.header(reqwest::header::RANGE, format!("bytes={offset}-"));
        }
        self.resumed = offset > 0;
        let resp = match req.send() {
            Ok(r) => r,
            Err(e) => {
                if insecure_redirect.load(Ordering::SeqCst) {
                    return Err(ModelError::InsecureRedirect);
                }
                return Err(net_err(e));
            }
        };

        let status = resp.status();
        let content_length = resp.content_length().filter(|&n| n > 0);
        let mut received: u64;
        let total: Option<u64>;
        let mut file;
        match status {
            StatusCode::OK => {
                // The server ignored our Range (or we sent none): start the file again.
                received = 0;
                self.resumed = false;
                total = content_length;
                file = OpenOptions::new().write(true).create(true).truncate(true).open(&self.part)?;
            }
            StatusCode::PARTIAL_CONTENT => {
                let (start, size) = parse_content_range(resp.headers().get(reqwest::header::CONTENT_RANGE).and_then(|v| v.to_str().ok()));
                if start != Some(offset) {
                    return Err(ModelError::SizeMismatch { id: id.to_string() });
                }
                received = offset;
                total = size;
                file = OpenOptions::new().write(true).open(&self.part)?;
                file.seek(SeekFrom::End(0))?;
            }
            s => return Err(ModelError::HttpStatus(s.as_u16())),
        }
        if let (Some(expected), Some(total)) = (self.expected_bytes, total) {
            if total != expected {
                return Err(ModelError::SizeMismatch { id: id.to_string() });
            }
        }

        let limit = self.expected_bytes.or(total);
        let mut body = resp;
        let mut buf = vec![0u8; 256 * 1024];
        let mut last_report: Option<Instant> = None;
        loop {
            if self.cancel.is_cancelled() {
                return Err(ModelError::Cancelled);
            }
            let n = match body.read(&mut buf) {
                Ok(0) => break,
                Ok(n) => n,
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
                Err(e) => return Err(ModelError::Network(short_io(&e))),
            };
            file.write_all(&buf[..n])?;
            received += n as u64;
            if limit.is_some_and(|l| received > l) {
                return Err(ModelError::TooLarge { id: id.to_string() });
            }
            if last_report.is_none_or(|t| t.elapsed() >= Duration::from_millis(100)) {
                last_report = Some(Instant::now());
                progress(received, self.expected_bytes.or(total));
            }
        }
        file.flush()?;
        drop(file);
        progress(received, self.expected_bytes.or(total).or(Some(received)));
        Ok(())
    }
}

fn short_io(e: &std::io::Error) -> String {
    format!("{:?}", e.kind())
}

/// A short reason without the address (a URL can carry tokens) or file path.
fn net_err(e: reqwest::Error) -> ModelError {
    let kind = if e.is_timeout() {
        "timed out"
    } else if e.is_connect() {
        "could not connect"
    } else if e.is_redirect() {
        "bad redirect"
    } else if e.is_body() || e.is_decode() {
        "connection broke while reading"
    } else {
        "request failed"
    };
    ModelError::Network(kind.to_string())
}

/// "bytes 100-199/200" -> (Some(100), Some(200)). Unknown parts are None.
pub(crate) fn parse_content_range(header: Option<&str>) -> (Option<u64>, Option<u64>) {
    let Some(h) = header else { return (None, None) };
    let Some(spec) = h.get(..6).filter(|p| p.eq_ignore_ascii_case("bytes ")).map(|_| &h[6..]) else {
        return (None, None);
    };
    let mut halves = spec.splitn(2, '/');
    let range = halves.next().unwrap_or("");
    let start = range.split('-').next().and_then(|s| s.trim().parse().ok());
    let total = halves.next().and_then(|s| s.trim().parse().ok());
    (start, total)
}

