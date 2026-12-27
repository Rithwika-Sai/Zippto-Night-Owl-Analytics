-- =============================================================================
-- 03_Unit_Economics.sql — Full Post-Launch P&L, Hour Bands, City x Arm,
-- Store Density & Promo Drag (Dynamic store_nights, zero hardcoded constants)
-- Prerequisite: run 02_Business_Questions.sql first (creates base & v_store_nights)
-- =============================================================================

-- 1. Post-launch P&L split by Night vs Day (including full fixed night store cost!)
WITH sc AS (
    SELECT COALESCE(SUM(night_store_cost), 0.0) AS total_store_cost
    FROM v_store_nights
)
SELECT
    b.period,
    COUNT(*) AS orders,
    ROUND(SUM(b.gmv), 2) AS total_gmv,
    ROUND(SUM(b.discount), 2) AS total_discount,
    ROUND(SUM(b.refund_gmv), 2) AS total_refund_gmv,
    ROUND(SUM(b.net_gmv), 2) AS total_net_gmv,
    ROUND(SUM(b.goods_margin), 2) AS total_goods_margin,
    ROUND(SUM(b.delivery_fee), 2) AS total_delivery_fee,
    ROUND(SUM(b.net_revenue), 2) AS total_net_revenue,
    ROUND(SUM(b.rider_cost), 2) AS total_rider_cost,
    ROUND(SUM(b.packaging_cost), 2) AS total_packaging_cost,
    ROUND(CASE WHEN b.period = 'night' THEN (SELECT total_store_cost FROM sc) ELSE 0.0 END, 2) AS total_night_store_cost,
    ROUND(SUM(b.var_cm), 2) AS total_var_cm_ex_store,
    ROUND(SUM(b.var_cm) - CASE WHEN b.period = 'night' THEN (SELECT total_store_cost FROM sc) ELSE 0.0 END, 2) AS total_cm_ex_refund,
    ROUND(SUM(b.var_cm_after_ref_margin) - CASE WHEN b.period = 'night' THEN (SELECT total_store_cost FROM sc) ELSE 0.0 END, 2) AS total_cm_after_ref_margin
FROM base b
WHERE b.is_since_launch
GROUP BY b.period
ORDER BY b.period;

-- 2. Contribution margin by Hour Band (IST)
WITH sc AS (
    SELECT COALESCE(SUM(night_store_cost), 0.0) AS total_store_cost
    FROM v_store_nights
),
hb AS (
    SELECT
        CASE
            WHEN hour_ist BETWEEN 0 AND 3 THEN '00-04 (Night)'
            WHEN hour_ist BETWEEN 4 AND 5 THEN '04-06 (Closed)'
            WHEN hour_ist BETWEEN 6 AND 11 THEN '06-12 (Morning)'
            WHEN hour_ist BETWEEN 12 AND 16 THEN '12-17 (Afternoon)'
            WHEN hour_ist BETWEEN 17 AND 21 THEN '17-22 (Evening)'
            ELSE '22-24 (Late Eve)'
        END AS hour_band,
        *
    FROM base
    WHERE is_since_launch
)
SELECT
    hour_band,
    COUNT(*) AS orders,
    ROUND(AVG(gmv), 2) AS avg_gmv,
    ROUND(AVG(discount), 2) AS avg_discount,
    ROUND(AVG(delivery_fee), 2) AS avg_delivery_fee,
    ROUND(AVG(net_revenue), 2) AS avg_net_revenue,
    ROUND(AVG(rider_cost), 2) AS avg_rider_cost,
    ROUND(AVG(var_cm), 2) AS avg_var_cm_ex_store,
    ROUND(CASE WHEN hour_band = '00-04 (Night)' THEN (SELECT total_store_cost FROM sc) / COUNT(*) ELSE 0.0 END, 2) AS avg_store_cost,
    ROUND((SUM(var_cm) - CASE WHEN hour_band = '00-04 (Night)' THEN (SELECT total_store_cost FROM sc) ELSE 0.0 END) / COUNT(*), 2) AS avg_cm_total,
    ROUND(100.0 * AVG(CASE WHEN is_on_time THEN 1.0 ELSE 0.0 END), 2) AS on_time_pct
FROM hb
GROUP BY hour_band
ORDER BY hour_band;

-- 3. Night unit economics by City x Experiment Group (pooled city store cost/order)
WITH city_sc AS (
    SELECT city, SUM(night_store_cost) AS city_store_cost
    FROM v_store_nights
    GROUP BY city
),
city_ord AS (
    SELECT city, COUNT(*) AS city_night_orders
    FROM base
    WHERE is_since_launch AND is_night_ist
    GROUP BY city
)
SELECT
    b.city,
    b.experiment_group,
    COUNT(*) AS night_orders,
    ROUND(AVG(b.gmv), 2) AS avg_gmv,
    ROUND(AVG(b.delivery_fee), 2) AS avg_fee,
    ROUND(AVG(b.net_revenue), 2) AS avg_net_rev,
    ROUND(AVG(b.var_cm), 2) AS avg_var_cm,
    ROUND(MAX(cs.city_store_cost) / MAX(co.city_night_orders), 2) AS pooled_store_cost_per_ord,
    ROUND(AVG(b.var_cm) - (MAX(cs.city_store_cost) / MAX(co.city_night_orders)), 2) AS cm_per_ord_ex_refund,
    ROUND(AVG(b.var_cm_after_ref_margin) - (MAX(cs.city_store_cost) / MAX(co.city_night_orders)), 2) AS cm_per_ord_after_ref_margin
FROM base b
JOIN city_sc cs ON b.city = cs.city
JOIN city_ord co ON b.city = co.city
WHERE b.is_since_launch AND b.is_night_ist
GROUP BY b.city, b.experiment_group
ORDER BY b.city, b.experiment_group;

-- 4. Store-level night density & P&L (includes ZERO-order store-nights automatically!)
WITH sn AS (
    SELECT
        store_id,
        city,
        COUNT(*) AS nights,
        SUM(night_order_count) AS orders,
        SUM(night_store_cost) AS store_cost
    FROM v_store_nights
    GROUP BY store_id, city
),
ord AS (
    SELECT
        store_id,
        SUM(var_cm) AS sum_var_cm,
        AVG(var_cm) AS avg_var_cm,
        AVG(CASE WHEN is_on_time THEN 1.0 ELSE 0.0 END) AS ot_rate
    FROM base
    WHERE is_since_launch AND is_night_ist
    GROUP BY store_id
)
SELECT
    sn.store_id,
    sn.city,
    sn.nights,
    sn.orders,
    ROUND(1.0 * sn.orders / NULLIF(sn.nights, 0), 2) AS orders_per_night,
    ROUND(COALESCE(ord.avg_var_cm, 0.0), 2) AS avg_var_cm,
    ROUND(sn.store_cost / NULLIF(sn.orders, 0), 2) AS store_cost_per_ord,
    ROUND((COALESCE(ord.sum_var_cm, 0.0) - sn.store_cost) / NULLIF(sn.orders, 0), 2) AS cm_per_ord,
    ROUND(COALESCE(ord.sum_var_cm, 0.0) - sn.store_cost, 2) AS total_store_cm,
    ROUND(100.0 * COALESCE(ord.ot_rate, 0.0), 2) AS on_time_pct
FROM sn
LEFT JOIN ord ON sn.store_id = ord.store_id
ORDER BY total_store_cm ASC;

-- 5. Promo code drag on Night orders (NIGHT15 vs NONE)
SELECT
    promo_code,
    COUNT(*) AS night_orders,
    ROUND(AVG(gmv), 2) AS avg_gmv,
    ROUND(AVG(discount), 2) AS avg_discount,
    ROUND(AVG(delivery_fee), 2) AS avg_fee,
    ROUND(AVG(net_revenue), 2) AS avg_net_rev,
    ROUND(AVG(var_cm), 2) AS avg_var_cm
FROM base
WHERE is_since_launch AND is_night_ist
GROUP BY promo_code
ORDER BY promo_code;
