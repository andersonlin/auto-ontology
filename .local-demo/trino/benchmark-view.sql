CREATE OR REPLACE VIEW federated_sales.default.benchmark_orders_by_customer_region AS
SELECT orders.customer_id, customers.region, orders.order_count, orders.total_sales
FROM TABLE(polar.system.query(
  query => 'SELECT customer_id, count(*) AS order_count, CAST(sum(order_amount) AS numeric(24,2)) AS total_sales
            FROM ao_join_bench.orders GROUP BY customer_id'
)) AS orders
JOIN TABLE(sqlite_bridge.system.query(
  query => 'SELECT customer_id, region FROM sqlite_scan(''/benchmark/customers.sqlite'', ''customers'')'
)) AS customers ON orders.customer_id = customers.customer_id;
