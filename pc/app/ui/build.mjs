// Bundles the three pages (main window, overlay pill, result card) into dist/. No framework: esbuild only.
import { build } from "esbuild";
import { cpSync, mkdirSync, rmSync, readdirSync } from "node:fs";

rmSync("dist", { recursive: true, force: true });
mkdirSync("dist", { recursive: true });

await build({
  entryPoints: { main: "src/main.ts", overlay: "src/overlay.ts", card: "src/card.ts" },
  bundle: true,
  format: "iife",
  target: "es2022",
  outdir: "dist",
  minify: process.env.JSI_NO_MINIFY ? false : true,
  sourcemap: false,
  logLevel: "info",
});

for (const f of readdirSync("src")) {
  if (f.endsWith(".html") || f.endsWith(".css")) cpSync(`src/${f}`, `dist/${f}`);
}
