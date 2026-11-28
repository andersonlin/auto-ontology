#!/bin/sh
set -eu

ready=/tmp/ao-federated-view-ready
rm -f "$ready"
/usr/lib/trino/bin/launcher run --etc-dir /etc/trino &
server_pid=$!

cleanup() {
  kill -TERM "$server_pid" 2>/dev/null || true
  wait "$server_pid" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

attempt=0
until /usr/lib/trino/bin/health-check >/dev/null 2>&1; do
  if ! kill -0 "$server_pid" 2>/dev/null || [ "$attempt" -ge 60 ]; then
    echo "Trino did not become ready for federated view setup" >&2
    exit 1
  fi
  attempt=$((attempt + 1))
  sleep 2
done

trino --execute "CALL sqlite_bridge.system.execute('INSTALL sqlite FROM ''https://extensions.duckdb.org''')"
trino --file /bootstrap/view.sql
trino --execute 'SELECT order_id FROM federated_sales.default.orders_with_customer_region LIMIT 1'
trino --file /bootstrap/benchmark-view.sql
trino --execute 'SELECT customer_id FROM federated_sales.default.benchmark_orders_by_customer_region LIMIT 1'
touch "$ready"
echo "Federated Trino view is ready"
wait "$server_pid"
