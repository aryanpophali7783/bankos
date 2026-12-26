-- 11_views.sql: permanent views for the dashboard (schema: bankos)

-- ===== v_stress_score (Query 05, repaired: account signal removed from composite) =====
DROP VIEW IF EXISTS bankos.v_stress_score;
CREATE VIEW bankos.v_stress_score AS
WITH loan_score AS (
    SELECT l.customer_id,
           ROUND(LEAST(100,
               CASE WHEN MAX(lp.dpd) > 90 THEN 60
                    WHEN MAX(lp.dpd) > 60 THEN 45
                    WHEN MAX(lp.dpd) > 30 THEN 30
                    WHEN MAX(lp.dpd) > 0  THEN 15 ELSE 0 END
               + LEAST(25, SUM(CASE WHEN lp.payment_status = 'missed' THEN 5 ELSE 0 END))
               + LEAST(15, SUM(CASE WHEN lp.penalty_charged > 0 THEN 1 ELSE 0 END))
           ), 1) AS loan_stress_score
    FROM loan_payments lp JOIN loans l ON lp.loan_id = l.loan_id
    GROUP BY l.customer_id
),
card_util AS (
    SELECT cc.customer_id, AVG(ct.amount / NULLIF(cc.credit_limit, 0)) AS avg_util
    FROM credit_cards cc JOIN card_transactions ct ON cc.card_id = ct.card_id
    GROUP BY cc.customer_id
),
card_pay AS (
    SELECT cc.customer_id,
           AVG(cp.amount_paid / NULLIF(cp.statement_balance, 0)) AS avg_repay,
           SUM(CASE WHEN cp.payment_status = 'missed' THEN 1 ELSE 0 END) AS missed
    FROM credit_cards cc JOIN card_payments cp ON cc.card_id = cp.card_id
    GROUP BY cc.customer_id
),
card_score AS (
    SELECT p.customer_id,
           ROUND(LEAST(100,
               LEAST(50, COALESCE(u.avg_util, 0) * 50)
               + CASE WHEN p.avg_repay < 0.3 THEN 35
                      WHEN p.avg_repay < 0.6 THEN 20
                      WHEN p.avg_repay < 0.9 THEN 8 ELSE 0 END
               + LEAST(15, p.missed * 3)
           ), 1) AS card_stress_score
    FROM card_pay p LEFT JOIN card_util u ON p.customer_id = u.customer_id
),
spend_stats AS (
    SELECT cc.customer_id, COUNT(*) AS total_txns,
           SUM(CASE WHEN ct.mcc_group = 'cash_advance' THEN 1 ELSE 0 END) AS cash_adv,
           SUM(CASE WHEN ct.mcc_group = 'essential'    THEN 1 ELSE 0 END) AS essential,
           SUM(CASE WHEN ct.mcc_group = 'luxury'       THEN 1 ELSE 0 END) AS luxury,
           SUM(CASE WHEN ct.mcc_category IN ('grocery','food_dining') THEN 1 ELSE 0 END) AS food
    FROM credit_cards cc JOIN card_transactions ct ON cc.card_id = ct.card_id
    GROUP BY cc.customer_id
),
spend_score AS (
    SELECT customer_id,
           ROUND(LEAST(100,
               LEAST(50, cash_adv * 1.0 / NULLIF(total_txns, 0) * 100)
               + LEAST(30, GREATEST(0, (essential - luxury) * 1.0 / NULLIF(total_txns, 0) * 60))
               + LEAST(20, food * 1.0 / NULLIF(total_txns, 0) * 40)
           ), 1) AS spend_stress_score
    FROM spend_stats
),
account_score AS (
    SELECT a.customer_id,
           ROUND(LEAST(100,
               CASE WHEN MIN(t.balance_after) < 0 THEN 50
                    WHEN MIN(t.balance_after) < AVG(t.balance_after) * 0.10 THEN 35
                    WHEN MIN(t.balance_after) < AVG(t.balance_after) * 0.25 THEN 20
                    WHEN MIN(t.balance_after) < AVG(t.balance_after) * 0.50 THEN 10 ELSE 0 END
               + CASE WHEN SUM(CASE WHEN t.transaction_type='debit'  THEN t.amount ELSE 0 END) >
                           SUM(CASE WHEN t.transaction_type='credit' THEN t.amount ELSE 0 END) * 1.5 THEN 30
                      WHEN SUM(CASE WHEN t.transaction_type='debit'  THEN t.amount ELSE 0 END) >
                           SUM(CASE WHEN t.transaction_type='credit' THEN t.amount ELSE 0 END) * 1.2 THEN 15
                      ELSE 0 END
               + LEAST(20, COUNT(*) FILTER (WHERE t.transaction_type='debit' AND t.amount < 500) / 10.0)
           ), 1) AS account_stress_score
    FROM accounts a JOIN transactions t ON a.account_id = t.account_id
    GROUP BY a.customer_id
),
composite AS (
    SELECT c.customer_id, c.full_name, c.occupation_type, c.city,
           COALESCE(ls.loan_stress_score, 0)    AS loan_score,
           COALESCE(cs.card_stress_score, 0)    AS card_score,
           COALESCE(ss.spend_stress_score, 0)   AS spend_score,
           COALESCE(ac.account_stress_score, 0) AS account_score_diagnostic,
           (ls.loan_stress_score IS NOT NULL)::int AS has_loan,
           (cs.card_stress_score IS NOT NULL)::int AS has_card,
           ROUND(CASE
               WHEN ls.loan_stress_score IS NOT NULL AND cs.card_stress_score IS NOT NULL
                   THEN ls.loan_stress_score * 0.45 + cs.card_stress_score * 0.30
                        + COALESCE(ss.spend_stress_score, 0) * 0.25
               WHEN ls.loan_stress_score IS NOT NULL THEN ls.loan_stress_score
               WHEN cs.card_stress_score IS NOT NULL
                   THEN cs.card_stress_score * 0.60 + COALESCE(ss.spend_stress_score, 0) * 0.40
               ELSE 0 END, 1) AS composite_stress_score
    FROM customers c
    LEFT JOIN loan_score    ls ON c.customer_id = ls.customer_id
    LEFT JOIN card_score    cs ON c.customer_id = cs.customer_id
    LEFT JOIN spend_score   ss ON c.customer_id = ss.customer_id
    LEFT JOIN account_score ac ON c.customer_id = ac.customer_id
)
SELECT *,
       CASE WHEN composite_stress_score >= 75 THEN 'CRITICAL'
            WHEN composite_stress_score >= 50 THEN 'HIGH'
            WHEN composite_stress_score >= 25 THEN 'MODERATE'
            ELSE 'LOW' END AS stress_band
FROM composite;

-- ===== v_aum_npa_conflict (Query 06, with the 35x inflation fix) =====
DROP VIEW IF EXISTS bankos.v_aum_npa_conflict;
CREATE VIEW bankos.v_aum_npa_conflict AS
WITH loan_exposure AS (
    SELECT l.customer_id,
           SUM(l.outstanding_amount) AS total_outstanding,
           MAX(pd.max_dpd)           AS max_dpd,
           SUM(pd.missed_emis)       AS total_missed_emis,
           CASE WHEN MAX(pd.max_dpd) > 90 THEN 'NPA'
                WHEN MAX(pd.max_dpd) > 60 THEN 'SMA-2'
                WHEN MAX(pd.max_dpd) > 30 THEN 'SMA-1'
                WHEN MAX(pd.max_dpd) > 0  THEN 'SMA-0'
                ELSE 'CLEAN' END AS loan_status_band
    FROM loans l
    JOIN (SELECT loan_id, MAX(dpd) AS max_dpd,
                 SUM(CASE WHEN payment_status = 'missed' THEN 1 ELSE 0 END) AS missed_emis
          FROM loan_payments GROUP BY loan_id) pd ON l.loan_id = pd.loan_id
    WHERE l.outstanding_amount > 0
    GROUP BY l.customer_id
),
aum AS (
    SELECT customer_id, SUM(quantity * current_price) AS investment_aum
    FROM holdings GROUP BY customer_id
),
deposits AS (
    SELECT customer_id, SUM(current_balance) AS account_deposits
    FROM accounts GROUP BY customer_id
),
combined AS (
    SELECT c.customer_id, c.full_name, c.occupation_type, c.city,
           le.loan_status_band, le.max_dpd, le.total_missed_emis,
           le.total_outstanding AS outstanding_loan,
           COALESCE(a.investment_aum, 0)    AS investment_aum,
           COALESCE(d.account_deposits, 0)  AS account_deposits,
           COALESCE(a.investment_aum, 0) + COALESCE(d.account_deposits, 0) AS total_relationship_value
    FROM customers c
    JOIN loan_exposure le ON c.customer_id = le.customer_id
    LEFT JOIN aum a      ON c.customer_id = a.customer_id
    LEFT JOIN deposits d ON c.customer_id = d.customer_id
)
SELECT customer_id, full_name, occupation_type, city, loan_status_band, max_dpd,
       total_missed_emis, ROUND(outstanding_loan, 0) AS outstanding_loan,
       ROUND(investment_aum, 0) AS investment_aum,
       ROUND(account_deposits, 0) AS account_deposits,
       ROUND(total_relationship_value, 0) AS total_relationship_value,
       ROUND(total_relationship_value / NULLIF(outstanding_loan, 0), 2) AS relationship_to_loan_ratio,
       CASE WHEN loan_status_band = 'CLEAN' THEN 'NO_CONFLICT'
            WHEN total_relationship_value / NULLIF(outstanding_loan, 0) >= 3 THEN 'PROTECT_RELATIONSHIP'
            WHEN total_relationship_value / NULLIF(outstanding_loan, 0) >= 1 THEN 'MONITOR'
            ELSE 'PURSUE_RECOVERY' END AS conflict_zone,
       ROUND(total_relationship_value - outstanding_loan, 0) AS net_relationship_value
FROM combined;

-- ===== v_cohort_retention (Query 07) =====
DROP VIEW IF EXISTS bankos.v_cohort_retention;
CREATE VIEW bankos.v_cohort_retention AS
WITH product_events AS (
    SELECT customer_id, 'CARD' AS product, 1 AS priority, MIN(issue_date)::date AS event_date
    FROM credit_cards GROUP BY customer_id
    UNION ALL
    SELECT customer_id, 'LOAN', 2, MIN(disbursal_date)::date FROM loans GROUP BY customer_id
    UNION ALL
    SELECT customer_id, 'INVESTMENT', 3, MIN(opening_date)::date FROM investments GROUP BY customer_id
),
first_product AS (
    SELECT DISTINCT ON (customer_id) customer_id, product, event_date
    FROM product_events ORDER BY customer_id, event_date, priority
),
base AS (
    SELECT c.customer_id,
           COALESCE(fp.product, 'ACCOUNT_ONLY') AS cohort,
           COALESCE(fp.event_date, c.joining_date::date) AS anchor_date,
           la.last_txn,
           (SELECT MAX(transaction_date)::date FROM transactions) AS data_end
    FROM customers c
    LEFT JOIN first_product fp ON c.customer_id = fp.customer_id
    LEFT JOIN (SELECT customer_id, MAX(transaction_date)::date AS last_txn
               FROM transactions GROUP BY customer_id) la ON c.customer_id = la.customer_id
)
SELECT cohort, COUNT(*) AS customers,
       ROUND(100.0 * COUNT(*) FILTER (WHERE anchor_date + INTERVAL '6 months' <= data_end
             AND last_txn >= anchor_date + INTERVAL '6 months')
             / NULLIF(COUNT(*) FILTER (WHERE anchor_date + INTERVAL '6 months' <= data_end), 0), 1) AS retained_6m_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE anchor_date + INTERVAL '12 months' <= data_end
             AND last_txn >= anchor_date + INTERVAL '12 months')
             / NULLIF(COUNT(*) FILTER (WHERE anchor_date + INTERVAL '12 months' <= data_end), 0), 1) AS retained_12m_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE anchor_date + INTERVAL '24 months' <= data_end
             AND last_txn >= anchor_date + INTERVAL '24 months')
             / NULLIF(COUNT(*) FILTER (WHERE anchor_date + INTERVAL '24 months' <= data_end), 0), 1) AS retained_24m_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE last_txn >= data_end - 90) / COUNT(*), 1) AS active_last_90d_pct
FROM base GROUP BY cohort;

-- ===== v_loan_card_corroboration (Query 09 v2, now permanent) =====
DROP VIEW IF EXISTS bankos.v_loan_card_corroboration;
CREATE VIEW bankos.v_loan_card_corroboration AS
WITH loan_sig AS (
    SELECT l.customer_id, MAX(pd.max_dpd) AS max_dpd
    FROM loans l
    JOIN (SELECT loan_id, MAX(dpd) AS max_dpd FROM loan_payments GROUP BY loan_id) pd
      ON l.loan_id = pd.loan_id
    GROUP BY l.customer_id
),
card_sig AS (
    SELECT customer_id,
           AVG(amount_paid / NULLIF(statement_balance, 0)) AS repay_ratio,
           SUM(CASE WHEN payment_status = 'missed' THEN 1 ELSE 0 END) AS missed
    FROM card_payments GROUP BY customer_id
),
flags AS (
    SELECT c.customer_id, c.full_name, c.occupation_type,
           (ls.customer_id IS NOT NULL) AS has_loan,
           (cs.customer_id IS NOT NULL) AS has_card,
           COALESCE(ls.max_dpd, 0) > 30 AS loan_flag,
           (COALESCE(cs.repay_ratio, 1) < 0.6 OR COALESCE(cs.missed, 0) > 2) AS card_flag,
           COALESCE(ls.max_dpd, 0) AS loan_max_dpd,
           ROUND(cs.repay_ratio * 100, 1) AS card_repay_pct
    FROM customers c
    LEFT JOIN loan_sig ls ON c.customer_id = ls.customer_id
    LEFT JOIN card_sig cs ON c.customer_id = cs.customer_id
)
SELECT *,
       CASE WHEN NOT loan_flag AND NOT card_flag THEN 'NOT_FLAGGED'
            WHEN loan_flag AND card_flag         THEN 'CONFIRMED_MULTI'
            WHEN has_loan AND has_card           THEN 'EARLY_SIGNAL'
            ELSE 'UNCORROBORABLE' END AS flag_result
FROM flags;