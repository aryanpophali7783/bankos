-- ============================================================
-- QUERY 06: AUM VS NPA CONFLICT
-- ============================================================
-- Business Question:
--   Where does forcing loan recovery destroy more relationship
--   value than the loan itself is worth? Customers who are
--   delinquent on loans but hold significant AUM with the bank
--   need a different strategy — restructuring, not collections.
--
-- Conflict Zones:
--   PROTECT_RELATIONSHIP  → AUM >> outstanding loan. Recovery
--                           action risks losing far more in
--                           deposits/investments than is owed.
--   MONITOR               → AUM and loan exposure are comparable.
--                           Tread carefully.
--   PURSUE_RECOVERY       → Loan exposure >> AUM. Standard
--                           collections approach is appropriate.
--   NO_CONFLICT           → Customer is not delinquent. No action
--                           needed on this dimension.
--
-- SQL Features: CTEs, LEFT JOIN, CASE, ratio analysis
-- ============================================================

WITH loan_exposure AS (
    SELECT
        l.customer_id,
        SUM(l.outstanding_amount)                       AS total_outstanding,
        SUM(l.principal_amount)                         AS total_principal,
        MAX(pd.max_dpd)                                 AS max_dpd,
        SUM(pd.missed_emis)                             AS total_missed_emis,
        CASE
            WHEN MAX(pd.max_dpd) > 90  THEN 'NPA'
            WHEN MAX(pd.max_dpd) > 60  THEN 'SMA-2'
            WHEN MAX(pd.max_dpd) > 30  THEN 'SMA-1'
            WHEN MAX(pd.max_dpd) > 0   THEN 'SMA-0'
            ELSE 'CLEAN'
        END                                             AS loan_status_band
    FROM loans l
    JOIN (
        SELECT loan_id,
               MAX(dpd) AS max_dpd,
               SUM(CASE WHEN payment_status = 'missed' THEN 1 ELSE 0 END) AS missed_emis
        FROM loan_payments
        GROUP BY loan_id
    ) pd ON l.loan_id = pd.loan_id
    WHERE l.outstanding_amount > 0
    GROUP BY l.customer_id
),
investment_aum AS (
    SELECT
        h.customer_id,
        SUM(h.quantity * h.current_price)               AS total_aum,
        COUNT(DISTINCT h.holding_id)                    AS num_investments,
        SUM(CASE WHEN h.asset_type = 'mutual_fund'
            THEN h.quantity * h.current_price ELSE 0 END) AS mf_aum,
        SUM(CASE WHEN h.asset_type = 'equity'
            THEN h.quantity * h.current_price ELSE 0 END) AS stock_aum,
        SUM(CASE WHEN h.asset_type = 'fd'
            THEN h.quantity * h.current_price ELSE 0 END) AS fd_aum
    FROM holdings h
    GROUP BY h.customer_id
),

account_deposits AS (
    SELECT
        customer_id,
        SUM(current_balance)                            AS total_deposits
    FROM accounts
    GROUP BY customer_id
),

combined AS (
    SELECT
        c.customer_id,
        c.full_name,
        c.occupation_type,
        c.city,
        le.total_outstanding,
        le.total_principal,
        le.max_dpd,
        le.total_missed_emis,
        le.loan_status_band,
        COALESCE(ia.total_aum, 0)                       AS investment_aum,
        COALESCE(ia.num_investments, 0)                 AS num_investments,
        COALESCE(ia.mf_aum, 0)                          AS mf_aum,
        COALESCE(ia.stock_aum, 0)                       AS stock_aum,
        COALESCE(ia.fd_aum, 0)                          AS fd_aum,
        COALESCE(ad.total_deposits, 0)                  AS account_deposits,
        -- Total relationship value at risk
        COALESCE(ia.total_aum, 0)
            + COALESCE(ad.total_deposits, 0)            AS total_relationship_value,
        -- The conflict ratio: how much value vs how much is owed
        CASE
            WHEN le.total_outstanding > 0
            THEN ROUND(
                (COALESCE(ia.total_aum, 0) + COALESCE(ad.total_deposits, 0))
                / le.total_outstanding, 2)
            ELSE NULL
        END                                             AS relationship_to_loan_ratio
    FROM customers c
    JOIN loan_exposure le ON c.customer_id = le.customer_id
    LEFT JOIN investment_aum ia ON c.customer_id = ia.customer_id
    LEFT JOIN account_deposits ad ON c.customer_id = ad.customer_id
)

SELECT
    customer_id,
    full_name,
    occupation_type,
    city,
    loan_status_band,
    max_dpd,
    total_missed_emis,
    ROUND(total_outstanding, 0)                         AS outstanding_loan,
    ROUND(investment_aum, 0)                            AS investment_aum,
    ROUND(account_deposits, 0)                          AS account_deposits,
    ROUND(total_relationship_value, 0)                  AS total_relationship_value,
    relationship_to_loan_ratio,

    -- Conflict classification
    CASE
        WHEN loan_status_band = 'CLEAN'
            THEN 'NO_CONFLICT'
        WHEN loan_status_band IN ('NPA', 'SMA-2', 'SMA-1', 'SMA-0')
             AND relationship_to_loan_ratio >= 3
            THEN 'PROTECT_RELATIONSHIP'
        WHEN loan_status_band IN ('NPA', 'SMA-2', 'SMA-1', 'SMA-0')
             AND relationship_to_loan_ratio BETWEEN 1 AND 3
            THEN 'MONITOR'
        WHEN loan_status_band IN ('NPA', 'SMA-2', 'SMA-1', 'SMA-0')
             AND relationship_to_loan_ratio < 1
            THEN 'PURSUE_RECOVERY'
        ELSE 'NO_CONFLICT'
    END                                                 AS conflict_zone,

    -- Net position: what the bank stands to lose net of the loan
    ROUND(total_relationship_value - total_outstanding, 0) AS net_relationship_value

FROM combined
ORDER BY
    CASE loan_status_band
        WHEN 'NPA'   THEN 1
        WHEN 'SMA-2' THEN 2
        WHEN 'SMA-1' THEN 3
        WHEN 'SMA-0' THEN 4
        ELSE 5
    END,
    relationship_to_loan_ratio DESC NULLS LAST;