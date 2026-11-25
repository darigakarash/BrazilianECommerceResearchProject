-- Срок доставки. Среднее по этому датасету врать будет наверняка (306 заказов с
-- доставкой дольше двух месяцев), поэтому сразу перцентили. Знаменатель доли
-- просрочек — только доставленные с датой (DQ-21: 8 заказов без даты).
-- переименование колонки витрины через CREATE OR REPLACE невозможно,
-- поэтому витрина пересоздаётся целиком (зависимости внутри файла создаются ниже)
DROP VIEW IF EXISTS mart.delivery_sla_month CASCADE;
CREATE VIEW mart.delivery_sla_month AS
SELECT d.year, d.month, d.month_start,
       count(*) FILTER (WHERE f.has_delivery_date)                       AS delivered,
       count(*) FILTER (WHERE f.is_late)                                 AS late,
       (count(*) FILTER (WHERE f.is_late)
         / nullif(count(*) FILTER (WHERE f.has_delivery_date),0)::numeric)::numeric(6,4) AS late_share,
       percentile_cont(0.5) WITHIN GROUP (ORDER BY f.delivery_days)      AS p50_delivery_days,
       percentile_cont(0.9) WITHIN GROUP (ORDER BY f.delivery_days)      AS p90_delivery_days,
       percentile_cont(0.5) WITHIN GROUP (ORDER BY f.promise_gap_days)   AS p50_gap_days,
       percentile_cont(0.9) WITHIN GROUP (ORDER BY f.promise_gap_days)   AS p90_gap_days,
       count(*) FILTER (WHERE f.is_long_tail)                            AS long_tail,
       count(*) FILTER (WHERE f.is_date_conflict)                        AS date_conflicts
FROM core.fact_order f
JOIN core.dim_date d ON d.date_key = f.purchase_date_key
WHERE f.has_delivery_date
GROUP BY d.year, d.month, d.month_start;

-- Тот же разрез по штату покупателя: где именно живёт логистическая проблема.
-- переименование колонки витрины через CREATE OR REPLACE невозможно,
-- поэтому витрина пересоздаётся целиком (зависимости внутри файла создаются ниже)
DROP VIEW IF EXISTS mart.delivery_sla_state CASCADE;
CREATE VIEW mart.delivery_sla_state AS
SELECT c.state,
       count(*)                                                          AS orders,
       count(*) FILTER (WHERE f.has_delivery_date)                       AS delivered,
       (count(*) FILTER (WHERE f.is_late)
         / nullif(count(*) FILTER (WHERE f.has_delivery_date),0)::numeric)::numeric(6,4) AS late_share,
       percentile_cont(0.9) WITHIN GROUP (ORDER BY f.delivery_days)      AS p90_delivery_days,
       percentile_cont(0.9) WITHIN GROUP (ORDER BY f.promise_gap_days)   AS p90_gap_days
FROM core.fact_order f
JOIN core.dim_customer c USING (customer_key)
WHERE f.has_delivery_date
GROUP BY c.state;

-- Оценка против просрочки: то, ради чего вся логистика и считается.
-- переименование колонки витрины через CREATE OR REPLACE невозможно,
-- поэтому витрина пересоздаётся целиком (зависимости внутри файла создаются ниже)
DROP VIEW IF EXISTS mart.review_vs_delay CASCADE;
CREATE VIEW mart.review_vs_delay AS
SELECT CASE WHEN r.review_score >= 4 THEN '4-5' WHEN r.review_score = 3 THEN '3' ELSE '1-2' END AS rating_group,
       width_bucket(coalesce(f.promise_gap_days, 0), -30, 30, 12)        AS delay_bucket,
       min(coalesce(f.promise_gap_days, 0))                              AS from_days,
       max(coalesce(f.promise_gap_days, 0))                              AS to_days,
       count(*)                                                          AS reviews
FROM core.fact_review r
JOIN core.fact_order f USING (order_id)
WHERE r.is_last_for_order AND f.has_delivery_date
GROUP BY 1, 2 ORDER BY 1, 2;
