//! The Whisper side: a `jsi-whisper-host` child process (see whisper-host/src/main.rs for why it is a process and
//! for the wire format).

use crate::{EngineError, Gpu, Result};
use serde_json::{json, Value};
use std::io::{self, BufReader, BufWriter, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};

pub const HOST_NAME: &str = if cfg!(windows) { "jsi-whisper-host.exe" } else { "jsi-whisper-host" };

/// Where the host binary is: `$JSI_WHISPER_HOST`, else beside the running executable (the installed layout, and
/// `target/<profile>/` in development), else one folder up (test binaries live in `target/<profile>/deps/`).
pub fn find_host() -> Option<PathBuf> {
    if let Some(p) = std::env::var_os("JSI_WHISPER_HOST") {
        let p = PathBuf::from(p);
        return p.is_file().then_some(p);
    }
    let exe = std::env::current_exe().ok()?;
    let dir = exe.parent()?;
    [dir.join(HOST_NAME), dir.parent()?.join(HOST_NAME)].into_iter().find(|p| p.is_file())
}

pub struct WhisperClient {
    child: Child,
    stdin: BufWriter<ChildStdin>,
    stdout: BufReader<ChildStdout>,
}

fn write_frame(w: &mut impl Write, v: &Value, data: &[f32]) -> io::Result<()> {
    let json = serde_json::to_vec(v).map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
    w.write_all(&(json.len() as u32).to_le_bytes())?;
    w.write_all(&json)?;
    w.write_all(&((data.len() * 4) as u32).to_le_bytes())?;
    // f32 little-endian; every platform we build for is little-endian
    let bytes = unsafe { std::slice::from_raw_parts(data.as_ptr() as *const u8, data.len() * 4) };
    w.write_all(bytes)?;
    w.flush()
}

fn read_frame(r: &mut impl Read) -> io::Result<Value> {
    let mut len = [0u8; 4];
    r.read_exact(&mut len)?;
    let mut json = vec![0u8; u32::from_le_bytes(len) as usize];
    r.read_exact(&mut json)?;
    r.read_exact(&mut len)?; // data length (replies carry none)
    let n = u32::from_le_bytes(len) as usize;
    if n > 0 {
        io::copy(&mut r.take(n as u64), &mut io::sink())?;
    }
    serde_json::from_slice(&json).map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))
}

impl WhisperClient {
    /// Starts the host and waits until it has loaded the model (a second or two, longer on first read from disk).
    pub fn start(host: &Path, model: &Path, gpu: Gpu, threads: usize) -> Result<WhisperClient> {
        let mut cmd = Command::new(host);
        cmd.arg("--model").arg(model).arg("--threads").arg(threads.to_string());
        cmd.arg("--gpu").arg(if gpu == Gpu::Cpu { "cpu" } else { "auto" });
        cmd.stdin(Stdio::piped()).stdout(Stdio::piped());
        // ggml's own logging goes to stderr; it can echo text, so it is dropped unless asked for
        cmd.stderr(if std::env::var("JSI_LOG").ok().as_deref() == Some("1") { Stdio::inherit() } else { Stdio::null() });
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            cmd.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
        }
        let mut child = cmd.spawn().map_err(|e| EngineError::LoadFailed(format!("Whisper host: {e}")))?;
        let stdin = BufWriter::new(child.stdin.take().expect("piped"));
        let mut stdout = BufReader::new(child.stdout.take().expect("piped"));
        match read_frame(&mut stdout) {
            Ok(v) if v["ok"].as_bool() == Some(true) => Ok(WhisperClient { child, stdin, stdout }),
            Ok(v) => {
                let _ = child.wait();
                Err(EngineError::LoadFailed(v["error"].as_str().unwrap_or("Whisper model").to_string()))
            }
            Err(_) => {
                let _ = child.kill();
                let _ = child.wait();
                Err(EngineError::LoadFailed("Whisper host stopped while loading".into()))
            }
        }
    }

    fn call(&mut self, req: Value, samples: &[f32]) -> Result<Value> {
        let io_err = |e: io::Error| EngineError::NotReady(format!("Whisper host: {e}"));
        write_frame(&mut self.stdin, &req, samples).map_err(io_err)?;
        let v = read_frame(&mut self.stdout).map_err(io_err)?;
        if v["ok"].as_bool() == Some(true) {
            Ok(v)
        } else {
            Err(EngineError::NotReady(v["error"].as_str().unwrap_or("Whisper failed").to_string()))
        }
    }

    /// Language probabilities from the first seconds of audio.
    pub fn detect(&mut self, samples: &[f32]) -> Result<Vec<(String, f32)>> {
        let v = self.call(json!({"op": "detect"}), samples)?;
        Ok(v["probs"]
            .as_array()
            .map(|a| {
                a.iter()
                    .filter_map(|p| Some((p[0].as_str()?.to_string(), p[1].as_f64()? as f32)))
                    .collect()
            })
            .unwrap_or_default())
    }

    pub fn transcribe(&mut self, samples: &[f32], lang: &str, prompt: &str) -> Result<String> {
        let v = self.call(json!({"op": "transcribe", "lang": lang, "prompt": prompt}), samples)?;
        Ok(v["text"].as_str().unwrap_or("").to_string())
    }

    /// Asks the host to leave (it frees its Metal/Vulkan buffers first), then waits a moment and kills it if it hangs.
    pub fn shutdown(mut self) {
        let _ = write_frame(&mut self.stdin, &json!({"op": "quit"}), &[]);
        let _ = self.stdin.flush();
        for _ in 0..60 {
            if matches!(self.child.try_wait(), Ok(Some(_))) {
                return;
            }
            std::thread::sleep(std::time::Duration::from_millis(50));
        }
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

impl Drop for WhisperClient {
    fn drop(&mut self) {
        // Dropped without `shutdown` (a crash path): closing stdin ends the host; make sure it is gone.
        if matches!(self.child.try_wait(), Ok(None)) {
            let _ = self.child.kill();
        }
        let _ = self.child.wait();
    }
}
