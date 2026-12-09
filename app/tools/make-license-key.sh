#!/usr/bin/env bash
# One-time: make the Ed25519 key pair that signs JustSayIt licences (NOT the Sparkle update key).
#   private key -> ~/.config/justsayit/license_ed25519   (mode 600, base64 of the PKCS#8 DER; never committed, never printed)
#                  this exact text is the Worker secret LICENSE_SIGNING_KEY (see beta/README.md)
#   public key  -> app/tools/license-public-key.txt      (base64 of the raw 32 bytes; committed and embedded in the app,
#                  see Packages/JSICore/Sources/JSICore/LicenseKey.swift)
# Refuses to overwrite an existing private key: replacing it makes every licence already sold stop verifying.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
PRIV="${JSI_LICENSE_KEY_FILE:-$HOME/.config/justsayit/license_ed25519}"
[ ! -e "$PRIV" ] || { echo "$PRIV already exists: not overwriting (that would invalidate every licence sold)" >&2; exit 1; }
mkdir -p "$(dirname "$PRIV")"
umask 077
PRIV="$PRIV" PUB="tools/license-public-key.txt" node --input-type=module -e '
import { generateKeyPairSync } from "node:crypto";
import { writeFileSync } from "node:fs";
const { publicKey, privateKey } = generateKeyPairSync("ed25519");
writeFileSync(process.env.PRIV, privateKey.export({ type: "pkcs8", format: "der" }).toString("base64") + "\n", { mode: 0o600 });
const spki = publicKey.export({ type: "spki", format: "der" });
writeFileSync(process.env.PUB, spki.subarray(spki.length - 32).toString("base64") + "\n");
'
chmod 600 "$PRIV"
echo "private key written to $PRIV (not shown); public key in app/tools/license-public-key.txt"
