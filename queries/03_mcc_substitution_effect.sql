-- ============================================================
-- QUERY 03: MCC SUBSTITUTION EFFECT DETECTION
-- ============================================================
-- Business Question:
--   Which customers have shifted their spending from luxury/
--   discretionary categories to essential/survival categories
--   over the past 6 months? This behavioral shift is a leading
--   indicator of financial distress, preceding EMI defaults
--   by 2-3 months on average.
--
-- Method:
--   Compare each customer's MCC group spending mix in the
--   RECENT period (last 3 months) vs BASELINE period (3-6
--   months ago). A drop in luxury + rise in essential signals
--   the substitution effect.
--
--   We also normalize against the macro_index to filter out
--   portfolio-wide inflation effects.
--
-- Used by: Citi Bank, Axis Bank, JP Morgan, Revolut
-- SQL Features: CTEs, window functions, FILTER clause,
--               conditional aggregation, macro normalization
-- ============================================================

WITH customer_monthly_spend AS (
    SELECT
        ct.customer_id,
        DATE_TRUNC('month', ct.transaction_date)::DATE   AS spend_month,
        ct.mcc_group,
        SUM(ct.amount)                                    AS total_spend
    FROM card_transactions ct
    GROUP BY ct.customer_id, DATE_TRUNC('month', ct.transaction_date), ct.mcc_group
),

-- Define baseline and recent periods relative to latest data
periods AS (
    SELECT
        MAX(spend_month)                                  AS latest_month,
        MAX(spend_month) - INTERVAL '3 months'           AS recent_cutoff,
        MAX(spend_month) - INTERVAL '6 months'           AS baseline_cutoff
    FROM customer_monthly_spend
),

-- Customer spend by group in recent period (last 3 months)
recent_spend AS (
    SELECT
        cms.customer_id,
        SUM(CASE WHEN cms.mcc_group = 'luxury'
            THEN cms.total_spend ELSE 0 END)             AS recent_luxury,
        SUM(CASE WHEN cms.mcc_group = 'essential'
            THEN cms.total_spend ELSE 0 END)             AS recent_essential,
        SUM(CASE WHEN cms.mcc_group = 'cash_advance'
            THEN cms.total_spend ELSE 0 END)             AS recent_cash_advance,
        SUM(CASE WHEN cms.mcc_group = 'risk'
            THEN cms.total_spend ELSE 0 END)             AS recent_risk,
        SUM(cms.total_spend)                             AS recent_total
    FROM customer_monthly_spend cms, periods p
    WHERE cms.spend_month > p.recent_cutoff
    GROUP BY cms.customer_id
),

-- Customer spend by group in baseline period (3-6 months ago)
baseline_spend AS (
    SELECT
        cms.customer_id,
        SUM(CASE WHEN cms.mcc_group = 'luxury'
            THEN cms.total_spend ELSE 0 END)             AS baseline_luxury,
        SUM(CASE WHEN cms.mcc_group = 'essential'
            THEN cms.total_spend ELSE 0 END)             AS baseline_essential,
        SUM(CASE WHEN cms.mcc_group = 'cash_advance'
            THEN cms.total_spend ELSE 0 END)             AS baseline_cash_advance,
        SUM(cms.total_spend)                             AS baseline_total
    FROM customer_monthly_spend cms, periods p
    WHERE cms.spend_month > p.baseline_cutoff
      AND cms.spend_month <= p.recent_cutoff
    GROUP BY cms.customer_id
),

-- Portfolio-wide macro shift for normalization
macro_shift AS (
    SELECT
        AVG(CASE WHEN mi.mcc_group = 'essential'
            THEN mi.avg_spend ELSE NULL END)
            FILTER (WHERE mi.month > (SELECT recent_cutoff FROM periods))
                                                         AS macro_recent_essential,
        AVG(CASE WHEN mi.mcc_group = 'essential'
            THEN mi.avg_spend ELSE NULL END)
            FILTER (WHERE mi.month > (SELECT baseline_cutoff FROM periods)
                      AND mi.month <= (SELECT recent_cutoff FROM periods))
                                                         AS macro_baseline_essential,
        AVG(CASE WHEN mi.mcc_group = 'luxury'
            THEN mi.avg_spend ELSE NULL END)
            FILTER (WHERE mi.month > (SELECT recent_cutoff FROM periods))
                                                         AS macro_recent_luxury,
        AVG(CASE WHEN mi.mcc_group = 'luxury'
            THEN mi.avg_spend ELSE NULL END)
            FILTER (WHERE mi.month > (SELECT baseline_cutoff FROM periods)
                      AND mi.month <= (SELECT recent_cutoff FROM periods))
                                                         AS macro_baseline_luxury
    FROM macro_index mi
),

combined AS (
    SELECT
        c.customer_id,
        c.full_name,
        c.occupation_type,
        c.city,

        -- Recent period metrics
        ROUND(rs.recent_luxury, 2)                       AS recent_luxury_spend,
        ROUND(rs.recent_essential, 2)                    AS recent_essential_spend,
        ROUND(rs.recent_cash_advance, 2)                 AS recent_cash_advance,
        ROUND(rs.recent_risk, 2)                         AS recent_risk_spend,
        ROUND(rs.recent_total, 2)                        AS recent_total_spend,

        -- Baseline period metrics
        ROUND(bs.baseline_luxury, 2)                     AS baseline_luxury_spend,
        ROUND(bs.baseline_essential, 2)                  AS baseline_essential_spend,
        ROUND(bs.baseline_total, 2)                      AS baseline_total_spend,

        -- Share of spend by category (recent)
        ROUND(rs.recent_luxury
            / NULLIF(rs.recent_total, 0) * 100, 2)      AS recent_luxury_pct,
        ROUND(rs.recent_essential
            / NULLIF(rs.recent_total, 0) * 100, 2)      AS recent_essential_pct,

        -- Share of spend by category (baseline)
        ROUND(bs.baseline_luxury
            / NULLIF(bs.baseline_total, 0) * 100, 2)    AS baseline_luxury_pct,
        ROUND(bs.baseline_essential
            / NULLIF(bs.baseline_total, 0) * 100, 2)    AS baseline_essential_pct,

        -- Substitution shift scores
        ROUND((bs.baseline_luxury
            / NULLIF(bs.baseline_total, 0) * 100)
            - (rs.recent_luxury
            / NULLIF(rs.recent_total, 0) * 100), 2)     AS luxury_drop_pct,

        ROUND((rs.recent_essential
            / NULLIF(rs.recent_total, 0) * 100)
            - (bs.baseline_essential
            / NULLIF(bs.baseline_total, 0) * 100), 2)   AS essential_rise_pct,

        -- Macro normalization flag
        ROUND(ms.macro_recent_essential
            - ms.macro_baseline_essential, 2)            AS macro_essential_shift,
        ROUND(ms.macro_recent_luxury
            - ms.macro_baseline_luxury, 2)               AS macro_luxury_shift

    FROM customers c
    JOIN recent_spend rs      ON c.customer_id = rs.customer_id
    JOIN baseline_spend bs    ON c.customer_id = bs.customer_id
    CROSS JOIN macro_shift ms
)

SELECT
    customer_id,
    full_name,
    occupation_type,
    city,
    baseline_luxury_pct,
    recent_luxury_pct,
    luxury_drop_pct,
    baseline_essential_pct,
    recent_essential_pct,
    essential_rise_pct,
    recent_cash_advance,
    recent_risk_spend,
    recent_total_spend,
    macro_essential_shift,
    CASE
        WHEN essential_rise_pct > 0
         AND essential_rise_pct > macro_essential_shift * 2
         AND luxury_drop_pct > 5
         AND recent_cash_advance > 0
            THEN 'STRONG_SUBSTITUTION'
        WHEN essential_rise_pct > 0
         AND luxury_drop_pct > 5
            THEN 'MILD_SUBSTITUTION'
        WHEN recent_cash_advance > recent_total_spend * 0.05
            THEN 'CASH_ADVANCE_STRESS'
        WHEN recent_risk_spend > recent_total_spend * 0.10
            THEN 'LATE_STAGE_RISK'
        ELSE 'STABLE'
    END                                                   AS substitution_signal
FROM combined
WHERE recent_total_spend > 0
ORDER BY
    CASE
        WHEN essential_rise_pct > 0
         AND essential_rise_pct > macro_essential_shift * 2
         AND luxury_drop_pct > 5
         AND recent_cash_advance > 0     THEN 1
        WHEN essential_rise_pct > 0
         AND luxury_drop_pct > 5         THEN 2
        WHEN recent_cash_advance > recent_total_spend * 0.05 THEN 3
        WHEN recent_risk_spend > recent_total_spend * 0.10   THEN 4
        ELSE 5
    END,
    luxury_drop_pct DESC;