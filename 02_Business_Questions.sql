-- =============================================================================
-- 02_Business_Questions.sql — Dynamic Reusable Views + All 12 Business Questions
-- Rectified bugs from original:
--   1. Pre-aggregates refunds per base_order_id BEFORE joining (prevents fan-out
--      duplication when an unseen dataset has 2+ partial refunds on one order!)
--   2. Loads margin/packaging/store-night rates dynamically from cost_sheet
--      (never hardcodes 0.22, 7.0, 2300.0, or 56 days!)
--   3. Builds dynamic store_nights grid using GENERATE_SERIES (handles ANY
--      number of post-launch days & captures ZERO-order store-nights!)
--   4. Fixes DuckDB boolean comparisons (no BOOLEAN = 1 errors)
--   5. Adds missing Q10 (duplicate rows removed), Q2 RANK(), Q11 UTC suffixes,
--      and Q12 % lift calculation!
-- =============================================================================

CREATE OR REPLACE TEMP VIEW v_params AS
SELECT
    CAST(gross_margin_on_goods AS DOUBLE) AS gm_rate,
    CAST(packaging_cost_per_order AS DOUBLE) AS pkg_cost,
    CAST(night_store_cost_per_store_per_night_inr AS DOUBLE) AS store_night_cost,
    TIMESTAMP '2026-09-28 00:00:00' AS launch_ts
FROM cost_sheet
LIMIT 1;

-- Pre-aggregate refunds per base_order_id to prevent fan-out on multi-partial refunds
CREATE OR REPLACE TEMP VIEW v_refund_agg AS
SELECT
    base_order_id,
    SUM(ABS(gmv)) AS refund_gmv,
    COUNT(*) AS refund_count
FROM orders_refunded_clean
GROUP BY base_order_id;

-- Dynamic store-night grid covering EVERY night-enabled store x EVERY calendar day since launch
CREATE OR REPLACE TEMP VIEW v_store_nights AS
WITH bounds AS (
    SELECT
        p.launch_ts,
        DATE_TRUNC('day', MAX(CAST(d.created_at_ist AS TIMESTAMP))) AS max_day,
        p.store_night_cost
    FROM orders_delivered_clean d
    CROSS JOIN v_params p
    WHERE CAST(d.is_since_launch AS BOOLEAN)
    GROUP BY p.launch_ts, p.store_night_cost
),
cal AS (
    SELECT UNNEST(GENERATE_SERIES(b.launch_ts, b.max_day, INTERVAL 1 DAY))::DATE AS ist_date,
           b.store_night_cost
    FROM bounds b
),
night_stores AS (
    SELECT store_id, city FROM stores WHERE CAST(night_enabled AS BOOLEAN)
),
sn_orders AS (
    SELECT store_id, CAST(created_at_ist AS DATE) AS ist_date, COUNT(*) AS night_order_count
    FROM orders_delivered_clean
    WHERE CAST(is_since_launch AS BOOLEAN) AND CAST(is_night_ist AS BOOLEAN)
    GROUP BY 1, 2
)
SELECT
    ns.store_id,
    ns.city,
    c.ist_date,
    COALESCE(o.night_order_count, 0) AS night_order_count,
    c.store_night_cost AS night_store_cost
FROM night_stores ns
CROSS JOIN cal c
LEFT JOIN sn_orders o ON ns.store_id = o.store_id AND c.ist_date = o.ist_date;

-- Reusable cleaned fact view (1 row per delivered order, exact refunds, dynamic costs)
CREATE OR REPLACE TEMP VIEW base AS
SELECT
    d.order_id,
    d.customer_id,
    d.store_id,
    d.rider_id,
    d.city,
    CAST(d.created_at_ist AS TIMESTAMP) AS created_at_ist,
    CAST(d.created_at_ist AS DATE) AS ist_date,
    CAST(d.hour_ist AS INT) AS hour_ist,
    CAST(d.is_night_ist AS BOOLEAN) AS is_night_ist,
    CASE WHEN CAST(d.is_night_ist AS BOOLEAN) THEN 'night' ELSE 'day' END AS period,
    CAST(d.is_since_launch AS BOOLEAN) AS is_since_launch,
    COALESCE(d.promo_code, 'NONE') AS promo_code,
    d.gmv,
    d.discount,
    d.delivery_fee,
    d.promised_minutes,
    d.delivered_minutes,
    (d.delivered_minutes <= d.promised_minutes) AS is_on_time,
    COALESCE(r.refund_gmv, 0.0) AS refund_gmv,
    COALESCE(r.refund_count, 0) AS refund_count,
    (COALESCE(r.refund_count, 0) > 0) AS has_refund,
    d.gmv - COALESCE(r.refund_gmv, 0.0) AS net_gmv,
    rc.rider_cost_per_order AS rider_cost,
    p.pkg_cost AS packaging_cost,
    p.gm_rate * (d.gmv - d.discount) AS goods_margin,
    p.gm_rate * (d.gmv - d.discount) + d.delivery_fee AS net_revenue,
    (p.gm_rate * (d.gmv - d.discount) + d.delivery_fee) - rc.rider_cost_per_order - p.pkg_cost AS var_cm,
    ((p.gm_rate * (d.gmv - d.discount) + d.delivery_fee) - rc.rider_cost_per_order - p.pkg_cost)
      - p.gm_rate * COALESCE(r.refund_gmv, 0.0) AS var_cm_after_ref_margin,
    e.experiment_group
FROM orders_delivered_clean d
CROSS JOIN v_params p
LEFT JOIN v_refund_agg r ON d.order_id = r.base_order_id
JOIN cost_rider_by_hour rc ON CAST(d.hour_ist AS INT) = CAST(rc.hour AS INT)
LEFT JOIN experiment_assignment e ON d.customer_id = e.customer_id;

-- Q1: Total delivered orders after cleaning (all 16 weeks)
SELECT COUNT(*) AS q1_delivered_orders_all_16w
FROM orders_delivered_clean;

-- Q2: Net GMV (GMV minus refunds) by city since launch, ranked
SELECT
    RANK() OVER (ORDER BY SUM(net_gmv) DESC) AS rank,
    city,
    COUNT(*) AS orders,
    ROUND(SUM(gmv), 2) AS gross_gmv,
    ROUND(SUM(refund_gmv), 2) AS refunded_gmv,
    ROUND(SUM(net_gmv), 2) AS net_gmv
FROM base
WHERE is_since_launch
GROUP BY city
ORDER BY net_gmv DESC;

-- Q3, Q4, Q5, Q9: Night vs Day Share (%), AOV (GMV), On-Time (%), Refund Rate (% of GMV)
SELECT
    period,
    COUNT(*) AS orders,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 4) AS q3_order_share_pct,
    ROUND(AVG(gmv), 2) AS q4_aov_gmv,
    ROUND(MEDIAN(gmv), 2) AS median_gmv,
    ROUND(100.0 * AVG(CASE WHEN is_on_time THEN 1.0 ELSE 0.0 END), 4) AS q5_on_time_pct,
    ROUND(SUM(refund_gmv), 2) AS refunded_gmv,
    ROUND(100.0 * SUM(refund_gmv) / SUM(gmv), 4) AS q9_gmv_refund_rate_pct,
    ROUND(100.0 * AVG(CASE WHEN has_refund THEN 1.0 ELSE 0.0 END), 4) AS order_refund_rate_pct
FROM base
WHERE is_since_launch
GROUP BY period
ORDER BY period;

-- Q6: Contribution margin per order (Night vs Day, dynamic store-nights incl. 0-order nights)
WITH sc AS (
    SELECT COALESCE(SUM(night_store_cost), 0.0) AS total_store_cost,
           COUNT(*) AS total_store_nights,
           SUM(CASE WHEN night_order_count = 0 THEN 1 ELSE 0 END) AS zero_order_store_nights
    FROM v_store_nights
)
SELECT
    b.period,
    COUNT(*) AS orders,
    ROUND(AVG(b.net_revenue), 2) AS avg_net_rev,
    ROUND(AVG(b.rider_cost), 2) AS avg_rider_cost,
    ROUND(AVG(b.packaging_cost), 2) AS avg_pkg_cost,
    ROUND(CASE WHEN b.period = 'night' THEN (SELECT total_store_cost FROM sc) / COUNT(*) ELSE 0.0 END, 2) AS avg_night_store_cost,
    ROUND(AVG(b.var_cm), 2) AS avg_var_cm_ex_store,
    ROUND((SUM(b.var_cm) - CASE WHEN b.period = 'night' THEN (SELECT total_store_cost FROM sc) ELSE 0.0 END) / COUNT(*), 2) AS q6_cm_per_order_ex_refund,
    ROUND((SUM(b.var_cm_after_ref_margin) - CASE WHEN b.period = 'night' THEN (SELECT total_store_cost FROM sc) ELSE 0.0 END) / COUNT(*), 2) AS cm_per_order_after_ref_margin,
    ROUND((SUM(b.var_cm - b.refund_gmv) - CASE WHEN b.period = 'night' THEN (SELECT total_store_cost FROM sc) ELSE 0.0 END) / COUNT(*), 2) AS cm_per_order_after_full_refund
FROM base b
WHERE b.is_since_launch
GROUP BY b.period
ORDER BY b.period;

-- Q7: City with the most negative contribution margin per night order (dynamic store-nights)
WITH city_sc AS (
    SELECT city, SUM(night_store_cost) AS store_cost, COUNT(*) AS city_store_nights
    FROM v_store_nights
    GROUP BY city
)
SELECT
    b.city,
    COUNT(*) AS night_orders,
    ROUND(AVG(b.var_cm), 2) AS avg_var_cm,
    ROUND(c.store_cost / COUNT(*), 2) AS store_cost_per_ord,
    ROUND((SUM(b.var_cm) - c.store_cost) / COUNT(*), 2) AS q7_night_cm_per_ord,
    ROUND(SUM(b.var_cm) - c.store_cost, 2) AS total_night_cm
FROM base b
JOIN city_sc c ON b.city = c.city
WHERE b.is_since_launch AND b.is_night_ist
GROUP BY b.city, c.store_cost
ORDER BY q7_night_cm_per_ord ASC;

-- Q8: Night repeat rate (% of night customers with >= 2 night orders since launch)
WITH cn AS (
    SELECT customer_id, COUNT(*) AS n_ord
    FROM base
    WHERE is_since_launch AND is_night_ist
    GROUP BY customer_id
)
SELECT
    COUNT(*) AS night_customers,
    SUM(CASE WHEN n_ord >= 2 THEN 1 ELSE 0 END) AS repeat_customers,
    ROUND(100.0 * SUM(CASE WHEN n_ord >= 2 THEN 1 ELSE 0 END) / COUNT(*), 4) AS q8_repeat_rate_pct,
    ROUND(AVG(n_ord), 4) AS avg_night_orders_per_buyer,
    MAX(n_ord) AS max_night_orders
FROM cn;

-- Q10: Duplicate order rows removed (was MISSING in original!)
SELECT
    COUNT(*) - COUNT(DISTINCT order_id) AS q10_duplicate_order_id_rows_removed,
    COUNT(*) - (SELECT COUNT(*) FROM (SELECT DISTINCT * FROM orders_raw)) AS exact_row_duplicates_only,
    COUNT(*) FILTER (WHERE NOT COALESCE(CAST(is_test AS BOOLEAN), FALSE))
      - COUNT(DISTINCT order_id) FILTER (WHERE NOT COALESCE(CAST(is_test AS BOOLEAN), FALSE)) AS non_test_duplicate_order_id_rows
FROM orders_raw;

-- Q11: Raw rows with timestamps stamped in UTC (timestamp suffix only: 'Z' or '+00:00')
SELECT
    COUNT(*) FILTER (
        WHERE CAST(created_at AS VARCHAR) LIKE '%Z'
           OR CAST(created_at AS VARCHAR) LIKE '%+00:00'
    ) AS q11_raw_utc_rows,
    COUNT(*) FILTER (WHERE CAST(created_at AS VARCHAR) LIKE '%Z') AS rows_ending_Z,
    COUNT(*) FILTER (WHERE source_system = 'legacy_pos') AS rows_legacy_pos,
    COUNT(*) AS total_raw_rows,
    ROUND(100.0 * COUNT(*) FILTER (
        WHERE CAST(created_at AS VARCHAR) LIKE '%Z'
           OR CAST(created_at AS VARCHAR) LIKE '%+00:00'
    ) / COUNT(*), 4) AS pct_utc
FROM orders_raw;

-- Q12: Experiment — night orders per assigned user & % lift (ITT, includes 0-order users!)
WITH grp AS (
    SELECT
        e.experiment_group,
        COUNT(DISTINCT e.customer_id) AS assigned_users,
        COUNT(b.order_id) AS night_orders,
        1.0 * COUNT(b.order_id) / COUNT(DISTINCT e.customer_id) AS opu
    FROM experiment_assignment e
    LEFT JOIN base b
        ON e.customer_id = b.customer_id
       AND b.is_since_launch
       AND b.is_night_ist
    GROUP BY e.experiment_group
)
SELECT
    g.experiment_group,
    g.assigned_users,
    g.night_orders,
    ROUND(g.opu, 6) AS q12_night_orders_per_user,
    ROUND(100.0 * (
        (SELECT opu FROM grp WHERE experiment_group = 'free_delivery')
        / NULLIF((SELECT opu FROM grp WHERE experiment_group = 'control'), 0) - 1
    ), 4) AS q12_pct_lift_vs_control
FROM grp g
ORDER BY g.experiment_group;
