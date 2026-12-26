-- ============================================================
-- QUERY 05: CROSS-DOMAIN STRESS SCORE
-- ============================================================
WITH

-- ── DOMAIN 1: LOAN DELINQUENCY SCORE ────────────────────────
loan_score AS (
    SELECT
        l.customer_id,
        ROUND(LEAST(100,
            CASE
                WHEN MAX(lp.dpd) > 90 THEN 60
                WHEN MAX(lp.dpd) > 60 THEN 45
                WHEN MAX(lp.dpd) > 30 THEN 30
                WHEN MAX(lp.dpd) > 0  THEN 15
                ELSE 0
            END
            + LEAST(25, SUM(CASE WHEN lp.payment_status = 'missed' THEN 5 ELSE 0 END))
            + LEAST(15, SUM(CASE WHEN lp.penalty_charged > 0 THEN 1 ELSE 0 END))
        ), 1)                                           AS loan_stress_score
    FROM loan_payments lp
    JOIN loans l ON lp.loan_id = l.loan_id
    GROUP BY l.customer_id
),

-- ── DOMAIN 2: CARD UTILIZATION & REPAYMENT ──────────────────
card_util AS (
    SELECT
        cc.customer_id,
        AVG(ct.amount / NULLIF(cc.credit_limit, 0))    AS avg_utilization_ratio
    FROM credit_cards cc
    JOIN card_transactions ct ON cc.card_id = ct.card_id
    GROUP BY cc.customer_id
),

card_payment_stats AS (
    SELECT
        cc.customer_id,
        AVG(cp.amount_paid / NULLIF(cp.statement_balance, 0))  AS avg_repayment_ratio,
        SUM(CASE WHEN cp.payment_status = 'missed' THEN 1 ELSE 0 END) AS missed_payments
    FROM credit_cards cc
    JOIN card_payments cp ON cc.card_id = cp.card_id
    GROUP BY cc.customer_id
),

card_score AS (
    SELECT
        cps.customer_id,
        ROUND(LEAST(100,
            -- Utilization (max 50 pts)
            LEAST(50, COALESCE(cu.avg_utilization_ratio, 0) * 50)
            -- Low repayment (max 35 pts)
            + CASE
                WHEN cps.avg_repayment_ratio < 0.3 THEN 35
                WHEN cps.avg_repayment_ratio < 0.6 THEN 20
                WHEN cps.avg_repayment_ratio < 0.9 THEN 8
                ELSE 0
              END
            -- Missed payments (max 15 pts)
            + LEAST(15, cps.missed_payments * 3)
        ), 1)                                           AS card_stress_score
    FROM card_payment_stats cps
    LEFT JOIN card_util cu ON cps.customer_id = cu.customer_id
),

-- ── DOMAIN 3: SPENDING PATTERN ──────────────────────────────
spend_stats AS (
    SELECT
        cc.customer_id,
        COUNT(*)                                        AS total_txns,
        SUM(CASE WHEN ct.mcc_group = 'cash_advance' THEN 1 ELSE 0 END)     AS cash_advance_count,
        SUM(CASE WHEN ct.mcc_group = 'essential'    THEN 1 ELSE 0 END)     AS essential_count,
        SUM(CASE WHEN ct.mcc_group = 'luxury'       THEN 1 ELSE 0 END)     AS luxury_count,
        SUM(CASE WHEN ct.mcc_category IN ('grocery', 'food_dining')
                 THEN 1 ELSE 0 END)                     AS food_count
    FROM credit_cards cc
    JOIN card_transactions ct ON cc.card_id = ct.card_id
    GROUP BY cc.customer_id
),

spend_score AS (
    SELECT
        customer_id,
        ROUND(LEAST(100,
            -- Cash advance share (max 50 pts)
            LEAST(50, cash_advance_count * 1.0 / NULLIF(total_txns, 0) * 100)
            -- Essential > luxury shift (max 30 pts)
            + LEAST(30, GREATEST(0,
                (essential_count - luxury_count) * 1.0 / NULLIF(total_txns, 0) * 60))
            -- Food/grocery survival spending (max 20 pts)
            + LEAST(20, food_count * 1.0 / NULLIF(total_txns, 0) * 40)
        ), 1)                                           AS spend_stress_score
    FROM spend_stats
),

-- ── DOMAIN 4: ACCOUNT HEALTH ─────────────────────────────────
account_score AS (
    SELECT
        a.customer_id,
        ROUND(LEAST(100,
            -- Low balance signal (max 50 pts)
            CASE
                WHEN MIN(t.balance_after) < 0                                THEN 50
                WHEN MIN(t.balance_after) < AVG(t.balance_after) * 0.10     THEN 35
                WHEN MIN(t.balance_after) < AVG(t.balance_after) * 0.25     THEN 20
                WHEN MIN(t.balance_after) < AVG(t.balance_after) * 0.50     THEN 10
                ELSE 0
            END
            -- Debit > credit ratio (max 30 pts)
            + CASE
                WHEN SUM(CASE WHEN t.transaction_type = 'debit'  THEN t.amount ELSE 0 END) >
                     SUM(CASE WHEN t.transaction_type = 'credit' THEN t.amount ELSE 0 END) * 1.5
                     THEN 30
                WHEN SUM(CASE WHEN t.transaction_type = 'debit'  THEN t.amount ELSE 0 END) >
                     SUM(CASE WHEN t.transaction_type = 'credit' THEN t.amount ELSE 0 END) * 1.2
                     THEN 15
                ELSE 0
              END
            -- Frequent small debits (max 20 pts)
            + LEAST(20,
                COUNT(*) FILTER (WHERE t.transaction_type = 'debit' AND t.amount < 500) / 10.0)
        ), 1)                                           AS account_stress_score
    FROM accounts a
    JOIN transactions t ON a.account_id = t.account_id
    GROUP BY a.customer_id
),

-- ── COMPOSITE ────────────────────────────────────────────────
composite AS (
    SELECT
        c.customer_id,
        c.full_name,
        c.occupation_type,
        c.city,
        COALESCE(ls.loan_stress_score,    0)            AS loan_score,
        COALESCE(cs.card_stress_score,    0)            AS card_score,
        COALESCE(ss.spend_stress_score,   0)            AS spend_score,
        COALESCE(ac.account_stress_score, 0)            AS account_score,
        (ls.loan_stress_score IS NOT NULL)::int         AS has_loan,
        (cs.card_stress_score IS NOT NULL)::int         AS has_card,
                ROUND(
            CASE
                WHEN ls.loan_stress_score IS NOT NULL
                 AND cs.card_stress_score IS NOT NULL
                THEN COALESCE(ls.loan_stress_score, 0) * 0.45
                   + COALESCE(cs.card_stress_score, 0) * 0.30
                   + COALESCE(ss.spend_stress_score, 0) * 0.25
                WHEN ls.loan_stress_score IS NOT NULL
                THEN ls.loan_stress_score
                WHEN cs.card_stress_score IS NOT NULL
                THEN COALESCE(cs.card_stress_score, 0) * 0.60
                   + COALESCE(ss.spend_stress_score, 0) * 0.40
                ELSE 0
            END
        , 1)                                            AS composite_stress_score
    FROM customers c
    LEFT JOIN loan_score    ls ON c.customer_id = ls.customer_id
    LEFT JOIN card_score    cs ON c.customer_id = cs.customer_id
    LEFT JOIN spend_score   ss ON c.customer_id = ss.customer_id
    LEFT JOIN account_score ac ON c.customer_id = ac.customer_id
)
SELECT CASE WHEN composite_stress_score >= 75 THEN 'CRITICAL'
            WHEN composite_stress_score >= 50 THEN 'HIGH'
            WHEN composite_stress_score >= 25 THEN 'MODERATE'
            ELSE 'LOW' END AS stress_band,
       COUNT(*) AS customers,
       COUNT(*) FILTER (WHERE has_loan = 0 AND has_card = 0) AS account_only
FROM composite
GROUP BY 1 ORDER BY 2 DESC;