import json
import os
from decimal import Decimal
from statistics import median
from time import perf_counter, sleep
from urllib.request import Request, urlopen

import psycopg
import trino

AGGREGATE = """
SELECT c.region, count(*) AS order_count, sum(o.order_amount) AS total_sales
FROM {orders} AS o
JOIN {customers} AS c ON o.customer_id = c.customer_id
GROUP BY c.region ORDER BY c.region
"""
LOCAL = AGGREGATE.format(orders="ao_join_bench.orders", customers="ao_join_bench.customers")
FEDERATED = AGGREGATE.format(
    orders="polar.ao_join_bench.orders",
    customers="""TABLE(sqlite_bridge.system.query(
        query => 'SELECT customer_id, region FROM sqlite_scan(''/demo/customers.sqlite'', ''customers'')'
    ))""",
)
DETAILS = (
    "executionTime", "elapsedTime", "physicalInputDataSize", "physicalInputPositions",
    "internalNetworkInputDataSize", "peakUserMemoryReservation", "peakTotalMemoryReservation",
    "peakTaskTotalMemory", "spilledDataSize",
)


def read_json(url):
    with urlopen(Request(url, headers={"X-Trino-User": "bench"}), timeout=15) as result:
        return json.load(result)


def wire():
    return read_json("http://bench-wire:8999/")


def records(rows):
    return [(r, n, str(value)) for r, n, value in rows]


def scan_plan(node):
    yield {k: v for k, v in node.items() if k in (
        "Node Type", "Peak Memory Usage", "Hash Batches", "Workers Launched"
    )}
    for child in node.get("Plans", ()):
        yield from scan_plan(child)


with psycopg.connect(
    host="bench-wire", port=5546, dbname="ao_orders_demo",
    user=os.environ["POLAR_USER"], password=os.environ["POLAR_PASSWORD"],
    autocommit=True, application_name="ao_join_bench",
) as pg:
    pg.execute("SET max_parallel_workers_per_gather = 0")
    print("PG_PID", pg.info.backend_pid, flush=True)
    sleep(8)
    cursors = {
        mode: trino.dbapi.connect(host="bench-coordinator", port=8080, user="bench",
                                  source="ao-join-bench",
                                  session_properties={"join_distribution_type": mode}).cursor()
        for mode in ("BROADCAST", "PARTITIONED")
    }

    def execute(mode):
        before = wire()
        start = perf_counter()
        if mode == "POLARDB":
            data = pg.execute(LOCAL).fetchall()
        else:
            cursor = cursors[mode]
            cursor.execute(FEDERATED)
            data = cursor.fetchall()
        timing = 1000 * (perf_counter() - start)
        after = wire()
        stats = {
            "ms": round(timing, 2),
            **{key: after[key] - value for key, value in before.items()},
        }
        if mode != "POLARDB":
            query_id = cursors[mode].query_id
            query = read_json("http://bench-coordinator:8080/v1/query/" + query_id)
            stats.update({key: query["queryStats"].get(key) for key in DETAILS})
            stats["query_id"] = query_id
        return records(data), stats

    modes = ["POLARDB", "BROADCAST", "PARTITIONED"]
    expected = execute("POLARDB")[0]
    assert len(expected) == 20 and sum(row[1] for row in expected) == 1000000
    for mode in modes[1:]:
        actual, _ = execute(mode)
        assert actual == expected, mode
    print("RESULT_CHECK", len(expected), sum(r[1] for r in expected),
          sum(Decimal(r[2]) for r in expected), flush=True)

    trials = {mode: [] for mode in modes}
    for i in range(5):
        for mode in modes[i % 3:] + modes[:i % 3]:
            result, stats = execute(mode)
            assert result == expected, mode
            trials[mode].append(stats)
            print(mode, json.dumps(stats), flush=True)

    for mode in modes[1:]:
        cursor = cursors[mode]
        cursor.execute("EXPLAIN (TYPE DISTRIBUTED) " + FEDERATED)
        print("JOIN_PLAN", mode, [line.strip() for row in cursor.fetchall() for line in row[0].splitlines()
                                  if "distribution =" in line], flush=True)
    plan = pg.execute("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " + LOCAL).fetchone()[0][0]
    print("PG_PLAN", json.dumps({"execution_ms": plan["Execution Time"],
                                 "operators": list(scan_plan(plan["Plan"]))}), flush=True)
    print("MEDIAN_MS", json.dumps({mode: median(r["ms"] for r in trial) for mode, trial in trials.items()}), flush=True)
    print("PG_MEASUREMENTS_READY", flush=True)
    sleep(15)
