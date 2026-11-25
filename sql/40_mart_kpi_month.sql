-- Витрина «как дела в этом месяце». Два разных числа про деньги держим раздельно,
-- потому что это два разных вопроса: сколько оформили (GMV) и сколько заработали
-- (выручка, без отменённых и недоступных).
-- переименование колонки витрины через CREATE OR REPLACE невозможно,
-- поэтому витрина пересоздаётся целиком (зависимости внутри файла создаются ниже)
DROP VIEW IF EXISTS mart.kpi_month CASCADE;
CREATE VIEW mart.kpi_month AS
SELECT d.year, d.month, d.month_start, d.is_partial_year, d.year_months_covered,
       count(*)                                                              AS orders_placed,
       count(*) FILTER (WHERE f.is_cancelled)                                AS orders_cancelled,
       count(*) FILTER (WHERE f.is_unavailable)                              AS orders_unavailable,
       count(*) FILTER (WHERE NOT f.excluded_from_revenue)                   AS orders_paid,
       sum(f.gmv)                                                            AS gmv,
       sum(f.revenue)                                                        AS revenue,
       sum(f.revenue) FILTER (WHERE f.revenue > 0)
         / nullif(count(*) FILTER (WHERE f.revenue > 0), 0)                  AS aov,
       count(DISTINCT f.customer_key)                                        AS buyers,
       count(*) FILTER (WHERE f.is_late)
         / nullif(count(*) FILTER (WHERE f.has_delivery_date), 0)::numeric   AS late_share,
       sum(f.freight) / nullif(sum(f.gmv), 0)::numeric                       AS freight_share
FROM core.fact_order f
JOIN core.dim_date d ON d.date_key = f.purchase_date_key
GROUP BY d.year, d.month, d.month_start, d.is_partial_year, d.year_months_covered;
