-- ============================================================
-- QUERY 08: PORTFOLIO CONCENTRATION RISK
-- ============================================================
-- Business Question:
--   Which customers are heavily concentrated in a single holding,
--   and is that concentration organic (a deliberate, healthy bet)
--   or reckless (combined with loan stress or pledged collateral)?
--
-- Definitions:
--   Holding value   = quantity * current_price
--   Concentrated    = largest single holding >= 50% of portfolio
--   Stress signal   = loan max DPD > 30  OR  >= 30% of portfolio pledged
--   HHI             = sum of squared holding weights (1.0 = one asset)
-- ============================================================

WITH holding_values AS (
    SELECT
        holding_id,
        customer_id,
        asset_name,
        asset_type,
        is_collateralized,
        quantity * current_price                        AS value
    FROM holdings
),

portfolio AS (
    SELECT
        customer_id,
        SUM(value)                                      AS total_aum,
        COUNT(*)                                        AS num_holdings,
        SUM(value) FILTER (WHERE is_collateralized)     AS pledged_value
    FROM holding_values
    GROUP BY customer_id
),

top_holding AS (
    SELECT DISTINCT ON (customer_id)
        customer_id,
        asset_name                                      AS top_asset,
        asset_type                                      AS top_asset_type,
        value                                           AS top_value
    FROM holding_values
    ORDER BY customer_id, value DESC
),

hhi AS (
    SELECT
        hv.customer_id,
        SUM(POWER(hv.value / NULLIF(p.total_aum, 0), 2)) AS hhi
    FROM holding_values hv
    JOIN portfolio p ON hv.customer_id = p.customer_id
    GROUP BY hv.customer_id
),

loan_dpd AS (
    SELECT loan_id, MAX(dpd) AS max_dpd
    FROM loan_payments
    GROUP BY loan_id
),

loan_stress AS (
    SELECT
        l.customer_id,
        SUM(l.outstanding_amount)                       AS outstanding_loan,
        MAX(ld.max_dpd)                                 AS max_dpd
    FROM loans l
    JOIN loan_dpd ld ON l.loan_id = ld.loan_id
    WHERE l.outstanding_amount > 0
    GROUP BY l.customer_id
),

combined AS (
    SELECT
        c.customer_id,
        c.full_name,
        c.occupation_type,
        p.total_aum,
        p.num_holdings,
        th.top_asset,
        th.top_asset_type,
        ROUND(100.0 * th.top_value / NULLIF(p.total_aum, 0), 1)  AS top_holding_pct,
        ROUND(h.hhi::numeric, 3)                                  AS hhi,
        ROUND(100.0 * COALESCE(p.pledged_value, 0)
              / NULLIF(p.total_aum, 0), 1)                        AS pledged_pct,
        COALESCE(ls.outstanding_loan, 0)                          AS outstanding_loan,
        COALESCE(ls.max_dpd, 0)                                   AS max_dpd
    FROM customers c
    JOIN portfolio p       ON c.customer_id = p.customer_id
    JOIN top_holding th    ON c.customer_id = th.customer_id
    JOIN hhi h             ON c.customer_id = h.customer_id
    LEFT JOIN loan_stress ls ON c.customer_id = ls.customer_id
)

SELECT
    customer_id,
    full_name,
    occupation_type,
    ROUND(total_aum, 0)                                 AS total_aum,
    num_holdings,
    top_asset,
    top_asset_type,
    top_holding_pct,
    hhi,
    pledged_pct,
    ROUND(outstanding_loan, 0)                          AS outstanding_loan,
    max_dpd,

    CASE
        WHEN num_holdings = 1
            THEN 'SINGLE_HOLDING'
        WHEN top_holding_pct >= 50
             AND (max_dpd > 30 OR pledged_pct >= 30)
            THEN 'RECKLESS_CONCENTRATION'
        WHEN top_holding_pct >= 50
            THEN 'ORGANIC_CONCENTRATION'
        ELSE 'DIVERSIFIED'
    END                                                 AS concentration_class

FROM combined
ORDER BY
    CASE
        WHEN num_holdings = 1 THEN 4
        WHEN top_holding_pct >= 50 AND (max_dpd > 30 OR pledged_pct >= 30) THEN 1
        WHEN top_holding_pct >= 50 THEN 2
        ELSE 3
    END,
    top_holding_pct DESC;