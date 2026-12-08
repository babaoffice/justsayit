//! Compares `to_traditional` with golden lines made by the Mac app's own code (ICU `Hans-Hant` + the 係 / 回覆 fixes):
//! `tests/data/hans_hant_golden.tsv`, columns `input<TAB>expected`.
//! Set `JSI_GOLDEN=<file>` to check a bigger file instead.

fn check(path: &str) {
    let data = std::fs::read_to_string(path).unwrap();
    let mut bad = Vec::new();
    let mut n = 0;
    for line in data.lines() {
        let Some((input, expected)) = line.split_once('\t') else { continue };
        n += 1;
        let got = jsi_core::text::to_traditional(input);
        if got != expected {
            bad.push(format!("{input:?}: expected {expected:?}, got {got:?}"));
        }
    }
    assert!(n > 1000, "golden file looks empty");
    assert!(bad.is_empty(), "{} of {} differ from ICU, first ones:\n{}", bad.len(), n, bad.iter().take(25).cloned().collect::<Vec<_>>().join("\n"));
}

#[test]
fn matches_icu_golden() {
    check(concat!(env!("CARGO_MANIFEST_DIR"), "/tests/data/hans_hant_golden.tsv"));
}

#[test]
fn matches_big_golden_when_asked() {
    if let Ok(p) = std::env::var("JSI_GOLDEN") {
        check(&p);
    }
}
