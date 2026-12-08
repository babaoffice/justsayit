use super::downloader::parse_content_range;
use super::files::{identity_of, sha256_of_file, StampFile};
use super::test_support::*;
use super::*;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, UNIX_EPOCH};

// Ported from ModelManagerTests.swift and ModelIntegrityTests.swift.

fn entry(srv: &TestServer, id: &str, path: &str, data: &[u8]) -> ModelEntry {
    ModelEntry::new(id, &format!("{}/{id}", srv.base), &hex_sha256(data), Some(data.len() as u64), path)
}

fn unpinned_entry(srv: &TestServer, id: &str, path: &str) -> ModelEntry {
    ModelEntry::new(id, &format!("{}/{id}", srv.base), "TODO", None, path)
}

fn manager(dir: &Path, entries: Vec<ModelEntry>, unpinned: bool, insecure: bool) -> ModelManager {
    ModelManager::with_options(Manifest::new(entries), dir.to_path_buf(), unpinned, insecure)
}

fn run(m: &ModelManager) -> (Result<(), ModelError>, Vec<Status>) {
    let mut seen = Vec::new();
    let r = m.ensure_all(|s| seen.push(s));
    (r, seen)
}

fn error_text(seen: &[Status]) -> Option<String> {
    match seen.last() {
        Some(Status::Error(t)) => Some(t.clone()),
        _ => None,
    }
}

fn part_files(dir: &Path) -> Vec<PathBuf> {
    fn walk(d: &Path, out: &mut Vec<PathBuf>) {
        if let Ok(rd) = fs::read_dir(d) {
            for e in rd.flatten() {
                let p = e.path();
                if p.is_dir() {
                    walk(&p, out);
                } else if p.extension().is_some_and(|x| x == "part") {
                    out.push(p);
                }
            }
        }
    }
    let mut v = Vec::new();
    walk(dir, &mut v);
    v
}

fn paths(e: &ModelEntry, dir: &Path) -> (PathBuf, PathBuf) {
    let f = e.path_in(dir);
    let mut part = f.clone().into_os_string();
    part.push(".part");
    (f, PathBuf::from(part))
}

// MARK: manifest

#[test]
fn bundled_manifest_has_the_models() {
    let m = bundled();
    assert_eq!(m.entries.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(), ["vad", "sensevoice", "sensevoice-tokens", "whisper", "llm"]);
    let base = "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17";
    assert_eq!(m.entry("vad").unwrap().relative_path, "vad/silero_vad_v5.onnx");
    assert_eq!(m.entry("sensevoice").unwrap().relative_path, format!("{base}/model.int8.onnx"));
    assert_eq!(m.entry("sensevoice-tokens").unwrap().relative_path, format!("{base}/tokens.txt"));
    assert_eq!(m.entry("whisper").unwrap().relative_path, "whisper/ggml-large-v3-turbo-q5_0.bin");
    assert_eq!(m.entry("llm").unwrap().relative_path, "llm/Qwen3-4B-Instruct-2507-Q4_K_M.gguf");
    for e in &m.entries {
        assert!(e.url.starts_with("https://"), "{}", e.id);
        assert!(e.is_pinned() && e.bytes.unwrap() > 0, "{}", e.id);
    }
    assert_eq!(m.entry("whisper").unwrap().bytes, Some(574_041_195));
    assert_eq!(m.entry("llm").unwrap().bytes, Some(2_497_281_120));
    assert_eq!(m.entry("vad").unwrap().sha256, "6b99cbfd39246b6706f98ec13c7c50c6b299181f2474fa05cbc8046acc274396");
    assert_eq!(
        m.entry("sensevoice").unwrap().url,
        format!("https://huggingface.co/csukuangfj/{base}/resolve/2365baeacb507f821a0c8120fcee3d484dba7a07/model.int8.onnx")
    );
    assert!(m.entry("sensevoice-tokens").unwrap().url.ends_with("/2365baeacb507f821a0c8120fcee3d484dba7a07/tokens.txt"));
    assert_eq!(m.entry("vad").unwrap().url, "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad_v5.onnx");
    assert_eq!(
        m.entry("whisper").unwrap().url,
        "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo-q5_0.bin"
    );
    assert_eq!(
        m.entry("llm").unwrap().url,
        "https://huggingface.co/unsloth/Qwen3-4B-Instruct-2507-GGUF/resolve/a06e946bb6b655725eafa393f4a9745d460374c9/Qwen3-4B-Instruct-2507-Q4_K_M.gguf"
    );
}

#[test]
fn manifest_decodes_numbers_and_todo() {
    let hash = "ab".repeat(32);
    let json = format!(r#"[{{"id":"a","url":"https://x/y","sha256":"{hash}","bytes":1234,"relativePath":"d/a.bin"}}]"#);
    let m = Manifest::from_json(&json).unwrap();
    assert!(m.entries[0].bytes == Some(1234) && m.entries[0].is_pinned());
    let todo = r#"[{"id":"a","url":"https://x/y","sha256":" ToDo ","bytes":"TODO","relativePath":"a"}]"#;
    let m = Manifest::from_json(todo).unwrap();
    assert!(m.entries[0].bytes.is_none() && m.entries[0].sha256 == "TODO" && !m.entries[0].is_pinned());
}

#[test]
fn manifest_rejects_unsafe_paths() {
    for p in ["../x", "/abs/x", "a/../x", "a//b", "", "a\\\\b", "C:/x", "./x"] {
        let json = format!(r#"[{{"id":"a","url":"https://x/y","sha256":"TODO","bytes":"TODO","relativePath":"{p}"}}]"#);
        assert!(matches!(Manifest::from_json(&json), Err(ModelError::InvalidManifest(_))), "{p}");
    }
}

#[test]
fn manifest_rejects_duplicate_ids_and_bad_json() {
    let one = r#"{"id":"a","url":"https://x/y","sha256":"TODO","bytes":"TODO","relativePath":"a"}"#;
    assert!(Manifest::from_json(&format!("[{one},{one}]")).is_err());
    assert!(Manifest::from_json("not json").is_err());
}

// MARK: manager: success

#[test]
fn downloads_verifies_and_installs() {
    let srv = TestServer::new();
    let t = TempModels::new("dl");
    let a = sample_data(100_000, 1);
    let b = sample_data(300_000, 2);
    let ea = entry(&srv, "a", "x/a.bin", &a);
    let eb = entry(&srv, "b", "deep/er/b.bin", &b);
    srv.set("/a", Route::Body(a.clone()));
    srv.set("/b", Route::Body(b.clone()));
    let m = manager(&t.dir, vec![ea.clone(), eb.clone()], false, true);
    let (r, seen) = run(&m);
    assert!(r.is_ok());
    assert_eq!(seen.first(), Some(&Status::Loading));
    assert_eq!(seen.last(), Some(&Status::Ready));
    assert_eq!(fs::read(ea.path_in(&t.dir)).unwrap(), a);
    assert_eq!(fs::read(eb.path_in(&t.dir)).unwrap(), b);
    assert!(part_files(&t.dir).is_empty());
    assert_eq!(m.file_path("b"), Some(eb.path_in(&t.dir)));
    assert!(m.file_path("nope").is_none());
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(fs::metadata(&t.dir).unwrap().permissions().mode() & 0o777, 0o700);
    }
    // progress: never goes backwards, stays within 0..=1, names what is downloading
    let mut last = 0.0;
    let mut details = std::collections::HashSet::new();
    for s in &seen {
        if let Status::Downloading { progress, detail } = s {
            assert!(*progress >= last - 1e-9 && *progress <= 1.0);
            last = *progress;
            details.insert(detail.clone());
        }
    }
    assert!(!details.contains("Voice detection model"));
    assert!(details.contains("Model a") && details.contains("Model b"));
    assert!(last > 0.2); // a (25 % of the bytes) is done before b starts
}

#[test]
fn progress_is_weighted_by_bytes() {
    let srv = TestServer::new();
    let t = TempModels::new("weight");
    let a = sample_data(100_000, 3);
    let b = sample_data(300_000, 4);
    let ea = entry(&srv, "a", "a.bin", &a);
    let eb = entry(&srv, "b", "b.bin", &b);
    srv.set("/a", Route::Body(a));
    srv.set("/b", Route::Body(b));
    let (r, seen) = run(&manager(&t.dir, vec![ea, eb], false, true));
    assert!(r.is_ok());
    // When b starts, a is complete: progress is 100000 / 400000, not 1 / 2.
    let at_start_of_b = seen.iter().find_map(|s| match s {
        Status::Downloading { progress, detail } if detail == "Model b" => Some(*progress),
        _ => None,
    });
    assert!((at_start_of_b.unwrap() - 0.25).abs() < 0.001);
}

// MARK: manager: failures

#[test]
fn hash_mismatch_installs_nothing_and_removes_part() {
    let srv = TestServer::new();
    let t = TempModels::new("hash");
    let good = sample_data(50_000, 5);
    let mut bad = good.clone();
    bad[1000] ^= 0xFF; // same size, different content
    let e = entry(&srv, "a", "x/a.bin", &good);
    srv.set("/a", Route::Body(bad));
    let (r, seen) = run(&manager(&t.dir, vec![e.clone()], false, true));
    assert!(matches!(r, Err(ModelError::HashMismatch { .. })));
    assert!(error_text(&seen).unwrap().contains("integrity check"));
    assert!(!e.path_in(&t.dir).exists());
    assert!(part_files(&t.dir).is_empty());
}

#[test]
fn size_mismatch_installs_nothing() {
    let srv = TestServer::new();
    let t = TempModels::new("size");
    let data = sample_data(50_000, 6);
    let mut e = entry(&srv, "a", "a.bin", &data);
    e.bytes = Some(40_000); // manifest says smaller than what the server sends
    srv.set("/a", Route::Body(data));
    let (r, seen) = run(&manager(&t.dir, vec![e.clone()], false, true));
    assert!(r.is_err());
    assert!(error_text(&seen).is_some());
    assert!(!e.path_in(&t.dir).exists());
    assert!(part_files(&t.dir).is_empty());
}

#[test]
fn redirect_to_http_is_refused() {
    let srv = TestServer::new();
    let t = TempModels::new("redir");
    let e = entry(&srv, "a", "a.bin", &sample_data(10_000, 7));
    srv.set("/a", Route::Redirect("http://example.invalid/model.bin".into()));
    let (r, seen) = run(&manager(&t.dir, vec![e.clone()], false, true));
    assert_eq!(r, Err(ModelError::InsecureRedirect));
    assert!(error_text(&seen).unwrap().contains("redirect"));
    assert!(!e.path_in(&t.dir).exists());
    assert!(part_files(&t.dir).is_empty());
    assert_eq!(srv.requests().iter().map(|r| r.path.as_str()).collect::<Vec<_>>(), ["/a"]); // nothing fetched from the target
}

#[test]
fn redirect_to_file_scheme_is_refused() {
    let srv = TestServer::new();
    let t = TempModels::new("redirfile");
    let e = entry(&srv, "a", "a.bin", &sample_data(10, 8));
    srv.set("/a", Route::Redirect("file:///etc/passwd".into()));
    let (r, seen) = run(&manager(&t.dir, vec![e.clone()], false, true));
    assert!(r.is_err());
    assert!(error_text(&seen).is_some());
    assert!(!e.path_in(&t.dir).exists());
}

#[test]
fn plain_http_is_refused_unless_test_mode_is_on() {
    let srv = TestServer::new();
    let t = TempModels::new("http");
    let data = sample_data(10_000, 9);
    let e = entry(&srv, "a", "a.bin", &data);
    srv.set("/a", Route::Body(data));
    let (r, seen) = run(&manager(&t.dir, vec![e], false, false));
    assert!(matches!(r, Err(ModelError::InsecureUrl(_))));
    assert!(error_text(&seen).unwrap().contains("HTTPS"));
    assert!(srv.requests().is_empty());
}

#[test]
fn public_constructor_never_allows_http_or_unpinned() {
    let srv = TestServer::new();
    let t = TempModels::new("pub");
    let data = sample_data(100, 9);
    let e = entry(&srv, "a", "a.bin", &data);
    srv.set("/a", Route::Body(data));
    let (r, _) = run(&ModelManager::new(Manifest::new(vec![e]), t.dir.clone()));
    assert!(matches!(r, Err(ModelError::InsecureUrl(_))));
    assert!(srv.requests().is_empty());
}

#[test]
fn http_error_status_is_an_error() {
    let srv = TestServer::new();
    let t = TempModels::new("status");
    let e = entry(&srv, "a", "a.bin", &sample_data(10, 10));
    srv.set("/a", Route::Status(503));
    let (r, seen) = run(&manager(&t.dir, vec![e], false, true));
    assert_eq!(r, Err(ModelError::HttpStatus(503)));
    assert!(error_text(&seen).unwrap().contains("503"));
    let mut e2 = entry(&srv, "b", "b.bin", &sample_data(10, 10));
    e2.url = format!("{}/missing", srv.base);
    let (r2, seen2) = run(&manager(&t.dir, vec![e2], false, true));
    assert_eq!(r2, Err(ModelError::HttpStatus(404)));
    assert!(error_text(&seen2).unwrap().contains("404"));
}

#[test]
fn error_message_has_no_home_path_and_no_url() {
    let srv = TestServer::new();
    let t = TempModels::new("nohome");
    let e = entry(&srv, "a", "a.bin", &sample_data(10, 11));
    srv.set("/a", Route::Status(500));
    let (_, seen) = run(&manager(&t.dir, vec![e], false, true));
    let text = error_text(&seen).unwrap();
    assert!(!text.contains(&dirs::home_dir().unwrap().to_string_lossy().into_owned()));
    assert!(!text.contains("127.0.0.1"));
}

#[test]
fn connection_refused_is_a_short_network_error() {
    let t = TempModels::new("refused");
    let data = sample_data(10, 12);
    let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = l.local_addr().unwrap().port();
    drop(l);
    let e = ModelEntry::new("a", &format!("http://127.0.0.1:{port}/a"), &hex_sha256(&data), Some(10), "a.bin");
    let (r, seen) = run(&manager(&t.dir, vec![e], false, true));
    assert!(matches!(r, Err(ModelError::Network(_))));
    assert!(!error_text(&seen).unwrap().contains(&port.to_string()));
}

// MARK: unpinned

#[test]
fn refuses_todo_hashes_unless_allowed() {
    let srv = TestServer::new();
    let t = TempModels::new("todo");
    let data = sample_data(20_000, 12);
    let e = unpinned_entry(&srv, "a", "a.bin");
    srv.set("/a", Route::Body(data.clone()));
    let (r, seen) = run(&manager(&t.dir, vec![e.clone()], false, true));
    assert_eq!(r, Err(ModelError::NotPinned("a".into())));
    assert!(error_text(&seen).unwrap().contains("pinned"));
    assert!(srv.requests().is_empty());
    assert!(!e.path_in(&t.dir).exists());

    let dev = manager(&t.dir, vec![e.clone()], true, true);
    let (r, seen) = run(&dev);
    assert!(r.is_ok());
    assert_eq!(seen.last(), Some(&Status::Ready));
    assert_eq!(fs::read(e.path_in(&t.dir)).unwrap(), data);
}

#[test]
fn unpinned_file_on_disk_does_not_count_as_present() {
    let srv = TestServer::new();
    let t = TempModels::new("todofile");
    let e = unpinned_entry(&srv, "a", "a.bin");
    fs::create_dir_all(&t.dir).unwrap();
    fs::write(e.path_in(&t.dir), [1, 2, 3]).unwrap();
    let (r, seen) = run(&manager(&t.dir, vec![e], false, true));
    assert!(r.is_err());
    assert!(error_text(&seen).unwrap().contains("pinned"));
}

// MARK: stamp cache

#[test]
fn existing_good_file_is_hashed_once_then_trusted() {
    let srv = TestServer::new();
    let t = TempModels::new("stamp");
    let data = sample_data(80_000, 13);
    let e = entry(&srv, "a", "x/a.bin", &data);
    fs::create_dir_all(e.path_in(&t.dir).parent().unwrap()).unwrap();
    fs::write(e.path_in(&t.dir), &data).unwrap();

    let first = manager(&t.dir, vec![e.clone()], false, true);
    assert!(run(&first).0.is_ok());
    assert_eq!(first.hash_count(), 1);
    assert!(srv.requests().is_empty()); // nothing downloaded
    assert!(t.dir.join(".verified.json").exists());

    let second = manager(&t.dir, vec![e], false, true); // "next launch"
    let (r, seen) = run(&second);
    assert!(r.is_ok());
    assert_eq!(second.hash_count(), 0); // the stamp is enough
    assert_eq!(seen.last(), Some(&Status::Ready));
}

#[test]
fn installed_file_is_not_hashed_again_next_launch() {
    let srv = TestServer::new();
    let t = TempModels::new("again");
    let data = sample_data(60_000, 14);
    let e = entry(&srv, "a", "a.bin", &data);
    srv.set("/a", Route::Body(data));
    assert!(run(&manager(&t.dir, vec![e.clone()], false, true)).0.is_ok());
    let again = manager(&t.dir, vec![e], false, true);
    assert!(run(&again).0.is_ok());
    assert_eq!(again.hash_count(), 0);
    assert_eq!(srv.requests().len(), 1);
}

#[test]
fn changed_content_forces_rehash_and_repair() {
    let srv = TestServer::new();
    let t = TempModels::new("repair");
    let data = sample_data(60_000, 15);
    let e = entry(&srv, "a", "a.bin", &data);
    srv.set("/a", Route::Body(data.clone()));
    assert!(run(&manager(&t.dir, vec![e.clone()], false, true)).0.is_ok());

    // Corrupt the file but keep its size: the changed mtime / ctime invalidates the stamp, so it is hashed and replaced.
    let mut bad = data.clone();
    bad[10] ^= 0x55;
    std::thread::sleep(Duration::from_millis(20));
    fs::write(e.path_in(&t.dir), &bad).unwrap();
    let m = manager(&t.dir, vec![e.clone()], false, true);
    assert!(run(&m).0.is_ok());
    assert!(m.hash_count() >= 1);
    assert_eq!(fs::read(e.path_in(&t.dir)).unwrap(), data);
    assert_eq!(srv.requests().len(), 2);
}

#[test]
fn wrong_size_file_is_replaced_without_hashing() {
    let srv = TestServer::new();
    let t = TempModels::new("wrongsize");
    let data = sample_data(30_000, 16);
    let e = entry(&srv, "a", "a.bin", &data);
    srv.set("/a", Route::Body(data.clone()));
    fs::create_dir_all(&t.dir).unwrap();
    fs::write(e.path_in(&t.dir), b"short").unwrap();
    assert!(run(&manager(&t.dir, vec![e.clone()], false, true)).0.is_ok());
    assert_eq!(fs::read(e.path_in(&t.dir)).unwrap(), data);
}

// MARK: resume

#[test]
fn resumes_a_part_file() {
    let srv = TestServer::new();
    let t = TempModels::new("resume");
    let data = sample_data(200_000, 17);
    let e = entry(&srv, "a", "a.bin", &data);
    srv.set("/a", Route::Body(data.clone()));
    fs::create_dir_all(&t.dir).unwrap();
    let (file, part) = paths(&e, &t.dir);
    fs::write(&part, &data[..60_000]).unwrap();
    assert!(run(&manager(&t.dir, vec![e], false, true)).0.is_ok());
    assert_eq!(fs::read(file).unwrap(), data);
    assert_eq!(srv.requests()[0].range.as_deref(), Some("bytes=60000-"));
    assert!(part_files(&t.dir).is_empty());
}

#[test]
fn bad_resumed_part_is_retried_from_scratch() {
    let srv = TestServer::new();
    let t = TempModels::new("badresume");
    let data = sample_data(150_000, 18);
    let e = entry(&srv, "a", "a.bin", &data);
    srv.set("/a", Route::Body(data.clone()));
    fs::create_dir_all(&t.dir).unwrap();
    let (file, part) = paths(&e, &t.dir);
    fs::write(&part, sample_data(50_000, 99)).unwrap(); // garbage prefix
    assert!(run(&manager(&t.dir, vec![e], false, true)).0.is_ok());
    assert_eq!(fs::read(file).unwrap(), data);
    let reqs = srv.requests();
    assert_eq!(reqs.len(), 2);
    assert!(reqs[0].range.as_deref() == Some("bytes=50000-") && reqs[1].range.is_none());
}

#[test]
fn oversized_part_file_starts_over() {
    let srv = TestServer::new();
    let t = TempModels::new("bigpart");
    let data = sample_data(40_000, 19);
    let e = entry(&srv, "a", "a.bin", &data);
    srv.set("/a", Route::Body(data.clone()));
    fs::create_dir_all(&t.dir).unwrap();
    let (file, part) = paths(&e, &t.dir);
    fs::write(&part, sample_data(90_000, 20)).unwrap();
    assert!(run(&manager(&t.dir, vec![e], false, true)).0.is_ok());
    assert_eq!(fs::read(file).unwrap(), data);
    assert!(srv.requests()[0].range.is_none());
}

#[test]
fn complete_part_file_is_verified_without_a_request() {
    let srv = TestServer::new();
    let t = TempModels::new("completepart");
    let data = sample_data(40_000, 21);
    let e = entry(&srv, "a", "a.bin", &data);
    fs::create_dir_all(&t.dir).unwrap();
    let (file, part) = paths(&e, &t.dir);
    fs::write(&part, &data).unwrap();
    assert!(run(&manager(&t.dir, vec![e], false, true)).0.is_ok());
    assert_eq!(fs::read(file).unwrap(), data);
    assert!(srv.requests().is_empty());
}

#[cfg(unix)]
#[test]
fn symlinked_part_file_is_never_written_through() {
    let srv = TestServer::new();
    let t = TempModels::new("sympart");
    let data = sample_data(20_000, 23);
    let e = entry(&srv, "a", "a.bin", &data);
    srv.set("/a", Route::Body(data.clone()));
    fs::create_dir_all(&t.dir).unwrap();
    let (file, part) = paths(&e, &t.dir);
    let victim = t.root.join("victim.txt");
    fs::write(&victim, "precious").unwrap();
    symlink(&victim, &part);
    assert!(run(&manager(&t.dir, vec![e], false, true)).0.is_ok());
    assert_eq!(fs::read(file).unwrap(), data);
    assert_eq!(fs::read_to_string(victim).unwrap(), "precious");
}

#[test]
fn concurrent_ensure_all_runs_once() {
    let srv = TestServer::new();
    let t = TempModels::new("concurrent");
    let data = sample_data(50_000, 21);
    let e = entry(&srv, "a", "a.bin", &data);
    srv.set("/a", Route::Body(data));
    let m = std::sync::Arc::new(manager(&t.dir, vec![e], false, true));
    let hs: Vec<_> = (0..2)
        .map(|_| {
            let m = m.clone();
            std::thread::spawn(move || m.ensure_all(|_| {}))
        })
        .collect();
    for h in hs {
        assert!(h.join().unwrap().is_ok());
    }
    assert_eq!(srv.requests().len(), 1);
}

#[test]
fn cancel_stops_the_download() {
    let srv = TestServer::new();
    let t = TempModels::new("cancel");
    let data = sample_data(2_000_000, 22);
    let e = entry(&srv, "a", "a.bin", &data);
    srv.set("/a", Route::Body(data));
    let m = manager(&t.dir, vec![e.clone()], false, true);
    let token = m.cancel_token();
    let mut seen = Vec::new();
    let r = m.ensure_all(|s| {
        if matches!(s, Status::Downloading { .. }) {
            token.cancel();
        }
        seen.push(s);
    });
    assert_eq!(r, Err(ModelError::Cancelled));
    assert_eq!(error_text(&seen).as_deref(), Some("Model download was cancelled."));
    assert!(!e.path_in(&t.dir).exists());
    // and it can run again afterwards
    assert!(m.ensure_all(|_| {}).is_ok());
}

#[test]
fn content_range_parsing() {
    assert_eq!(parse_content_range(Some("bytes 100-199/200")), (Some(100), Some(200)));
    assert_eq!(parse_content_range(Some("bytes 0-9/*")), (Some(0), None));
    assert_eq!(parse_content_range(None), (None, None));
    assert_eq!(parse_content_range(Some("garbage")), (None, None));
}

// MARK: integrity (ModelIntegrityTests.swift)

fn install(dir: &Path, e: &ModelEntry, data: &[u8]) -> PathBuf {
    let p = e.path_in(dir);
    fs::create_dir_all(p.parent().unwrap()).unwrap();
    fs::write(&p, data).unwrap();
    p
}

fn local_entry(id: &str, path: &str, data: &[u8]) -> ModelEntry {
    ModelEntry::new(id, &format!("https://example.invalid/{id}"), &hex_sha256(data), Some(data.len() as u64), path)
}

fn local_manager(dir: &Path, entries: Vec<ModelEntry>) -> ModelManager {
    ModelManager::new(Manifest::new(entries), dir.to_path_buf())
}

/// Replaces the bytes with different bytes of the same length and puts the old mtime back.
fn swap_keeping_mtime(path: &Path, data: &[u8]) {
    let old = identity_of(path).unwrap();
    fs::write(path, data).unwrap();
    let t = UNIX_EPOCH + Duration::from_nanos(old.mtime_ns as u64);
    fs::OpenOptions::new().write(true).open(path).unwrap().set_modified(t).unwrap();
}

#[cfg(unix)]
fn symlink(from: &Path, to: &Path) {
    std::os::unix::fs::symlink(from, to).unwrap();
}
#[cfg(windows)]
fn symlink(from: &Path, to: &Path) {
    // needs Developer Mode or admin; the test is skipped when it cannot be created
    let _ = std::os::windows::fs::symlink_file(from, to);
}

#[test]
fn identity_refuses_symlinks_and_has_ctime_and_inode() {
    let t = TempModels::new("ident");
    fs::create_dir_all(&t.dir).unwrap();
    let real = t.dir.join("real.bin");
    fs::write(&real, sample_data(1000, 1)).unwrap();
    let link = t.dir.join("link.bin");
    symlink(&real, &link);
    let id = identity_of(&real).unwrap();
    assert!(id.size == 1000 && id.ctime_ns > 0 && id.inode > 0 && id.mtime_ns > 0);
    if link.symlink_metadata().is_ok() {
        assert!(identity_of(&link).is_none());
    }
    assert!(identity_of(&t.dir).is_none());
    assert!(identity_of(&t.dir.join("nope")).is_none());
}

#[test]
fn symlinked_model_is_not_present() {
    let t = TempModels::new("symmodel");
    fs::create_dir_all(&t.dir).unwrap();
    let data = sample_data(5000, 3);
    let e = local_entry("a", "a.bin", &data);
    let outside = t.root.join("outside.bin");
    fs::write(&outside, &data).unwrap();
    let link = t.dir.join("a.bin");
    symlink(&outside, &link);
    if link.symlink_metadata().is_err() {
        return;
    }
    let m = local_manager(&t.dir, vec![e]);
    // The symlink is not accepted as the model: the manager tries to download it (and fails: the address is fake).
    assert!(m.ensure_all(|_| {}).is_err());
    assert_eq!(m.hash_count(), 0);
}

#[test]
fn old_stamp_without_ctime_and_inode_decodes_and_forces_one_rehash() {
    let srv = TestServer::new();
    let t = TempModels::new("oldstamp");
    let data = sample_data(20_000, 4);
    let e = entry(&srv, "a", "a.bin", &data);
    let path = install(&t.dir, &e, &data);
    let id = identity_of(&path).unwrap();
    // a stamp file from the old version: size, mtime and sha256 only
    let old = format!(r#"{{"a.bin":{{"mtimeNs":{},"sha256":"{}","size":{}}}}}"#, id.mtime_ns, e.sha256, id.size);
    fs::write(t.dir.join(".verified.json"), old).unwrap();
    let loaded = StampFile::load(&t.dir);
    assert!(loaded.stamps["a.bin"].ctime_ns.is_none());
    assert!(!loaded.stamps["a.bin"].matches(&id));

    let first = manager(&t.dir, vec![e.clone()], false, true);
    assert!(run(&first).0.is_ok());
    assert_eq!(first.hash_count(), 1); // one re-hash, no error
    let second = manager(&t.dir, vec![e], false, true);
    assert!(run(&second).0.is_ok());
    assert_eq!(second.hash_count(), 0); // and the new stamp is trusted
    let upgraded = &StampFile::load(&t.dir).stamps["a.bin"];
    assert!(upgraded.ctime_ns.is_some() && upgraded.inode.is_some());
}

#[test]
fn swap_keeping_size_and_mtime_forces_rehash() {
    let srv = TestServer::new();
    let t = TempModels::new("swap");
    let good = sample_data(30_000, 5);
    let evil = sample_data(30_000, 6);
    let e = entry(&srv, "a", "a.bin", &good);
    let path = install(&t.dir, &e, &good);
    assert!(run(&manager(&t.dir, vec![e.clone()], false, true)).0.is_ok());
    std::thread::sleep(Duration::from_millis(20));
    swap_keeping_mtime(&path, &evil);
    let before = identity_of(&path).unwrap();
    let stamp = StampFile::load(&t.dir).stamps["a.bin"].clone();
    assert!(stamp.size == before.size && stamp.mtime_ns == before.mtime_ns); // size and mtime alone would be fooled
    assert!(!stamp.matches(&before)); // ctime (or inode) gives it away

    let m = manager(&t.dir, vec![e], false, true);
    let _ = m.ensure_all(|_| {}); // it tries to re-download the (fake) address and fails, but it must have hashed first
    assert!(m.hash_count() >= 1);
}

#[cfg(unix)]
#[test]
fn stamp_file_is_written_with_mode_0600() {
    use std::os::unix::fs::PermissionsExt;
    let t = TempModels::new("stamp600");
    fs::create_dir_all(&t.dir).unwrap();
    // a leftover temp file with loose permissions must not leak into the new one
    let tmp = t.dir.join(format!("..verified.json.{}.tmp", std::process::id()));
    fs::write(&tmp, "x").unwrap();
    fs::set_permissions(&tmp, fs::Permissions::from_mode(0o644)).unwrap();
    let mut f = StampFile::load(&t.dir);
    f.stamps.insert("a".into(), Stamp { size: 1, mtime_ns: 2, sha256: "abc".into(), ctime_ns: Some(3), inode: Some(4) });
    f.save();
    assert_eq!(fs::metadata(&f.path).unwrap().permissions().mode() & 0o777, 0o600);
    assert!(!tmp.exists());
    assert_eq!(StampFile::load(&t.dir).stamps["a"], f.stamps["a"]);
}

#[test]
fn verify_before_load_accepts_the_verified_file() {
    let t = TempModels::new("vbl1");
    let data = sample_data(40_000, 7);
    let e = local_entry("m", "m/a.bin", &data);
    let path = install(&t.dir, &e, &data);
    let m = local_manager(&t.dir, vec![e]);
    assert!(m.ensure_all(|_| {}).is_ok());
    assert_eq!(m.hash_count(), 1);
    assert_eq!(m.verify_before_load(&path), Ok(()));
}

#[test]
fn verify_before_load_without_stamp_rehashes_and_records() {
    let t = TempModels::new("vbl2");
    let data = sample_data(10_000, 8);
    let e = local_entry("a", "a.bin", &data);
    let path = install(&t.dir, &e, &data);
    let mf = Manifest::new(vec![e]);
    assert_eq!(verify_before_load(&path, &t.dir, Some(&mf)), Ok(()));
    let id = identity_of(&path).unwrap();
    assert!(StampFile::load(&t.dir).stamps["a.bin"].matches(&id));
}

#[test]
fn verify_before_load_refuses_swap_that_keeps_size_and_mtime() {
    let t = TempModels::new("vbl3");
    let good = sample_data(50_000, 9);
    let evil = sample_data(50_000, 10);
    let e = local_entry("speech", "a.bin", &good);
    let path = install(&t.dir, &e, &good);
    let mf = Manifest::new(vec![e]);
    assert_eq!(verify_before_load(&path, &t.dir, Some(&mf)), Ok(()));
    std::thread::sleep(Duration::from_millis(20));
    swap_keeping_mtime(&path, &evil);
    assert_eq!(verify_before_load(&path, &t.dir, Some(&mf)), Err(IntegrityError::Changed("speech".into())));
    // putting the right bytes back is accepted again (it is re-hashed, and the stamp renewed)
    swap_keeping_mtime(&path, &good);
    assert_eq!(verify_before_load(&path, &t.dir, Some(&mf)), Ok(()));
}

#[test]
fn verify_before_load_refuses_symlink_missing_wrong_size_and_unknown_files() {
    let t = TempModels::new("vbl4");
    fs::create_dir_all(&t.dir).unwrap();
    let data = sample_data(8_000, 11);
    let e = local_entry("vad", "a.bin", &data);
    let mf = Manifest::new(vec![e]);
    let url = t.dir.join("a.bin");
    assert_eq!(verify_before_load(&url, &t.dir, Some(&mf)), Err(IntegrityError::Missing("vad".into())));
    let real = t.dir.join("real.bin");
    fs::write(&real, &data).unwrap();
    symlink(&real, &url);
    if url.symlink_metadata().is_ok() {
        assert_eq!(verify_before_load(&url, &t.dir, Some(&mf)), Err(IntegrityError::Missing("vad".into())));
        fs::remove_file(&url).unwrap();
    }
    let mut longer = data.clone();
    longer.push(1);
    fs::write(&url, longer).unwrap();
    assert_eq!(verify_before_load(&url, &t.dir, Some(&mf)), Err(IntegrityError::Changed("vad".into())));
    assert_eq!(
        verify_before_load(&t.dir.join("other.bin"), &t.dir, Some(&mf)),
        Err(IntegrityError::NotInManifest("other.bin".into()))
    );
}

#[cfg(debug_assertions)]
#[test]
fn verify_before_load_allows_unpinned_only_in_dev_builds() {
    let t = TempModels::new("vbl5");
    let e = ModelEntry::new("x", "https://example.invalid/x", "TODO", None, "x.bin");
    let path = install(&t.dir, &e, b"abc");
    assert_eq!(verify_before_load(&path, &t.dir, Some(&Manifest::new(vec![e]))), Ok(()));
}

#[test]
fn sha256_of_file_matches_known_vector() {
    let t = TempModels::new("sha");
    fs::create_dir_all(&t.dir).unwrap();
    let p = t.dir.join("abc.txt");
    fs::write(&p, b"abc").unwrap();
    assert_eq!(sha256_of_file(&p).unwrap(), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
}

#[test]
fn error_texts_are_short_and_path_free() {
    for e in [
        ModelError::ManifestMissing,
        ModelError::NotPinned("llm".into()),
        ModelError::InsecureUrl("llm".into()),
        ModelError::InsecureRedirect,
        ModelError::HttpStatus(500),
        ModelError::SizeMismatch { id: "a".into() },
        ModelError::HashMismatch { id: "a".into() },
        ModelError::TooLarge { id: "a".into() },
    ] {
        assert!(!e.to_string().contains('/') && e.to_string().len() < 80, "{e}");
    }
}
