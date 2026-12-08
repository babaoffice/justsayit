//! Simplified -> Traditional, the same rules as ICU's `Hans-Hant` transliterator (which the Mac app uses via
//! `applyingTransform`). The rules are ICU's own `Hans_Hant.txt` (forward direction only), turned into
//! `data/hans_hant.tsv` by `tools/gen_hans_hant.py`: about 2,800 single characters, about 1,000 words that need a
//! different character than the plain mapping (汇报 -> 彙報, 长发 -> 長髮, 内脏 -> 內臟 ...) and 7 rules that depend on
//! the characters around them (a number before 余 gives 餘, 周 before a number gives 週 ...).
//!
//! Pure Rust, no system libraries, same output on every platform.

use std::collections::HashMap;
use std::sync::OnceLock;

/// Fixes that go first (they keep our output equal to the Mac app's, whose ICU is a bit older).
const OVERRIDES: &str = include_str!("../../data/hans_hant_overrides.tsv");
const DATA: &str = include_str!("../../data/hans_hant.tsv");

enum Ctx {
    /// One character out of this set.
    Class(Vec<char>),
    /// This exact text.
    Lit(Vec<char>),
}

impl Ctx {
    fn parse(s: &str) -> Option<Ctx> {
        if let Some(c) = s.strip_prefix("C:") {
            Some(Ctx::Class(c.chars().collect()))
        } else {
            s.strip_prefix("L:").map(|l| Ctx::Lit(l.chars().collect()))
        }
    }

    /// Does the text right after the key (`rest`) start with this context?
    fn matches_after(&self, rest: &[char]) -> bool {
        match self {
            Ctx::Class(set) => rest.first().is_some_and(|c| set.contains(c)),
            Ctx::Lit(l) => rest.starts_with(l),
        }
    }

    /// Does the already converted text (`done`) end with this context?
    fn matches_before(&self, done: &[char]) -> bool {
        match self {
            Ctx::Class(set) => done.last().is_some_and(|c| set.contains(c)),
            Ctx::Lit(l) => done.ends_with(l),
        }
    }
}

struct Rule {
    ante: Option<Ctx>,
    key: Vec<char>,
    post: Option<Ctx>,
    out: String,
}

struct Table {
    by_first: HashMap<char, Vec<Rule>>,
}

fn table() -> &'static Table {
    static T: OnceLock<Table> = OnceLock::new();
    T.get_or_init(|| {
        let mut by_first: HashMap<char, Vec<Rule>> = HashMap::new();
        for line in OVERRIDES.lines().chain(DATA.lines()) {
            if line.starts_with('#') || line.is_empty() {
                continue;
            }
            let mut f = line.split('\t');
            let (ante, key, post, out) = (f.next(), f.next(), f.next(), f.next());
            let (Some(ante), Some(key), Some(post), Some(out)) = (ante, key, post, out) else { continue };
            let key: Vec<char> = key.chars().collect();
            let Some(&first) = key.first() else { continue };
            by_first.entry(first).or_default().push(Rule {
                ante: Ctx::parse(ante),
                key,
                post: Ctx::parse(post),
                out: out.to_string(),
            });
        }
        // Rules stay in file order: ICU applies the first rule that matches (the file lists longer words first).
        Table { by_first }
    })
}

/// Converts Simplified Chinese characters in `s` to Traditional. Everything else is copied unchanged.
pub(super) fn convert(s: &str) -> String {
    if s.is_ascii() {
        return s.to_string();
    }
    let t = table();
    let input: Vec<char> = s.chars().collect();
    let mut done: Vec<char> = Vec::with_capacity(input.len());
    let mut i = 0;
    while i < input.len() {
        let c = input[i];
        let mut hit: Option<&Rule> = None;
        if let Some(rules) = t.by_first.get(&c) {
            for r in rules {
                if !input[i..].starts_with(&r.key) {
                    continue;
                }
                if let Some(a) = &r.ante {
                    if !a.matches_before(&done) {
                        continue;
                    }
                }
                if let Some(p) = &r.post {
                    if !p.matches_after(&input[i + r.key.len()..]) {
                        continue;
                    }
                }
                hit = Some(r);
                break;
            }
        }
        match hit {
            Some(r) => {
                done.extend(r.out.chars());
                i += r.key.len();
            }
            None => {
                done.push(c);
                i += 1;
            }
        }
    }
    done.into_iter().collect()
}
