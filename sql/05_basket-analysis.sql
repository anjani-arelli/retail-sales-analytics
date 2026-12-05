/* ============================================================
   Retail Sales Analytics - 05. Market-basket analysis
   Which products are bought together, and how often?
   ------------------------------------------------------------
   Runs against the star schema in 01_schema.sql. Grain of the
   fact table is one row per order line, so products bought in
   the same order share an order_id — a self-join on order_id
   gives every product pair per basket.

   What this is for: bundle ideas, cross-sell prompts, and
   shelf/store layout — the pairs that show up far more often
   than chance are the ones worth acting on. What it is not:
   proof that buying A causes buying B. Pairs can be driven by
   a shared occasion (a holiday, a promotion) rather than by
   each other, so treat the ranking as a shortlist to check
   against the business, not a conclusion.
   ============================================================ */

-- 1. Top product pairs: bought in the same order, most often ----
SELECT TOP 20
    p1.product_name AS product_a,
    p2.product_name AS product_b,
    COUNT(DISTINCT f1.order_id) AS orders_together,
    SUM(f1.line_total + f2.line_total) AS combined_revenue
FROM fact_orders f1
JOIN fact_orders f2
    ON f1.order_id = f2.order_id
   AND f1.product_key < f2.product_key   -- each pair once, no self-pairs
JOIN dim_product p1 ON p1.product_key = f1.product_key
JOIN dim_product p2 ON p2.product_key = f2.product_key
GROUP BY p1.product_name, p2.product_name
ORDER BY orders_together DESC;

-- 2. Lift: how much more often than chance? ---------------------
-- Lift > 1 means the pair appears together more often than the
-- two products' individual frequencies would predict. I rank by
-- lift (with a minimum support) rather than raw count, because
-- raw count just rediscovers the bestsellers.
WITH pair_counts AS (
    SELECT f1.product_key AS product_a_key,
           f2.product_key AS product_b_key,
           COUNT(DISTINCT f1.order_id) AS pair_orders
    FROM fact_orders f1
    JOIN fact_orders f2
        ON f1.order_id = f2.order_id
       AND f1.product_key < f2.product_key
    GROUP BY f1.product_key, f2.product_key
),
product_orders AS (
    SELECT product_key, COUNT(DISTINCT order_id) AS orders_with_product
    FROM fact_orders
    GROUP BY product_key
),
totals AS (
    SELECT COUNT(DISTINCT order_id) AS total_orders FROM fact_orders
)
SELECT TOP 20
    pa.product_name AS product_a,
    pb.product_name AS product_b,
    pc.pair_orders,
    ROUND(
        (pc.pair_orders * 1.0 / t.total_orders)
        / ((po_a.orders_with_product * 1.0 / t.total_orders)
         * (po_b.orders_with_product * 1.0 / t.total_orders))
    , 2) AS lift
FROM pair_counts pc
JOIN product_orders po_a ON po_a.product_key = pc.product_a_key
JOIN product_orders po_b ON po_b.product_key = pc.product_b_key
JOIN dim_product pa ON pa.product_key = pc.product_a_key
JOIN dim_product pb ON pb.product_key = pc.product_b_key
CROSS JOIN totals t
WHERE pc.pair_orders >= 10   -- minimum support: ignore one-off pairs
ORDER BY lift DESC;

-- 3. Same-category vs cross-category pairs -----------------------
-- Are the strong pairs mostly within one category (a natural
-- complement, like two items from the same range) or across
-- categories (a genuine cross-sell opportunity)?
SELECT
    CASE WHEN p1.category = p2.category
         THEN 'Same category' ELSE 'Cross-category' END AS pair_type,
    COUNT(DISTINCT f1.order_id) AS orders_together,
    COUNT(*) AS pair_occurrences
FROM fact_orders f1
JOIN fact_orders f2
    ON f1.order_id = f2.order_id
   AND f1.product_key < f2.product_key
JOIN dim_product p1 ON p1.product_key = f1.product_key
JOIN dim_product p2 ON p2.product_key = f2.product_key
GROUP BY CASE WHEN p1.category = p2.category
              THEN 'Same category' ELSE 'Cross-category' END;

-- 4. Basket size: how many lines does a typical order have? -----
-- Context for the pairs above: if most orders are single-line,
-- pair analysis is working with a thin slice of the data.
SELECT
    lines_per_order,
    COUNT(*) AS orders,
    ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (), 1) AS pct_of_orders
FROM (
    SELECT order_id, COUNT(*) AS lines_per_order
    FROM fact_orders
    GROUP BY order_id
) o
GROUP BY lines_per_order
ORDER BY lines_per_order;
