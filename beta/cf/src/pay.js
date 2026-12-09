// The paid unlocks: public routes, no invite gate (a buyer may not have the invite cookie).
//   "Your key"       US$1 a month, billed yearly = US$12, auto-renewing  -> licence entitlements ["byok"]
//   "JustSayIt Cloud" US$5 a month billed yearly = US$60, or US$8.99 monthly -> ["cloud","byok"] (Cloud includes BYOK)
//   GET  /buy/byok                      -> Stripe Checkout Session (subscription) -> 303 to Stripe's page
//   GET  /buy/cloud?plan=yearly|monthly -> the same for JustSayIt Cloud (default yearly; any other plan is a 400)
//   GET  /license/success?session_id=   -> checks the session is paid, shows the signed licence (valid to period end + grace)
//   POST /license/refresh               -> body = the app's current licence; if the Stripe subscription is still live,
//                                          answers {"licence": "<fresh licence>"}; 402 past_due, 410 canceled
//   GET  /billing/portal?licence=       -> Stripe billing portal (cancel, card, invoices) for that licence's customer
//   POST /stripe/webhook                -> verified, then only logged (checkout.session.completed, invoice.paid,
//                                          customer.subscription.deleted)
// Secrets (never in code or wrangler.jsonc): STRIPE_SECRET_KEY, STRIPE_PRICE_BYOK, STRIPE_PRICE_CLOUD_YEAR,
// STRIPE_PRICE_CLOUD_MONTH, STRIPE_WEBHOOK_SECRET, LICENSE_SIGNING_KEY.
// Optional: STRIPE_PORTAL_CONFIG (a billing-portal configuration id, bpc_...).
import { issueForSession, loadKeys, periodEnd, renew, verifyLicense } from "./license.js";
import { licencePage, noticePage } from "./license-page.js";
import {
  createCheckoutSession, createPortalSession, entitlementsFor, isCustomerId, isLive, isSessionId, isSubscriptionId,
  paidSessionProduct, priceProducts, retrieveSession, retrieveSubscription, subscriptionProduct, verifyWebhook,
} from "./stripe.js";

const headers = (type) => ({ "Content-Type": type, "Cache-Control": "no-store", "Referrer-Policy": "no-referrer", "X-Robots-Tag": "noindex, nofollow" });
const page = (body, status = 200) => new Response(body, { status, headers: headers("text/html; charset=utf-8") });
const json = (obj, status = 200) => new Response(JSON.stringify(obj), { status, headers: headers("application/json") });
const notConfigured = (what) => {
  console.log(JSON.stringify({ event: "pay_not_configured", missing: what }));
  return page(noticePage("Not available yet", "Purchases aren't switched on yet. Please try again later."), 503);
};
const bad = (status, title, text, link) => page(noticePage(title, text, link), status);
const methodNotAllowed = (allow) => new Response("Method not allowed", { status: 405, headers: { Allow: allow } });
const MAX_LICENCE = 4096;

const PAY_PATHS = new Set(["/buy/byok", "/buy/cloud", "/license/success", "/license/refresh", "/billing/portal", "/stripe/webhook"]);
export const isPayPath = (path) => PAY_PATHS.has(path);

const customerOf = (sub) => (typeof sub?.customer === "string" ? sub.customer : sub?.customer?.id);

/** Returns a Response for the pay routes. `fetchFn` is for tests (mocked Stripe). */
export async function handlePay(req, env, url, fetchFn = fetch) {
  const path = url.pathname;

  if (path === "/buy/byok" || path === "/buy/cloud") {
    if (req.method !== "GET" && req.method !== "HEAD") return methodNotAllowed("GET, HEAD");
    const cloud = path === "/buy/cloud";
    let priceId = env.STRIPE_PRICE_BYOK;
    if (cloud) {
      const plan = (url.searchParams.get("plan") || "yearly").toLowerCase();
      if (plan !== "yearly" && plan !== "monthly") return bad(400, "Link not valid", "Choose the yearly or the monthly plan.", { href: "/buy/cloud?plan=yearly", label: "Buy yearly" });
      priceId = plan === "monthly" ? env.STRIPE_PRICE_CLOUD_MONTH : env.STRIPE_PRICE_CLOUD_YEAR;
    }
    if (!env.STRIPE_SECRET_KEY || !priceId) return notConfigured("stripe");
    const next = await createCheckoutSession(env, url.origin, cloud ? "cloud" : "byok", priceId, fetchFn);
    if (!next) return bad(502, "Something went wrong", "We couldn't start the checkout. Please try again in a minute.", { href: url.pathname + url.search, label: "Try again" });
    console.log(JSON.stringify({ event: "checkout_started", product: cloud ? "cloud" : "byok" }));
    return new Response(null, { status: 303, headers: { Location: next, "Cache-Control": "no-store" } });
  }

  if (path === "/license/success") {
    if (req.method !== "GET" && req.method !== "HEAD") return methodNotAllowed("GET, HEAD");
    if (!env.STRIPE_SECRET_KEY || priceProducts(env).size === 0 || !env.LICENSE_SIGNING_KEY) return notConfigured("license");
    const id = url.searchParams.get("session_id") || "";
    if (!isSessionId(id)) return bad(400, "Link not valid", "This licence link is incomplete.", { href: "/", label: "Back to JustSayIt" });
    const got = await retrieveSession(env, id, fetchFn);
    if (got.error === "not_found") return bad(404, "Link not valid", "We couldn't find that purchase.");
    if (got.error) return bad(502, "Something went wrong", "We couldn't check your payment just now. Reload this page in a minute.");
    const product = paidSessionProduct(got.session, env);   // only our own prices, paid, live: another product can never unlock this one
    if (!product) {
      return bad(402, "Payment not completed", "We haven't received this payment yet. If you were charged, reload this page in a minute.", { href: "/", label: "Back to JustSayIt" });
    }
    let licence;
    try {
      licence = await issueForSession((await loadKeys(env.LICENSE_SIGNING_KEY)).priv, got.session, entitlementsFor(product));
    } catch {
      console.log(JSON.stringify({ event: "license_sign_failed" }));
      return bad(500, "Something went wrong", "We couldn't create your licence. Please contact support with your receipt.");
    }
    console.log(JSON.stringify({ event: "license_issued", session: id, product }));
    return page(licencePage(licence, periodEnd(got.session.subscription), product));
  }

  if (path === "/license/refresh") {
    if (req.method !== "POST") return methodNotAllowed("POST");
    if (!env.STRIPE_SECRET_KEY || priceProducts(env).size === 0 || !env.LICENSE_SIGNING_KEY) return json({ error: "not configured" }, 503);
    const text = (await req.text()).slice(0, MAX_LICENCE + 1);
    if (text.length > MAX_LICENCE) return json({ error: "bad licence" }, 400);
    const keys = await loadKeys(env.LICENSE_SIGNING_KEY);
    const old = await verifyLicense(keys.pub, text);
    if (!old || !isSubscriptionId(old.subscription) || !isCustomerId(old.customer)) return json({ error: "bad licence" }, 400);
    const got = await retrieveSubscription(env, old.subscription, fetchFn);
    if (got.error === "not_found") return json({ error: "canceled" }, 410);
    if (got.error) return json({ error: "try later" }, 502);
    const sub = got.subscription;
    const product = subscriptionProduct(sub, env);   // "byok" | "cloud" | null (not one of our prices)
    if (customerOf(sub) !== old.customer || !product) return json({ error: "bad licence" }, 400);
    if (!isLive(sub)) return sub.status === "past_due" ? json({ error: "past_due" }, 402) : json({ error: "canceled" }, 410);
    let licence;
    try {
      licence = await renew(keys.priv, old, sub, entitlementsFor(product));
    } catch {
      return json({ error: "try later" }, 502);
    }
    console.log(JSON.stringify({ event: "license_refreshed", id: old.id }));
    return json({ licence });
  }

  if (path === "/billing/portal") {
    if (req.method !== "GET" && req.method !== "HEAD") return methodNotAllowed("GET, HEAD");
    if (!env.STRIPE_SECRET_KEY || !env.LICENSE_SIGNING_KEY) return notConfigured("portal");
    const text = (url.searchParams.get("licence") || "").slice(0, MAX_LICENCE + 1);
    const old = text.length > MAX_LICENCE ? null : await verifyLicense((await loadKeys(env.LICENSE_SIGNING_KEY)).pub, text);
    if (!old || !isCustomerId(old.customer)) return bad(400, "Link not valid", "We couldn't read that licence. In JustSayIt, open Settings > Licence > Manage.");
    const cancel = url.searchParams.get("action") === "cancel" && typeof old.subscription === "string" && old.subscription.startsWith("sub_");
    const next = await createPortalSession(env, old.customer, `${url.origin}/`, fetchFn, { cancelSubscription: cancel ? old.subscription : null });
    if (!next) return bad(502, "Something went wrong", "We couldn't open the billing page. Please try again in a minute.");
    console.log(JSON.stringify({ event: cancel ? "cancel_opened" : "portal_opened", id: old.id }));
    return new Response(null, { status: 303, headers: { Location: next, "Cache-Control": "no-store", "Referrer-Policy": "no-referrer" } });
  }

  if (path === "/stripe/webhook") {
    if (req.method !== "POST") return methodNotAllowed("POST");
    if (!env.STRIPE_WEBHOOK_SECRET) return json({ error: "not configured" }, 503);
    const raw = await req.text();
    if (!(await verifyWebhook(raw, req.headers.get("Stripe-Signature") || "", env.STRIPE_WEBHOOK_SECRET))) {
      console.log(JSON.stringify({ event: "webhook_bad_signature" }));
      return json({ error: "bad signature" }, 400);
    }
    let evt = null;
    try { evt = JSON.parse(raw); } catch { /* signed but not JSON: ignore */ }
    const o = evt?.data?.object || {};
    // For now only logged: ids and amounts, no email, no card data.
    if (evt?.type === "checkout.session.completed") {
      console.log(JSON.stringify({ event: evt.type, session: o.id, payment_status: o.payment_status, amount_total: o.amount_total, currency: o.currency, livemode: evt.livemode }));
    } else if (evt?.type === "invoice.paid") {
      console.log(JSON.stringify({ event: evt.type, invoice: o.id, subscription: o.subscription ?? o.parent?.subscription_details?.subscription, amount_paid: o.amount_paid, currency: o.currency, livemode: evt.livemode }));
    } else if (evt?.type === "customer.subscription.deleted") {
      console.log(JSON.stringify({ event: evt.type, subscription: o.id, status: o.status, livemode: evt.livemode }));
    }
    return json({ received: true });
  }

  return null;
}
