-- Когорты по месяцу ПЕРВОЙ покупки покупателя (customer_unique_id). Когорта считается
-- по покупателю, а не по заказу, иначе «повторные» получились бы 100%.
-- переименование колонки витрины через CREATE OR REPLACE невозможно,
-- поэтому витрина пересоздаётся целиком (зависимости внутри файла создаются ниже)
DROP VIEW IF EXISTS mart.cohort CASCADE;
CREATE VIEW mart.cohort AS
WITH order_month AS (
    SELECT f.customer_key, d.month_start AS order_month
      FROM core.fact_order f JOIN core.dim_date d ON d.date_key = f.purchase_date_key
), first_month AS (
    SELECT customer_key, min(order_month) AS cohort_month FROM order_month GROUP BY customer_key
), size AS (
    SELECT cohort_month, count(*) AS cohort_size FROM first_month GROUP BY cohort_month
)
SELECT to_char(fm.cohort_month, 'YYYY-MM')                              AS cohort_month,
       s.cohort_size,
       (extract(year from om.order_month) - extract(year from fm.cohort_month)) * 12
         + (extract(month from om.order_month) - extract(month from fm.cohort_month))::int AS month_offset,
       count(DISTINCT om.customer_key)                                   AS buyers,
       (count(DISTINCT om.customer_key)::numeric / nullif(s.cohort_size,0))::numeric(6,4) AS retention
FROM first_month fm
JOIN order_month om USING (customer_key)
JOIN size s USING (cohort_month)
GROUP BY fm.cohort_month, s.cohort_size, month_offset;
