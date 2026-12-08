#!/usr/bin/env bash
# Creates the self-signed code-signing identity "JustSayIt Local Signing" in the LOGIN keychain, only if there is none
# yet (10 years, codeSigning extended key usage, made with the system openssl and imported with `security import`).
#
# Why: an ad-hoc signature changes with every build, so macOS forgets the Microphone / Accessibility / Input Monitoring
# permissions after each update. Every build signed with this identity has the same designated requirement
# ("bundle ID and this certificate"), so the permissions survive in-app updates. build-app.sh uses the identity by itself
# when it exists and falls back to ad hoc when it does not.
#
#   tools/make-local-cert.sh                                   # once, on the Mac that builds releases
#   KEYCHAIN=/path/to/other.keychain-db tools/make-local-cert.sh   # somewhere else (tests)
#
# Nothing here opens a password or trust dialog: the certificate is NOT added to the trust settings (it does not need
# to be: signing and the designated requirement do not depend on trust), and the key is imported with codesign on its
# access list. At the end the script signs a throw-away file with the identity as a check; if macOS did ask for the
# keychain password there, the check times out and the script tells you what to click ("Always Allow").
# This does NOT replace a Developer ID: other Macs still show the Gatekeeper warning on first install (docs/release-signing.md).
# BACK UP the key: it is the app's identity. Lose it and testers have to grant the permissions once more.
set -euo pipefail
NAME="JustSayIt Local Signing"
KC="${KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
OPENSSL=/usr/bin/openssl   # LibreSSL: its PKCS#12 output is what `security import` reads (Homebrew's OpenSSL 3 needs -legacy)

# Signs a copy of a tiny system binary with the identity; gives up after 25 s (= a dialog is waiting for a click).
check_signing() {
  local d; d="$(mktemp -d "${TMPDIR:-/tmp}/jsi-signcheck.XXXXXX")"
  cp /usr/bin/true "$d/probe"
  if /usr/bin/perl -e 'alarm 25; exec @ARGV' /usr/bin/codesign --force --sign "$NAME" --keychain "$KC" --timestamp=none "$d/probe" >/dev/null 2>"$d/err"; then
    rm -rf "$d"; return 0
  fi
  echo "codesign could not use \"$NAME\" without help:" >&2; sed 's/^/  /' "$d/err" >&2
  echo "If a dialog asked to let codesign use the key: click \"Always Allow\" (it asks for your login password once)." >&2
  rm -rf "$d"; return 1
}

if security find-certificate -c "$NAME" "$KC" >/dev/null 2>&1; then
  echo "\"$NAME\" is already in $KC"
  check_signing && echo "codesign can use it without a prompt"
  exit 0
fi
TMP="$(mktemp -d "${TMPDIR:-/tmp}/jsi-cert.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
umask 077
cat > "$TMP/openssl.cnf" <<CNF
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
CNF
PASS="$("$OPENSSL" rand -hex 16)"
"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -days 3650 -config "$TMP/openssl.cnf" 2>/dev/null
"$OPENSSL" pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -out "$TMP/id.p12" -passout "pass:$PASS" 2>/dev/null
security import "$TMP/id.p12" -k "$KC" -P "$PASS" -T /usr/bin/codesign >/dev/null
echo "Created \"$NAME\" in $KC"
check_signing && echo "codesign can use it without a prompt"
echo "Next: tools/build-app.sh (it uses the identity by itself). Grant Microphone, Accessibility and Input Monitoring once more after the first build signed with it."
