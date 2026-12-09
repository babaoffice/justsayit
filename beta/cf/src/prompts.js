// JS port of the app's cleanup prompt builder (app/Packages/JSICore/Sources/JSICore/Prompts.swift: buildCleanupPrompt,
// Prompts.defang, Prompts.vocabList, stripModelOutput). The prompt TEXT is generated from the Swift package's .txt files
// (tools/sync-prompts.mjs); test/cloud-prompts.test.js keeps the two in sync.
import { PROMPT_TEMPLATES } from "./prompts.generated.js";

export const MAX_VOCAB_CHARS = 1200;   // Prompts.maxVocabChars
export const isChinese = (lang) => lang === "zh" || lang === "yue";   // Guard.swift chineseLanguages

/** Breaks the start of a chat-template control token: "<|" becomes "< |". */
export const defang = (s) => s.replaceAll("<|", "< |");

/** The words joined with ", ", defanged, cut at a whole word so the list never passes MAX_VOCAB_CHARS characters. */
export function vocabList(words) {
  let out = "";
  for (const w of words) {
    const word = defang(w);
    const next = out === "" ? word : out + ", " + word;
    if ([...next].length > MAX_VOCAB_CHARS) break;
    out = next;
  }
  return out;
}

/** mode: "spoken" | "written". Returns { system, user } exactly like buildCleanupPrompt (no `alt`: one transcript). */
export function buildCleanupPrompt({ mode, lang, vocab = [], text }) {
  const name = isChinese(lang) ? mode : `${mode}_other`;
  const template = PROMPT_TEMPLATES[name];
  if (!template) throw new Error(`no prompt ${name}`);
  const system = template.replaceAll("{vocab}", vocabList(vocab)).replaceAll("{lang}", lang === "" ? "unknown" : lang);
  return { system, user: `<<<${defang(text)}>>>` };
}

/** Removes <think> blocks, surrounding <<< >>> and whitespace (stripModelOutput). */
export function stripModelOutput(output) {
  let s = String(output);
  s = s.replace(/<think>[\s\S]*?<\/think>/gi, "");
  const open = s.search(/<think>/i);
  if (open >= 0) s = s.slice(0, open);
  const close = s.toLowerCase().lastIndexOf("</think>");
  if (close >= 0) s = s.slice(close + "</think>".length);
  s = s.trim();
  if (s.startsWith("<<<")) s = s.slice(3);
  if (s.endsWith(">>>")) s = s.slice(0, -3);
  return s.trim();
}
