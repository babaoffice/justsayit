// In-memory stand-ins for Workers KV and an R2 bucket, shared by the improve tests.
const NOW = 1_780_000_000;

export class KV {
  constructor() { this.m = new Map(); }
  async get(k) { return this.m.get(k) ?? null; }
  async put(k, v) { this.m.set(k, v); }
}
/** A small in-memory R2. pageSize forces pagination so cursors get exercised. */
export class R2 {
  constructor(pageSize = 1000) { this.m = new Map(); this.pageSize = pageSize; this.deletes = []; }
  async put(k, v, o) {
    const bytes = typeof v === "string" ? new TextEncoder().encode(v) : new Uint8Array(v);
    this.m.set(k, { bytes, httpMetadata: o?.httpMetadata, uploaded: new Date(NOW * 1000) });
  }
  obj(k) {
    const e = this.m.get(k);
    if (!e) return null;
    return { key: k, size: e.bytes.length, httpMetadata: e.httpMetadata, uploaded: e.uploaded, body: new Blob([e.bytes]).stream(), json: async () => JSON.parse(new TextDecoder().decode(e.bytes)) };
  }
  async get(k) { return this.obj(k); }
  async head(k) { return this.m.has(k) ? { key: k, size: this.m.get(k).bytes.length } : null; }
  async delete(k) { for (const x of Array.isArray(k) ? k : [k]) { this.m.delete(x); this.deletes.push(x); } }
  async list({ prefix = "", cursor, limit = 1000 } = {}) {
    const keys = [...this.m.keys()].filter((k) => k.startsWith(prefix)).sort();
    const start = cursor ? Number(cursor) : 0;
    const n = Math.min(limit, this.pageSize);
    const slice = keys.slice(start, start + n);
    const truncated = start + n < keys.length;
    return { objects: slice.map((k) => ({ key: k, size: this.m.get(k).bytes.length, uploaded: this.m.get(k).uploaded })), truncated, cursor: truncated ? String(start + n) : undefined };
  }
  keys() { return [...this.m.keys()].sort(); }
}
