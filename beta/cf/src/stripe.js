// Stripe over plain fetch (no SDK): Checkout Session create / retrieve, subscriptions, billing portal, webhook checks.
// Nothing here runs unless a request reaches one of the public pay routes (src/pay.js).

const API = "https://api.stripe.com/v1";
const enc = new TextEncoder();
const SESSION_ID = /^cs_(test|live)_[A-Za-z0-9]{10,200}$/;
const SUB_ID = /^sub_[A-Za-z0-9]{6,200}$/;
const CUS_ID = /^cus_[A-Za-z0-9]{6,200}$/;
export const isSessionId = (s) => typeof s === "string" && SESSION_ID.test(s);
export const isSubscriptionId = (s) => typeof s === "string" && SUB_ID.test(s);
export const isCustomerId = (s) => typeof s === "string" && CUS_ID.test(s);

const hexToBytes = (hex) => {
  if (!/^([0-9a-f]{2})+$/i.test(hex)) return null;
  return Uint8Array.from(hex.match(/../g), (h) => parseInt(h, 16));
};

/** Products we sell. byok = "Your key" (US$12 a year); cloud = JustSayIt Cloud (US$60 a year or US$8.99 a month). */
export const PRODUCTS = ["byok", "cloud"];

/** price id -> product, from the Worker secrets. Unset secrets are left out. */
export function priceProducts(env) {
  const m = new Map();
  if (env.STRIPE_PRICE_BYOK) m.set(env.STRIPE_PRICE_BYOK, "byok");
  if (env.STRIPE_PRICE_CLOUD_YEAR) m.set(env.STRIPE_PRICE_CLOUD_YEAR, "cloud");
  if (env.STRIPE_PRICE_CLOUD_MONTH) m.set(env.STRIPE_PRICE_CLOUD_MONTH, "cloud");
  return m;
}
/** The one product that all of `priceIds` belong to, else null (empty, unknown price, or a mix: another product can never unlock this one). */
export function productOfPrices(env, priceIds) {
  if (!priceIds.length) return null;
  const m = priceProducts(env);
  const products = new Set(priceIds.map((id) => m.get(id)));
  return products.size === 1 && !products.has(undefined) ? [...products][0] : null;
}
/** Licence entitlements per product. Cloud includes BYOK. */
export const entitlementsFor = (product) => (product === "cloud" ? ["cloud", "byok"] : ["byok"]);

/** The form body of a Checkout Session: a subscription (yearly for "Your key", yearly or monthly for Cloud).
 *  `{CHECKOUT_SESSION_ID}` stays literal: Stripe fills it in. */
export function checkoutBody({ origin, priceId, product = "byok" }) {
  const p = new URLSearchParams();
  p.set("mode", "subscription");
  p.set("line_items[0][price]", priceId);
  p.set("line_items[0][quantity]", "1");
  p.set("success_url", `${origin}/license/success?session_id={CHECKOUT_SESSION_ID}`);
  p.set("cancel_url", `${origin}/`);
  p.set("metadata[product]", product);
  p.set("subscription_data[metadata][product]", product);
  p.set("allow_promotion_codes", "true");   // friend codes such as FRIEND50 (Stripe promotion codes)
  return p;
}

async function call(env, path, init = {}, fetchFn = fetch) {
  const res = await fetchFn(`${API}${path}`, {
    ...init,
    headers: { Authorization: `Bearer ${env.STRIPE_SECRET_KEY}`, ...(init.headers || {}) },
  });
  const body = await res.json().catch(() => null);
  if (!res.ok) {
    // Stripe's error message never contains the key; log only its type and code.
    console.log(JSON.stringify({ event: "stripe_error", path: path.split("?")[0].replace(/\/(cs|sub|cus)_[A-Za-z0-9_]+/, "/$1_…"), status: res.status, type: body?.error?.type, code: body?.error?.code }));
    return { ok: false, status: res.status, body };
  }
  return { ok: true, status: res.status, body };
}
const form = { "Content-Type": "application/x-www-form-urlencoded" };

/** Creates the Checkout Session; returns its hosted-page URL or null. */
export async function createCheckoutSession(env, origin, product, priceId, fetchFn = fetch) {
  const r = await call(env, "/checkout/sessions", {
    method: "POST", headers: form, body: checkoutBody({ origin, priceId, product }).toString(),
  }, fetchFn);
  return r.ok && typeof r.body?.url === "string" ? r.body.url : null;
}
export const createByokSession = (env, origin, fetchFn = fetch) => createCheckoutSession(env, origin, "byok", env.STRIPE_PRICE_BYOK, fetchFn);

/**
 * A Checkout Session with its line items and subscription. Returns { session } or { error: "not_found" | "stripe" }.
 * The caller decides whether it counts as paid for the unlock.
 */
export async function retrieveSession(env, id, fetchFn = fetch) {
  const r = await call(env, `/checkout/sessions/${encodeURIComponent(id)}?expand[]=line_items&expand[]=subscription`, { method: "GET" }, fetchFn);
  if (r.ok) return { session: r.body };
  return { error: r.status === 404 || r.status === 400 ? "not_found" : "stripe" };
}

/** The live subscription. Returns { subscription } or { error: "not_found" | "stripe" }. */
export async function retrieveSubscription(env, id, fetchFn = fetch) {
  const r = await call(env, `/subscriptions/${encodeURIComponent(id)}`, { method: "GET" }, fetchFn);
  if (r.ok) return { subscription: r.body };
  return { error: r.status === 404 ? "not_found" : "stripe" };
}

/** A Stripe billing-portal session (cancel, card, invoices); returns its url or null. */
export async function createPortalSession(env, customerId, returnUrl, fetchFn = fetch, { cancelSubscription = null } = {}) {
  const p = new URLSearchParams({ customer: customerId, return_url: returnUrl });
  if (env.STRIPE_PORTAL_CONFIG) p.set("configuration", env.STRIPE_PORTAL_CONFIG);
  // Cancel straight away, with one save offer (STRIPE_RETENTION_COUPON, e.g. 50% off the next year) the user can skip.
  if (cancelSubscription) {
    p.set("flow_data[type]", "subscription_cancel");
    p.set("flow_data[subscription_cancel][subscription]", cancelSubscription);
    if (env.STRIPE_RETENTION_COUPON) {
      p.set("flow_data[subscription_cancel][retention][type]", "coupon_offer");
      p.set("flow_data[subscription_cancel][retention][coupon_offer][coupon]", env.STRIPE_RETENTION_COUPON);
    }
  }
  const r = await call(env, "/billing_portal/sessions", { method: "POST", headers: form, body: p.toString() }, fetchFn);
  return r.ok && typeof r.body?.url === "string" ? r.body.url : null;
}

/** A subscription that is paying. ("past_due" = a late card, still retrying; "canceled" = over.) */
export const isLive = (sub) => sub?.status === "active" || sub?.status === "trialing";
/** The subscription is for the BYOK price only. */
export const subscriptionIsByok = (sub, priceId) => {
  const items = sub?.items?.data || [];
  return items.length > 0 && items.every((i) => i.price?.id === priceId);
};

/** "byok" | "cloud" | null: the product a subscription is for, from its price ids. */
export const subscriptionProduct = (sub, env) => productOfPrices(env, (sub?.items?.data || []).map((i) => i.price?.id));

/** The product of a paid, live subscription Checkout session ("byok" | "cloud"), or null when it is not one of ours / not paid. */
export function paidSessionProduct(session, env) {
  if (!session || session.object !== "checkout.session") return null;
  if (session.mode !== "subscription" || session.payment_status !== "paid") return null;
  const sub = session.subscription;
  if (!sub || typeof sub !== "object" || !isLive(sub)) return null;
  return productOfPrices(env, (session.line_items?.data || []).map((i) => i.price?.id));
}

/** Paid, a subscription, for the BYOK price only, and the subscription is live (another product can never unlock this one). */
export function isPaidByok(session, priceId) {
  if (!session || session.object !== "checkout.session") return false;
  if (session.mode !== "subscription" || session.payment_status !== "paid") return false;
  const items = session.line_items?.data || [];
  if (items.length === 0 || !items.every((i) => i.price?.id === priceId)) return false;
  const sub = session.subscription;
  return !!sub && typeof sub === "object" && isLive(sub);
}

/**
 * Stripe's webhook scheme: header "t=<unix>,v1=<hex>[,v1=<hex>…]"; v1 = HMAC-SHA256(secret, `${t}.${rawBody}`).
 * The timestamp must be within `tolerance` seconds. The compare is WebCrypto's own (constant time).
 */
export async function verifyWebhook(rawBody, header, secret, { tolerance = 300, now = Date.now() / 1000 } = {}) {
  if (!secret || !header) return false;
  let t = null;
  const sigs = [];
  for (const part of header.split(",")) {
    const i = part.indexOf("=");
    if (i < 0) continue;
    const k = part.slice(0, i).trim();
    const v = part.slice(i + 1).trim();
    if (k === "t") t = v;
    else if (k === "v1") sigs.push(v);
  }
  if (!t || !/^\d{1,12}$/.test(t) || sigs.length === 0) return false;
  if (Math.abs(now - Number(t)) > tolerance) return false;
  const key = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["verify"]);
  const data = enc.encode(`${t}.${rawBody}`);
  for (const s of sigs) {
    const bytes = hexToBytes(s);
    if (bytes && (await crypto.subtle.verify("HMAC", key, bytes, data))) return true;
  }
  return false;
}
