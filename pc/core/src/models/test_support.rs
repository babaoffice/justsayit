//! A tiny HTTP/1.1 server on 127.0.0.1 for the downloader tests. One request per connection.
//! Serves bodies with Range support (206), redirects and plain status codes; logs every request.

use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

#[derive(Clone)]
pub enum Route {
    Body(Vec<u8>),
    Redirect(String),
    Status(u16),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Request {
    pub path: String,
    pub range: Option<String>,
}

pub struct TestServer {
    pub base: String,
    routes: Arc<Mutex<HashMap<String, Route>>>,
    log: Arc<Mutex<Vec<Request>>>,
    stop: Arc<AtomicBool>,
}

impl TestServer {
    pub fn new() -> TestServer {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        listener.set_nonblocking(true).unwrap();
        let port = listener.local_addr().unwrap().port();
        let routes: Arc<Mutex<HashMap<String, Route>>> = Default::default();
        let log: Arc<Mutex<Vec<Request>>> = Default::default();
        let stop = Arc::new(AtomicBool::new(false));
        {
            let (routes, log, stop) = (routes.clone(), log.clone(), stop.clone());
            std::thread::spawn(move || {
                while !stop.load(Ordering::SeqCst) {
                    match listener.accept() {
                        Ok((s, _)) => {
                            let (routes, log) = (routes.clone(), log.clone());
                            std::thread::spawn(move || handle(s, routes, log));
                        }
                        Err(_) => std::thread::sleep(Duration::from_millis(5)),
                    }
                }
            });
        }
        TestServer { base: format!("http://127.0.0.1:{port}"), routes, log, stop }
    }

    pub fn set(&self, path: &str, route: Route) {
        self.routes.lock().unwrap().insert(path.to_string(), route);
    }

    pub fn requests(&self) -> Vec<Request> {
        self.log.lock().unwrap().clone()
    }
}

impl Drop for TestServer {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
    }
}

fn handle(mut s: TcpStream, routes: Arc<Mutex<HashMap<String, Route>>>, log: Arc<Mutex<Vec<Request>>>) {
    s.set_nonblocking(false).ok();
    s.set_read_timeout(Some(Duration::from_secs(5))).ok();
    let mut received = Vec::new();
    let mut buf = [0u8; 8192];
    while !received.windows(4).any(|w| w == b"\r\n\r\n") {
        match s.read(&mut buf) {
            Ok(0) | Err(_) => return,
            Ok(n) => received.extend_from_slice(&buf[..n]),
        }
        if received.len() > 65536 {
            return;
        }
    }
    let text = String::from_utf8_lossy(&received).into_owned();
    let mut lines = text.split("\r\n");
    let first = lines.next().unwrap_or("");
    let mut parts = first.split(' ');
    let (_, Some(path)) = (parts.next(), parts.next()) else { return };
    let range = lines
        .find(|l| l.to_lowercase().starts_with("range:"))
        .map(|l| l[6..].trim().to_string());
    log.lock().unwrap().push(Request { path: path.to_string(), range: range.clone() });
    let route = routes.lock().unwrap().get(path).cloned();

    let mut body: Vec<u8> = Vec::new();
    let mut head;
    match route {
        Some(Route::Body(data)) => {
            let start = range
                .as_deref()
                .and_then(|r| r.strip_prefix("bytes="))
                .and_then(|r| r.split('-').next())
                .and_then(|n| n.parse::<usize>().ok());
            match start {
                Some(start) if start >= data.len() => {
                    head = format!("HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */{}\r\n", data.len());
                }
                Some(start) => {
                    body = data[start..].to_vec();
                    head = format!("HTTP/1.1 206 Partial Content\r\nContent-Range: bytes {}-{}/{}\r\n", start, data.len() - 1, data.len());
                }
                None => {
                    body = data;
                    head = "HTTP/1.1 200 OK\r\n".to_string();
                }
            }
        }
        Some(Route::Redirect(to)) => head = format!("HTTP/1.1 302 Found\r\nLocation: {to}\r\n"),
        Some(Route::Status(code)) => head = format!("HTTP/1.1 {code} Status\r\n"),
        None => head = "HTTP/1.1 404 Not Found\r\n".to_string(),
    }
    head += &format!("Content-Length: {}\r\nConnection: close\r\n\r\n", body.len());
    let _ = s.write_all(head.as_bytes());
    let _ = s.write_all(&body);
}

pub fn hex_sha256(data: &[u8]) -> String {
    super::files::hex(&Sha256::digest(data))
}

/// Deterministic pseudo-random bytes, so a wrong byte offset is noticed.
pub fn sample_data(count: usize, seed: u64) -> Vec<u8> {
    let mut x = seed;
    (0..count)
        .map(|_| {
            x = x.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            (x >> 33) as u8
        })
        .collect()
}

/// A unique temp folder `<tmp>/jsi-<tag>-<pid>-<n>/models` (removed on drop of the returned guard).
pub struct TempModels {
    pub root: std::path::PathBuf,
    pub dir: std::path::PathBuf,
}

impl TempModels {
    pub fn new(tag: &str) -> TempModels {
        use std::sync::atomic::AtomicUsize;
        static N: AtomicUsize = AtomicUsize::new(0);
        let root = std::env::temp_dir().join(format!("jsi-{tag}-{}-{}", std::process::id(), N.fetch_add(1, Ordering::SeqCst)));
        let dir = root.join("models");
        let _ = std::fs::remove_dir_all(&root);
        TempModels { root, dir }
    }
}

impl Drop for TempModels {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.root);
    }
}
