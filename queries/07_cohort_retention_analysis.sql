-- ============================================================
-- QUERY 07: COHORT RETENTION BY FIRST PRODUCT
-- ============================================================
-- Business Question:
--   Does the first product a customer adopts predict whether
--   they stay active with the bank?
--
-- Definitions:
--   Cohort   = first non-account product (CARD / LOAN / INVESTMENT),
--              or ACCOUNT_ONLY if none
--   Anchor   = date of that first product (joining_date for ACCOUNT_ONLY)
--   Retained at N months = has a transaction on/after anchor + N months
--   Only customers old enough to be observable at N months are counted
-- ============================================================

WITH product_events AS (
    SELECT customer_id, 'CARD' AS product, 1 AS priority,
           MIN(issue_date)::date AS event_date
    FROM credit_cards GROUP BY customer_id
    UNION ALL
    SELECT customer_id, 'LOAN', 2, MIN(disbursal_date)::date
    FROM loans GROUP BY customer_id
    UNION ALL
    SELECT customer_id, 'INVESTMENT', 3, MIN(opening_date)::date
    FROM investments GROUP BY customer_id
),

first_product AS (
    SELECT DISTINCT ON (customer_id)
           customer_id, product, event_date
    FROM product_events
    ORDER BY customer_id, event_date, priority
),

data_horizon AS (
    SELECT MAX(transaction_date)::date AS data_end
    FROM transactions
),

last_activity AS (
    SELECT customer_id, MAX(transaction_date)::date AS last_txn
    FROM transactions
    GROUP BY customer_id
),

base AS (
    SELECT
        c.customer_id,
        COALESCE(fp.product, 'ACCOUNT_ONLY')            AS cohort,
        COALESCE(fp.event_date, c.joining_date::date)   AS anchor_date,
        la.last_txn,
        dh.data_end
    FROM customers c
    LEFT JOIN first_product fp  ON c.customer_id = fp.customer_id
    LEFT JOIN last_activity la  ON c.customer_id = la.customer_id
    CROSS JOIN data_horizon dh
)

SELECT
    cohort,
    COUNT(*)                                            AS customers,

    ROUND(100.0 * COUNT(*) FILTER (
        WHERE anchor_date + INTERVAL '6 months' <= data_end
          AND last_txn >= anchor_date + INTERVAL '6 months')
        / NULLIF(COUNT(*) FILTER (
        WHERE anchor_date + INTERVAL '6 months' <= data_end), 0), 1)
                                                        AS retained_6m_pct,

    ROUND(100.0 * COUNT(*) FILTER (
        WHERE anchor_date + INTERVAL '12 months' <= data_end
          AND last_txn >= anchor_date + INTERVAL '12 months')
        / NULLIF(COUNT(*) FILTER (
        WHERE anchor_date + INTERVAL '12 months' <= data_end), 0), 1)
                                                        AS retained_12m_pct,

    ROUND(100.0 * COUNT(*) FILTER (
        WHERE anchor_date + INTERVAL '24 months' <= data_end
          AND last_txn >= anchor_date + INTERVAL '24 months')
        / NULLIF(COUNT(*) FILTER (
        WHERE anchor_date + INTERVAL '24 months' <= data_end), 0), 1)
                                                        AS retained_24m_pct,

    ROUND(100.0 * COUNT(*) FILTER (
        WHERE last_txn >= data_end - 90)
        / COUNT(*), 1)                                  AS active_last_90d_pct

FROM base
GROUP BY cohort
ORDER BY customers DESC;