-- QUERY 10: SELL REASON CLASSIFIER (derived from behaviour, validated against stored sell_reason)
-- Rule order matters: distress is checked before maturity, because breaking an
-- FD/bond early while behind on EMIs is a distress signal, not a real maturity.

DROP VIEW IF EXISTS sells;
CREATE TEMP VIEW sells AS
SELECT it.inv_txn_id, it.customer_id, it.transaction_date::date AS sale_date,
       it.price_at_txn, h.purchase_price, h.asset_type,
       it.sell_reason AS stored_reason,
       CASE
         WHEN EXISTS (
              SELECT 1 FROM loan_payments lp
              JOIN loans l ON lp.loan_id = l.loan_id
              WHERE l.customer_id = it.customer_id
                AND lp.dpd > 0
                AND lp.due_date BETWEEN it.transaction_date::date - 60
                                    AND it.transaction_date::date + 60
         ) THEN 'distress'
         WHEN h.asset_type IN ('fd', 'bond') THEN 'maturity'
         WHEN it.price_at_txn < h.purchase_price
              AND EXTRACT(MONTH FROM it.transaction_date) IN (1, 2, 3)
              THEN 'tax_harvest'
         WHEN it.price_at_txn >= h.purchase_price THEN 'rebalance'
         ELSE 'unclassified'
       END AS derived_reason
FROM investment_transactions it
JOIN holdings h ON it.holding_id = h.holding_id
WHERE it.transaction_type = 'sell';

-- Output 1: derived class counts
SELECT derived_reason, COUNT(*) AS sells FROM sells GROUP BY 1 ORDER BY 2 DESC;

-- Output 2: derived vs stored
SELECT derived_reason, stored_reason, COUNT(*) AS sells
FROM sells GROUP BY 1, 2 ORDER BY 1, 3 DESC;