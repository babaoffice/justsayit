// JustSayIt licences: base64url(JSON payload) + "." + base64url(Ed25519 signature over the payload bytes).
// Same format as app/Packages/JSICore/Sources/JSICore/License.swift (which verifies). Pure WebCrypto, so it runs on
// Workers and in node --test alike. Ed25519 signing is deterministic: the same payload always gives the same licence,
// so asking twice for the same subscription period gives the same licence, byte for byte.
// "Your key" is a yearly subscription: `expires` = end of the paid period + GRACE_DAYS. The app treats a licence past
// `expires` as locked and renews it quietly through POST /license/refresh.

export const GRACE_DAYS = 14;   // keep equal to License.graceSeconds in License.swift

const enc = new TextEncoder();
const dec = new TextDecoder();

export const b64urlEncode = (bytes) => {
  let s = "";
  for (const b of new Uint8Array(bytes)) s += String.fromCharCode(b);
  return btoa(s).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");
};
export const b64urlDecode = (str) => {
  const b = String(str).replaceAll("-", "+").replaceAll("_", "/");
  const bin = atob(b + "=".repeat((4 - (b.length % 4)) % 4));
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
};
const b64decode = (str) => Uint8Array.from(atob(String(str).trim()), (c) => c.charCodeAt(0));

/** LICENSE_SIGNING_KEY: base64 of the PKCS#8 DER private key (the text of ~/.config/justsayit/license_ed25519). */
export async function importSigningKey(base64Pkcs8) {
  return crypto.subtle.importKey("pkcs8", b64decode(base64Pkcs8), { name: "Ed25519" }, false, ["sign"]);
}
/** Public key as base64 of the raw 32 bytes (the text of app/tools/license-public-key.txt). */
export async function importPublicKey(base64Raw) {
  return crypto.subtle.importKey("raw", b64decode(base64Raw), { name: "Ed25519" }, false, ["verify"]);
}

/** Signs a payload object. Key order is fixed here so the same input always gives the same bytes. */
export async function signLicense(privateKey, p) {
  const payload = { v: 1, id: p.id };
  if (p.email) payload.email = p.email;
  payload.entitlements = p.entitlements;
  payload.issued = p.issued;
  if (p.expires != null) payload.expires = p.expires;
  if (p.customer) payload.customer = p.customer;
  if (p.subscription) payload.subscription = p.subscription;
  if (p.checkout) payload.checkout = p.checkout;
  const bytes = enc.encode(JSON.stringify(payload));
  const sig = await crypto.subtle.sign({ name: "Ed25519" }, privateKey, bytes);
  return `${b64urlEncode(bytes)}.${b64urlEncode(sig)}`;
}

/** Returns the payload when the signature is good, else null. Mirrors License.verify in Swift (expiry is not checked here). */
export async function verifyLicense(publicKey, text) {
  try {
    const parts = String(text).replace(/\s+/g, "").split(".");
    if (parts.length !== 2) return null;
    const bytes = b64urlDecode(parts[0]);
    const sig = b64urlDecode(parts[1]);
    if (sig.length !== 64) return null;
    if (!(await crypto.subtle.verify({ name: "Ed25519" }, publicKey, sig, bytes))) return null;
    const payload = JSON.parse(dec.decode(bytes));
    return payload && payload.v === 1 ? payload : null;
  } catch {
    return null;
  }
}

/** The signing key (extractable once, in memory only) and its public half, from the one secret LICENSE_SIGNING_KEY. */
export async function loadKeys(base64Pkcs8) {
  const priv = await crypto.subtle.importKey("pkcs8", b64decode(base64Pkcs8), { name: "Ed25519" }, true, ["sign"]);
  const jwk = await crypto.subtle.exportKey("jwk", priv);
  const pub = await crypto.subtle.importKey("jwk", { kty: jwk.kty, crv: jwk.crv, x: jwk.x }, { name: "Ed25519" }, false, ["verify"]);
  return { priv, pub };
}

/** A stable licence id for a checkout session: "lic_" + 12 hex of SHA-256(session id). */
export async function licenseIdFor(sessionId) {
  const h = new Uint8Array(await crypto.subtle.digest("SHA-256", enc.encode(sessionId)));
  return "lic_" + [...h.slice(0, 6)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** End of the current paid period (unix seconds). Newer Stripe API versions keep it on the subscription items. */
export function periodEnd(sub) {
  return sub?.current_period_end ?? sub?.items?.data?.[0]?.current_period_end ?? null;
}
export const expiryFor = (periodEndSeconds) => periodEndSeconds + GRACE_DAYS * 86400;

/**
 * The licence for one paid subscription Checkout session (entitlements ["byok"], or ["cloud","byok"] for Cloud), valid to the end of the paid period + grace.
 * `session.subscription` must be the expanded subscription object.
 */
export async function issueForSession(privateKey, session, entitlements = ["byok"]) {
  const sub = session.subscription;
  const end = periodEnd(sub);
  if (!sub || typeof sub !== "object" || !end) throw new Error("no subscription period");
  return signLicense(privateKey, {
    id: await licenseIdFor(session.id),
    email: session.customer_details?.email || session.customer_email || undefined,
    entitlements,
    issued: session.created,
    expires: expiryFor(end),
    customer: typeof session.customer === "string" ? session.customer : session.customer?.id,
    subscription: sub.id,
    checkout: session.id,
  });
}

/** A fresh licence for the same holder from the live subscription: same id / issued / customer, a later `expires`.
 *  `entitlements` come from what the subscription is now, so a plan change is picked up. */
export async function renew(privateKey, old, sub, entitlements = old.entitlements) {
  const end = periodEnd(sub);
  if (!end) throw new Error("no subscription period");
  return signLicense(privateKey, { ...old, entitlements, expires: expiryFor(end) });
}
