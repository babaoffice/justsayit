#!/usr/bin/env bash
# One-time Stripe setup for "Your key" (US$1 a month, billed yearly = US$12, auto-renewing). NOT run by anyone yet.
# It CREATES LIVE OBJECTS in the Stripe account the key belongs to, so it refuses to run unless you say so:
#
#   CONFIRM_LIVE=yes beta/cf/stripe-setup.sh
#
# What it does (each step prints the id it made):
#   1. Product  "JustSayIt — Your key unlock"
#   2. Price    1200 USD cents, recurring every 1 year   -> Worker secret STRIPE_PRICE_BYOK
#   3. Webhook  <worker>/stripe/webhook for checkout.session.completed, invoice.paid, customer.subscription.deleted
#                                                        -> Worker secret STRIPE_WEBHOOK_SECRET
#   4. Customer portal configuration (cancel at period end, card, invoices) -> optional Worker secret STRIPE_PORTAL_CONFIG
#      (if this step fails the script goes on: save the default portal settings once in the Stripe dashboard instead)
# STRIPE_SECRET_KEY comes from the environment or from ~/.config/justsayit/stripe.env. Secrets (the webhook signing secret)
# are NOT printed: they go to ~/.config/justsayit/stripe-setup-output.env (mode 600), and the next steps read them from there.
# The script refuses a second run (it would make duplicates) unless that file is removed or FORCE=yes.
# DRY_RUN=1 prints the plan and calls nothing.
#
# Variables: WORKER_URL (default https://justsayit-beta.justsayit.workers.dev), STRIPE_ENV_FILE, OUT_FILE.
set -euo pipefail

WORKER_URL="${WORKER_URL:-https://justsayit-beta.justsayit.workers.dev}"
WORKER_URL="${WORKER_URL%/}"
STRIPE_ENV_FILE="${STRIPE_ENV_FILE:-$HOME/.config/justsayit/stripe.env}"
OUT_FILE="${OUT_FILE:-$HOME/.config/justsayit/stripe-setup-output.env}"
EVENTS=(checkout.session.completed invoice.paid customer.subscription.deleted)

if [ "${DRY_RUN:-0}" = 1 ]; then
  echo "DRY RUN: nothing is sent to Stripe. With CONFIRM_LIVE=yes this would create:"
  echo "  product  \"JustSayIt — Your key unlock\""
  echo "  price    1200 usd, recurring yearly (US\$1 a month, billed yearly)"
  echo "  webhook  $WORKER_URL/stripe/webhook  events: ${EVENTS[*]}"
  echo "  portal   a billing-portal configuration (cancel at period end, payment method, invoices)"
  echo "  and write the ids and the webhook secret to $OUT_FILE (mode 600)"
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
R="$(stripe_post products "name=JustSayIt — Your key unlock" "description=Use your own API key or your own server in JustSayIt. US\$1 a month, billed yearly.")"
PRODUCT="$(printf '%s' "$R" | jget id)"; [ -n "$PRODUCT" ] || fail "$R"
echo "  product $PRODUCT"

echo "Creating the yearly price (US\$12 a year)…"
R="$(stripe_post prices "product=$PRODUCT" "currency=usd" "unit_amount=1200" "recurring[interval]=year" "nickname=Your key, US\$1 a month billed yearly")"
PRICE="$(printf '%s' "$R" | jget id)"; [ -n "$PRICE" ] || fail "$R"
echo "  price   $PRICE"

echo "Creating the webhook endpoint…"
EV=(); for e in "${EVENTS[@]}"; do EV+=("enabled_events[]=$e"); done
R="$(stripe_post webhook_endpoints "url=$WORKER_URL/stripe/webhook" "${EV[@]}" "description=JustSayIt licence Worker")"
HOOK="$(printf '%s' "$R" | jget id)"; [ -n "$HOOK" ] || fail "$R"
WHSEC="$(printf '%s' "$R" | jget secret)"
echo "  webhook $HOOK ($WORKER_URL/stripe/webhook)"

echo "Creating the customer portal configuration…"
R="$(stripe_post billing_portal/configurations \
  "business_profile[headline]=Manage your JustSayIt key" \
  "default_return_url=$WORKER_URL/" \
  "features[subscription_cancel][enabled]=true" "features[subscription_cancel][mode]=at_period_end" \
  "features[subscription_cancel][cancellation_reason][enabled]=true" \
  "features[subscription_cancel][cancellation_reason][options][]=too_expensive" \
  "features[subscription_cancel][cancellation_reason][options][]=unused" \
  "features[subscription_cancel][cancellation_reason][options][]=switched_service" \
  "features[subscription_cancel][cancellation_reason][options][]=missing_features" \
  "features[subscription_cancel][cancellation_reason][options][]=other" \
  "features[payment_method_update][enabled]=true" "features[invoice_history][enabled]=true" || true)"
PORTAL="$(printf '%s' "$R" | jget id)"
if [ -n "$PORTAL" ]; then echo "  portal  $PORTAL"; else echo "  portal configuration NOT created ($(printf '%s' "$R" | jget error.message)). Save the default customer portal settings in the Stripe dashboard (Settings > Billing > Customer portal), then continue." >&2; fi

umask 077
mkdir -p "$(dirname "$OUT_FILE")"
{
  echo "# made by beta/cf/stripe-setup.sh on $(date -u +%Y-%m-%dT%H:%M:%SZ). Secrets: keep private, never commit."
  echo "STRIPE_PRODUCT_ID=$PRODUCT"
  echo "STRIPE_PRICE_BYOK=$PRICE"
  echo "STRIPE_WEBHOOK_ID=$HOOK"
  echo "STRIPE_WEBHOOK_SECRET=$WHSEC"
  echo "STRIPE_PORTAL_CONFIG=$PORTAL"
} > "$OUT_FILE"
chmod 600 "$OUT_FILE"

cat <<EOF

Done. Ids are in $OUT_FILE (the webhook signing secret is there too, not shown).

Next, from beta/cf (secrets are read from files, never typed or printed):
  set -a; . ~/.config/justsayit/cloudflare.env; set +a
  ( . ~/.config/justsayit/stripe.env;               printf '%s' "\$STRIPE_SECRET_KEY"     ) | npx wrangler secret put STRIPE_SECRET_KEY
  ( . $OUT_FILE;                                    printf '%s' "\$STRIPE_PRICE_BYOK"     ) | npx wrangler secret put STRIPE_PRICE_BYOK
  ( . $OUT_FILE;                                    printf '%s' "\$STRIPE_WEBHOOK_SECRET" ) | npx wrangler secret put STRIPE_WEBHOOK_SECRET
  tr -d '\\n' < ~/.config/justsayit/license_ed25519 | npx wrangler secret put LICENSE_SIGNING_KEY
  ( . $OUT_FILE;                                    printf '%s' "\$STRIPE_PORTAL_CONFIG"  ) | npx wrangler secret put STRIPE_PORTAL_CONFIG   # only if a portal id was printed above
Then deploy the Worker (see beta/README.md) and test with a Stripe test key first if you can.
EOF
