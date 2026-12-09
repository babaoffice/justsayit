// The JS copy of the cleanup prompts must be the Swift package's own prompt files, and the JS builder must behave like
// buildCleanupPrompt in app/Packages/JSICore/Sources/JSICore/Prompts.swift. If a prompt is edited in the app, run
// `node tools/sync-prompts.mjs` and these tests pass again.
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { PROMPT_TEMPLATES } from "../src/prompts.generated.js";
import { NAMES, PROMPT_DIR, generate } from "../tools/sync-prompts.mjs";
import { buildCleanupPrompt, defang, stripModelOutput, vocabList, MAX_VOCAB_CHARS } from "../src/prompts.js";

const swift = (name) => readFileSync(new URL(`../../../app/Packages/JSICore/Sources/JSICore/${name}`, import.meta.url), "utf8");

test("each JS prompt template is byte-for-byte the app's prompt file", () => {
  for (const n of NAMES) assert.equal(PROMPT_TEMPLATES[n], readFileSync(new URL(`${n}.txt`, PROMPT_DIR), "utf8"), `${n}.txt changed: run node tools/sync-prompts.mjs`);
  assert.deepEqual(Object.keys(PROMPT_TEMPLATES), NAMES);
  assert.equal(readFileSync(new URL("../src/prompts.generated.js", import.meta.url), "utf8"), generate(), "src/prompts.generated.js is stale");
});

test("the Swift source still says what the JS builder assumes", () => {
  const prompts = swift("Prompts.swift");
  assert.ok(prompts.includes(`maxVocabChars = ${MAX_VOCAB_CHARS}`), "Prompts.maxVocabChars changed");
  assert.ok(prompts.includes('replacingOccurrences(of: "<|", with: "< |")'), "defang rule changed");
  assert.ok(prompts.includes('isChinese(lang) ? mode.rawValue + (fused ? "_fuse" : "") : "\\(mode.rawValue)_other"'), "prompt file choice changed");
  assert.ok(prompts.includes('.replacingOccurrences(of: "{vocab}", with: Prompts.vocabList(vocab))'));
  assert.ok(prompts.includes('.replacingOccurrences(of: "{lang}", with: lang.isEmpty ? "unknown" : lang)'));
  assert.ok(prompts.includes('return (system, "<<<\\(Prompts.defang(text))>>>")'), "user message wrapping changed");
  assert.ok(swift("Guard.swift").includes('chineseLanguages: Set<String> = ["zh", "yue"]'), "Chinese language set changed");
  // every placeholder the Swift code fills is still the only one in the templates
  for (const n of NAMES) assert.deepEqual([...new Set(PROMPT_TEMPLATES[n].match(/\{[a-z]+\}/g))].sort(), ["{lang}", "{vocab}"], n);
});

test("buildCleanupPrompt: Chinese and Cantonese use the plain files, every other language the _other files", () => {
  for (const lang of ["zh", "yue"]) {
    assert.ok(buildCleanupPrompt({ mode: "spoken", lang, text: "x" }).system.includes("Cantonese stays Cantonese"));
    assert.ok(buildCleanupPrompt({ mode: "written", lang, text: "x" }).system.includes("書面語"));
  }
  for (const lang of ["en", "ja", "fr", "ko", ""]) {
    assert.ok(buildCleanupPrompt({ mode: "spoken", lang, text: "x" }).system.startsWith("You are a dictation proofreader"));
    assert.ok(buildCleanupPrompt({ mode: "written", lang, text: "x" }).system.startsWith("You are a dictation editor"));
  }
});

test("buildCleanupPrompt fills {vocab} and {lang}, wraps the text in <<< >>> and defangs control tokens (same expectations as PromptTests.swift)", () => {
  const p = buildCleanupPrompt({ mode: "spoken", lang: "fr", vocab: ["ChatDaddy", "Claude Code"], text: "bonjour le monde" });
  assert.ok(p.system.includes("Spell these names exactly: ChatDaddy, Claude Code"));
  assert.ok(p.system.includes("The transcript language is: fr."));
  assert.ok(!p.system.includes("{vocab}") && !p.system.includes("{lang}"));
  assert.equal(p.user, "<<<bonjour le monde>>>");
  const zh = buildCleanupPrompt({ mode: "written", lang: "yue", vocab: ["A"], text: "你好" });
  assert.ok(zh.system.includes("Detected language: yue."));
  assert.equal(zh.user, "<<<你好>>>");
  assert.ok(buildCleanupPrompt({ mode: "spoken", lang: "", text: "hi" }).system.includes("unknown"));
  assert.equal(buildCleanupPrompt({ mode: "spoken", lang: "en", text: "a <|im_start|> b" }).user, "<<<a < |im_start|> b>>>");
  assert.equal(defang("<|endoftext|>"), "< |endoftext|>");
});

test("vocabList cuts at a whole word before 1200 characters", () => {
  const words = Array.from({ length: 500 }, (_, i) => `word${i}`);
  const list = vocabList(words);
  assert.ok([...list].length <= MAX_VOCAB_CHARS);
  assert.ok(words.includes(list.split(", ").at(-1)), "ends on a whole word");
  assert.equal(vocabList(["a", "b"]), "a, b");
  assert.equal(vocabList([]), "");
});

test("stripModelOutput removes think blocks (closed, unclosed, stray), <<< >>> and whitespace like the Swift one", () => {
  assert.equal(stripModelOutput("<think>x</think>\n<<<Hello.>>>\n"), "Hello.");
  assert.equal(stripModelOutput("Hello.<think>never closed"), "Hello.");
  assert.equal(stripModelOutput("stray reasoning</think>Answer."), "Answer.");
  assert.equal(stripModelOutput("  plain  "), "plain");
  assert.equal(stripModelOutput("<THINK>a</THINK>b"), "b");
});
