CREATE OR REPLACE VIEW federated_sales.default.orders_with_customer_region AS
SELECT o.order_id, o.customer_id, o.order_date, o.order_amount, c.region
FROM polar.public.orders AS o
JOIN TABLE(
  sqlite_bridge.system.query(
    query => 'SELECT customer_id, region FROM sqlite_scan(''/demo/customers.sqlite'', ''customers'')'
  )
) AS c ON c.customer_id = o.customer_id;
