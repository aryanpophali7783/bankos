-- ============================================================
-- QUERY 01: DYNAMIC CUSTOMER SEGMENTATION
-- ============================================================
-- Business Question:
--   How do we classify customers into meaningful segments
--   based on actual observed financial behavior -- not just
--   what they told us at onboarding?
--
-- Segments (for customers with product activity):
--   ULTRA_HNI  → High balance + high AUM + clean repayment
--   HNI        → Moderate-high balance + investment portfolio
--   AFFLUENT   → Stable balance + credit card + loan repayment
--   MASS       → Low balance, basic product usage
--   AT_RISK    → Any segment showing multi-product stress
--
-- Engagement Tiers:
--   FULL         → Has credit card + loan + investment
--   PARTIAL      → Has some but not all products
--   ACCOUNT_ONLY → Only a savings/current account, no products
--
-- Key Design Decision:
--   ACCOUNT_ONLY customers are NOT scored for risk segments.
--   They are classified as UNCLASSIFIED. A customer with no
--   product activity cannot be meaningfully called stable or
--   at-risk — the bank simply does not have enough data yet.
--
-- Used by: Axis Bank, Citi, JP Morgan (CRM & targeting)
-- SQL Features: CTEs, CASE, aggregation, multi-table join
-- ============================================================

CREATE OR REPLACE VIEW bankos.v_customer_segmentation AS

WITH account_summary AS (
    SELECT
        customer_id,
        AVG(current_balance)                        AS avg_balance,
        MAX(current_balance)                        AS peak_balance
    FROM accounts
    GROUP BY customer_id
),

card_summary AS (
    SELECT
        cp.customer_id,
        COUNT(DISTINCT cp.card_id)                  AS num_cards,
        ROUND(AVG(cp.amount_paid / NULLIF(cp.statement_balance, 0)) * 100, 2)
                                                    AS avg_repayment_pct,
        SUM(CASE WHEN cp.payment_status = 'missed' THEN 1 ELSE 0 END)
                                                    AS missed_payments
    FROM card_payments cp
    GROUP BY cp.customer_id
),

loan_summary AS (
    SELECT
        customer_id,
        COUNT(DISTINCT loan_id)                     AS num_loans,
        MAX(dpd)                                    AS max_dpd,
        SUM(CASE WHEN payment_status = 'missed' THEN 1 ELSE 0 END)
                                                    AS missed_emis
    FROM loan_payments
    GROUP BY customer_id
),

investment_summary AS (
    SELECT
        h.customer_id,
        SUM(h.quantity * h.current_price)           AS total_aum,
        COUNT(DISTINCT h.holding_id)                AS num_holdings
    FROM holdings h
    GROUP BY h.customer_id
),

-- Captures which products each customer actually has
product_engagement AS (
    SELECT
        c.customer_id,
        CASE
            WHEN cc.customer_id IS NOT NULL
             AND l.customer_id  IS NOT NULL
             AND i.customer_id  IS NOT NULL THEN 'FULL'
            WHEN cc.customer_id IS NULL
             AND l.customer_id  IS NULL
             AND i.customer_id  IS NULL THEN 'ACCOUNT_ONLY'
            ELSE 'PARTIAL'
        END                                         AS engagement_tier,
        CASE
            WHEN cc.customer_id IS NOT NULL THEN TRUE ELSE FALSE
        END                                         AS has_card,
        CASE
            WHEN l.customer_id  IS NOT NULL THEN TRUE ELSE FALSE
        END                                         AS has_loan,
        CASE
            WHEN i.customer_id  IS NOT NULL THEN TRUE ELSE FALSE
        END                                         AS has_investment
    FROM customers c
    LEFT JOIN (SELECT DISTINCT customer_id FROM credit_cards)  cc ON c.customer_id = cc.customer_id
    LEFT JOIN (SELECT DISTINCT customer_id FROM loans)          l ON c.customer_id = l.customer_id
    LEFT JOIN (SELECT DISTINCT customer_id FROM investments)    i ON c.customer_id = i.customer_id
),

combined AS (
    SELECT
        c.customer_id,
        c.full_name,
        c.occupation_type,
        c.city,
        COALESCE(a.avg_balance, 0)                  AS avg_balance,
        COALESCE(cs.avg_repayment_pct, 100)         AS avg_repayment_pct,
        COALESCE(cs.missed_payments, 0)             AS missed_card_payments,
        COALESCE(ls.max_dpd, 0)                     AS max_dpd,
        COALESCE(ls.missed_emis, 0)                 AS missed_emis,
        COALESCE(inv.total_aum, 0)                  AS total_aum,
        COALESCE(inv.num_holdings, 0)               AS num_holdings,
        pe.engagement_tier,
        pe.has_card,
        pe.has_loan,
        pe.has_investment
    FROM customers c
    LEFT JOIN account_summary    a   ON c.customer_id = a.customer_id
    LEFT JOIN card_summary       cs  ON c.customer_id = cs.customer_id
    LEFT JOIN loan_summary       ls  ON c.customer_id = ls.customer_id
    LEFT JOIN investment_summary inv ON c.customer_id = inv.customer_id
    LEFT JOIN product_engagement pe  ON c.customer_id = pe.customer_id
)

SELECT
    customer_id,
    full_name,
    occupation_type,
    city,
    engagement_tier,
    has_card,
    has_loan,
    has_investment,
    ROUND(avg_balance, 2)                           AS avg_balance,
    ROUND(total_aum, 2)                             AS total_aum,
    ROUND(avg_repayment_pct, 2)                     AS repayment_pct,
    max_dpd,
    missed_emis,

    CASE
        -- ACCOUNT_ONLY customers are not scored
        WHEN engagement_tier = 'ACCOUNT_ONLY'
            THEN 'UNCLASSIFIED'
        WHEN (missed_card_payments > 2 OR missed_emis > 2 OR max_dpd > 60)
            THEN 'AT_RISK'
        WHEN (avg_balance > 500000 AND total_aum > 1000000 AND max_dpd = 0)
            THEN 'ULTRA_HNI'
        WHEN (avg_balance > 200000 AND total_aum > 200000 AND missed_emis = 0)
            THEN 'HNI'
        WHEN (avg_balance > 50000 AND avg_repayment_pct > 70)
            THEN 'AFFLUENT'
        ELSE 'MASS'
    END                                             AS customer_segment,

    CASE
        WHEN engagement_tier = 'ACCOUNT_ONLY' THEN 'N/A'
        WHEN max_dpd = 0                      THEN 'CLEAN'
        WHEN max_dpd BETWEEN 1  AND 30        THEN 'SMA-0'
        WHEN max_dpd BETWEEN 31 AND 60        THEN 'SMA-1'
        WHEN max_dpd BETWEEN 61 AND 90        THEN 'SMA-2'
        ELSE 'NPA'
    END                                             AS dpd_classification

FROM combined
ORDER BY
    engagement_tier,
    total_aum DESC,
    avg_balance DESC;








