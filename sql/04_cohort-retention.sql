/* ============================================================
   Retail Sales Analytics - monthly cohort retention (T-SQL)
   Written against the star schema in 01_schema.sql.

   A cohort is all customers whose FIRST order falls in the same
   calendar month. For each cohort and each month after that first
   order (month_index 0 = the cohort month itself), this returns
   how many of the cohort's customers ordered again, and what
   share of the cohort that is.

   Why I look at this: revenue can grow while the customer base
   quietly leaks. A cohort table shows whether new customers
   stick around or buy once and disappear — and whether that's
   getting better or worse for newer cohorts. It pairs naturally
   with the RFM work in 03_rfm_segmentation.sql: RFM says who is
   drifting away right now; cohorts say whether the business is
   keeping the customers it wins.

   Notes:
   - Retention is measured on "ordered at all in the month",
     not on spend — a customer who comes back and spends less
     still counts as retained.
   - Later cohorts have fewer observable months (right-censoring).
     A 2-month-old cohort can't have a month-6 retention number
     yet; compare cohorts at the same month_index, not across
     different ones.
   ============================================================ */

WITH first_order AS (
    -- Each customer's first order date, from the fact table.
    SELECT f.customer_key,
           MIN(d.full_date) AS first_order_date
    FROM fact_orders f
    JOIN dim_date d ON d.date_key = f.date_key
    GROUP BY f.customer_key
),
customer_months AS (
    -- One row per (customer, month they ordered), tagged with
    -- their cohort month and how many months after joining it is.
    SELECT DISTINCT
           fo.customer_key,
           DATEFROMPARTS(YEAR(fo.first_order_date),
                         MONTH(fo.first_order_date), 1) AS cohort_month,
           DATEDIFF(MONTH,
               DATEFROMPARTS(YEAR(fo.first_order_date),
                             MONTH(fo.first_order_date), 1),
               DATEFROMPARTS(d.year_num, d.month_num, 1)) AS month_index
    FROM fact_orders f
    JOIN first_order fo ON fo.customer_key = f.customer_key
    JOIN dim_date d     ON d.date_key = f.date_key
),
cohort_size AS (
    -- How many customers each cohort started with.
    SELECT cohort_month,
           COUNT(*) AS cohort_customers
    FROM (SELECT DISTINCT customer_key, cohort_month
          FROM customer_months) c
    GROUP BY cohort_month
)
SELECT cm.cohort_month,
       cs.cohort_customers,
       cm.month_index,
       COUNT(DISTINCT cm.customer_key) AS active_customers,
       CAST(100.0 * COUNT(DISTINCT cm.customer_key)
            / cs.cohort_customers AS DECIMAL(5,1)) AS retention_pct
FROM customer_months cm
JOIN cohort_size cs ON cs.cohort_month = cm.cohort_month
GROUP BY cm.cohort_month, cs.cohort_customers, cm.month_index
ORDER BY cm.cohort_month, cm.month_index;

/* How to read it:
   - month_index 0 is always 100% by construction (every cohort
     member ordered in their first month). The interesting column
     is month_index 1: what share came back the next month.
   - A healthy pattern decays slowly (e.g. 100 / 45 / 35 / 30).
     A cliff at month 1 means the first purchase isn't turning
     into a habit — look at onboarding, product quality, or
     whether the first order was discount-driven.
   - Compare the same month_index across cohorts: if month-1
     retention is rising for newer cohorts, whatever changed is
     working. If it's falling, growth is coming from customers
     who don't come back.
*/
