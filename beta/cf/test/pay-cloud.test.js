// JustSayIt Cloud on the existing Stripe flow: /buy/cloud, the licence that comes back, refresh, portal, and that the
// two products can never unlock each other. Stripe is mocked.
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { checkoutBody, entitlementsFor, paidSessionProduct, productOfPrices, subscriptionProduct } from "../src/stripe.js";
import { handlePay } from "../src/pay.js";
import { GRACE_DAYS, importPublicKey, loadKeys, signLicense, verifyLicense } from "../src/license.js";
import { handleCloud } from "../src/cloud.js";

const fx = JSON.parse(readFileSync(new URL("./fixtures/licence-fixture.json", import.meta.url), "utf8"));
const SID = "cs_test_c1D2e3F4g5H6i7J8k9L0";
const CUS = "cus_TEST0123456789";
const SUB = "sub_TEST0123456789";
const PERIOD_END = 1801536000 - GRACE_DAYS * 86400;
const env = {
  STRIPE_SECRET_KEY: "sk_test_x", STRIPE_PRICE_BYOK: "price_byok", STRIPE_PRICE_CLOUD_YEAR: "price_cloud_year", STRIPE_PRICE_CLOUD_MONTH: "price_cloud_month",
  STRIPE_WEBHOOK_SECRET: "whsec_test", LICENSE_SIGNING_KEY: fx.testPrivateKeyPkcs8,
};
const base = "https://beta.example.dev";
const mkReq = (path, init) => new Request(`${base}${path}`, init);
const U = (path) => new URL(`${base}${path}`);
const sub = (price) => ({ id: SUB, object: "subscription", customer: CUS, status: "active", current_period_end: PERIOD_END, items: { data: [{ price: { id: price } }] } });
const session = (price, over = {}) => ({ object: "checkout.session", id: SID, mode: "subscription", payment_status: "paid", created: 1770000000, customer: CUS, customer_details: { email: "buyer@example.com" }, line_items: { data: [{ price: { id: price } }] }, subscription: sub(price), ...over });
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
const licenceOf = (html) => html.match(/<textarea[^>]*>([^<]+)<\/textarea>/)[1];

test("GET /buy/cloud?plan=yearly|monthly creates a subscription Checkout at the right price with metadata product=cloud", async () => {
  for (const [plan, price] of [["yearly", "price_cloud_year"], ["monthly", "price_cloud_month"], [null, "price_cloud_year"]]) {
    const f = mockFetch(() => ({ body: { url: "https://checkout.stripe.com/c/pay/cs_test_cloud" } }));
    const path = plan ? `/buy/cloud?plan=${plan}` : "/buy/cloud";
    const res = await handlePay(mkReq(path), env, U(path), f);
    assert.equal(res.status, 303, String(plan));
    assert.equal(res.headers.get("Location"), "https://checkout.stripe.com/c/pay/cs_test_cloud");
    const sent = new URLSearchParams(f.calls[0].init.body);
    assert.equal(sent.get("mode"), "subscription");
    assert.equal(sent.get("line_items[0][price]"), price);
    assert.equal(sent.get("metadata[product]"), "cloud");
    assert.equal(sent.get("subscription_data[metadata][product]"), "cloud");
    assert.equal(sent.get("success_url"), `${base}/license/success?session_id={CHECKOUT_SESSION_ID}`);
  }
});

test("/buy/cloud: a wrong plan is a 400 (Stripe not called); a missing price or key is a 503; a Stripe failure is a 502; POST is 405", async () => {
  const f = mockFetch(() => ({ body: { url: "https://x" } }));
  assert.equal((await handlePay(mkReq("/buy/cloud?plan=weekly"), env, U("/buy/cloud?plan=weekly"), f)).status, 400);
  assert.equal((await handlePay(mkReq("/buy/cloud?plan=monthly"), { ...env, STRIPE_PRICE_CLOUD_MONTH: undefined }, U("/buy/cloud?plan=monthly"), f)).status, 503);
  assert.equal((await handlePay(mkReq("/buy/cloud"), { ...env, STRIPE_SECRET_KEY: undefined }, U("/buy/cloud"), f)).status, 503);
  assert.equal((await handlePay(mkReq("/buy/cloud", { method: "POST" }), env, U("/buy/cloud"), f)).status, 405);
  assert.equal(f.calls.length, 0);
  const down = mockFetch(() => ({ status: 500, body: { error: {} } }));
  assert.equal((await handlePay(mkReq("/buy/cloud"), env, U("/buy/cloud"), down)).status, 502);
});

test("/buy/byok still works with the Cloud prices configured", async () => {
  const f = mockFetch(() => ({ body: { url: "https://checkout.stripe.com/c/pay/cs_test_byok" } }));
  const res = await handlePay(mkReq("/buy/byok"), env, U("/buy/byok"), f);
  assert.equal(res.status, 303);
  const sent = new URLSearchParams(f.calls[0].init.body);
  assert.equal(sent.get("line_items[0][price]"), "price_byok");
  assert.equal(sent.get("metadata[product]"), "byok");
  assert.equal(checkoutBody({ origin: base, priceId: "p" }).get("metadata[product]"), "byok");
});

test("/license/success for a Cloud purchase (yearly or monthly) issues entitlements [cloud, byok]; BYOK stays [byok]", async () => {
  const go = async (price) => {
    const res = await handlePay(mkReq(`/license/success?session_id=${SID}`), env, U(`/license/success?session_id=${SID}`), mockFetch(() => ({ body: session(price) })));
    assert.equal(res.status, 200);
    const html = await res.text();
    return { html, p: await verifyLicense(await pubKey(), licenceOf(html)) };
  };
  for (const price of ["price_cloud_year", "price_cloud_month"]) {
    const { html, p } = await go(price);
    assert.deepEqual(p.entitlements, ["cloud", "byok"], price);
    assert.equal(p.customer, CUS);
    assert.equal(p.subscription, SUB);
    assert.equal(p.expires, PERIOD_END + GRACE_DAYS * 86400);
    assert.ok(html.includes("JustSayIt Cloud"));
  }
  const byok = await go("price_byok");
  assert.deepEqual(byok.p.entitlements, ["byok"]);
  assert.ok(!byok.html.includes("JustSayIt Cloud"));
});

test("/license/success refuses an unpaid, one-time, cancelled, unknown-price or mixed-price session", async () => {
  const go = (s) => handlePay(mkReq(`/license/success?session_id=${SID}`), env, U(`/license/success?session_id=${SID}`), mockFetch(() => ({ body: s })));
  assert.equal((await go(session("price_cloud_year", { payment_status: "unpaid" }))).status, 402);
  assert.equal((await go(session("price_cloud_year", { mode: "payment" }))).status, 402);
  assert.equal((await go(session("price_cloud_year", { subscription: { ...sub("price_cloud_year"), status: "canceled" } }))).status, 402);
  assert.equal((await go(session("price_someone_elses"))).status, 402);
  assert.equal((await go(session("price_cloud_year", { line_items: { data: [{ price: { id: "price_cloud_year" } }, { price: { id: "price_byok" } }] } }))).status, 402);
  assert.equal((await go(session("price_cloud_year", { line_items: { data: [] } }))).status, 402);
});

test("product lookup: prices map to products, a mix or an unknown price maps to none, Cloud includes BYOK", () => {
  assert.equal(productOfPrices(env, ["price_byok"]), "byok");
  assert.equal(productOfPrices(env, ["price_cloud_month"]), "cloud");
  assert.equal(productOfPrices(env, ["price_cloud_year", "price_cloud_month"]), "cloud");
  assert.equal(productOfPrices(env, ["price_cloud_year", "price_byok"]), null);
  assert.equal(productOfPrices(env, ["nope"]), null);
  assert.equal(productOfPrices(env, []), null);
  assert.equal(productOfPrices({}, ["price_byok"]), null);
  assert.equal(subscriptionProduct(sub("price_cloud_month"), env), "cloud");
  assert.equal(paidSessionProduct(session("price_cloud_year"), env), "cloud");
  assert.equal(paidSessionProduct(null, env), null);
  assert.deepEqual(entitlementsFor("cloud"), ["cloud", "byok"]);
  assert.deepEqual(entitlementsFor("byok"), ["byok"]);
});

const refresh = (body, f, e = env) => handlePay(mkReq("/license/refresh", { method: "POST", body }), e, U("/license/refresh"), f);
const cloudLicence = async (over = {}) => signLicense((await loadKeys(fx.testPrivateKeyPkcs8)).priv, { ...fx.payload, entitlements: ["cloud", "byok"], ...over });

test("POST /license/refresh renews a Cloud licence and keeps [cloud, byok]; a plan switch is picked up from the subscription", async () => {
  const old = await cloudLicence();
  const f = mockFetch(() => ({ body: { ...sub("price_cloud_month"), current_period_end: PERIOD_END + 30 * 86400 } }));
  const res = await refresh(old, f);
  assert.equal(res.status, 200);
  const p = await verifyLicense(await pubKey(), (await res.json()).licence);
  assert.deepEqual(p.entitlements, ["cloud", "byok"]);
  assert.equal(p.expires, PERIOD_END + 30 * 86400 + GRACE_DAYS * 86400);
  assert.equal(p.id, fx.payload.id);
  // downgraded to "Your key": the renewed licence has no cloud any more
  const down = await (await refresh(old, mockFetch(() => ({ body: sub("price_byok") })))).json();
  assert.deepEqual((await verifyLicense(await pubKey(), down.licence)).entitlements, ["byok"]);
  // upgraded from "Your key" to Cloud
  const up = await (await refresh(fx.licence, mockFetch(() => ({ body: sub("price_cloud_year") })))).json();
  assert.deepEqual((await verifyLicense(await pubKey(), up.licence)).entitlements, ["cloud", "byok"]);
});

test("POST /license/refresh: cancelled -> 410, past_due -> 402, another customer or an unknown price -> 400", async () => {
  const old = await cloudLicence();
  assert.equal((await refresh(old, mockFetch(() => ({ body: { ...sub("price_cloud_year"), status: "canceled" } })))).status, 410);
  assert.equal((await refresh(old, mockFetch(() => ({ body: { ...sub("price_cloud_year"), status: "past_due" } })))).status, 402);
  assert.equal((await refresh(old, mockFetch(() => ({ body: { ...sub("price_cloud_year"), customer: "cus_OTHER000000" } })))).status, 400);
  assert.equal((await refresh(old, mockFetch(() => ({ body: sub("price_unknown") })))).status, 400);
  assert.equal((await refresh(old, mockFetch(() => ({ body: sub("price_cloud_year") })), { ...env, STRIPE_PRICE_CLOUD_YEAR: undefined, STRIPE_PRICE_CLOUD_MONTH: undefined })).status, 400);
});

test("billing portal and cancel flow work for a Cloud licence (same customer-based routes)", async () => {
  const old = await cloudLicence();
  const f = mockFetch(() => ({ body: { url: "https://billing.stripe.com/p/session/c" } }));
  const res = await handlePay(mkReq(`/billing/portal?licence=${old}&action=cancel`), { ...env, STRIPE_RETENTION_COUPON: "coupon_half" }, U(`/billing/portal?licence=${old}&action=cancel`), f);
  assert.equal(res.status, 303);
  const sent = new URLSearchParams(f.calls[0].init.body);
  assert.equal(sent.get("customer"), CUS);
  assert.equal(sent.get("flow_data[type]"), "subscription_cancel");
  assert.equal(sent.get("flow_data[subscription_cancel][subscription]"), SUB);
  assert.equal(sent.get("flow_data[subscription_cancel][retention][coupon_offer][coupon]"), "coupon_half");
});

test("end to end: the licence from a Cloud purchase is accepted by /cloud/dictate; one from a BYOK purchase is refused with 403", async () => {
  const issue = async (price) => licenceOf(await (await handlePay(mkReq(`/license/success?session_id=${SID}`), env, U(`/license/success?session_id=${SID}`), mockFetch(() => ({ body: session(price) })))).text());
  const store = new Map();
  const cenv = { GROQ_API_KEY: "gsk_x", LICENSE_SIGNING_KEY: fx.testPrivateKeyPkcs8, CLOUD_KV: { get: async (k) => store.get(k) ?? null, put: async (k, v) => void store.set(k, v) } };
  const groq = async (url) => new Response(JSON.stringify(String(url).endsWith("transcriptions") ? { text: "hello there my friend", language: "English", duration: 1 } : { choices: [{ message: { content: "Hello there, my friend." } }] }));
  const wav = Buffer.alloc(44 + 3200); wav.write("RIFF", 0); wav.write("WAVE", 8); wav.write("fmt ", 12); wav.writeUInt32LE(16, 16); wav.writeUInt16LE(1, 20); wav.writeUInt16LE(1, 22); wav.writeUInt32LE(16000, 24); wav.writeUInt32LE(32000, 28); wav.writeUInt16LE(2, 32); wav.writeUInt16LE(16, 34); wav.write("data", 36); wav.writeUInt32LE(3200, 40);
  const call = async (licence) => {
    const fd = new FormData();
    fd.set("file", new Blob([wav]), "a.wav");
    return handleCloud(new Request(`${base}/cloud/dictate`, { method: "POST", headers: { Authorization: `Bearer ${licence}` }, body: fd }), cenv, U("/cloud/dictate"), groq, 1_780_000_000);
  };
  assert.equal((await call(await issue("price_cloud_month"))).status, 200);
  assert.equal((await call(await issue("price_byok"))).status, 403);
});
