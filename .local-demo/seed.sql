BEGIN;
CREATE TABLE public.customers (
  customer_id integer PRIMARY KEY,
  customer_name text NOT NULL,
  region text NOT NULL
);
CREATE TABLE public.orders (
  order_id integer PRIMARY KEY,
  customer_id integer NOT NULL REFERENCES public.customers(customer_id),
  order_date date NOT NULL,
  order_amount numeric(12,2) NOT NULL CHECK (order_amount >= 0)
);
INSERT INTO public.customers VALUES
  (1, 'Harbor Books', 'East'),
  (2, 'Maple Market', 'East'),
  (3, 'Redwood Supply', 'West'),
  (4, 'Summit Goods', 'West'),
  (5, 'Prairie Studio', 'Central'),
  (6, 'Lakeside Design', 'Central');
INSERT INTO public.orders VALUES
  (101, 1, '2026-10-01', 120.50),
  (102, 1, '2026-10-02', 79.50),
  (103, 2, '2026-10-03', 50.00),
  (104, 3, '2026-10-03', 180.25),
  (105, 4, '2026-10-04', 19.75),
  (106, 5, '2026-10-05', 45.00),
  (107, 5, '2026-10-06', 45.00);
COMMIT;

SELECT c.region, count(o.order_id) AS order_count,
       sum(o.order_amount) AS total_sales
FROM public.orders AS o
JOIN public.customers AS c ON c.customer_id = o.customer_id
GROUP BY c.region
ORDER BY c.region;
