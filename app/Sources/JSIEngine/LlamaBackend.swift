import Foundation
import llama

/// llama.cpp (Metal): the cleanup model. Only this file imports `llama` (see WhisperBackend.swift).
final class LlamaBackend: @unchecked Sendable {
  static let contextSize: UInt32 = 4096
  private let model: OpaquePointer
  private let ctx: OpaquePointer
  private let vocab: OpaquePointer
  private let sampler: UnsafeMutablePointer<llama_sampler>
  private let template: String
  /// Tokens whose keys/values are in the context from the last request (prompt + generated). The next prompt reuses
  /// the common beginning, which is most of it: the system prompt and examples only change with mode and language.
  private var cached: [llama_token] = []

  init(modelPath: String) throws {
    if ProcessInfo.processInfo.environment["JUSTSAYIT_DEBUG"] != "1" {
      llama_log_set({ _, _, _ in }, nil)
    }
    llama_backend_init()
    var mp = llama_model_default_params()
    mp.n_gpu_layers = 999  // all layers on the GPU
    guard let m = llama_model_load_from_file(modelPath, mp) else { throw EngineError.loadFailed("cleanup model") }
    var cp = llama_context_default_params()
    cp.n_ctx = Self.contextSize
    cp.n_batch = Self.contextSize
    cp.n_ubatch = 512
    cp.n_threads = 4
    cp.n_threads_batch = 4
    guard let c = llama_init_from_model(m, cp) else {
      llama_model_free(m)
      throw EngineError.loadFailed("cleanup context")
    }
    model = m
    ctx = c
    vocab = llama_model_get_vocab(m)!
    // The model's own chat template from the GGUF metadata (ChatML for Qwen); ChatML if the file has none.
    template = llama_model_chat_template(m, nil).map { String(cString: $0) } ?? "chatml"
    let s = llama_sampler_chain_init(llama_sampler_chain_default_params())!
    llama_sampler_chain_add(s, llama_sampler_init_greedy())
    sampler = s
  }

  deinit {
    llama_sampler_free(sampler)
    llama_free(ctx)
    llama_model_free(model)
  }

  /// One greedy chat completion. Returns nil if the prompt does not fit or generation fails.
  func chat(system: String, user: String, maxTokens: Int) -> String? {
    guard let prompt = applyTemplate(system: system, user: user) else { return nil }
    let v = vocab
    // tokenize (the template already contains the special tokens, so parse them, and add no BOS)
    var tokens = [llama_token](repeating: 0, count: prompt.utf8.count + 16)
    var n = llama_tokenize(v, prompt, Int32(prompt.utf8.count), &tokens, Int32(tokens.count), false, true)
    if n < 0 {
      tokens = [llama_token](repeating: 0, count: Int(-n))
      n = llama_tokenize(v, prompt, Int32(prompt.utf8.count), &tokens, Int32(tokens.count), false, true)
    }
    guard n > 0, Int(n) + 32 < Int(Self.contextSize) else { return nil }
    tokens = Array(tokens.prefix(Int(n)))
    let budget = min(maxTokens, Int(Self.contextSize) - tokens.count - 1)

    llama_sampler_reset(sampler)
    let mem = llama_get_memory(ctx)
    var common = 0
    while common < min(cached.count, tokens.count), cached[common] == tokens[common] { common += 1 }
    common = min(common, tokens.count - 1)  // at least one token must be decoded to get logits
    if common > 0, !llama_memory_seq_rm(mem, 0, Int32(common), -1) { common = 0 }
    if common == 0 { llama_memory_clear(mem, true) }
    cached = Array(tokens.prefix(common))

    var bytes: [UInt8] = []
    var piece = [CChar](repeating: 0, count: 256)
    var rest = Array(tokens[common...])
    let rc = rest.withUnsafeMutableBufferPointer { buf -> Int32 in
      llama_decode(ctx, llama_batch_get_one(buf.baseAddress, Int32(buf.count)))
    }
    guard rc == 0 else { cached = []; return nil }
    cached = tokens
    for _ in 0..<budget {
      var tok = llama_sampler_sample(sampler, ctx, -1)
      if llama_vocab_is_eog(v, tok) { break }
      let len = llama_token_to_piece(v, tok, &piece, Int32(piece.count), 0, false)
      if len > 0 { bytes.append(contentsOf: piece[0..<Int(len)].map { UInt8(bitPattern: $0) }) }
      cached.append(tok)
      let r = llama_decode(ctx, llama_batch_get_one(&tok, 1))
      if r != 0 { cached = []; break }
    }
    return String(decoding: bytes, as: UTF8.self)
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
