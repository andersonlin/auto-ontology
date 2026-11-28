#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
source ../.env.runtime
umask 077
cookies=$(mktemp)
response=$(mktemp)
baseline=$(mktemp)
trap 'rm -f "$cookies" "$response" "$baseline"' EXIT

docker exec -i shared-polardb-for-postgres-18 sh -lc \
  'exec psql -X -qAt -v ON_ERROR_STOP=1 -U "${POSTGRES_USER:-postgres}" -d ao_orders_demo' \
  > "$baseline" <<'SQL'
BEGIN READ ONLY;
SET LOCAL ROLE ao_demo_reader;
SELECT json_agg(regions ORDER BY region)
FROM (
  SELECT c.region, count(*) AS order_count, sum(o.order_amount) AS total_sales
  FROM ao_join_bench.orders o
  JOIN ao_join_bench.customers c ON c.customer_id = o.customer_id
  GROUP BY c.region
) regions;
ROLLBACK;
SQL

printf '{"email":"%s","password":"%s"}' "$AUTO_ONTOLOGY_ADMIN_EMAIL" "$AUTO_ONTOLOGY_ADMIN_PASSWORD" |
  curl -fsS -c "$cookies" -H "Origin: $APP_URL" -H 'Content-Type: application/json' \
    --data-binary @- "$APP_URL/api/auth/sign-in/email" >/dev/null
curl -fsS -b "$cookies" "$APP_URL/api/health"
printf '\n'
request='{"target_db":"federated_sales","question":"For the million-order benchmark, how many orders and how much total sales did each customer region have? Use only the Trino view federated_sales.default.benchmark_orders_by_customer_region. It has one row per customer with the customer-level order_count and total_sales. Sum both measures by region. Execute SQL and return all regions ordered by region, with the columns region, order_count, total_sales."}'
if [[ "${1:-}" == semantic ]]; then
  request='{"question":"在百万订单基准数据中，各客户地区的订单数和销售额分别是多少？请按地区顺序列出全部地区。"}'
elif [[ "${1:-}" == semantic-scoped ]]; then
  request='{"target_db":"federated_sales","question":"For the million-order benchmark, what are the order count and total sales for each customer region? Return every region in alphabetical order."}'
elif [[ "${1:-}" == semantic-en ]]; then
  request='{"question":"For the million-order benchmark, what are the order count and total sales for each customer region? Return every region in alphabetical order."}'
fi
curl --fail-with-body -sS -N --max-time 300 -b "$cookies" \
  -H "Origin: $APP_URL" -H 'Content-Type: application/json' \
  --data "$request" \
  "$APP_URL/api/chat/completions" > "$response"

python3 - "$baseline" "$response" "${2:-}" <<'PY'
import json
import re
import sys
from decimal import Decimal
from pathlib import Path

baseline = json.loads(Path(sys.argv[1]).read_text(), parse_float=Decimal)
events = [
    json.loads(line[6:], parse_float=Decimal)
    for line in Path(sys.argv[2]).read_text().splitlines()
    if line.startswith("data: ") and line[6:] != "[DONE]"
]
errors = [event for event in events if event.get("type") == "error"]
if errors:
    raise SystemExit(errors[-1].get("message", "Chat failed"))
answers = [event["answer"] for event in events if event.get("type") == "result"]
if not answers:
    raise SystemExit("Chat did not return a result")
answer = answers[-1]
sql = answer.get("sql_code") or ""
print(sql)
normalized = sql.lower().replace('"', '')
from_views = re.findall(r"\b(?:from|join)\s+([\w.]+)", normalized)
if from_views != ["federated_sales.default.benchmark_orders_by_customer_region"]:
    raise SystemExit(f"Unexpected SQL sources: {from_views}")
for measure in ("order_count", "total_sales"):
    if not re.search(rf"\bsum\s*\(\s*(?:\w+\.)?{measure}\s*\)", normalized):
        raise SystemExit(f"SQL did not sum {measure}")

rows = answer.get("sql_response_from_db") or answer.get("result") or []
if len(rows) == 1 and isinstance(rows[0], str):
    rows = json.loads(rows[0], parse_float=Decimal)

def comparable(data):
    return [(r["region"], int(r["order_count"]), Decimal(str(r["total_sales"]))) for r in data]

expected = comparable(baseline)
actual = comparable(rows)
if len(expected) != 20 or actual != expected:
    mismatches = [(a, b) for a, b in zip(expected, actual) if a != b]
    raise SystemExit(f"Row comparison failed: baseline={len(expected)}, chat={len(actual)}, differences={mismatches}")
print("\nregion,order_count,total_sales")
for region, orders, amount in actual:
    print(f"{region},{orders},{amount:.2f}")
print(f"TOTAL,{sum(r[1] for r in actual)},{sum(r[2] for r in actual):.2f}")
if sys.argv[3]:
    Path(sys.argv[3]).write_text(sql)
print("PASS: All 20 Chat rows match the independent PolarDB baseline.")
PY
