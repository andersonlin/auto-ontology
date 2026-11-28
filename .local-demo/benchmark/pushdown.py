"""Compare raw and source-aggregated federated joins on the same two nodes."""
import json
import os
from decimal import Decimal
from time import perf_counter
from urllib.request import Request, urlopen

import psycopg
import trino

ORDERS = "SELECT customer_id, count(*) AS order_count, sum(order_amount) AS total_sales FROM ao_join_bench.orders GROUP BY customer_id"
CUSTOMERS = """TABLE(sqlite_bridge.system.query(
    query => 'SELECT customer_id, region FROM sqlite_scan(''/demo/customers.sqlite'', ''customers'')'
))"""
RAW = f"""
SELECT c.region, count(*) AS order_count, sum(o.order_amount) AS total_sales
FROM polar.ao_join_bench.orders o JOIN {CUSTOMERS} c ON c.customer_id = o.customer_id
GROUP BY c.region ORDER BY c.region
"""
PUSHDOWN = f"""
SELECT c.region, sum(o.order_count) AS order_count, sum(o.total_sales) AS total_sales
FROM TABLE(polar.system.query(query => '{ORDERS}')) o
JOIN {CUSTOMERS} c ON c.customer_id = o.customer_id
GROUP BY c.region ORDER BY c.region
"""
LOCAL = f"""
SELECT c.region, sum(o.order_count) AS order_count, sum(o.total_sales) AS total_sales
FROM ({ORDERS}) o JOIN ao_join_bench.customers c ON c.customer_id = o.customer_id
GROUP BY c.region ORDER BY c.region
"""
FIELDS = (
    "executionTime", "elapsedTime", "physicalInputPositions",
    "internalNetworkInputDataSize", "peakTotalMemoryReservation",
    "peakTaskTotalMemory", "spilledDataSize",
)


def read_json(url):
    request = Request(url, headers={"X-Trino-User": "bench"})
    with urlopen(request, timeout=15) as response:
        return json.load(response)


def wire():
    return read_json("http://bench-wire:8999/")


def rows(result):
    return [(region, int(count), Decimal(amount)) for region, count, amount in result]


def memory_operators(node):
    keys = ("Node Type", "Actual Rows", "Peak Memory Usage", "HashAgg Batches", "Disk Usage", "Workers Launched")
    if "Peak Memory Usage" in node or "Workers Launched" in node:
        yield {key: node[key] for key in keys if key in node}
    for child in node.get("Plans", []):
        yield from memory_operators(child)


def main():
    host = "bench-coordinator"
    cursors = {
        mode: trino.dbapi.connect(host=host, port=8080, user="bench",
                                  source="ao-join-pushdown",
                                  session_properties={"join_distribution_type": mode}).cursor()
        for mode in ("BROADCAST", "PARTITIONED")
    }
    cursor = cursors["BROADCAST"]
    cursor.execute("SELECT count(*) FROM system.runtime.nodes WHERE state = 'active'")
    assert cursor.fetchone()[0] == 2
    with psycopg.connect(
        host="bench-wire", port=5546, dbname="ao_orders_demo",
        user=os.environ["POLAR_USER"], password=os.environ["POLAR_PASSWORD"],
        autocommit=True, application_name="ao_join_pushdown",
    ) as pg:
        expected = rows(pg.execute(LOCAL).fetchall())
        assert len(expected) == 20 and sum(r[1] for r in expected) == 1_000_000
        print("BASELINE", len(expected), sum(r[1] for r in expected), sum(r[2] for r in expected), flush=True)

        variants = [(mode, name, sql) for mode in cursors
                    for name, sql in (("RAW", RAW), ("PUSHDOWN", PUSHDOWN))]

        def execute(mode, name, sql, measured):
            cursor = cursors[mode]
            before = wire()
            start = perf_counter()
            cursor.execute(sql)
            actual = rows(cursor.fetchall())
            elapsed_ms = (perf_counter() - start) * 1000
            after = wire()
            assert actual == expected, (mode, name)
            if measured:
                query_id = cursor.query_id
                query = read_json(f"http://{host}:8080/v1/query/{query_id}")
                stats = query["queryStats"]
                print("TRIAL", json.dumps({
                    "mode": mode, "variant": name, "query_id": query_id,
                    "ms": round(elapsed_ms, 2),
                    **{key: after[key] - value for key, value in before.items()},
                    **{key: stats.get(key) for key in FIELDS},
                }), flush=True)

        for variant in variants:
            execute(*variant, measured=False)

        for i in range(5):
            offset = i % len(variants)
            for variant in variants[offset:] + variants[:offset]:
                execute(*variant, measured=True)

        for mode, name, sql in variants:
            cursor = cursors[mode]
            cursor.execute("EXPLAIN (TYPE DISTRIBUTED) " + sql)
            plan = "\n".join(r[0] for r in cursor.fetchall())
            assert ("distribution = REPLICATED" if mode == "BROADCAST"
                    else "distribution = PARTITIONED") in plan
            print("PLAN", mode, name, [line.strip() for line in plan.splitlines()
                                       if "distribution =" in line], flush=True)

        plan = pg.execute("EXPLAIN (ANALYZE, FORMAT JSON) " + ORDERS).fetchone()[0][0]
        print("POLAR_AGG_PLAN", json.dumps({
            "execution_ms": plan["Execution Time"],
            "rows": plan["Plan"]["Actual Rows"],
            "operators": list(memory_operators(plan["Plan"])),
        }), flush=True)


if __name__ == "__main__":
    main()
