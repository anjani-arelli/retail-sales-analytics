/* ============================================================
   Retail Sales Analytics - 06. Repeat-purchase timing
   How long do customers usually wait between orders?
   ------------------------------------------------------------
   Runs against the star schema in 01_schema.sql. The fact
   table is at order-line grain, so the first step collapses
   it to one row per customer order before LAG() looks at the
   previous order date. Skipping that step would treat every
   extra line in a basket as a repeat purchase.

   What this is for: setting a sensible "overdue" window for
   retention work. A customer who normally buys every 30 days
   and has been quiet for 90 is a different conversation from
   a customer whose normal gap is already 120 days. The
   segment view keeps that distinction visible instead of
   applying one inactivity rule to everybody.
   ============================================================ */

-- 1. Distribution of gaps between consecutive orders -----------
WITH customer_orders AS (
    SELECT DISTINCT
        f.customer_key,
        f.order_id,
        d.full_date AS order_date
    FROM fact_orders f
    JOIN dim_date d
        ON d.date_key = f.date_key
),
order_gaps AS (
    SELECT
        customer_key,
        order_date,
        DATEDIFF(
            DAY,
            LAG(order_date) OVER (
                PARTITION BY customer_key
                ORDER BY order_date, order_id
            ),
            order_date
        ) AS days_since_previous_order
    FROM customer_orders
)
SELECT
    CASE
        WHEN days_since_previous_order <= 30  THEN '0-30 days'
        WHEN days_since_previous_order <= 60  THEN '31-60 days'
        WHEN days_since_previous_order <= 90  THEN '61-90 days'
        WHEN days_since_previous_order <= 180 THEN '91-180 days'
        ELSE 'Over 180 days'
    END AS gap_band,
    COUNT(*) AS repeat_orders,
    ROUND(
        COUNT(*) * 100.0
        / SUM(COUNT(*)) OVER (),
        1
    ) AS pct_of_repeat_orders
FROM order_gaps
WHERE days_since_previous_order IS NOT NULL
GROUP BY
    CASE
        WHEN days_since_previous_order <= 30  THEN '0-30 days'
        WHEN days_since_previous_order <= 60  THEN '31-60 days'
        WHEN days_since_previous_order <= 90  THEN '61-90 days'
        WHEN days_since_previous_order <= 180 THEN '91-180 days'
        ELSE 'Over 180 days'
    END
ORDER BY MIN(days_since_previous_order);

-- 2. Typical gap by customer segment ---------------------------
-- Median matters here: a few very long gaps can drag an average
-- far away from what a typical repeat customer does. SQL Server
-- has no MEDIAN(), so PERCENTILE_CONT does the job.
WITH customer_orders AS (
    SELECT DISTINCT
        f.customer_key,
        f.order_id,
        d.full_date AS order_date
    FROM fact_orders f
    JOIN dim_date d
        ON d.date_key = f.date_key
),
order_gaps AS (
    SELECT
        c.segment,
        DATEDIFF(
            DAY,
            LAG(o.order_date) OVER (
                PARTITION BY o.customer_key
                ORDER BY o.order_date, o.order_id
            ),
            o.order_date
        ) AS days_since_previous_order
    FROM customer_orders o
    JOIN dim_customer c
        ON c.customer_key = o.customer_key
),
ranked_gaps AS (
    SELECT
        segment,
        days_since_previous_order,
        PERCENTILE_CONT(0.5) WITHIN GROUP (
            ORDER BY days_since_previous_order
        ) OVER (PARTITION BY segment) AS median_gap_days,
        PERCENTILE_CONT(0.9) WITHIN GROUP (
            ORDER BY days_since_previous_order
        ) OVER (PARTITION BY segment) AS p90_gap_days
    FROM order_gaps
    WHERE days_since_previous_order IS NOT NULL
)
SELECT
    segment,
    COUNT(*) AS repeat_orders,
    CAST(ROUND(AVG(days_since_previous_order * 1.0), 1) AS DECIMAL(10,1))
        AS avg_gap_days,
    CAST(ROUND(MAX(median_gap_days), 1) AS DECIMAL(10,1))
        AS median_gap_days,
    CAST(ROUND(MAX(p90_gap_days), 1) AS DECIMAL(10,1))
        AS p90_gap_days
FROM ranked_gaps
GROUP BY segment
ORDER BY median_gap_days;

-- 3. Customers who look overdue against their own rhythm -------
-- A customer is flagged when the time since their last order is
-- more than twice their own median gap, with at least three
-- previous gaps so the rhythm means something. The reference
-- date is the latest order date in the data, not today, so the
-- query gives the same answer whenever it is re-run against
-- this synthetic dataset.
WITH customer_orders AS (
    SELECT DISTINCT
        f.customer_key,
        f.order_id,
        d.full_date AS order_date
    FROM fact_orders f
    JOIN dim_date d
        ON d.date_key = f.date_key
),
order_gaps AS (
    SELECT
        customer_key,
        order_date,
        DATEDIFF(
            DAY,
            LAG(order_date) OVER (
                PARTITION BY customer_key
                ORDER BY order_date, order_id
            ),
            order_date
        ) AS days_since_previous_order
    FROM customer_orders
),
gap_medians AS (
    SELECT
        customer_key,
        order_date,
        days_since_previous_order,
        PERCENTILE_CONT(0.5) WITHIN GROUP (
            ORDER BY days_since_previous_order
        ) OVER (PARTITION BY customer_key) AS median_gap_days
    FROM order_gaps
    WHERE days_since_previous_order IS NOT NULL
),
customer_rhythm AS (
    SELECT
        customer_key,
        MAX(order_date) AS last_order_date,
        COUNT(*) AS previous_gaps,
        MAX(median_gap_days) AS median_gap_days
    FROM gap_medians
    GROUP BY customer_key
),
reference_date AS (
    SELECT MAX(full_date) AS max_order_date
    FROM dim_date d
    WHERE EXISTS (
        SELECT 1
        FROM fact_orders f
        WHERE f.date_key = d.date_key
    )
)
SELECT TOP 25
    c.customer_id,
    c.customer_name,
    c.segment,
    r.last_order_date,
    DATEDIFF(DAY, r.last_order_date, ref.max_order_date)
        AS days_since_last_order,
    CAST(ROUND(r.median_gap_days, 1) AS DECIMAL(10,1))
        AS usual_gap_days,
    r.previous_gaps
FROM customer_rhythm r
JOIN dim_customer c
    ON c.customer_key = r.customer_key
CROSS JOIN reference_date ref
WHERE r.previous_gaps >= 3
  AND r.median_gap_days > 0
  AND DATEDIFF(DAY, r.last_order_date, ref.max_order_date)
      > 2 * r.median_gap_days
ORDER BY days_since_last_order DESC;
