# Cleanup model benchmark — 2026-12-08

14 raw transcripts (Cantonese/Mandarin/English/Japanese/Korean/French/German) × Spoken + Written = 28 runs per model.
Same prompts and guard as the app. MLX 4-bit on M4 Max. Latency was measured while 3 other agents used the GPU, so compare models only to each other.

| Model | Size (4-bit) | Passed guard | Correct key words | Answered a question | Median latency |
|---|---|---|---|---|---|
| **Qwen3-4B-Instruct-2507** | 2.5 GB | 28/28 | **26/28** | 0 | 1.7 s* |
| Qwen3-1.7B (no-think) | 1.1 GB | 27/28 | 23/28 | 0 | 1.1 s* |
| Qwen3-0.6B (no-think) | 0.4 GB | 28/28 | 22/28 | 0 | 0.3 s* |
| Gemma 3 1B | 0.7 GB | 1/28 | 1/28 | 4 | 4.3 s* |
| Apple Foundation Model | built in | not tested: `modelNotReady` (Apple Intelligence off or still downloading) | | | |

\* inflated by GPU contention; the app's 4B cleanup is 0.2–0.5 s when the machine is idle.

## What the outputs show
- **4B** is the only one that really cleans: drops fillers (um/euh/ähm/呃), applies self-corrections ("Peter no sorry Mary" → "Mary"; "Donnerstag nein Freitag" → "Freitag"), fixes vocab (chat dad → ChatDaddy), and writes proper 書面語. Weak spots: one Cantonese self-correction missed, a few odd particles (咗/嘅) inserted.
- **1.7B / 0.6B** mostly return the input with punctuation: fillers stay, self-corrections stay, "Chat Daddy" not fixed. 0.6B sometimes changes meaning (adds "是的", swaps Freitag/Donnerstag). Usable only as a punctuation pass, not as cleanup, without fine-tuning.
- **Gemma 3 1B** ignores the format: leaks `<end_of_turn>`, invents URLs, rewrites in English, answers. Not usable.

## Conclusion
- Mac: keep Qwen3-4B-Instruct-2507.
- iPhone/Android: off-the-shelf small models are not good enough. Options, best first:
  1. **Fine-tune Qwen3-1.7B (or 0.6B) for this one task** (LoRA with mlx-lm on the Mac): thousands of raw → clean pairs made by the 4B (or a larger model) from real dictation text; re-run this benchmark. Target: 1.7B ≥ 25/28.
  2. **Apple's built-in model** (iOS/macOS 26+): free, no download. Turn on Apple Intelligence and re-run `afm` (scratchpad bench) to judge Cantonese.
  3. **Cloud cleanup** for phones (paid plan).
- Cheap win for every model: a deterministic vocabulary matcher in JSICore (case/space-insensitive: "chat daddy" / "Chat Daddy" → "ChatDaddy") so names are right even when the model misses them.
