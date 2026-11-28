#!/usr/bin/env bash
set -euo pipefail

benchmark_dir=$(cd "$(dirname "$0")" && pwd)
cd "$benchmark_dir/../.."
compose=(
  docker-compose --env-file .local-demo/.env.runtime -p ao-orders-demo
  -f docker-compose.yml -f .local-demo/compose.yaml
)
metrics_url=http://localhost:3382/metrics
gateway_db=ao-orders-demo-trino-gateway-db-1
lock="$benchmark_dir/.gateway-failover.lock"

if ! mkdir "$lock"; then
  echo "Could not acquire the failover test lock: $lock" >&2
  exit 1
fi

gateway_sql() {
  docker exec -i "$gateway_db"     psql -X -qAt -v ON_ERROR_STOP=1 -U gateway -d gateway "$@"
}

gateway_status() {
  local metrics=$1 backend=$2 status=$3
  rg -q "^io_.*trino_${backend}_TrinoStatus${status} 1\\.0$" <<< "$metrics"
}

container_healthy() {
  local container=$1
  [[ $(docker inspect "$container" --format '{{.State.Status}}/{{.State.Health.Status}}') == running/healthy ]]
}

wait_both_healthy() {
  local attempt metrics
  for ((attempt = 0; attempt < 75; attempt++)); do
    if metrics=$(curl -fsS --max-time 4 "$metrics_url" 2>/dev/null) &&
      container_healthy ao-orders-trino &&
      container_healthy ao-orders-trino-b &&
      gateway_status "$metrics" a Healthy &&
      gateway_status "$metrics" b Healthy; then
      return 0
    fi
    sleep 2
  done
  echo 'Both Trino clusters did not become healthy in Docker and Gateway.' >&2
  return 1
}

finish() {
  local status=$1
  trap - EXIT
  trap '' INT TERM
  if "${compose[@]}" start trino trino-b && wait_both_healthy; then
    echo 'RESTORED: Trino A and B are healthy in Docker and Gateway.'
  else
    echo 'RESTORE FAILED: inspect both Trino services before rerunning.' >&2
    status=1
  fi
  rm -f "$lock/chat.sql"
  rmdir "$lock"
  exit "$status"
}
trap 'finish "$?"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

wait_for_failover() {
  local stopped=$1 surviving=$2 attempt metrics
  for ((attempt = 0; attempt < 30; attempt++)); do
    if metrics=$(curl -fsS --max-time 4 "$metrics_url" 2>/dev/null) &&
      gateway_status "$metrics" "$stopped" Unhealthy &&
      gateway_status "$metrics" "$surviving" Healthy; then
      return 0
    fi
    sleep 2
  done
  echo "Gateway did not mark Trino $stopped unhealthy and Trino $surviving healthy." >&2
  return 1
}

check_failover() {
  local service=$1 stopped_container=$2 stopped=$3 surviving=$4 backend_url=$5
  local started finished audit
  echo "TEST: Stop Trino $stopped and route the unscoped Chat to Trino $surviving."
  "${compose[@]}" stop --timeout 20 "$service"
  [[ $(docker inspect "$stopped_container" --format '{{.State.Status}}') == exited ]]
  wait_for_failover "$stopped" "$surviving"

  started=$(gateway_sql <<'SQL'
SELECT floor(extract(epoch FROM clock_timestamp()) * 1000)::bigint;
SQL
)
  bash "$benchmark_dir/chat-pushdown.sh" semantic-en "$lock/chat.sql"
  finished=$(gateway_sql <<'SQL'
SELECT floor(extract(epoch FROM clock_timestamp()) * 1000)::bigint;
SQL
)
  audit=$(gateway_sql -v start_ms="$started" -v end_ms="$finished" \
    -v backend="$backend_url" -v chat_sql="$(cat "$lock/chat.sql")" <<'SQL'
WITH matched AS (
  SELECT query_id, backend_url, created
  FROM query_history
  WHERE source = 'auto-ontology'
    AND created BETWEEN :'start_ms'::bigint AND :'end_ms'::bigint
    AND btrim(regexp_replace(query_text, '\s+', ' ', 'g'), ' ;')
      = btrim(regexp_replace(:'chat_sql', '\s+', ' ', 'g'), ' ;')
)
SELECT query_id || ' via ' || backend_url
FROM matched
WHERE backend_url = :'backend'
  AND NOT EXISTS (SELECT 1 FROM matched WHERE backend_url IS DISTINCT FROM :'backend')
ORDER BY created DESC
LIMIT 1;
SQL
)
  if [[ -z "$audit" ]]; then
    echo "No matching Gateway audit entry for $backend_url during this Chat." >&2
    return 1
  fi
  [[ $(docker inspect "$stopped_container" --format '{{.State.Status}}') == exited ]]
  echo "PASS: $audit"
}

"${compose[@]}" start trino trino-b
wait_both_healthy
check_failover trino ao-orders-trino a b http://trino-b:8080
"${compose[@]}" start trino
wait_both_healthy
check_failover trino-b ao-orders-trino-b b a http://trino:8080
echo 'PASS: Both failover directions verified.'
