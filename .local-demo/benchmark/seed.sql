\set ON_ERROR_STOP on
BEGIN;
CREATE SCHEMA ao_join_bench;
CREATE TABLE ao_join_bench.customers (customer_id integer PRIMARY KEY, region text NOT NULL);
INSERT INTO ao_join_bench.customers
SELECT i, 'R' || lpad(((i - 1) % 20)::text, 2, '0') FROM generate_series(1, 100000) AS s(i);
CREATE TABLE ao_join_bench.orders (
  order_id integer PRIMARY KEY,
  customer_id integer NOT NULL,
  order_amount numeric(12,2) NOT NULL
);
INSERT INTO ao_join_bench.orders
SELECT i, ((i::bigint*7919 + 17) % 100000) + 1, ((i::bigint*73) % 100000 + 1)::numeric / 100
FROM generate_series(1, 1000000) AS s(i);
GRANT USAGE ON SCHEMA ao_join_bench TO ao_demo_reader;
GRANT SELECT ON ALL TABLES IN SCHEMA ao_join_bench TO ao_demo_reader;
COMMIT;
ANALYZE ao_join_bench.orders;
ANALYZE ao_join_bench.customers;
