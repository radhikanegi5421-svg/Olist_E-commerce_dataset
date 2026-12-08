ALTER TABLE olist_order_items_dataset
alter column price type numeric(10,2) ;

-- Q1) What are the monthly order count and revenue?

CREATE VIEW monthly_revenue AS
WITH monthly AS (
    SELECT
        DATE_TRUNC('month', od.order_purchase_timestamp::timestamp) AS month_order,
        COUNT(DISTINCT od.order_id)                                 AS total_order,
        SUM(oid.price)                                              AS revenue
    FROM olist_orders_dataset AS od
    INNER JOIN olist_order_items_dataset AS oid
            ON od.order_id = oid.order_id
    WHERE od.order_status NOT IN ('canceled', 'unavailable')
    GROUP BY DATE_TRUNC('month', od.order_purchase_timestamp::timestamp)
)
SELECT
    TO_CHAR(month_order, 'FMmonth yyyy') AS month_name,
    total_order,
    revenue
FROM monthly
ORDER BY month_order;

SELECT * FROM monthly_revenue;



-- Q2) Which are the top 10 categories by revenue?

CREATE VIEW top_10_categories_by_revenue AS
WITH category_revenue AS (
    SELECT
        COALESCE(t.product_category_name_english,
                 p.product_category_name,
                 'unknown')                    AS product_category,
        COUNT(DISTINCT oi.order_id)            AS total_order,
        ROUND(SUM(oi.price)::numeric, 2)       AS revenue
    FROM olist_order_items_dataset AS oi
    INNER JOIN olist_orders_dataset AS o
            ON oi.order_id = o.order_id
    INNER JOIN olist_products_dataset AS p
            ON oi.product_id = p.product_id
    LEFT JOIN product_category_name_translation AS t
           ON p.product_category_name = t.product_category_name
    WHERE o.order_status NOT IN ('canceled', 'unavailable')
    GROUP BY 1
),
ranked AS (
    SELECT
        *,
        ROUND((100 * revenue / SUM(revenue) OVER ())::numeric, 2) AS revenue_share_pct,
        ROUND((100 * SUM(revenue) OVER (ORDER BY revenue DESC)
                   / SUM(revenue) OVER ())::numeric, 2)           AS cumulative_share_pct
    FROM category_revenue
)
SELECT *
FROM ranked
ORDER BY revenue DESC
LIMIT 10;

SELECT * FROM top_10_categories_by_revenue;



-- Q3) Which payment method is used the most, and which has the highest AOV?


CREATE VIEW v_payment_method_aov AS
SELECT
    payment_type                                         AS payment_method,
    COUNT(DISTINCT order_id)                             AS total_order,
    ROUND(SUM(payment_value)::numeric, 2)                AS total_payment,
    ROUND(SUM(payment_value)::numeric
          / COUNT(DISTINCT order_id), 2)                 AS aov
FROM olist_order_payments_dataset
WHERE payment_type NOT IN ('not_defined')
GROUP BY payment_type
ORDER BY total_order DESC;

SELECT * FROM v_payment_method_aov;



-- Q4) How do credit-card installments relate to order value?

CREATE VIEW v_installment_vs_order_value AS
WITH installment_relation AS (
    SELECT
        order_id,
        SUM(payment_value)         AS order_value,
        MAX(payment_installments)  AS installments
    FROM olist_order_payments_dataset
    WHERE payment_type = 'credit_card'
    GROUP BY order_id
)
SELECT
    CASE
        WHEN installments = 1             THEN 'one installment'
        WHEN installments BETWEEN 2 AND 3 THEN 'low installment'
        WHEN installments BETWEEN 4 AND 6 THEN 'medium installment'
        ELSE 'high installment'
    END                                       AS installment_category,
    COUNT(*)                                  AS total_orders,
    ROUND(AVG(order_value)::numeric, 2)       AS avg_order_value
FROM installment_relation
GROUP BY 1
ORDER BY MIN(installments);      -- logical order instead of alphabetical

SELECT * FROM v_installment_vs_order_value;



-- Q5) What % of orders were canceled or unavailable?


-- 5a) Overall: share of every order status (stage)
DROP VIEW IF EXISTS v_order_status_summary;
CREATE VIEW v_order_status_summary AS
SELECT
    order_status,
    COUNT(*)                                                    AS total_orders,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 2)          AS pct_of_all_orders
FROM olist_orders_dataset
GROUP BY order_status
ORDER BY total_orders DESC;

SELECT * FROM v_order_status_summary;

-- 5b) By category
DROP VIEW IF EXISTS v_cancellation_by_category;
CREATE VIEW v_cancellation_by_category AS
WITH order_category AS (
    SELECT DISTINCT
        oi.order_id,
        COALESCE(t.product_category_name_english,
                 p.product_category_name,
                 'unknown') AS category
    FROM olist_order_items_dataset oi
    INNER JOIN olist_products_dataset p
            ON oi.product_id = p.product_id
    LEFT JOIN product_category_name_translation t
           ON p.product_category_name = t.product_category_name
)
SELECT
    oc.category,
    COUNT(*)                                                                 AS total_order,
    COUNT(*) FILTER (WHERE o.order_status IN ('canceled', 'unavailable'))    AS failed_order,
    ROUND(100.0 * COUNT(*) FILTER (WHERE o.order_status IN ('canceled', 'unavailable'))
          / COUNT(*), 2)                                                     AS failed_pct
FROM order_category oc
INNER JOIN olist_orders_dataset o
        ON oc.order_id = o.order_id
GROUP BY oc.category
HAVING COUNT(*) >= 50          -- ignore tiny categories (adjust as needed)
ORDER BY failed_pct DESC;

SELECT * FROM v_cancellation_by_category;

-- 5c) By seller
DROP VIEW IF EXISTS v_cancellation_by_seller;
CREATE VIEW v_cancellation_by_seller AS
WITH order_seller AS (
    SELECT DISTINCT order_id, seller_id
    FROM olist_order_items_dataset
)
SELECT
    os.seller_id,
    COUNT(*)                                                                 AS total_order,
    COUNT(*) FILTER (WHERE o.order_status IN ('canceled', 'unavailable'))    AS failed_order,
    ROUND(100.0 * COUNT(*) FILTER (WHERE o.order_status IN ('canceled', 'unavailable'))
          / COUNT(*), 2)                                                     AS failed_pct
FROM order_seller os
INNER JOIN olist_orders_dataset o
        ON os.order_id = o.order_id
GROUP BY os.seller_id
HAVING COUNT(*) >= 30          -- ignore tiny sellers (adjust as needed)
ORDER BY failed_pct DESC;

SELECT * FROM v_cancellation_by_seller;

-- Q6) Which state has the highest state-wise AOV (Average Order Value)?

DROP VIEW IF EXISTS v_state_aov;
CREATE VIEW v_state_aov AS
SELECT
    c.customer_state,
    COUNT(DISTINCT o.order_id)                                   AS total_orders,
    ROUND(SUM(oi.price)::numeric, 2)                             AS total_revenue,
    ROUND(SUM(oi.price)::numeric / COUNT(DISTINCT o.order_id), 2) AS aov_state,
    RANK() OVER (ORDER BY SUM(oi.price) / COUNT(DISTINCT o.order_id) DESC) AS aov_rank,
    RANK() OVER (ORDER BY COUNT(DISTINCT o.order_id) DESC)                 AS volume_rank
FROM olist_order_items_dataset oi
INNER JOIN olist_orders_dataset o
        ON oi.order_id = o.order_id
INNER JOIN olist_customers_dataset c
        ON o.customer_id = c.customer_id
WHERE o.order_status NOT IN ('canceled', 'unavailable')
GROUP BY c.customer_state
ORDER BY aov_state DESC;

SELECT * FROM v_state_aov;

-- Q7) What % of orders were delivered after the estimated delivery date?

-- 7a) Overall late-delivery %
DROP VIEW IF EXISTS v_late_delivery_overall;
CREATE VIEW v_late_delivery_overall AS
SELECT
    COUNT(*) AS total_order,
    COUNT(*) FILTER (WHERE o.order_delivered_customer_date::date
                         > o.order_estimated_delivery_date::date) AS late_order,
    ROUND(100.0 * COUNT(*) FILTER (WHERE o.order_delivered_customer_date::date
                                       > o.order_estimated_delivery_date::date)
          / COUNT(*), 2) AS late_percentage
FROM olist_orders_dataset o
WHERE o.order_status = 'delivered'
  AND o.order_delivered_customer_date IS NOT NULL;

SELECT * FROM v_late_delivery_overall;

-- 7b) By state
DROP VIEW IF EXISTS v_late_delivery_by_state;
CREATE VIEW v_late_delivery_by_state AS
SELECT
    c.customer_state,
    COUNT(*) AS total_order,
    COUNT(*) FILTER (WHERE o.order_delivered_customer_date::date
                         > o.order_estimated_delivery_date::date) AS late_order,
    ROUND(100.0 * COUNT(*) FILTER (WHERE o.order_delivered_customer_date::date
                                       > o.order_estimated_delivery_date::date)
          / COUNT(*), 2) AS late_percentage
FROM olist_orders_dataset o
INNER JOIN olist_customers_dataset c
        ON o.customer_id = c.customer_id
WHERE o.order_status = 'delivered'
  AND o.order_delivered_customer_date IS NOT NULL
GROUP BY c.customer_state
HAVING COUNT(*) > 100
ORDER BY late_percentage DESC;

SELECT * FROM v_late_delivery_by_state;


-- Q8) How long does it take from order approval to delivery at the customer?

DROP VIEW IF EXISTS v_delivery_stage_times;
CREATE VIEW v_delivery_stage_times AS
WITH stage_time AS (
    SELECT
        order_id,
        EXTRACT(EPOCH FROM (order_delivered_customer_date::timestamp - order_purchase_timestamp::timestamp)) AS total_time,
        EXTRACT(EPOCH FROM (order_approved_at::timestamp            - order_purchase_timestamp::timestamp)) AS purchase_to_approval,
        EXTRACT(EPOCH FROM (order_delivered_carrier_date::timestamp - order_approved_at::timestamp))        AS approval_to_carrier,   -- seller dispatch
        EXTRACT(EPOCH FROM (order_delivered_customer_date::timestamp - order_delivered_carrier_date::timestamp)) AS carrier_to_customer  -- carrier transit
    FROM olist_orders_dataset
    WHERE order_status = 'delivered'
      AND order_approved_at IS NOT NULL
      AND order_delivered_carrier_date IS NOT NULL
      AND order_delivered_customer_date IS NOT NULL
)
SELECT
    COUNT(*)                                          AS orders_analysed,
    ROUND((AVG(total_time)           / 86400)::numeric, 2) AS avg_total_days,
    ROUND((AVG(purchase_to_approval) / 86400)::numeric, 2) AS avg_approval_days,
    ROUND((AVG(approval_to_carrier)  / 86400)::numeric, 2) AS avg_seller_dispatch_days,
    ROUND((AVG(carrier_to_customer)  / 86400)::numeric, 2) AS avg_carrier_transit_days
FROM stage_time;

SELECT * FROM v_delivery_stage_times;



-- Q9) Late delivery vs review score

DROP VIEW IF EXISTS v_late_delivery_vs_review;
CREATE VIEW v_late_delivery_vs_review AS
SELECT
    r.review_score,
    COUNT(DISTINCT o.order_id) AS total_order,
    COUNT(DISTINCT o.order_id) FILTER (WHERE o.order_delivered_customer_date::date
                                           > o.order_estimated_delivery_date::date) AS late_delivery,
    ROUND(100.0 * COUNT(DISTINCT o.order_id) FILTER (WHERE o.order_delivered_customer_date::date
                                                         > o.order_estimated_delivery_date::date)
          / COUNT(DISTINCT o.order_id), 2) AS late_pct
FROM olist_orders_dataset o
INNER JOIN olist_order_reviews_dataset r
        ON o.order_id = r.order_id
WHERE o.order_status = 'delivered'
  AND o.order_delivered_customer_date IS NOT NULL
GROUP BY r.review_score
ORDER BY r.review_score;

SELECT * FROM v_late_delivery_vs_review;


-- Q10  Repeat customer rate:

DROP VIEW IF EXISTS v_repeat_customer_rate;
CREATE VIEW v_repeat_customer_rate AS
WITH customer_orders AS (
-- one row = one real person, with their total orders
    SELECT
        c.customer_unique_id,
        COUNT(DISTINCT o.order_id) AS orders
    FROM olist_orders_dataset o
    INNER JOIN olist_customers_dataset c
            ON o.customer_id = c.customer_id
    WHERE o.order_status NOT IN ('canceled', 'unavailable')
    GROUP BY c.customer_unique_id
)
SELECT
    COUNT(*)                                            AS total_customers,
    COUNT(*) FILTER (WHERE orders >= 2)                 AS repeat_customers,
    ROUND(100.0 * COUNT(*) FILTER (WHERE orders >= 2)
          / COUNT(*), 2)                                AS repeat_rate_pct
FROM customer_orders;

SELECT * FROM v_repeat_customer_rate;


-- Q11) Which product categories have the highest share of 1-star and

DROP VIEW IF EXISTS v_low_review_by_category;
CREATE VIEW v_low_review_by_category AS
WITH category_review AS (
    SELECT DISTINCT
        r.review_id,
        COALESCE(t.product_category_name_english,
                 p.product_category_name,
                 'unknown') AS category,
        r.review_score
    FROM olist_order_reviews_dataset r
    INNER JOIN olist_order_items_dataset oi
            ON r.order_id = oi.order_id
    INNER JOIN olist_products_dataset p
            ON oi.product_id = p.product_id
    LEFT JOIN product_category_name_translation t
           ON p.product_category_name = t.product_category_name
)
SELECT
    category,
    COUNT(*)                                          AS total_reviews,
    COUNT(*) FILTER (WHERE review_score <= 2)         AS low_reviews,
    ROUND(100.0 * COUNT(*) FILTER (WHERE review_score <= 2)
          / COUNT(*), 2)                              AS low_review_pct
FROM category_review
GROUP BY category
HAVING COUNT(*) >= 100        -- ignore categories with very few reviews
ORDER BY low_review_pct DESC;

SELECT * FROM v_low_review_by_category;



-- Q11b) Seller revenue concentration:
--       how much of total revenue comes from the top 10% sellers, etc.?

DROP VIEW IF EXISTS v_seller_concentration;
CREATE VIEW v_seller_concentration AS
WITH seller_revenue AS (
    -- Step 1: one row = one seller with their total revenue
    SELECT
        oi.seller_id,
        SUM(oi.price) AS revenue
    FROM olist_order_items_dataset oi
    INNER JOIN olist_orders_dataset o
            ON oi.order_id = o.order_id
    WHERE o.order_status NOT IN ('canceled', 'unavailable')
    GROUP BY oi.seller_id
),
seller_decile AS (
    -- Step 2: split sellers into 10 equal groups by revenue
    SELECT
        seller_id,
        revenue,
        NTILE(10) OVER (ORDER BY revenue DESC) AS decile
    FROM seller_revenue
)
-- Step 3: share and cumulative share of each decile
SELECT
    decile,
    COUNT(*)                                                       AS sellers,
    ROUND(SUM(revenue)::numeric, 2)                                AS revenue,
    ROUND((100.0 * SUM(revenue) / SUM(SUM(revenue)) OVER ())::numeric, 2)
                                                                   AS share_pct,
    ROUND((100.0 * SUM(SUM(revenue)) OVER (ORDER BY decile)
           / SUM(SUM(revenue)) OVER ())::numeric, 2)               AS cumulative_share_pct
FROM seller_decile
GROUP BY decile;

SELECT * FROM v_seller_concentration ORDER BY decile;



-- Q12) Which categories' revenue grew fastest in the last 6 months and

DROP VIEW IF EXISTS v_category_growth;
CREATE VIEW v_category_growth AS
WITH category_sales AS (
    -- Step 1: one row = one item, with its category and purchase date
    SELECT
        COALESCE(t.product_category_name_english,
                 p.product_category_name,
                 'unknown')                         AS category,
        oi.price,
        o.order_purchase_timestamp::timestamp       AS purchased_at
    FROM olist_order_items_dataset oi
    INNER JOIN olist_orders_dataset o
            ON oi.order_id = o.order_id
    INNER JOIN olist_products_dataset p
            ON oi.product_id = p.product_id
    LEFT JOIN product_category_name_translation t
           ON p.product_category_name = t.product_category_name
    WHERE o.order_status NOT IN ('canceled', 'unavailable')
),
period_revenue AS (
    -- Step 2: one row per category, both periods' revenue side by side
    SELECT
        category,
        SUM(price) FILTER (WHERE purchased_at >= '2018-03-01'
                             AND purchased_at <  '2018-09-01')  AS recent_6m,
        SUM(price) FILTER (WHERE purchased_at >= '2017-09-01'
                             AND purchased_at <  '2018-03-01')  AS previous_6m
    FROM category_sales
    GROUP BY category
)
-- Step 3: calculate growth and add a label
SELECT
    category,
    ROUND(COALESCE(previous_6m, 0)::numeric, 2)                      AS previous_6m_revenue,
    ROUND(COALESCE(recent_6m, 0)::numeric, 2)                        AS recent_6m_revenue,
    ROUND((COALESCE(recent_6m, 0) - COALESCE(previous_6m, 0))::numeric, 2)
                                                                     AS growth_amount,
    ROUND((100.0 * (COALESCE(recent_6m, 0) - previous_6m)
           / NULLIF(previous_6m, 0))::numeric, 2)                    AS growth_pct,
    CASE
        WHEN 100.0 * (COALESCE(recent_6m, 0) - previous_6m) / NULLIF(previous_6m, 0) >= 20  THEN 'Growing'
        WHEN 100.0 * (COALESCE(recent_6m, 0) - previous_6m) / NULLIF(previous_6m, 0) <= -20 THEN 'Declining'
        ELSE 'Stable'
    END                                                              AS trend
FROM period_revenue
WHERE previous_6m >= 5000;   -- exclude small categories

SELECT * FROM v_category_growth ORDER BY growth_pct DESC;


-- Q13) Within the same category, which products perform well

DROP VIEW IF EXISTS v_high_price_good_performers;
CREATE VIEW v_high_price_good_performers AS
WITH order_review AS (
    -- step 1: one review score per order (so orders do not repeat in the join)
    SELECT order_id, AVG(review_score) AS review_score
    FROM olist_order_reviews_dataset
    GROUP BY order_id
),
product_stats AS (
    -- step 2: one row = one product, with category, price, sales and review
    SELECT
        oi.product_id,
        COALESCE(t.product_category_name_english,
                 p.product_category_name, 'unknown')   AS category,
        COUNT(*)                                       AS units_sold,
        ROUND(AVG(oi.price)::numeric, 2)               AS avg_price,
        ROUND(SUM(oi.price)::numeric, 2)               AS revenue,
        ROUND(AVG(r.review_score)::numeric, 2)         AS avg_review,
        COUNT(r.review_score)                          AS reviews_count
    FROM olist_order_items_dataset oi
    INNER JOIN olist_orders_dataset o
            ON oi.order_id = o.order_id
    INNER JOIN olist_products_dataset p
            ON oi.product_id = p.product_id
    LEFT JOIN product_category_name_translation t
           ON p.product_category_name = t.product_category_name
    LEFT JOIN order_review r
           ON oi.order_id = r.order_id
    WHERE o.order_status NOT IN ('canceled', 'unavailable')
    GROUP BY 1, 2
    HAVING COUNT(*) >= 10          -- drop products with very few sales
),
category_threshold AS (
    -- step 3: each category's own "high price" and "high sales" cut-off
    SELECT
        category,
        COUNT(*)                                                 AS products_in_category,
        PERCENTILE_CONT(0.75) WITHIN GROUP (ORDER BY avg_price)  AS price_p75,
        PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY units_sold) AS units_median
    FROM product_stats
    GROUP BY category
    HAVING COUNT(*) >= 5           -- comparison is meaningless in tiny categories
)
-- step 4: all three conditions together
SELECT
    ps.category,
    ps.product_id,
    ps.avg_price,
    ps.units_sold,
    ps.revenue,
    ps.avg_review,
    ps.reviews_count
FROM product_stats ps
INNER JOIN category_threshold ct
        ON ps.category = ct.category
WHERE ps.avg_price     >= ct.price_p75      -- top 25% most expensive products in the category
  AND ps.units_sold    >= ct.units_median   -- sales at or above the category median
  AND ps.avg_review    >= 4.2               -- good reviews
  AND ps.reviews_count >= 5                 -- enough reviews to trust the score
ORDER BY ps.category, ps.revenue DESC;

SELECT * FROM v_high_price_good_performers;
