//! `jsi-core`: the pure-logic core of JustSayIt, ported from the Swift package `app/Packages/JSICore`.
//!
//! Modules: [`text`] (Simplified -> Traditional, sanitising, question marks), [`guard`] (cleanup guard +
//! hallucination filter), [`route`] (which speech engine), [`prompts`], [`vocab`], [`paths`], [`models`]
//! (manifest, pinned downloader, integrity checks) and [`words`] (stats word count).
//!
//! One source of truth: the prompts and `models.json` are the files of the Swift package, embedded at compile time.

pub mod guard;
pub mod models;
pub mod paths;
pub mod prompts;
pub mod route;
pub mod text;
pub mod vocab;
pub mod words;

mod fsutil;
mod ucd;

/// Language codes handled as Chinese (Traditional output, SenseVoice).
pub fn is_chinese(lang: &str) -> bool {
    matches!(lang, "zh" | "yue")
}
