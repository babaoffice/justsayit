//! llama.cpp: the cleanup model (port of LlamaBackend.swift).
//!
//! The llama.cpp model and context live on one worker thread (a `LlamaContext` borrows its model and is not `Send`);
//! the rest of the engine talks to it through a channel. One request at a time, like the Swift actor.

use crate::{CleanupModel, EngineError, Gpu, Result};
use llama_cpp_2::context::params::LlamaContextParams;
use llama_cpp_2::context::LlamaContext;
use llama_cpp_2::llama_backend::LlamaBackend;
use llama_cpp_2::llama_batch::LlamaBatch;
use llama_cpp_2::model::params::LlamaModelParams;
use llama_cpp_2::model::{LlamaChatMessage, LlamaChatTemplate, LlamaModel};
use llama_cpp_2::sampling::LlamaSampler;
use llama_cpp_2::token::LlamaToken;
use std::num::NonZeroU32;
use std::path::PathBuf;
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::Mutex;
use std::thread::JoinHandle;
use std::time::Instant;

/// Context size in tokens, shared by the slots. The longest prompt (written, Chinese) is about 1,200 tokens, which
/// leaves room for roughly two minutes of speech and its cleaned text; a longer dictation is not cleaned (the caller
/// keeps the raw text).
const CONTEXT_SIZE: u32 = 3072;
/// Longest draft (tokens copied from the transcript and checked in one pass), see `draft`.
const MAX_DRAFT: usize = 12;
/// Two slots, so Cantonese and English dictation (two different system prompts) can follow each other without
/// reading the long prompt again.
const SLOT_COUNT: usize = 2;
const N_BATCH: u32 = 1024;
const N_UBATCH: u32 = 512;
/// `llama_flash_attn_type` values of llama.h: forced on for the GPU (the Swift app does the same); on the CPU llama.cpp decides.
const FLASH_ATTN_ENABLED: i32 = 1;
const FLASH_ATTN_AUTO: i32 = -1;

enum Msg {
    Chat { system: String, user: String, max_tokens: usize, reply: Sender<Option<String>> },
    Quit,
}

/// Handle to the worker thread. `chat` blocks until the answer is there.
pub struct Llama {
    tx: Mutex<Sender<Msg>>,
    thread: Mutex<Option<JoinHandle<()>>>,
    pub device: String,
}

impl Llama {
    /// Loads the model on a new thread; returns when it is loaded (or failed). Slow (seconds): call it off the UI thread.
    pub fn load(path: PathBuf, model: CleanupModel, gpu: Gpu, threads: usize) -> Result<Llama> {
        let (tx, rx) = channel::<Msg>();
        let (ready_tx, ready_rx) = channel::<std::result::Result<String, String>>();
        let thread = std::thread::Builder::new()
            .name("jsi-llama".into())
            .spawn(move || worker(path, model, gpu, threads, rx, ready_tx))
            .map_err(|e| EngineError::LoadFailed(format!("cleanup thread: {e}")))?;
        match ready_rx.recv() {
            Ok(Ok(device)) => Ok(Llama { tx: Mutex::new(tx), thread: Mutex::new(Some(thread)), device }),
            Ok(Err(e)) => {
                let _ = thread.join();
                Err(EngineError::LoadFailed(e))
            }
            Err(_) => Err(EngineError::LoadFailed("cleanup model thread ended".into())),
        }
    }

    /// One greedy chat completion. None if the prompt does not fit or generation fails.
    pub fn chat(&self, system: &str, user: &str, max_tokens: usize) -> Option<String> {
        let (reply, rx) = channel();
        self.tx.lock().ok()?.send(Msg::Chat { system: system.into(), user: user.into(), max_tokens, reply }).ok()?;
        rx.recv().ok().flatten()
    }

    /// Frees the context, the model and the llama backend (in that order) and ends the thread.
    pub fn shutdown(&self) {
        if let Ok(tx) = self.tx.lock() {
            let _ = tx.send(Msg::Quit);
        }
        if let Some(t) = self.thread.lock().ok().and_then(|mut t| t.take()) {
            let _ = t.join();
        }
    }
}

impl Drop for Llama {
    fn drop(&mut self) {
        self.shutdown();
    }
}

fn worker(
    path: PathBuf,
    cleanup: CleanupModel,
    gpu: Gpu,
    threads: usize,
    rx: Receiver<Msg>,
    ready: Sender<std::result::Result<String, String>>,
) {
    // Silence llama's and ggml's logging from the very start (device discovery logs while the backend initialises, and
    // the logs can echo text): they go to `tracing`, which nobody listens to. JSI_LOG=1 prints them to stderr.
    if std::env::var("JSI_LOG").ok().as_deref() != Some("1") {
        llama_cpp_2::send_logs_to_tracing(llama_cpp_2::LogOptions::default().with_logs_enabled(false));
    }
    let backend = match LlamaBackend::init() {
        Ok(b) => b,
        Err(e) => {
            let _ = ready.send(Err(format!("llama backend: {e}")));
            return;
        }
    };
    let use_gpu = gpu != Gpu::Cpu && backend.supports_gpu_offload();
    // all layers on the GPU, or none; weights are memory-mapped, so pages load on first use and stay in the file cache
    let mp = LlamaModelParams::default().with_n_gpu_layers(if use_gpu { 999 } else { 0 }).with_use_mmap(true);
    let model = match LlamaModel::load_from_file(&backend, &path, &mp) {
        Ok(m) => m,
        Err(e) => {
            let _ = ready.send(Err(format!("cleanup model: {e}")));
            return;
        }
    };
    let cp = LlamaContextParams::default()
        .with_n_ctx(NonZeroU32::new(CONTEXT_SIZE))
        .with_n_batch(N_BATCH)
        .with_n_ubatch(N_UBATCH)
        .with_n_seq_max(SLOT_COUNT as u32)
        .with_kv_unified(true) // the slots share one pool of cells: a long text in one does not need space reserved in the other
        .with_n_threads(threads as i32)
        .with_n_threads_batch(threads as i32)
        .with_flash_attention_policy(if use_gpu { FLASH_ATTN_ENABLED } else { FLASH_ATTN_AUTO })
        .with_no_perf(true);
    let ctx = match model.new_context(&backend, cp) {
        Ok(c) => c,
        Err(e) => {
            let _ = ready.send(Err(format!("cleanup context: {e}")));
            return;
        }
    };
    let batch = LlamaBatch::new(N_BATCH as usize, 1);
    // The model's own chat template from the GGUF metadata (ChatML for Qwen); ChatML if the file has none.
    let template = model.chat_template(None).or_else(|_| LlamaChatTemplate::new("chatml")).ok();
    let Some(template) = template else {
        let _ = ready.send(Err("cleanup model has no usable chat template".into()));
        return;
    };
    let mut session = Session {
        model: &model,
        ctx,
        batch,
        sampler: LlamaSampler::greedy(),
        template,
        no_think: cleanup.no_think(),
        slots: vec![Slot::default(); SLOT_COUNT],
        use_counter: 0,
        speculate: std::env::var("JUSTSAYIT_NO_SPEC").ok().as_deref() != Some("1"),
        timing: std::env::var("JUSTSAYIT_TIMING").ok().as_deref() == Some("1"),
    };
    let _ = ready.send(Ok(if use_gpu { "gpu".into() } else { "cpu".into() }));
    while let Ok(msg) = rx.recv() {
        match msg {
            Msg::Chat { system, user, max_tokens, reply } => {
                let _ = reply.send(session.chat(&system, &user, max_tokens));
            }
            Msg::Quit => break,
        }
    }
    // Order matters on exit: context, then model, then the backend (ggml's static destructors can assert otherwise).
    drop(session);
    drop(model);
    drop(backend);
}

/// The context holds the keys/values of the last prompts, one sequence per slot (prompt + generated tokens). A new
/// prompt reuses the common beginning of the slot it matches best, which is most of it: the system prompt and
/// examples only change with mode and language.
#[derive(Clone, Default)]
struct Slot {
    tokens: Vec<LlamaToken>,
    last_used: u64,
}

struct Session<'m> {
    model: &'m LlamaModel,
    ctx: LlamaContext<'m>,
    batch: LlamaBatch<'m>,
    sampler: LlamaSampler,
    template: LlamaChatTemplate,
    /// Qwen3 hybrid models think before answering unless the empty think block is already in the prompt.
    no_think: bool,
    slots: Vec<Slot>,
    use_counter: u64,
    /// Prompt-lookup drafting (see `draft`); JUSTSAYIT_NO_SPEC=1 turns it off, for comparisons.
    speculate: bool,
    timing: bool,
}

impl<'m> Session<'m> {
    /// Feeds `tokens` to the model at positions `pos...`. Logits are kept for the last token, or for all of them.
    fn decode(&mut self, tokens: &[LlamaToken], seq: i32, pos: usize, all_logits: bool) -> bool {
        let mut i = 0;
        while i < tokens.len() {
            let end = (i + N_BATCH as usize).min(tokens.len());
            self.batch.clear();
            for j in i..end {
                let logits = all_logits || j == tokens.len() - 1;
                if self.batch.add(tokens[j], (pos + j) as i32, &[seq], logits).is_err() {
                    return false;
                }
            }
            if self.ctx.decode(&mut self.batch).is_err() {
                return false;
            }
            i = end;
        }
        true
    }

    fn seq_rm(&mut self, seq: i32, from: Option<u32>) -> bool {
        self.ctx.kv_cache_seq_rm(seq, from, None).is_ok()
    }

    fn tokenize(&self, text: &str, parse_special: bool) -> Option<Vec<LlamaToken>> {
        let t = self.model.vocab().tokenize(text.as_bytes(), false, parse_special);
        if t.is_empty() { None } else { Some(t) }
    }

    fn apply_template(&self, system: &str, user: &str) -> Option<String> {
        let msgs = [
            LlamaChatMessage::new("system".into(), system.into()).ok()?,
            LlamaChatMessage::new("user".into(), user.into()).ok()?,
        ];
        let mut p = self.model.apply_chat_template(&self.template, &msgs, true).ok()?;
        if self.no_think {
            p.push_str("<think>\n\n</think>\n\n");
        }
        Some(p)
    }

    /// One greedy chat completion. Returns None if the prompt does not fit or generation fails.
    fn chat(&mut self, system: &str, user: &str, max_tokens: usize) -> Option<String> {
        let prompt = self.apply_template(system, user)?;
        let tokens = self.tokenize(&prompt, true)?;
        if tokens.len() + 32 >= CONTEXT_SIZE as usize {
            return None;
        }
        // The transcript's own tokens: the output mostly repeats it, so it is where drafts are copied from.
        let user_tokens = if self.speculate { self.tokenize(user, false).unwrap_or_default() } else { vec![] };
        let corpus_start = tokens.len().saturating_sub(user_tokens.len() + 8);
        let corpus: Vec<LlamaToken> = tokens[corpus_start..].to_vec();
        let budget = max_tokens.min(CONTEXT_SIZE as usize - tokens.len() - 1);

        self.sampler.reset();
        // The slot whose cached tokens share the longest beginning with this prompt; a prompt with nothing in common
        // takes the least recently used slot.
        let (mut slot, mut common) = (0usize, -1i64);
        for (i, sl) in self.slots.iter().enumerate() {
            let n = sl.tokens.iter().zip(tokens.iter()).take_while(|(a, b)| a == b).count() as i64;
            if n > common || (n == common && sl.last_used < self.slots[slot].last_used) {
                slot = i;
                common = n;
            }
        }
        let mut common = common.max(0) as usize;
        if common < 128 {
            // below that the prompts only share their first lines: a different prompt
            slot = (0..self.slots.len()).min_by_key(|&i| self.slots[i].last_used).unwrap_or(0);
            common = 0;
        }
        let seq = slot as i32;
        common = common.min(tokens.len() - 1); // at least one token must be decoded to get logits
        if common > 0 && !self.seq_rm(seq, Some(common as u32)) {
            common = 0;
        }
        if common == 0 {
            let _ = self.seq_rm(seq, None);
        }
        self.slots[slot].tokens = tokens[..common].to_vec();
        // The other slots must leave room for this request; if not, they give up their cells.
        let others: usize = (0..self.slots.len()).filter(|&i| i != slot).map(|i| self.slots[i].tokens.len()).sum();
        if others + tokens.len() + budget > CONTEXT_SIZE as usize {
            for i in 0..self.slots.len() {
                if i != slot {
                    let _ = self.seq_rm(i as i32, None);
                    self.slots[i].tokens.clear();
                }
            }
        }
        self.use_counter += 1;
        self.slots[slot].last_used = self.use_counter;

        let t0 = Instant::now();
        if !self.decode(&tokens[common..], seq, common, false) {
            let _ = self.seq_rm(seq, None);
            self.slots[slot].tokens.clear();
            return None;
        }
        let t_prefill = Instant::now();
        let mut passes = 0usize;
        self.slots[slot].tokens = tokens.clone();
        let mut pos = tokens.len(); // next free position in the context
        let mut out: Vec<LlamaToken> = Vec::new(); // generated tokens, in order; the last one may not be in the context yet
        let mut bytes: Vec<u8> = Vec::new();
        let vocab = self.model.vocab();
        let mut tok = self.sampler.sample(&self.ctx, -1);
        let mut misses = 0usize; // drafts in a row that were wrong from their first token on
        'generation: while out.len() < budget {
            if vocab.is_eog(tok) {
                break;
            }
            out.push(tok);
            bytes.extend(vocab.token_to_piece(tok, false, None));
            if out.len() >= budget {
                break;
            }
            // After two total misses in a row the output is a rewrite, not a copy: stop guessing for this request.
            let drafted = if self.speculate && misses < 2 {
                draft(&out, &corpus, MAX_DRAFT.min(budget - out.len()))
            } else {
                vec![]
            };
            let mut step = vec![tok];
            step.extend_from_slice(&drafted);
            passes += 1;
            if !self.decode(&step, seq, pos, true) {
                self.slots[slot].tokens.clear();
                let _ = self.seq_rm(seq, None);
                break;
            }
            self.slots[slot].tokens.push(tok);
            pos += 1;
            // Row i of the logits says what follows step[i]. A draft token is right when the model would have said it.
            let mut row = 0usize;
            loop {
                let next = self.sampler.sample(&self.ctx, row as i32);
                if row < drafted.len() && next == drafted[row] {
                    if vocab.is_eog(next) {
                        break 'generation;
                    }
                    out.push(next);
                    bytes.extend(vocab.token_to_piece(next, false, None));
                    self.slots[slot].tokens.push(next);
                    pos += 1;
                    row += 1;
                    if out.len() >= budget {
                        break 'generation;
                    }
                    continue;
                }
                tok = next;
                break;
            }
            if !drafted.is_empty() {
                misses = if row == 0 { misses + 1 } else { 0 };
            }
            if row < drafted.len() {
                // the rest of the draft was wrong: take it out of the context again
                if !self.seq_rm(seq, Some(pos as u32)) {
                    self.slots[slot].tokens.clear();
                    break;
                }
            }
        }
        // whatever of a draft is still in the context after the loop (or a failed step) is not part of the output
        let keep = self.slots[slot].tokens.len();
        if keep > 0 && !self.seq_rm(seq, Some(keep as u32)) {
            let _ = self.seq_rm(seq, None);
            self.slots[slot].tokens.clear();
        }
        if self.timing {
            eprintln!(
                "llm: prompt {} tokens ({} new) in {} ms; {} tokens in {} passes, {} ms",
                tokens.len(),
                tokens.len() - common,
                (t_prefill - t0).as_millis(),
                out.len(),
                passes,
                t_prefill.elapsed().as_millis()
            );
        }
        Some(String::from_utf8_lossy(&bytes).into_owned())
    }
}

/// Prompt-lookup drafting: guesses the next tokens by finding where the last generated tokens occur in the
/// transcript and taking what follows there. Wrong guesses cost one slightly bigger batch, right ones save a
/// full model pass each, and the output is the same as without drafting.
fn draft(out: &[LlamaToken], corpus: &[LlamaToken], limit: usize) -> Vec<LlamaToken> {
    if limit == 0 || corpus.len() <= 2 {
        return vec![];
    }
    let Some(&last) = out.last() else { return vec![] };
    let mut at = 0usize; // index in `corpus` of the token that should come next (0 = none)
    if out.len() == 1 {
        // the output usually starts like the transcript: skip the `<<<` marker at its start
        if let Some(i) = corpus.iter().position(|&t| t == last) {
            at = i + 1;
        }
    } else {
        let before = out[out.len() - 2];
        for i in 1..corpus.len() {
            if corpus[i] == last && corpus[i - 1] == before {
                at = i + 1;
                break;
            }
        }
    }
    if at == 0 || at >= corpus.len() {
        return vec![];
    }
    corpus[at..corpus.len().min(at + limit)].to_vec()
}
