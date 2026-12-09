// Issues a free (complimentary) licence, signed with ~/.config/justsayit/license_ed25519. Prints only the licence text.
//   node tools/issue-comp.mjs <name-or-note> [years=10] [byok|cloud]   (cloud = JustSayIt Cloud + Your key)
// No customer/subscription: it never renews and Manage/Cancel stay hidden. Keep a note of who got one.
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { importSigningKey, signLicense } from "../src/license.js";
const [note = "comp", years = "10", plan = "byok"] = process.argv.slice(2);
const key = await importSigningKey(readFileSync(`${homedir()}/.config/justsayit/license_ed25519`, "utf8").replace(/\s+/g, ""));
const now = Math.floor(Date.now() / 1000);
const id = `comp-${note.toLowerCase().replace(/[^a-z0-9]+/g, "-").slice(0, 24)}-${now.toString(36)}`;
console.log(await signLicense(key, { id, entitlements: plan === "cloud" ? ["cloud", "byok"] : ["byok"], issued: now, expires: now + Number(years) * 365 * 86400 }));
