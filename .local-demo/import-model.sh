#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
source .env.runtime
umask 077
cookies=$(mktemp)
trap 'rm -f "$cookies"' EXIT

printf '{"email":"%s","password":"%s"}' "$AUTO_ONTOLOGY_ADMIN_EMAIL" "$AUTO_ONTOLOGY_ADMIN_PASSWORD" |
  curl -fsS -c "$cookies" -H "Origin: $APP_URL" -H 'Content-Type: application/json' \
    --data-binary @- "$APP_URL/api/auth/sign-in/email" >/dev/null

curl --fail-with-body -sS -b "$cookies" -H "Origin: $APP_URL" \
  -F 'file=@orders-customers.ossie.yaml' \
  "$APP_URL/api/model/import?replace=false&embed=${1:-false}"
printf '\n'
