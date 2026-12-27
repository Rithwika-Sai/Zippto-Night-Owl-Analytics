-- =============================================================================
-- 01_Data_Quality.sql — Comprehensive Raw Audit, Integrity & Cleaning Checks
-- Dialect: DuckDB (uses standard SQL + DuckDB date/regex helpers)
-- Expected tables: orders_raw, customers, stores, riders,
--                  experiment_assignment, orders_delivered_clean,
--                  orders_refunded_clean, cost_sheet
-- =============================================================================

-- 1. Table row counts & duplicate primary key checks
SELECT 'orders_raw' AS table_name, COUNT(*) AS row_count, COUNT(*) - COUNT(DISTINCT order_id) AS dup_keys FROM orders_raw
UNION ALL SELECT 'customers', COUNT(*), COUNT(*) - COUNT(DISTINCT customer_id) FROM customers
UNION ALL SELECT 'stores', COUNT(*), COUNT(*) - COUNT(DISTINCT store_id) FROM stores
UNION ALL SELECT 'riders', COUNT(*), COUNT(*) - COUNT(DISTINCT rider_id) FROM riders
UNION ALL SELECT 'experiment_assignment', COUNT(*), COUNT(*) - COUNT(DISTINCT customer_id) FROM experiment_assignment;

-- 2. Duplicate forensics: exact row dupes vs order_id dupes vs (order_id, status) dupes
SELECT
    COUNT(*) AS raw_rows,
    COUNT(*) - (SELECT COUNT(*) FROM (SELECT DISTINCT * FROM orders_raw)) AS exact_row_dups,
    COUNT(*) - COUNT(DISTINCT order_id) AS order_id_dups_total,
    COUNT(*) - (SELECT COUNT(*) FROM (SELECT DISTINCT order_id, status FROM orders_raw)) AS order_id_status_dups,
    COUNT(*) FILTER (WHERE NOT COALESCE(CAST(is_test AS BOOLEAN), FALSE))
      - COUNT(DISTINCT order_id) FILTER (WHERE NOT COALESCE(CAST(is_test AS BOOLEAN), FALSE)) AS non_test_order_id_dups
FROM orders_raw;

-- 3. Breakdown of duplicate order_ids by status and column differences
WITH dup_ids AS (
    SELECT order_id
    FROM orders_raw
    GROUP BY order_id
    HAVING COUNT(*) > 1
)
SELECT
    status,
    COUNT(*) AS total_rows_in_dup_groups,
    COUNT(*) - COUNT(DISTINCT order_id) AS extra_dup_rows
FROM orders_raw
WHERE order_id IN (SELECT order_id FROM dup_ids)
GROUP BY status
ORDER BY status;

-- 4. Raw city spelling audit (including whitespace anomalies)
SELECT
    city AS raw_city_value,
    LENGTH(city) AS str_len,
    COUNT(*) AS raw_rows,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 2) AS pct_of_raw
FROM orders_raw
GROUP BY city
ORDER BY raw_rows DESC;

-- 5. Timestamp format & UTC audit by source_system (handles 'Z' and '+00:00')
SELECT
    source_system,
    COUNT(*) AS raw_rows,
    COUNT(*) FILTER (WHERE CAST(created_at AS VARCHAR) LIKE '%Z') AS ends_with_Z,
    COUNT(*) FILTER (WHERE CAST(created_at AS VARCHAR) LIKE '%+00:00') AS ends_with_utc_offset,
    COUNT(*) FILTER (WHERE CAST(created_at AS VARCHAR) LIKE '%Z'
                        OR CAST(created_at AS VARCHAR) LIKE '%+00:00') AS total_utc_rows,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 4) AS pct_of_raw
FROM orders_raw
GROUP BY source_system
ORDER BY raw_rows DESC;

-- 6. Status x is_test matrix & GMV bounds
SELECT
    status,
    CAST(is_test AS BOOLEAN) AS is_test,
    COUNT(*) AS rows,
    ROUND(MIN(gmv), 2) AS min_gmv,
    ROUND(AVG(gmv), 2) AS avg_gmv,
    ROUND(MAX(gmv), 2) AS max_gmv,
    COUNT(*) FILTER (WHERE delivered_minutes IS NULL) AS null_delivered_min
FROM orders_raw
GROUP BY status, CAST(is_test AS BOOLEAN)
ORDER BY status, is_test;

-- 7. Referential integrity checks (non-test raw orders)
SELECT
    COUNT(*) FILTER (WHERE customer_id NOT IN (SELECT customer_id FROM customers)) AS missing_customer_id,
    COUNT(*) FILTER (WHERE store_id NOT IN (SELECT store_id FROM stores)) AS missing_store_id,
    COUNT(*) FILTER (WHERE rider_id NOT IN (SELECT rider_id FROM riders)) AS missing_rider_id,
    COUNT(*) FILTER (WHERE customer_id NOT IN (SELECT customer_id FROM experiment_assignment)) AS unassigned_customer_id
FROM orders_raw
WHERE NOT COALESCE(CAST(is_test AS BOOLEAN), FALSE);

-- 8. Refund linkage & +6h lag trap audit (works for ANY lag duration on unseen data!)
SELECT
    COUNT(*) AS clean_refund_rows,
    COUNT(*) - COUNT(DISTINCT base_order_id) AS multi_partial_refund_rows,
    ROUND(MIN(refund_lag_hours), 2) AS min_lag_hours,
    ROUND(AVG(refund_lag_hours), 2) AS avg_lag_hours,
    ROUND(MAX(refund_lag_hours), 2) AS max_lag_hours,
    SUM(CASE WHEN CAST(base_is_night_ist AS BOOLEAN) AND NOT CAST(stamp_is_night_ist AS BOOLEAN) THEN 1 ELSE 0 END) AS night_refunds_stamped_as_day,
    SUM(CASE WHEN NOT CAST(base_is_night_ist AS BOOLEAN) AND CAST(stamp_is_night_ist AS BOOLEAN) THEN 1 ELSE 0 END) AS day_refunds_stamped_as_night,
    SUM(CASE WHEN NOT CAST(base_is_since_launch AS BOOLEAN) AND CAST(stamp_is_since_launch AS BOOLEAN) THEN 1 ELSE 0 END) AS prelaunch_refunds_stamped_postlaunch
FROM orders_refunded_clean;

-- 9. Domain bounds & data hygiene assertions on cleaned delivered orders (expect ALL zeros!)
SELECT
    COUNT(*) FILTER (WHERE gmv <= 0) AS non_positive_gmv,
    COUNT(*) FILTER (WHERE discount < 0) AS negative_discount,
    COUNT(*) FILTER (WHERE discount > gmv) AS discount_gt_gmv,
    COUNT(*) FILTER (WHERE delivery_fee < 0) AS negative_delivery_fee,
    COUNT(*) FILTER (WHERE delivered_minutes IS NULL) AS null_delivered_minutes,
    COUNT(*) FILTER (WHERE city IS NULL OR TRIM(city) = '') AS blank_city,
    COUNT(*) - COUNT(DISTINCT order_id) AS remaining_dup_order_ids
FROM orders_delivered_clean;

-- 10. Cross-table city consistency check (delivered orders vs stores & riders, expect 0)
SELECT
    COUNT(*) FILTER (WHERE d.city <> s.city) AS order_city_vs_store_mismatch,
    COUNT(*) FILTER (WHERE d.city <> r.city) AS order_city_vs_rider_mismatch
FROM orders_delivered_clean d
JOIN stores s ON d.store_id = s.store_id
JOIN riders r ON d.rider_id = r.rider_id;

-- 11. Night-enabled store-night completeness check (captures ZERO-order store-nights!)
WITH bounds AS (
    SELECT
        TIMESTAMP '2026-09-28 00:00:00' AS launch_ts,
        DATE_TRUNC('day', MAX(CAST(created_at_ist AS TIMESTAMP))) AS max_day
    FROM orders_delivered_clean
    WHERE CAST(is_since_launch AS BOOLEAN)
),
cal AS (
    SELECT UNNEST(GENERATE_SERIES(b.launch_ts, b.max_day, INTERVAL 1 DAY))::DATE AS ist_date
    FROM bounds b
),
night_stores AS (
    SELECT store_id, city FROM stores WHERE CAST(night_enabled AS BOOLEAN)
),
sn_counts AS (
    SELECT store_id, CAST(created_at_ist AS DATE) AS ist_date, COUNT(*) AS night_orders
    FROM orders_delivered_clean
    WHERE CAST(is_since_launch AS BOOLEAN) AND CAST(is_night_ist AS BOOLEAN)
    GROUP BY 1, 2
),
grid AS (
    SELECT ns.store_id, ns.city, c.ist_date, COALESCE(sc.night_orders, 0) AS night_orders
    FROM night_stores ns
    CROSS JOIN cal c
    LEFT JOIN sn_counts sc ON ns.store_id = sc.store_id AND c.ist_date = sc.ist_date
)
SELECT
    COUNT(*) AS total_store_nights,
    SUM(CASE WHEN night_orders = 0 THEN 1 ELSE 0 END) AS zero_order_store_nights,
    MIN(night_orders) AS min_orders_per_store_night,
    ROUND(AVG(night_orders), 2) AS avg_orders_per_store_night,
    MAX(night_orders) AS max_orders_per_store_night
FROM grid;
