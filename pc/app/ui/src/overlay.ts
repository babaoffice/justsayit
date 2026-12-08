// The overlay pill: Recording (live bars + clock + hint), Analysing (shimmer over the last bars), a drawn tick,
// "No speech heard" and friends. It never takes the mouse or the keyboard (the window is click-through).
import { listen, reducedMotion } from "./api";
import type { BarsEvent, OverlayEvent } from "./types";
import { h, icon } from "./ui";

const params = new URLSearchParams(location.search);
if (params.get("theme")) document.documentElement.dataset.theme = params.get("theme")!;
if (params.get("bg")) document.body.style.background = params.get("bg") === "dark" ? "#1c2230" : "#cdd6e6"; // preview only: a fake desktop behind the transparent window

const pill = document.getElementById("pill")!;
let bars: number[] = new Array(24).fill(0);
let elapsed = 0;
let level = 0;
let phase: OverlayEvent["phase"] = "hidden";
let shimmerStart = 0;
let raf = 0;
let canvas: HTMLCanvasElement | null = null;
let timeEl: HTMLElement | null = null;
let glyph: HTMLElement | null = null;

const css = (name: string): string => getComputedStyle(document.documentElement).getPropertyValue(name).trim();

function clock(s: number): string {
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
}

function drawBars(): void {
  if (!canvas) return;
  const dpr = window.devicePixelRatio || 1;
  const W = 116, H = 32;
  if (canvas.width !== W * dpr) { canvas.width = W * dpr; canvas.height = H * dpr; }
  const ctx = canvas.getContext("2d")!;
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, W, H);
  const n = bars.length, gap = 2.5, bw = (W - gap * (n - 1)) / n;
  const tint = css("--blue-text");
  const analysing = phase === "analysing";
  const sweep = analysing ? (reducedMotion() ? 0.5 : (((performance.now() - shimmerStart) / 1400) % 1) * 1.5 - 0.25) : 0;
  for (let i = 0; i < n; i++) {
    const minH = analysing ? 3 : 2;
    const hh = Math.max(minH, bars[i] * H);
    const x = i * (bw + gap), y = (H - hh) / 2;
    ctx.beginPath();
    ctx.roundRect(x, y, bw, hh, bw / 2);
    if (analysing) {
      ctx.globalAlpha = 0.26;
      ctx.fillStyle = css("--ink");
      ctx.fill();
      const d = (x + bw / 2) / W - sweep;
      ctx.globalAlpha = 0.95 * Math.exp((-d * d) / (2 * 0.1 * 0.1));
      ctx.fillStyle = tint;
      ctx.fill();
      ctx.globalAlpha = 1;
    } else {
      ctx.fillStyle = tint;
      ctx.fill();
    }
  }
}

function loop(): void {
  drawBars();
  if (phase === "analysing" && !reducedMotion()) raf = requestAnimationFrame(loop);
  else raf = 0;
}

function wave(): HTMLElement {
  canvas = h("canvas", { width: 116, height: 32, "aria-hidden": "true" }) as HTMLCanvasElement;
  return canvas as unknown as HTMLElement;
}

function msg(ico: string, text: string, error = false): HTMLElement {
  return h("div", { class: "msg" + (error ? " error" : "") }, icon(ico), h("span", null, text));
}

function render(e: OverlayEvent): void {
  phase = e.phase;
  canvas = timeEl = glyph = null;
  cancelAnimationFrame(raf);
  switch (e.phase) {
    case "recording": {
      timeEl = h("span", { class: "time" }, clock(elapsed));
      glyph = h("span", { class: "glyph" }, icon("wave"));
      pill.replaceChildren(h("div", { class: "row" }, glyph, wave(), timeEl), h("div", { class: "hint" }, e.hint ?? ""));
      drawBars();
      break;
    }
    case "analysing":
      shimmerStart = performance.now();
      pill.replaceChildren(h("div", { class: "row", style: { height: "38px" } }, h("span", { class: "glyph" }, icon("wave")), wave(), h("span", { class: "label" }, "Analysing…")));
      loop();
      break;
    case "success": {
      const tick = h("span", { class: "tick" }, icon("check"));
      pill.replaceChildren(h("div", { class: "row" }, tick, h("span", { class: "label" }, "Done")));
      break;
    }
    case "notice": pill.replaceChildren(msg("micoff", e.text ?? "")); break;
    case "cancelled": pill.replaceChildren(msg("xcircle", "Cancelled")); break;
    case "error": pill.replaceChildren(msg("warn", e.text ?? "Something went wrong", true)); break;
    default: break;
  }
  if (e.phase === "hidden") {
    pill.classList.remove("show");
  } else {
    requestAnimationFrame(() => pill.classList.add("show"));
  }
}

listen<OverlayEvent>("overlay", (e) => {
  if (e.phase === "recording") { elapsed = 0; level = 0; bars = new Array(24).fill(0); }
  render(e);
});
listen<BarsEvent>("overlay-bars", (b) => {
  if (phase !== "recording") return;
  bars = b.bars;
  level = b.level;
  elapsed = b.elapsed;
  if (timeEl) timeEl.textContent = clock(elapsed);
  if (glyph) glyph.style.transform = `scaleY(${(0.75 + level * 0.5).toFixed(2)})`;
  drawBars();
});

// Preview in a browser: ?state=recording|analysing|success|notice|cancelled|error
const preview = params.get("state");
if (preview) {
  const hint = "Tap Right Ctrl to finish · Esc to cancel";
  if (preview === "recording") {
    bars = Array.from({ length: 24 }, (_, i) => Math.max(0, Math.min(1, 0.15 + 0.6 * Math.abs(Math.sin(i * 0.55)) * (i / 24 + 0.2))));
    elapsed = 7;
    level = 0.6;
  } else if (preview === "analysing") {
    bars = Array.from({ length: 24 }, (_, i) => Math.max(0, Math.min(1, 0.1 + 0.5 * Math.abs(Math.sin(i * 0.5)))));
  }
  render({ phase: preview as OverlayEvent["phase"], text: preview === "error" ? "Allow Microphone in Windows Settings" : "No speech heard", hint, handsFree: true });
}
