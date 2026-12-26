-- ============================================================
-- QUERY 04: EARLY DELINQUENCY SIGNALS
-- ============================================================
-- Business Question:
--   Which loan customers are showing early warning signs of
--   delinquency -- before they become NPAs -- so the bank
--   can intervene with restructuring, counseling, or enhanced
--   monitoring?
--
-- Risk Tiers:
--   NPA_CONFIRMED    → Already NPA (max_dpd > 90)
--   HIGH_RISK        → SMA-2 territory, multiple misses
--   EARLY_WARNING    → SMA-1 or DPD trending up with misses
--   WATCH            → SMA-0 with penalty history or rising DPD
--   CLEAN            → No delinquency signals
--
-- Key Insight:
--   Banks lose money fighting NPAs. The value is catching
--   SMA-0 customers who are trending toward SMA-2 before
--   the situation becomes unrecoverable.
--
-- Used by: Axis Bank, Citi, JP Morgan (credit risk teams)
-- SQL Features: CTEs, window functions, CASE, aggregation
-- ============================================================

WITH loan_payment_stats AS (
    SELECT
        lp.loan_id,
        l.customer_id,
        l.loan_type,
        l.principal_amount,
        l.outstanding_amount,
        l.interest_rate,
        l.emi_amount,
        l.is_collateralized,

        -- Delinquency metrics
        MAX(lp.dpd)                                         AS max_dpd,
        AVG(lp.dpd)                                         AS avg_dpd,
        SUM(CASE WHEN lp.payment_status = 'missed'
            THEN 1 ELSE 0 END)                              AS total_missed_emis,
        SUM(CASE WHEN lp.penalty_charged > 0
            THEN 1 ELSE 0 END)                              AS penalty_months,
        SUM(lp.penalty_charged)                             AS total_penalties_paid,
        COUNT(lp.payment_id)                                AS total_emi_payments,

        -- Recent trend: last 3 payments
        MAX(CASE WHEN lp.due_date >= (
                SELECT MAX(due_date) - INTERVAL '90 days'
                FROM loan_payments lp2
                WHERE lp2.loan_id = lp.loan_id)
            THEN lp.dpd ELSE 0 END)                         AS recent_max_dpd,

        -- How many of last 3 EMIs were missed
        SUM(CASE WHEN lp.payment_status = 'missed'
            AND lp.due_date >= (
                SELECT MAX(due_date) - INTERVAL '90 days'
                FROM loan_payments lp2
                WHERE lp2.loan_id = lp.loan_id)
            THEN 1 ELSE 0 END)                              AS recent_missed_emis

    FROM loan_payments lp
    JOIN loans l ON lp.loan_id = l.loan_id
    GROUP BY
        lp.loan_id, l.customer_id, l.loan_type, l.principal_amount,
        l.outstanding_amount, l.interest_rate, l.emi_amount, l.is_collateralized
),

-- Cross-signal: credit card stress at same time
card_stress AS (
    SELECT
        cp.customer_id,
        ROUND(AVG(cp.amount_paid / NULLIF(cp.statement_balance, 0)) * 100, 2)
                                                            AS avg_repayment_pct,
        SUM(CASE WHEN cp.payment_status = 'missed'
            THEN 1 ELSE 0 END)                              AS card_missed_payments
    FROM card_payments cp
    GROUP BY cp.customer_id
),

classified AS (
    SELECT
        lps.loan_id,
        lps.customer_id,
        c.full_name,
        c.occupation_type,
        c.city,
        lps.loan_type,
        ROUND(lps.principal_amount, 0)                             AS principal,
        ROUND(lps.outstanding_amount, 0)                           AS outstanding,
        lps.interest_rate,
        ROUND(lps.emi_amount, 0)                            AS emi_amount,
        lps.is_collateralized,
        lps.max_dpd,
        ROUND(lps.avg_dpd, 1)                               AS avg_dpd,
        lps.total_missed_emis,
        lps.penalty_months,
        ROUND(lps.total_penalties_paid, 0)                  AS total_penalties,
        lps.total_emi_payments,
        lps.recent_max_dpd,
        lps.recent_missed_emis,
        COALESCE(cs.avg_repayment_pct, 100)                 AS card_repayment_pct,
        COALESCE(cs.card_missed_payments, 0)                AS card_missed_payments,

        -- DPD classification (RBI standard)
        CASE
            WHEN lps.max_dpd > 90  THEN 'NPA'
            WHEN lps.max_dpd BETWEEN 61 AND 90 THEN 'SMA-2'
            WHEN lps.max_dpd BETWEEN 31 AND 60 THEN 'SMA-1'
            WHEN lps.max_dpd BETWEEN 1  AND 30 THEN 'SMA-0'
            ELSE 'CLEAN'
        END                                                 AS dpd_band,

        -- Risk tier: the actual intelligence
        CASE
            WHEN lps.max_dpd > 90
                THEN 'NPA_CONFIRMED'
            WHEN lps.max_dpd BETWEEN 61 AND 90
                OR (lps.total_missed_emis >= 3 AND lps.max_dpd > 30)
                THEN 'HIGH_RISK'
            WHEN lps.max_dpd BETWEEN 31 AND 60
                OR (lps.total_missed_emis >= 2 AND lps.recent_max_dpd > 0)
                OR (lps.recent_missed_emis >= 2)
                THEN 'EARLY_WARNING'
            WHEN lps.max_dpd BETWEEN 1 AND 30
                AND (lps.penalty_months > 0
                     OR lps.total_missed_emis >= 1
                     OR COALESCE(cs.avg_repayment_pct, 100) < 60)
                THEN 'WATCH'
            ELSE 'CLEAN'
        END                                                 AS delinquency_risk,

        -- Is cross-domain stress present?
        CASE
            WHEN COALESCE(cs.avg_repayment_pct, 100) < 60
              OR COALESCE(cs.card_missed_payments, 0) > 2
                THEN TRUE
            ELSE FALSE
        END                                                 AS has_credit_stress

    FROM loan_payment_stats lps
    JOIN customers c ON lps.customer_id = c.customer_id
    LEFT JOIN card_stress cs ON lps.customer_id = cs.customer_id
)

SELECT
    loan_id,
    customer_id,
    full_name,
    occupation_type,
    city,
    loan_type,
    principal,
    outstanding,
    interest_rate,
    emi_amount,
    is_collateralized,
    dpd_band,
    max_dpd,
    avg_dpd,
    total_missed_emis,
    penalty_months,
    total_penalties,
    recent_max_dpd,
    recent_missed_emis,
    card_repayment_pct,
    card_missed_payments,
    has_credit_stress,
    delinquency_risk
FROM classified
ORDER BY
    CASE delinquency_risk
        WHEN 'NPA_CONFIRMED' THEN 1
        WHEN 'HIGH_RISK'     THEN 2
        WHEN 'EARLY_WARNING' THEN 3
        WHEN 'WATCH'         THEN 4
        ELSE 5
    END,
    max_dpd DESC,
    total_missed_emis DESC;