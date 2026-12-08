#!/usr/bin/env bash
# Makes the local code-signing certificate "JustSayIt Local Signing" (self-signed, 10 years, only for this Mac) and
# puts it in your login keychain. build-app.sh then signs with it automatically. Why: an ad-hoc app either asks for
# Microphone / Accessibility / Input Monitoring again after every rebuild, or (the old workaround) lets any ad-hoc
# program with the same bundle ID inherit them. A certificate gives a stable identity that only you can sign as.
# It does NOT replace a Developer ID: other Macs still show the Gatekeeper warning. See docs/release-signing.md.
#
#   tools/make-local-cert.sh              # once
#   KEYCHAIN=/path/to/other.keychain-db tools/make-local-cert.sh   # elsewhere (tests)
#
# The first time codesign uses the key, macOS may ask to allow access to the keychain: choose Always Allow.
# The private key never leaves the keychain after import; the temporary files below are deleted at the end.
set -euo pipefail
NAME="JustSayIt Local Signing"
KC="${KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
if security find-certificate -c "$NAME" "$KC" >/dev/null 2>&1; then
  echo "\"$NAME\" is already in $KC"; exit 0
fi
TMP="$(mktemp -d "${TMPDIR:-/tmp}/jsi-cert.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
umask 077
cat > "$TMP/openssl.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
PASS="$(openssl rand -hex 16)"
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -days 3650 -config "$TMP/openssl.cnf" 2>/dev/null
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -out "$TMP/id.p12" -passout "pass:$PASS" 2>/dev/null
security import "$TMP/id.p12" -k "$KC" -P "$PASS" -T /usr/bin/codesign >/dev/null
echo "Created \"$NAME\" in $KC"
echo "Next: tools/build-app.sh (it uses the certificate by itself). Grant Microphone, Accessibility and Input Monitoring once more afterwards."
