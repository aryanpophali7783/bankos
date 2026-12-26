-- QUERY 09: FALSE POSITIVE FILTER (v2, loan + card corroboration)
-- Loan flag: max DPD > 30 | Card flag: repayment < 60% or missed > 2
-- CONFIRMED_MULTI = both flags | UNCONFIRMED_SINGLE = holds both products, only one flags
-- UNCORROBORABLE = flagged, but holds only one product so no second check exists

CREATE OR REPLACE TEMP VIEW fp AS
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
       CASE
           WHEN NOT loan_flag AND NOT card_flag THEN 'NOT_FLAGGED'
           WHEN loan_flag AND card_flag         THEN 'CONFIRMED_MULTI'
           WHEN has_loan AND has_card           THEN 'UNCONFIRMED_SINGLE'
           ELSE 'UNCORROBORABLE'
       END AS flag_result
FROM flags;

SELECT flag_result, COUNT(*) AS customers FROM fp GROUP BY 1 ORDER BY 2 DESC;

SELECT customer_id, full_name, has_loan, has_card, loan_max_dpd, card_repay_pct, flag_result
FROM fp WHERE flag_result = 'UNCONFIRMED_SINGLE' LIMIT 10;