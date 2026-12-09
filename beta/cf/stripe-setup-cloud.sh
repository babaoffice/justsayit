#!/usr/bin/env bash
# One-time Stripe setup for JustSayIt Cloud (US$5 a month billed yearly = US$60 a year, or US$8.99 monthly). NOT run by anyone yet.
# It CREATES LIVE OBJECTS in the Stripe account the key belongs to, so it refuses to run unless you say so:
#
#   CONFIRM_LIVE=yes beta/cf/stripe-setup-cloud.sh
#
# What it does (each step prints the id it made):
#   1. Product  "JustSayIt Cloud"
#   2. Price    6000 USD cents, recurring every 1 year   -> Worker secret STRIPE_PRICE_CLOUD_YEAR
#   3. Price    899 USD cents, recurring every 1 month   -> Worker secret STRIPE_PRICE_CLOUD_MONTH
# It does NOT make a webhook or a customer-portal configuration: stripe-setup.sh already made them, and both work for every
# subscription in the account (run stripe-setup.sh first if it has not been run). Cancelling and the 50%-off save offer
# (STRIPE_RETENTION_COUPON) go through the same portal flow for Cloud subscribers.
# STRIPE_SECRET_KEY comes from the environment or from ~/.config/justsayit/stripe.env. The ids go to
# ~/.config/justsayit/stripe-setup-cloud-output.env (mode 600). The script refuses a second run (it would make duplicates)
# unless that file is removed or FORCE=yes. DRY_RUN=1 prints the plan and calls nothing.
#
# Variables: STRIPE_ENV_FILE, OUT_FILE.
set -euo pipefail

STRIPE_ENV_FILE="${STRIPE_ENV_FILE:-$HOME/.config/justsayit/stripe.env}"
OUT_FILE="${OUT_FILE:-$HOME/.config/justsayit/stripe-setup-cloud-output.env}"

if [ "${DRY_RUN:-0}" = 1 ]; then
  echo "DRY RUN: nothing is sent to Stripe. With CONFIRM_LIVE=yes this would create:"
  echo "  product  \"JustSayIt Cloud\""
  echo "  price    6000 usd, recurring yearly  (US\$5 a month, billed yearly)  -> STRIPE_PRICE_CLOUD_YEAR"
  echo "  price    899 usd, recurring monthly  (US\$8.99 a month)              -> STRIPE_PRICE_CLOUD_MONTH"
  echo "  and write the ids to $OUT_FILE (mode 600)"
  exit 0
fi

[ "${CONFIRM_LIVE:-}" = "yes" ] || { echo "Refusing to run: this creates objects in a LIVE Stripe account. Run again with CONFIRM_LIVE=yes (DRY_RUN=1 shows the plan)." >&2; exit 1; }
if [ -z "${STRIPE_SECRET_KEY:-}" ] && [ -r "$STRIPE_ENV_FILE" ]; then
  # shellcheck disable=SC1090
  set -a; . "$STRIPE_ENV_FILE"; set +a
fi
case "${STRIPE_SECRET_KEY:-}" in sk_*|rk_*) ;; *) echo "STRIPE_SECRET_KEY is missing or not a secret key (sk_... / rk_...). Put it in $STRIPE_ENV_FILE." >&2; exit 1 ;; esac
if [ -e "$OUT_FILE" ] && [ "${FORCE:-}" != "yes" ]; then
  echo "$OUT_FILE already exists: setup was run before. Not making duplicates (FORCE=yes to run again)." >&2; exit 1
fi
command -v curl >/dev/null && command -v python3 >/dev/null || { echo "needs curl and python3" >&2; exit 1; }

# POST to Stripe with the key in a header (not on the command line): args are "key=value" form fields. Prints the JSON.
stripe_post() {
  local path="$1"; shift
  local args=()
  for kv in "$@"; do args+=(--data-urlencode "$kv"); done
  curl -sS -X POST "https://api.stripe.com/v1/$path" -K <(printf 'header = "Authorization: Bearer %s"\n' "$STRIPE_SECRET_KEY") "${args[@]}"
}
# field NAME from a JSON string on stdin; prints nothing when missing
jget() { python3 -c 'import json,sys
d=json.load(sys.stdin)
v=d
for k in sys.argv[1].split("."):
    v=v.get(k) if isinstance(v,dict) else None
print(v if v is not None else "")' "$1"; }
fail() { echo "Stripe said: $(printf '%s' "$1" | jget error.message)" >&2; exit 1; }

echo "Creating the product…"
R="$(stripe_post products "name=JustSayIt Cloud" "description=Speech recognition and tidy-up on our server: no API key needed. US\$5 a month billed yearly, or US\$8.99 monthly." "metadata[product]=cloud")"
PRODUCT="$(printf '%s' "$R" | jget id)"; [ -n "$PRODUCT" ] || fail "$R"
echo "  product $PRODUCT"

echo "Creating the yearly price (US\$60 a year)…"
R="$(stripe_post prices "product=$PRODUCT" "currency=usd" "unit_amount=6000" "recurring[interval]=year" "nickname=Cloud, US\$5 a month billed yearly" "metadata[product]=cloud")"
YEAR="$(printf '%s' "$R" | jget id)"; [ -n "$YEAR" ] || fail "$R"
echo "  price   $YEAR (yearly)"

echo "Creating the monthly price (US\$8.99 a month)…"
R="$(stripe_post prices "product=$PRODUCT" "currency=usd" "unit_amount=899" "recurring[interval]=month" "nickname=Cloud, US\$8.99 a month" "metadata[product]=cloud")"
MONTH="$(printf '%s' "$R" | jget id)"; [ -n "$MONTH" ] || { echo "The yearly price $YEAR was made; the monthly one failed (put it in $OUT_FILE by hand after fixing)." >&2; fail "$R"; }
echo "  price   $MONTH (monthly)"

umask 077
mkdir -p "$(dirname "$OUT_FILE")"
{
  echo "# made by beta/cf/stripe-setup-cloud.sh on $(date -u +%Y-%m-%dT%H:%M:%SZ). Keep private, never commit."
  echo "STRIPE_CLOUD_PRODUCT_ID=$PRODUCT"
  echo "STRIPE_PRICE_CLOUD_YEAR=$YEAR"
  echo "STRIPE_PRICE_CLOUD_MONTH=$MONTH"
} > "$OUT_FILE"
chmod 600 "$OUT_FILE"

cat <<EOF

Done. Ids are in $OUT_FILE.

Next, from beta/cf (read from the file, never typed or printed):
  set -a; . ~/.config/justsayit/cloudflare.env; set +a
  ( . $OUT_FILE; printf '%s' "\$STRIPE_PRICE_CLOUD_YEAR"  ) | npx wrangler secret put STRIPE_PRICE_CLOUD_YEAR
  ( . $OUT_FILE; printf '%s' "\$STRIPE_PRICE_CLOUD_MONTH" ) | npx wrangler secret put STRIPE_PRICE_CLOUD_MONTH
Then deploy the Worker (see beta/README.md, "JustSayIt Cloud: go live").
EOF
