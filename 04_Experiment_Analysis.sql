-- =============================================================================
-- 04_Experiment_Analysis.sql — SRM, Balance, ITT Readout, Novelty Decay,
-- City Heterogeneity & Daytime Halo Check (retains ALL assigned users!)
-- Prerequisite: run 02_Business_Questions.sql first (creates base & v_store_nights)
-- =============================================================================

-- 1. Sample Ratio Mismatch (SRM) check (expected 50/50 split)
SELECT
    experiment_group,
    COUNT(*) AS assigned_users,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 3) AS share_pct,
    ROUND(COUNT(*) - SUM(COUNT(*)) OVER () / 2.0, 1) AS diff_from_50pct
FROM experiment_assignment
GROUP BY experiment_group
ORDER BY experiment_group;

-- 2. Pre-launch covariate balance check (all assigned users, including 0-order users!)
WITH pre AS (
    SELECT
        customer_id,
        COUNT(*) AS pre_orders,
        SUM(gmv) AS pre_gmv,
        SUM(var_cm) AS pre_var_cm
    FROM base
    WHERE NOT is_since_launch
    GROUP BY customer_id
)
SELECT
    e.experiment_group,
    COUNT(*) AS assigned_users,
    ROUND(AVG(DATE_DIFF('day', CAST(c.signup_date AS DATE), CAST(e.assigned_at AS DATE))), 2) AS avg_signup_days,
    ROUND(AVG(COALESCE(p.pre_orders, 0)), 4) AS avg_pre_orders,
    ROUND(AVG(COALESCE(p.pre_gmv, 0.0)), 2) AS avg_pre_gmv,
    ROUND(AVG(COALESCE(p.pre_var_cm, 0.0)), 2) AS avg_pre_var_cm
FROM experiment_assignment e
JOIN customers c ON e.customer_id = c.customer_id
LEFT JOIN pre p ON e.customer_id = p.customer_id
GROUP BY e.experiment_group
ORDER BY e.experiment_group;

-- 3. Customer-level ITT table (retains zero-order users, ready for Welch t-test / CUPED)
CREATE OR REPLACE TEMP VIEW v_exp_user AS
SELECT
    e.customer_id,
    c.city,
    e.experiment_group,
    DATE_DIFF('day', CAST(c.signup_date AS DATE), CAST(e.assigned_at AS DATE)) AS signup_days,
    COUNT(CASE WHEN b.is_since_launch AND b.is_night_ist THEN 1 END) AS night_orders,
    MAX(CASE WHEN b.is_since_launch AND b.is_night_ist THEN 1 ELSE 0 END) AS night_converted,
    COALESCE(SUM(CASE WHEN b.is_since_launch AND b.is_night_ist THEN b.gmv ELSE 0.0 END), 0.0) AS night_gmv,
    COALESCE(SUM(CASE WHEN b.is_since_launch AND b.is_night_ist THEN b.var_cm ELSE 0.0 END), 0.0) AS night_var_cm,
    COUNT(CASE WHEN b.is_since_launch AND NOT b.is_night_ist THEN 1 END) AS day_orders,
    COALESCE(SUM(CASE WHEN b.is_since_launch AND NOT b.is_night_ist THEN b.gmv ELSE 0.0 END), 0.0) AS day_gmv,
    COALESCE(SUM(CASE WHEN b.is_since_launch THEN b.var_cm ELSE 0.0 END), 0.0) AS total_var_cm,
    COUNT(CASE WHEN NOT b.is_since_launch THEN 1 END) AS pre_orders
FROM experiment_assignment e
JOIN customers c ON e.customer_id = c.customer_id
LEFT JOIN base b ON e.customer_id = b.customer_id
GROUP BY e.customer_id, c.city, e.experiment_group, c.signup_date, e.assigned_at;

-- 4. Arm-level ITT summary + allocated fixed store cost per user (pro-rata by assigned share)
WITH sc AS (
    SELECT COALESCE(SUM(night_store_cost), 0.0) AS total_store_cost
    FROM v_store_nights
),
n_tot AS (
    SELECT COUNT(*) AS all_users FROM experiment_assignment
)
SELECT
    u.experiment_group,
    COUNT(*) AS assigned_users,
    ROUND(100.0 * AVG(u.night_converted), 3) AS night_conv_pct,
    ROUND(AVG(u.night_orders), 5) AS night_orders_per_user,
    ROUND(AVG(u.night_gmv), 2) AS night_gmv_per_user,
    ROUND(AVG(u.night_var_cm), 2) AS night_var_cm_per_user,
    ROUND(AVG(u.night_var_cm) - ((SELECT total_store_cost FROM sc) / (SELECT all_users FROM n_tot)), 2) AS night_cm_total_per_user_prorata,
    ROUND(AVG(u.day_orders), 5) AS day_orders_per_user,
    ROUND(AVG(u.night_orders + u.day_orders), 5) AS total_orders_per_user,
    ROUND(AVG(u.total_var_cm), 2) AS total_var_cm_per_user
FROM v_exp_user u
GROUP BY u.experiment_group
ORDER BY u.experiment_group;

-- 5. Week-by-week NOVELTY EFFECT readout (post-launch weeks dynamically numbered 1..N!)
WITH post_bounds AS (
    SELECT MIN(ist_date) AS launch_date FROM base WHERE is_since_launch
),
wk_orders AS (
    SELECT
        e.experiment_group,
        (DATE_DIFF('day', pb.launch_date, b.ist_date) // 7) + 1 AS launch_week,
        COUNT(*) AS night_orders
    FROM base b
    CROSS JOIN post_bounds pb
    JOIN experiment_assignment e ON b.customer_id = e.customer_id
    WHERE b.is_since_launch AND b.is_night_ist
    GROUP BY 1, 2
),
arm_sizes AS (
    SELECT experiment_group, COUNT(*) AS users
    FROM experiment_assignment
    GROUP BY experiment_group
),
piv AS (
    SELECT
        w.launch_week,
        MAX(CASE WHEN w.experiment_group = 'control' THEN 1.0 * w.night_orders / a.users END) AS ctrl_opu,
        MAX(CASE WHEN w.experiment_group = 'free_delivery' THEN 1.0 * w.night_orders / a.users END) AS treat_opu,
        MAX(CASE WHEN w.experiment_group = 'control' THEN w.night_orders END) AS ctrl_orders,
        MAX(CASE WHEN w.experiment_group = 'free_delivery' THEN w.night_orders END) AS treat_orders
    FROM wk_orders w
    JOIN arm_sizes a ON w.experiment_group = a.experiment_group
    GROUP BY w.launch_week
)
SELECT
    launch_week,
    ctrl_orders,
    treat_orders,
    ROUND(ctrl_opu, 5) AS ctrl_orders_per_user,
    ROUND(treat_opu, 5) AS treat_orders_per_user,
    ROUND(100.0 * (treat_opu / NULLIF(ctrl_opu, 0) - 1), 2) AS rel_lift_pct
FROM piv
ORDER BY launch_week;

-- 6. Experiment heterogeneity by city
SELECT
    city,
    experiment_group,
    COUNT(*) AS assigned_users,
    ROUND(AVG(night_orders), 4) AS night_orders_per_user,
    ROUND(AVG(night_var_cm), 2) AS night_var_cm_per_user,
    ROUND(AVG(day_orders), 4) AS day_orders_per_user
FROM v_exp_user
GROUP BY city, experiment_group
ORDER BY city, experiment_group;

-- 7. Daytime spillover / habit check (all assigned users — fixes 0-day-order survivorship bias!)
SELECT
    CASE WHEN night_converted = 1 THEN 'night_adopter' ELSE 'non_night' END AS segment,
    COUNT(*) AS users,
    ROUND(AVG(pre_orders), 4) AS avg_pre_day_orders,
    ROUND(AVG(day_orders), 4) AS avg_post_day_orders,
    ROUND(AVG(day_orders - pre_orders), 4) AS avg_day_order_delta
FROM v_exp_user
GROUP BY 1
ORDER BY 1;
