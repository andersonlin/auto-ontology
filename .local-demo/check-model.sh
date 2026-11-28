#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
source .env.runtime
umask 077
cookies=$(mktemp)
response=$(mktemp)
trap 'rm -f "$cookies" "$response"' EXIT

printf '{"email":"%s","password":"%s"}' "$AUTO_ONTOLOGY_ADMIN_EMAIL" "$AUTO_ONTOLOGY_ADMIN_PASSWORD" |
  curl -fsS -c "$cookies" -H "Origin: $APP_URL" -H 'Content-Type: application/json' \
    --data-binary @- "$APP_URL/api/auth/sign-in/email" >/dev/null

curl -fsS -b "$cookies" "$APP_URL/api/health"
printf '\n'
request='{"question":"Using the ao_orders_demo orders and customers model, return a SQL query and actual rows for order count and total sales in USD per customer region. Only include regions with orders, count each order once, sum order_amount without deduplicating equal amounts, and use the output columns region, order_count, total_sales. Include all orders and sort by region."}'
if [[ "${1:-}" == "trino" ]]; then
  request='{"target_db":"federated_sales","question":"Use the Trino view federated_sales.default.orders_with_customer_region and execute SQL to return order count and total sales in USD per customer region. Use columns region, order_count, total_sales. Count every order, sum all order amounts without deduplicating equal values, and sort by region."}'
fi
curl --fail-with-body -sS -N --max-time 300 -b "$cookies" \
  -H "Origin: $APP_URL" -H 'Content-Type: application/json' \
  --data "$request" \
  "$APP_URL/api/chat/completions" > "$response"
python3 - "$response" "${1:-}" <<'PY'
import json
import sys
from decimal import Decimal
from pathlib import Path

events = [
    json.loads(line[6:])
    for line in Path(sys.argv[1]).read_text().splitlines()
    if line.startswith("data: ") and line[6:] != "[DONE]"
]
for event in events:
    if event.get("type") == "error":
        raise SystemExit(event.get("message", "Auto-Ontology query failed"))

answers = [event["answer"] for event in events if event.get("type") == "result"]
if not answers:
    raise SystemExit("No result event from Auto-Ontology")
answer = answers[-1]
sql = answer.get("sql_code")
rows = answer.get("sql_response_from_db") or answer.get("result") or []
if len(rows) == 1 and isinstance(rows[0], str):
    rows = json.loads(rows[0])
print(sql or "No SQL returned")
print(json.dumps(rows, ensure_ascii=False, indent=2))
if not sql:
    raise SystemExit("The application did not execute SQL")
if sys.argv[2] == "trino" and "orders_with_customer_region" not in sql.lower():
    raise SystemExit("The SQL did not use the Trino federated view")
actual = {
    row["region"]: (int(row["order_count"]), Decimal(str(row["total_sales"])))
    for row in rows
}
expected = {
    "Central": (2, Decimal("90.00")),
    "East": (3, Decimal("250.00")),
    "West": (2, Decimal("200.00")),
}
if actual != expected or len(rows) != len(expected):
    raise SystemExit("The returned rows differ from the PolarDB SQL baseline")
print("Auto-Ontology results match all three PolarDB baseline rows.")
PY
