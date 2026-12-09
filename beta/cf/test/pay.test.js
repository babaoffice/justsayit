import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createHmac } from "node:crypto";
import { checkoutBody, isPaidByok, verifyWebhook } from "../src/stripe.js";
import { handlePay } from "../src/pay.js";
import worker from "../src/worker.js";
import { GRACE_DAYS, importPublicKey, verifyLicense } from "../src/license.js";

const fx = JSON.parse(readFileSync(new URL("./fixtures/licence-fixture.json", import.meta.url), "utf8"));
const SID = "cs_test_a1B2c3D4e5F6g7H8i9J0";
const CUS = "cus_TEST0123456789";
const SUB = "sub_TEST0123456789";
const PERIOD_END = 1801536000 - GRACE_DAYS * 86400;   // the fixture licence ends at PERIOD_END + grace
const env = { STRIPE_SECRET_KEY: "sk_test_x", STRIPE_PRICE_BYOK: "price_byok", STRIPE_WEBHOOK_SECRET: "whsec_test", LICENSE_SIGNING_KEY: fx.testPrivateKeyPkcs8 };
const base = "https://beta.example.dev";
const mkReq = (path, init) => new Request(`${base}${path}`, init);
const U = (path) => new URL(`${base}${path}`);
const liveSub = { id: SUB, object: "subscription", customer: CUS, status: "active", current_period_end: PERIOD_END, items: { data: [{ price: { id: "price_byok" } }] } };
const paid = { object: "checkout.session", id: SID, mode: "subscription", payment_status: "paid", created: 1770000000, customer: CUS, customer_details: { email: "buyer@example.com" }, line_items: { data: [{ price: { id: "price_byok" } }] }, subscription: liveSub };

// A mock Stripe: records calls, answers from `responses`.
const mockFetch = (responses) => {
  const calls = [];
  const fn = async (url, init = {}) => {
    calls.push({ url: String(url), init });
    const r = responses(String(url), init);
    return new Response(JSON.stringify(r.body), { status: r.status ?? 200, headers: { "Content-Type": "application/json" } });
  };
  fn.calls = calls;
  return fn;
};
const pubKey = () => importPublicKey(fx.testPublicKey);

test("checkout request body: subscription mode, one line item at the env price, success/cancel urls", () => {
  const body = checkoutBody({ origin: base, priceId: "price_byok" });
  assert.equal(body.get("mode"), "subscription");
  assert.equal(body.get("line_items[0][price]"), "price_byok");
  assert.equal(body.get("line_items[0][quantity]"), "1");
  assert.equal(body.get("success_url"), `${base}/license/success?session_id={CHECKOUT_SESSION_ID}`);
  assert.equal(body.get("cancel_url"), `${base}/`);
});

test("GET /buy/byok calls Stripe with the secret key and form body, then 303s to the session url", async () => {
  const f = mockFetch(() => ({ body: { id: SID, url: "https://checkout.stripe.com/c/pay/cs_test_x" } }));
  const res = await handlePay(mkReq("/buy/byok"), env, U("/buy/byok"), f);
  assert.equal(res.status, 303);
  assert.equal(res.headers.get("Location"), "https://checkout.stripe.com/c/pay/cs_test_x");
  assert.equal(f.calls.length, 1);
  const c = f.calls[0];
  assert.equal(c.url, "https://api.stripe.com/v1/checkout/sessions");
  assert.equal(c.init.method, "POST");
  assert.equal(c.init.headers.Authorization, "Bearer sk_test_x");
  assert.equal(c.init.headers["Content-Type"], "application/x-www-form-urlencoded");
  const sent = new URLSearchParams(c.init.body);
  assert.equal(sent.get("line_items[0][price]"), "price_byok");
  assert.equal(sent.get("mode"), "subscription");
});

test("/buy/byok without Stripe config answers 503 and calls nothing", async () => {
  const f = mockFetch(() => ({ body: {} }));
  const res = await handlePay(mkReq("/buy/byok"), {}, U("/buy/byok"), f);
  assert.equal(res.status, 503);
  assert.equal(f.calls.length, 0);
});

test("/buy/byok: a Stripe failure is a 502 page, never the error body", async () => {
  const f = mockFetch(() => ({ status: 401, body: { error: { type: "invalid_request_error", message: "Invalid API Key provided: sk_test_x" } } }));
  const res = await handlePay(mkReq("/buy/byok"), env, U("/buy/byok"), f);
  assert.equal(res.status, 502);
  assert.ok(!(await res.text()).includes("sk_test_x"));
});

test("/license/success for a paid subscription shows a licence valid to period end + grace; same session twice = same licence", async () => {
  const f = mockFetch(() => ({ body: paid }));
  const run = async () => {
    const res = await handlePay(mkReq(`/license/success?session_id=${SID}`), env, U(`/license/success?session_id=${SID}`), f);
    assert.equal(res.status, 200);
    return res.text();
  };
  const a = await run();
  const b = await run();
  const m = a.match(/<textarea[^>]*>([^<]+)<\/textarea>/);
  assert.ok(m, "licence in the page");
  assert.equal(m[1], b.match(/<textarea[^>]*>([^<]+)<\/textarea>/)[1]);
  assert.ok(a.includes(`justsayit://license?key=${m[1]}`), "Open in JustSayIt link");
  assert.ok(a.includes("Copy licence"));
  const p = await verifyLicense(await pubKey(), m[1]);
  assert.deepEqual(p.entitlements, ["byok"]);
  assert.equal(p.checkout, SID);
  assert.equal(p.customer, CUS);
  assert.equal(p.subscription, SUB);
  assert.equal(p.expires, PERIOD_END + GRACE_DAYS * 86400);
  assert.ok(m[1].length < 500, "short enough to paste");
  assert.match(f.calls[0].url, /^https:\/\/api\.stripe\.com\/v1\/checkout\/sessions\/cs_test_[A-Za-z0-9]+\?expand\[\]=line_items&expand\[\]=subscription$/);
});

test("/license/success: unpaid, wrong price, cancelled subscription, one-time payment, bad id, unknown session", async () => {
  const go = (id, f) => handlePay(mkReq(`/license/success?session_id=${id}`), env, U(`/license/success?session_id=${id}`), f);
  assert.equal((await go(SID, mockFetch(() => ({ body: { ...paid, payment_status: "unpaid" } })))).status, 402);
  assert.equal((await go(SID, mockFetch(() => ({ body: { ...paid, line_items: { data: [{ price: { id: "price_other" } }] } } })))).status, 402);
  assert.equal((await go(SID, mockFetch(() => ({ body: { ...paid, subscription: { ...liveSub, status: "canceled" } } })))).status, 402);
  assert.equal((await go(SID, mockFetch(() => ({ body: { ...paid, mode: "payment" } })))).status, 402);
  const f = mockFetch(() => ({ body: paid }));
  assert.equal((await go("../../etc", f)).status, 400);
  assert.equal((await go("", f)).status, 400);
  assert.equal(f.calls.length, 0, "a malformed id never reaches Stripe");
  assert.equal((await go(SID, mockFetch(() => ({ status: 404, body: { error: {} } })))).status, 404);
});

test("isPaidByok needs paid + subscription mode + only the BYOK price + a live subscription", () => {
  assert.equal(isPaidByok(paid, "price_byok"), true);
  assert.equal(isPaidByok({ ...paid, mode: "payment" }, "price_byok"), false);
  assert.equal(isPaidByok({ ...paid, line_items: { data: [] } }, "price_byok"), false);
  assert.equal(isPaidByok({ ...paid, subscription: SUB }, "price_byok"), false);
  assert.equal(isPaidByok(null, "price_byok"), false);
});

// ---- refresh
const refresh = (body, f) => handlePay(mkReq("/license/refresh", { method: "POST", body }), env, U("/license/refresh"), f);

test("POST /license/refresh: a live subscription returns a fresh licence with the new period end", async () => {
  const f = mockFetch(() => ({ body: { ...liveSub, current_period_end: PERIOD_END + 365 * 86400 } }));
  const res = await refresh(fx.licence, f);
  assert.equal(res.status, 200);
  const { licence } = await res.json();
  const p = await verifyLicense(await pubKey(), licence);
  assert.equal(p.id, fx.payload.id);
  assert.equal(p.expires, PERIOD_END + 365 * 86400 + GRACE_DAYS * 86400);
  assert.equal(f.calls[0].url, `https://api.stripe.com/v1/subscriptions/${SUB}`);
  assert.equal(f.calls[0].init.method, "GET");
});

test("POST /license/refresh: cancelled -> 410, past_due -> 402, unknown subscription -> 410, Stripe down -> 502", async () => {
  assert.equal((await refresh(fx.licence, mockFetch(() => ({ body: { ...liveSub, status: "canceled" } })))).status, 410);
  assert.equal((await refresh(fx.licence, mockFetch(() => ({ body: { ...liveSub, status: "past_due" } })))).status, 402);
  assert.equal((await refresh(fx.licence, mockFetch(() => ({ status: 404, body: { error: {} } })))).status, 410);
  assert.equal((await refresh(fx.licence, mockFetch(() => ({ status: 500, body: {} })))).status, 502);
});

test("POST /license/refresh: bad, tampered or foreign licences never reach Stripe; another customer's subscription is refused", async () => {
  const f = mockFetch(() => ({ body: liveSub }));
  const [payload, sig] = fx.licence.split(".");
  const evil = Buffer.from(JSON.stringify({ ...JSON.parse(Buffer.from(payload, "base64url")), expires: 4102444800 })).toString("base64url");
  for (const text of ["", "garbage", `${evil}.${sig}`, "x".repeat(5000)]) assert.equal((await refresh(text, f)).status, 400, text.slice(0, 20));
  assert.equal(f.calls.length, 0);
  assert.equal((await refresh(fx.licence, mockFetch(() => ({ body: { ...liveSub, customer: "cus_OTHER000000" } })))).status, 400);
  assert.equal((await refresh(fx.licence, mockFetch(() => ({ body: { ...liveSub, items: { data: [{ price: { id: "price_other" } }] } } })))).status, 400);
  assert.equal((await handlePay(mkReq("/license/refresh"), env, U("/license/refresh"), f)).status, 405);
});

// ---- billing portal
test("GET /billing/portal: a valid licence opens a portal session for its customer, then 303", async () => {
  const f = mockFetch(() => ({ body: { url: "https://billing.stripe.com/p/session/x" } }));
  const res = await handlePay(mkReq(`/billing/portal?licence=${fx.licence}`), { ...env, STRIPE_PORTAL_CONFIG: "bpc_123" }, U(`/billing/portal?licence=${fx.licence}`), f);
  assert.equal(res.status, 303);
  assert.equal(res.headers.get("Location"), "https://billing.stripe.com/p/session/x");
  assert.equal(f.calls[0].url, "https://api.stripe.com/v1/billing_portal/sessions");
  const sent = new URLSearchParams(f.calls[0].init.body);
  assert.equal(sent.get("customer"), CUS);
  assert.equal(sent.get("return_url"), `${base}/`);
  assert.equal(sent.get("configuration"), "bpc_123");
});

test("GET /billing/portal: a missing or forged licence is refused without calling Stripe", async () => {
  const f = mockFetch(() => ({ body: { url: "https://billing.stripe.com/x" } }));
  assert.equal((await handlePay(mkReq("/billing/portal"), env, U("/billing/portal"), f)).status, 400);
  const bogus = `${Buffer.from(JSON.stringify({ v: 1, id: "x", entitlements: ["byok"], issued: 1, customer: "cus_TEST0123456789" })).toString("base64url")}.${"A".repeat(86)}`;
  assert.equal((await handlePay(mkReq(`/billing/portal?licence=${bogus}`), env, U(`/billing/portal?licence=${bogus}`), f)).status, 400);
  assert.equal(f.calls.length, 0);
});

// ---- webhook
const sign = (body, secret, t) => `t=${t},v1=${createHmac("sha256", secret).update(`${t}.${body}`).digest("hex")}`;
const now = Math.floor(Date.now() / 1000);

test("webhook signature: valid, wrong secret, tampered body, stale timestamp, multiple v1, junk", async () => {
  const body = JSON.stringify({ type: "checkout.session.completed" });
  assert.equal(await verifyWebhook(body, sign(body, "whsec_test", now), "whsec_test"), true);
  assert.equal(await verifyWebhook(body, sign(body, "whsec_other", now), "whsec_test"), false);
  assert.equal(await verifyWebhook(body + " ", sign(body, "whsec_test", now), "whsec_test"), false);
  assert.equal(await verifyWebhook(body, sign(body, "whsec_test", now - 301), "whsec_test"), false);
  assert.equal(await verifyWebhook(body, sign(body, "whsec_test", now + 301), "whsec_test"), false);
  assert.equal(await verifyWebhook(body, sign(body, "whsec_test", now - 299), "whsec_test"), true);
  const good = sign(body, "whsec_test", now);
  assert.equal(await verifyWebhook(body, `${good},v1=${"0".repeat(64)}`, "whsec_test"), true);
  for (const junk of ["", "t=1", "v1=abc", `t=${now},v1=zz`, `t=abc,v1=${"0".repeat(64)}`]) assert.equal(await verifyWebhook(body, junk, "whsec_test"), false, junk);
  assert.equal(await verifyWebhook(body, good, ""), false);
});

const postHook = (obj, secret = "whsec_test") => {
  const body = JSON.stringify(obj);
  return handlePay(mkReq("/stripe/webhook", { method: "POST", body, headers: { "Stripe-Signature": sign(body, secret, now) } }), env, U("/stripe/webhook"));
};
const capture = async (fn) => {
  const logs = [];
  const orig = console.log;
  console.log = (...a) => logs.push(a.join(" "));
  try { return { res: await fn(), logs }; } finally { console.log = orig; }
};

test("POST /stripe/webhook logs checkout.session.completed, invoice.paid and customer.subscription.deleted (no email); 400 on a bad signature", async () => {
  const { logs } = await capture(async () => {
    assert.equal((await postHook({ type: "checkout.session.completed", livemode: false, data: { object: { id: SID, payment_status: "paid", amount_total: 1200, currency: "usd", customer_details: { email: "private@example.com" } } } })).status, 200);
    assert.equal((await postHook({ type: "invoice.paid", livemode: false, data: { object: { id: "in_123", subscription: SUB, amount_paid: 1200, currency: "usd", customer_email: "private@example.com" } } })).status, 200);
    assert.equal((await postHook({ type: "customer.subscription.deleted", livemode: false, data: { object: { id: SUB, status: "canceled" } } })).status, 200);
    assert.equal((await postHook({ type: "checkout.session.completed" }, "nope")).status, 400);
  });
  const all = logs.join("\n");
  assert.ok(logs.some((l) => l.includes("checkout.session.completed") && l.includes(SID)));
  assert.ok(logs.some((l) => l.includes("invoice.paid") && l.includes("in_123") && l.includes(SUB)));
  assert.ok(logs.some((l) => l.includes("customer.subscription.deleted") && l.includes(SUB)));
  assert.ok(logs.some((l) => l.includes("webhook_bad_signature")));
  assert.ok(!all.includes("private@example.com"), "no email in logs");
  assert.equal((await handlePay(mkReq("/stripe/webhook"), env, U("/stripe/webhook"))).status, 405);
});

test("the pay routes are public: the worker answers them without an invite cookie, before the gate", async () => {
  // No ASSETS binding and no COOKIE_SECRET: if the request fell through to the gate it would throw or show the invite page.
  const res = await worker.fetch(mkReq("/license/success?session_id=nope"), { ...env });
  assert.equal(res.status, 400);
  assert.ok(!(await res.text()).includes("Invite code"));
  assert.equal((await worker.fetch(mkReq("/stripe/webhook", { method: "POST", body: "{}" }), { ...env })).status, 400);
  assert.equal((await worker.fetch(mkReq("/buy/byok"), {})).status, 503);
  assert.equal((await worker.fetch(mkReq("/license/refresh", { method: "POST", body: "x" }), { ...env })).status, 400);
  assert.equal((await worker.fetch(mkReq("/billing/portal"), { ...env })).status, 400);
});
