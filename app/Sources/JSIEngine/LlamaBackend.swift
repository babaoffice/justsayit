import Foundation
import llama

/// llama.cpp (Metal): the cleanup model. Only this file imports `llama` (see WhisperBackend.swift).
final class LlamaBackend: @unchecked Sendable {
  /// Context size in tokens, shared by the slots. The longest prompt (written, Chinese) is about 1,200 tokens, which
  /// leaves room for roughly two minutes of speech and its cleaned text; a longer dictation is not cleaned (the
  /// caller keeps the raw text).
  static let contextSize: UInt32 = 3072
  /// Longest draft (tokens copied from the transcript and checked in one pass), see `draft(...)`.
  private static let maxDraft = 12
  private let model: OpaquePointer
  private let ctx: OpaquePointer
  private let vocab: OpaquePointer
  private let sampler: UnsafeMutablePointer<llama_sampler>
  private let batch: OpaquePointer
  private let template: String
  private let maxBatch: Int
  /// Prompt-lookup drafting (see `draft`); JUSTSAYIT_NO_SPEC=1 turns it off, for comparisons.
  private let speculate = ProcessInfo.processInfo.environment["JUSTSAYIT_NO_SPEC"] != "1"
  /// The context holds the keys/values of the last prompts, one sequence per slot (prompt + generated tokens). A new
  /// prompt reuses the common beginning of the slot it matches best, which is most of it: the system prompt and
  /// examples only change with mode and language. Two slots, so Cantonese and English dictation (two different
  /// system prompts) can follow each other without reading the long prompt again.
  private struct Slot { var tokens: [llama_token] = []; var lastUsed = 0 }
  private var slots = [Slot](repeating: Slot(), count: LlamaBackend.slotCount)
  private var useCounter = 0
  private static let slotCount = 2
  private let timing = ProcessInfo.processInfo.environment["JUSTSAYIT_TIMING"] == "1"

  init(modelPath: String) throws {
    // Silence llama's and ggml's logging; only a debug build with JUSTSAYIT_DEBUG=1 may show it (it can echo text).
    #if DEBUG
    if ProcessInfo.processInfo.environment["JUSTSAYIT_DEBUG"] != "1" { llama_log_set({ _, _, _ in }, nil) }
    #else
    llama_log_set({ _, _, _ in }, nil)
    #endif
    llama_backend_init()
    var mp = llama_model_default_params()
    mp.n_gpu_layers = 999  // all layers on the GPU
    mp.load_mode = LLAMA_LOAD_MODE_MMAP  // weights are mapped, not copied: pages load on first use and stay in the file cache
    guard let m = llama_model_load_from_file(modelPath, mp) else { throw EngineError.loadFailed("cleanup model") }
    var cp = llama_context_default_params()
    cp.n_ctx = Self.contextSize
    cp.n_batch = 1024
    cp.n_ubatch = 512
    cp.n_seq_max = UInt32(Self.slotCount)
    cp.kv_unified = true  // the slots share one pool of cells: a long text in one does not need space reserved in the other
    cp.n_threads = 4
    cp.n_threads_batch = 4
    cp.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
    cp.no_perf = true
    guard let c = llama_init_from_model(m, cp) else {
      llama_model_free(m)
      throw EngineError.loadFailed("cleanup context")
    }
    guard let b = llama_batch_ext_init(c) else {
      llama_free(c)
      llama_model_free(m)
      throw EngineError.loadFailed("cleanup batch")
    }
    model = m
    ctx = c
    batch = b
    maxBatch = Int(cp.n_batch)
    vocab = llama_model_get_vocab(m)!
    // The model's own chat template from the GGUF metadata (ChatML for Qwen); ChatML if the file has none.
    template = llama_model_chat_template(m, nil).map { String(cString: $0) } ?? "chatml"
    let s = llama_sampler_chain_init(llama_sampler_chain_default_params())!
    llama_sampler_chain_add(s, llama_sampler_init_greedy())
    sampler = s
  }

  deinit { release() }

  private var released = false
  /// Frees the context, the model and the llama backend in the order that lets the process exit without llama.cpp's
  /// Metal device asserting in its static destructors. Safe to call twice; the backend cannot be used afterwards.
  func release() {
    guard !released else { return }
    released = true
    llama_sampler_free(sampler)
    llama_batch_ext_free(batch)
    llama_free(ctx)
    llama_model_free(model)
    llama_backend_free()
  }

  /// Feeds `tokens` to the model at positions `pos...`. Logits are kept for the last token, or for all of them.
  private func decode(_ tokens: ArraySlice<llama_token>, seq: Int32, at pos: Int, allLogits: Bool) -> Bool {
    var i = tokens.startIndex
    while i < tokens.endIndex {
      let end = min(tokens.endIndex, i + maxBatch)
      llama_batch_ext_clear(batch)
      for j in i..<end {
        let idx = llama_batch_ext_add_token(batch, seq, tokens[j])
        if idx < 0 { return false }
        var p = llama_pos(pos + j - tokens.startIndex)
        if !llama_batch_ext_set_pos(batch, idx, &p) { return false }
        if allLogits || j == tokens.endIndex - 1 {
          if !llama_batch_ext_set_output_logits(batch, idx, true) { return false }
        }
      }
      if llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) != 0 { return false }
      i = end
    }
    return true
  }

  /// One greedy chat completion. Returns nil if the prompt does not fit or generation fails.
  func chat(system: String, user: String, maxTokens: Int) -> String? {
    guard let prompt = applyTemplate(system: system, user: user) else { return nil }
    let v = vocab
    guard let tokens = tokenize(prompt, parseSpecial: true), tokens.count + 32 < Int(Self.contextSize) else { return nil }
    // The transcript's own tokens: the output mostly repeats it, so it is where drafts are copied from.
    let userTokens = speculate ? (tokenize(user, parseSpecial: false) ?? []) : []
    let corpusStart = max(0, tokens.count - userTokens.count - 8)
    let corpus = Array(tokens[corpusStart...])
    let budget = min(maxTokens, Int(Self.contextSize) - tokens.count - 1)

    llama_sampler_reset(sampler)
    let mem = llama_get_memory(ctx)
    // The slot whose cached tokens share the longest beginning with this prompt; a prompt with nothing in common
    // takes the least recently used slot.
    var slot = 0, common = -1
    for (i, sl) in slots.enumerated() {
      var n = 0
      while n < min(sl.tokens.count, tokens.count), sl.tokens[n] == tokens[n] { n += 1 }
      if n > common || (n == common && sl.lastUsed < slots[slot].lastUsed) { slot = i; common = n }
    }
    if common < 128 {  // below that the prompts only share their first lines: a different prompt
      slot = slots.indices.min { slots[$0].lastUsed < slots[$1].lastUsed }!
      common = 0
    }
    let seq = Int32(slot)
    common = min(common, tokens.count - 1)  // at least one token must be decoded to get logits
    if common > 0, !llama_memory_seq_rm(mem, seq, Int32(common), -1) { common = 0 }
    if common == 0 { _ = llama_memory_seq_rm(mem, seq, -1, -1) }
    slots[slot].tokens = Array(tokens.prefix(common))
    // The other slots must leave room for this request; if not, they give up their cells.
    let others = slots.indices.filter { $0 != slot }.reduce(0) { $0 + slots[$1].tokens.count }
    if others + tokens.count + budget > Int(Self.contextSize) {
      for i in slots.indices where i != slot { _ = llama_memory_seq_rm(mem, Int32(i), -1, -1); slots[i].tokens = [] }
    }
    useCounter += 1
    slots[slot].lastUsed = useCounter

    let t0 = DispatchTime.now()
    guard decode(tokens[common...], seq: seq, at: common, allLogits: false) else {
      _ = llama_memory_seq_rm(mem, seq, -1, -1); slots[slot].tokens = []; return nil
    }
    let tPrefill = DispatchTime.now()
    var passes = 0
    slots[slot].tokens = tokens
    var pos = tokens.count          // next free position in the context
    var out: [llama_token] = []     // generated tokens, in order; the last one may not be in the context yet
    var piece = [CChar](repeating: 0, count: 256)
    var bytes: [UInt8] = []
    func emit(_ t: llama_token) {
      let len = llama_token_to_piece(v, t, &piece, Int32(piece.count), 0, false)
      if len > 0 { bytes.append(contentsOf: piece[0..<Int(len)].map { UInt8(bitPattern: $0) }) }
    }
    var tok = llama_sampler_sample(sampler, ctx, -1)
    var misses = 0                  // drafts in a row that were wrong from their first token on
    generation: while out.count < budget {
      if llama_vocab_is_eog(v, tok) { break }
      out.append(tok)
      emit(tok)
      if out.count >= budget { break }
      // After two total misses in a row the output is a rewrite, not a copy: stop guessing for this request.
      let drafted = speculate && misses < 2 ? draft(after: out, corpus: corpus, limit: min(Self.maxDraft, budget - out.count)) : []
      let step = [tok] + drafted
      passes += 1
      guard decode(step[...], seq: seq, at: pos, allLogits: true) else { slots[slot].tokens = []; _ = llama_memory_seq_rm(mem, seq, -1, -1); break }
      slots[slot].tokens.append(tok)
      pos += 1
      // Row i of the logits says what follows step[i]. A draft token is right when the model would have said it.
      var row = 0
      while true {
        let next = llama_sampler_sample(sampler, ctx, Int32(row))
        if row < drafted.count, next == drafted[row] {
          if llama_vocab_is_eog(v, next) { break generation }
          out.append(next)
          emit(next)
          slots[slot].tokens.append(next)
          pos += 1
          row += 1
          if out.count >= budget { break generation }
          continue
        }
        tok = next
        break
      }
      if !drafted.isEmpty { misses = row == 0 ? misses + 1 : 0 }
      if row < drafted.count {  // the rest of the draft was wrong: take it out of the context again
        if !llama_memory_seq_rm(mem, seq, Int32(pos), -1) { slots[slot].tokens = []; break }
      }
    }
    // whatever of a draft is still in the context after the loop (or a failed step) is not part of the output
    let keep = slots[slot].tokens.count
    if keep > 0, !llama_memory_seq_rm(mem, seq, Int32(keep), -1) { _ = llama_memory_seq_rm(mem, seq, -1, -1); slots[slot].tokens = [] }
    if timing {
      let pre = Int((tPrefill.uptimeNanoseconds - t0.uptimeNanoseconds) / 1_000_000)
      let gen = Int((DispatchTime.now().uptimeNanoseconds - tPrefill.uptimeNanoseconds) / 1_000_000)
      FileHandle.standardError.write(Data("llm: prompt \(tokens.count) tokens (\(tokens.count - common) new) in \(pre) ms; \(out.count) tokens in \(passes) passes, \(gen) ms\n".utf8))
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  /// Prompt-lookup drafting: guesses the next tokens by finding where the last generated tokens occur in the
  /// transcript and taking what follows there. Wrong guesses cost one slightly bigger batch, right ones save a
  /// full model pass each, and the output is the same as without drafting.
  private func draft(after out: [llama_token], corpus: [llama_token], limit: Int) -> [llama_token] {
    guard limit > 0, corpus.count > 2, let last = out.last else { return [] }
    var at = -1  // index in `corpus` of the token that should come next
    if out.count == 1 {
      // the output usually starts like the transcript: skip the `<<<` marker at its start
      if let i = corpus.firstIndex(of: last) { at = i + 1 }
    } else {
      let before = out[out.count - 2]
      for i in 1..<corpus.count where corpus[i] == last && corpus[i - 1] == before { at = i + 1; break }
    }
    guard at > 0, at < corpus.count else { return [] }
    return Array(corpus[at..<min(corpus.count, at + limit)])
  }

  private func tokenize(_ text: String, parseSpecial: Bool) -> [llama_token]? {
    let len = text.utf8.count
    var tokens = [llama_token](repeating: 0, count: len + 16)
    var n = llama_tokenize(vocab, text, Int32(len), &tokens, Int32(tokens.count), false, parseSpecial)
    if n < 0 {
      tokens = [llama_token](repeating: 0, count: Int(-n))
      n = llama_tokenize(vocab, text, Int32(len), &tokens, Int32(tokens.count), false, parseSpecial)
    }
    guard n > 0 else { return nil }
    return Array(tokens.prefix(Int(n)))
  }

  private func applyTemplate(system: String, user: String) -> String? {
    let roles: [UnsafeMutablePointer<CChar>?] = ["system", "user"].map { cDup($0) }
    let contents: [UnsafeMutablePointer<CChar>?] = [system, user].map { cDup($0) }
    defer { roles.forEach { free($0) }; contents.forEach { free($0) } }
    var msgs = (0..<2).map { llama_chat_message(role: UnsafePointer(roles[$0]), content: UnsafePointer(contents[$0])) }
    var size = max(4096, (system.utf8.count + user.utf8.count) * 2)
    for _ in 0..<2 {
      var buf = [CChar](repeating: 0, count: size)
      let n = llama_chat_apply_template(template, &msgs, 2, true, &buf, Int32(size))
      if n < 0 { return nil }
      if Int(n) <= size { return String(decoding: buf[0..<Int(n)].map { UInt8(bitPattern: $0) }, as: UTF8.self) }
      size = Int(n) + 1
    }
    return nil
  }
}

private func cDup(_ s: String) -> UnsafeMutablePointer<CChar>? { s.withCString { strdup($0) } }
