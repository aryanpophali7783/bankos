-- ============================================================
-- QUERY 02: CREDIT UTILIZATION TRENDS & TRANSACTOR vs REVOLVER
-- ============================================================
-- Business Question:
--   Which customers are genuinely at risk due to high credit
--   utilization, and which are simply high-volume transactors
--   who pay in full? Can we classify each customer dynamically?
--
-- Key Logic:
--   - Utilization = statement_balance / credit_limit
--   - Transactor  = avg repayment >= 95% of statement balance
--   - Revolver    = carries forward balance month over month
--   - At-Risk     = high utilization + low repayment + rising trend
--
-- Used by: Citi Bank, Axis Bank, Revolut, JP Morgan
-- SQL Features: Window functions, CTEs, CASE, rolling averages
-- ============================================================

WITH monthly_utilization AS (
    SELECT
        cp.customer_id,
        cp.card_id,
        cp.billing_month,
        cc.credit_limit,
        cp.statement_balance,
        cp.amount_paid,
        cp.payment_status,

        -- Utilization rate this month
        ROUND(cp.statement_balance / NULLIF(cc.credit_limit, 0) * 100, 2)
            AS utilization_pct,

        -- Repayment rate this month
        ROUND(cp.amount_paid / NULLIF(cp.statement_balance, 0) * 100, 2)
            AS repayment_pct,

        -- Carried forward balance
        ROUND(cp.statement_balance - cp.amount_paid, 2)
            AS carried_balance

    FROM card_payments cp
    JOIN credit_cards cc ON cp.card_id = cc.card_id
),

customer_aggregates AS (
    SELECT
        customer_id,

        -- Average utilization across all months
        ROUND(AVG(utilization_pct), 2)              AS avg_utilization_pct,

        -- Peak utilization ever recorded
        ROUND(MAX(utilization_pct), 2)              AS peak_utilization_pct,

        -- Average repayment rate
        ROUND(AVG(repayment_pct), 2)                AS avg_repayment_pct,

        -- Total months with missed payments
        SUM(CASE WHEN payment_status = 'missed'
            THEN 1 ELSE 0 END)                      AS missed_payment_months,

        -- Total months with minimum-only payment
        SUM(CASE WHEN payment_status = 'minimum'
            THEN 1 ELSE 0 END)                      AS minimum_payment_months,

        -- Average carried balance (how much debt rolls forward)
        ROUND(AVG(carried_balance), 2)              AS avg_carried_balance,

        -- Total billing months observed
        COUNT(*)                                    AS total_months_observed,

        -- Most recent utilization (last 3 months average)
        ROUND(AVG(utilization_pct) FILTER (
            WHERE billing_month >= (
                SELECT MAX(billing_month) - INTERVAL '3 months'
                FROM card_payments
            )
        ), 2)                                       AS recent_utilization_pct

    FROM monthly_utilization
    GROUP BY customer_id
),

classified AS (
    SELECT
        ca.customer_id,
        c.full_name,
        c.occupation_type,
        ca.avg_utilization_pct,
        ca.peak_utilization_pct,
        ca.recent_utilization_pct,
        ca.avg_repayment_pct,
        ca.avg_carried_balance,
        ca.missed_payment_months,
        ca.minimum_payment_months,
        ca.total_months_observed,

        -- Transactor vs Revolver classification
        CASE
            WHEN ca.avg_repayment_pct >= 95
                THEN 'TRANSACTOR'
            WHEN ca.avg_repayment_pct >= 60
                THEN 'SOFT_REVOLVER'
            ELSE
                'REVOLVER'
        END                                         AS payment_behavior,

        -- Risk classification combining utilization + repayment
        CASE
            WHEN ca.missed_payment_months > 2
                THEN 'HIGH_RISK'
            WHEN ca.avg_utilization_pct > 80
                AND ca.avg_repayment_pct < 60
                THEN 'HIGH_RISK'
            WHEN ca.avg_utilization_pct > 80
                AND ca.avg_repayment_pct >= 95
                THEN 'HIGH_UTILIZATION_LOW_RISK'
            WHEN ca.avg_utilization_pct BETWEEN 50 AND 80
                AND ca.avg_repayment_pct < 70
                THEN 'MODERATE_RISK'
            WHEN ca.recent_utilization_pct > ca.avg_utilization_pct * 1.3
                THEN 'RISING_RISK'
            ELSE
                'LOW_RISK'
        END                                         AS risk_classification

    FROM customer_aggregates ca
    JOIN customers c ON ca.customer_id = c.customer_id
)

SELECT
    customer_id,
    full_name,
    occupation_type,
    avg_utilization_pct,
    peak_utilization_pct,
    recent_utilization_pct,
    avg_repayment_pct,
    avg_carried_balance,
    missed_payment_months,
    payment_behavior,
    risk_classification
FROM classified
ORDER BY
    CASE risk_classification
        WHEN 'HIGH_RISK'                  THEN 1
        WHEN 'RISING_RISK'                THEN 2
        WHEN 'MODERATE_RISK'              THEN 3
        WHEN 'HIGH_UTILIZATION_LOW_RISK'  THEN 4
        ELSE 5
    END,
    avg_utilization_pct DESC;