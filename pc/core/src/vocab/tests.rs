use super::*;
use std::fs;
use std::path::PathBuf;

// Ported from VocabularyTests.swift.

fn temp_dir(name: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("jsi-vocab-{name}-{}-{:?}", std::process::id(), std::thread::current().id()));
    let _ = fs::remove_dir_all(&d);
    d
}

#[cfg(unix)]
fn mode(p: &Path) -> u32 {
    use std::os::unix::fs::PermissionsExt;
    fs::metadata(p).unwrap().permissions().mode() & 0o777
}

#[test]
fn creates_default_file_with_private_modes() {
    let root = temp_dir("create");
    let dir = root.join("support");
    let file = dir.join("vocab.txt");
    let v = load(&file); // file missing -> default is written
    assert!(file.exists());
    assert!(v.contains(&"ChatDaddy".to_string()) && v.contains(&"WhatsApp".to_string()));
    assert_eq!(v, ["JustSayIt", "Claude", "Claude Code", "ChatDaddy", "WhatsApp"]);
    #[cfg(unix)]
    {
        assert_eq!(mode(&dir), 0o700);
        assert_eq!(mode(&file), 0o600);
    }
    let _ = fs::remove_dir_all(root);
}

#[test]
fn reads_trims_and_skips_blank_lines() {
    let root = temp_dir("trim");
    let file = root.join("support").join("vocab.txt");
    load(&file);
    fs::write(&file, "Alpha\n\n  Beta Gamma  \r\n").unwrap();
    assert_eq!(load(&file), ["Alpha", "Beta Gamma"]);
    let _ = fs::remove_dir_all(root);
}

#[test]
fn does_not_overwrite_existing_file() {
    let root = temp_dir("keep");
    let file = root.join("support").join("vocab.txt");
    fs::create_dir_all(file.parent().unwrap()).unwrap();
    fs::write(&file, "Mine").unwrap();
    assert_eq!(load(&file), ["Mine"]);
    let _ = fs::remove_dir_all(root);
}

#[cfg(unix)]
#[test]
fn tightens_a_loose_folder_it_creates() {
    use std::os::unix::fs::PermissionsExt;
    let root = temp_dir("loose");
    let dir = root.join("support");
    fs::create_dir_all(&dir).unwrap();
    fs::set_permissions(&dir, fs::Permissions::from_mode(0o755)).unwrap();
    load(&dir.join("vocab.txt"));
    assert_eq!(mode(&dir), 0o700);
    let _ = fs::remove_dir_all(root);
}

#[test]
fn limits_words_and_length() {
    let many: String = (1..=400).map(|i| format!("w{i}")).collect::<Vec<_>>().join("\n");
    assert_eq!(parse(&many).len(), 150);
    assert_eq!(MAX_WORDS, 150);
    let long = "x".repeat(200);
    assert_eq!(parse(&long)[0].chars().count(), 80);
    assert!(parse("").is_empty());
}

#[test]
fn reads_at_most_the_first_128kb() {
    let root = temp_dir("limit");
    let file = root.join("support").join("vocab.txt");
    fs::create_dir_all(file.parent().unwrap()).unwrap();
    // 60 words of 80 chars, then 3 MB of filler lines: nothing past 128 KB may be read.
    let head = (0..60).map(|_| "a".repeat(80)).collect::<Vec<_>>().join("\n") + "\n";
    let filler = "Z\n".repeat(1_500_000);
    fs::write(&file, head + &filler).unwrap();
    let words = load(&file);
    assert_eq!(words.len(), 150); // the cap on words, reached within the first 128 KB
    assert!(words.iter().take(60).all(|w| w.chars().count() == 80));
    let tail = "\n".to_string() + &(1..=200_000).map(|i| format!("late{i}")).collect::<Vec<_>>().join("\n");
    fs::write(&file, format!("first{tail}")).unwrap();
    let w2 = load(&file);
    assert!(w2.len() == 150 && w2[0] == "first");
    assert!(!w2.contains(&"late200000".to_string()));
    let _ = fs::remove_dir_all(root);
}

#[test]
fn a_truncated_file_keeps_whole_lines_only() {
    let root = temp_dir("trunc");
    let file = root.join("support").join("vocab.txt");
    fs::create_dir_all(file.parent().unwrap()).unwrap();
    // "wNN\n" repeated so that the 128 KB cut lands in the middle of a word.
    let mut text = String::new();
    let mut i = 0;
    while text.len() < MAX_FILE_BYTES + 1000 {
        text.push_str(&format!("w{i}\n"));
        i += 1;
    }
    let all: Vec<&str> = text.lines().collect();
    fs::write(&file, &text).unwrap();
    let words = load(&file);
    assert_eq!(words, all[..150].to_vec()); // none of the first 150 is a cut word
    // a file that is cut inside a word, with fewer than 150 words in range: the cut word must not appear
    let long_line = "k".repeat(100);
    let text2 = format!("{}\n{}", "ab\n".repeat(MAX_FILE_BYTES / 3 - 2), long_line.repeat(1000));
    fs::write(&file, &text2).unwrap();
    let w = load(&file);
    assert!(w.iter().all(|x| x == "ab" || x.chars().all(|c| c == 'k') && x.chars().count() <= 80));
    let _ = fs::remove_dir_all(root);
}

#[test]
fn save_round_trips_and_is_private() {
    let root = temp_dir("save");
    let file = root.join("support").join("vocab.txt");
    let words: Vec<String> = ["Alpha", " Beta  Gamma ", "", "Delta\nEvil", "ChatDaddy"].iter().map(|s| s.to_string()).collect();
    save(&file, &words).unwrap();
    assert_eq!(load(&file), ["Alpha", "Beta  Gamma", "ChatDaddy"]);
    #[cfg(unix)]
    assert_eq!(mode(&file), 0o600);
    // overwriting works and leaves no temp file behind
    save(&file, &["One".to_string()]).unwrap();
    assert_eq!(load(&file), ["One"]);
    let leftovers: Vec<_> = fs::read_dir(file.parent().unwrap()).unwrap().map(|e| e.unwrap().file_name()).collect();
    assert_eq!(leftovers.len(), 1);
    let _ = fs::remove_dir_all(root);
}

#[test]
fn invalid_utf8_becomes_replacement_char() {
    let root = temp_dir("utf8");
    let file = root.join("support").join("vocab.txt");
    fs::create_dir_all(file.parent().unwrap()).unwrap();
    fs::write(&file, b"ok\xFF\xFEword\nnext\n").unwrap();
    let w = load(&file);
    assert_eq!(w.len(), 2);
    assert!(w[0].starts_with("ok") && w[0].contains('\u{FFFD}'));
    let _ = fs::remove_dir_all(root);
}
