import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { generateKeyPairSync } from "node:crypto";
import { GRACE_DAYS, importPublicKey, importSigningKey, issueForSession, licenseIdFor, loadKeys, periodEnd, renew, signLicense, verifyLicense } from "../src/license.js";

const fx = JSON.parse(readFileSync(new URL("./fixtures/licence-fixture.json", import.meta.url), "utf8"));

test("signing the fixture payload reproduces the committed licence byte for byte (the Swift test verifies that same text)", async () => {
  const licence = await signLicense(await importSigningKey(fx.testPrivateKeyPkcs8), fx.payload);
  assert.equal(licence, fx.licence);
});

test("round trip: a signed licence verifies and returns its payload", async () => {
  const pub = await importPublicKey(fx.testPublicKey);
  const p = await verifyLicense(pub, fx.licence);
  assert.deepEqual(p, { v: 1, ...fx.payload });
  assert.ok(fx.licence.length < 400, "short enough to paste");
});

test("whitespace from pasting is ignored", async () => {
  const pub = await importPublicKey(fx.testPublicKey);
  const wrapped = fx.licence.replace(/(.{60})/g, "$1\n  ");
  assert.ok(await verifyLicense(pub, wrapped));
});

test("tampered payload is rejected", async () => {
  const pub = await importPublicKey(fx.testPublicKey);
  const [payload, sig] = fx.licence.split(".");
  const evil = Buffer.from(JSON.stringify({ ...JSON.parse(Buffer.from(payload, "base64url")), entitlements: ["byok", "cloud"] })).toString("base64url");
  assert.equal(await verifyLicense(pub, `${evil}.${sig}`), null);
});

test("wrong key is rejected", async () => {
  const other = generateKeyPairSync("ed25519").publicKey.export({ type: "spki", format: "der" });
  const wrong = await importPublicKey(other.subarray(other.length - 32).toString("base64"));
  assert.equal(await verifyLicense(wrong, fx.licence), null);
});

test("garbage is rejected without throwing", async () => {
  const pub = await importPublicKey(fx.testPublicKey);
  for (const g of ["", "abc", "a.b", "a.b.c", "....", "%%%.%%%", "eyJ2IjoxfQ.", ".sig", "eyJ2IjoxfQ.AAAA"]) assert.equal(await verifyLicense(pub, g), null, g);
});

const sub = { id: "sub_TEST0123456789", customer: "cus_TEST0123456789", status: "active", current_period_end: 1801536000 - 14 * 86400 };
const session = { id: "cs_test_abcdefghij1234567890", created: 1770000123, customer: "cus_TEST0123456789", customer_details: { email: "a@b.co" }, subscription: sub };

test("issueForSession: expires = period end + 14 days, carries customer and subscription, is idempotent", async () => {
  const key = await importSigningKey(fx.testPrivateKeyPkcs8);
  const a = await issueForSession(key, session);
  const b = await issueForSession(key, { ...session });
  assert.equal(a, b);
  const p = await verifyLicense(await importPublicKey(fx.testPublicKey), a);
  assert.equal(p.id, await licenseIdFor(session.id));
  assert.match(p.id, /^lic_[0-9a-f]{12}$/);
  assert.deepEqual(p.entitlements, ["byok"]);
  assert.equal(p.issued, 1770000123);
  assert.equal(p.expires, sub.current_period_end + GRACE_DAYS * 86400);
  assert.equal(p.customer, "cus_TEST0123456789");
  assert.equal(p.subscription, "sub_TEST0123456789");
  assert.equal(p.checkout, session.id);
  assert.equal(p.email, "a@b.co");
});

test("period end is also read from the subscription item (newer Stripe API versions)", async () => {
  assert.equal(periodEnd({ items: { data: [{ current_period_end: 42 }] } }), 42);
  const key = await importSigningKey(fx.testPrivateKeyPkcs8);
  const s2 = { ...session, subscription: { id: "sub_x1x1x1x1", items: { data: [{ current_period_end: 5000 }] } } };
  const p = await verifyLicense(await importPublicKey(fx.testPublicKey), await issueForSession(key, s2));
  assert.equal(p.expires, 5000 + GRACE_DAYS * 86400);
});

test("a session without an expanded subscription cannot be issued", async () => {
  const key = await importSigningKey(fx.testPrivateKeyPkcs8);
  await assert.rejects(issueForSession(key, { ...session, subscription: "sub_TEST0123456789" }));
});

test("renew keeps id, issued, customer and subscription, and moves expires", async () => {
  const key = await importSigningKey(fx.testPrivateKeyPkcs8);
  const pub = await importPublicKey(fx.testPublicKey);
  const old = await verifyLicense(pub, fx.licence);
  const fresh = await verifyLicense(pub, await renew(key, old, { ...sub, current_period_end: 2_000_000_000 }));
  assert.equal(fresh.id, old.id);
  assert.equal(fresh.issued, old.issued);
  assert.equal(fresh.subscription, old.subscription);
  assert.equal(fresh.customer, old.customer);
  assert.equal(fresh.expires, 2_000_000_000 + GRACE_DAYS * 86400);
});

test("loadKeys derives the public key from the signing secret", async () => {
  const { priv, pub } = await loadKeys(fx.testPrivateKeyPkcs8);
  assert.ok(await verifyLicense(pub, await signLicense(priv, { id: "x", entitlements: ["byok"], issued: 1 })));
  assert.ok(await verifyLicense(pub, fx.licence), "same key as the fixture's public key");
});

test("no email on the session: the payload has no email key", async () => {
  const key = await importSigningKey(fx.testPrivateKeyPkcs8);
  const licence = await issueForSession(key, { ...session, customer_details: undefined });
  const p = await verifyLicense(await importPublicKey(fx.testPublicKey), licence);
  assert.ok(!("email" in p));
});
