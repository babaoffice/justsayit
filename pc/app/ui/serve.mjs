// `npm run preview`: serves dist/ on http://localhost:4392 so the pages can be looked at in a browser with sample data
// (without Tauri the pages use src/mock.ts). ?page=history&theme=dark picks a page / theme.
import { createServer } from "node:http";
import { readFileSync, existsSync } from "node:fs";
import { extname, join } from "node:path";

const types = { ".html": "text/html", ".js": "text/javascript", ".css": "text/css", ".svg": "image/svg+xml", ".png": "image/png" };
createServer((req, res) => {
  let p = new URL(req.url, "http://x").pathname;
  if (p === "/") p = "/index.html";
  const f = join("dist", p);
  if (!existsSync(f)) { res.writeHead(404); res.end("not found"); return; }
  res.writeHead(200, { "content-type": types[extname(f)] ?? "application/octet-stream" });
  res.end(readFileSync(f));
}).listen(4392, () => console.log("http://localhost:4392"));
