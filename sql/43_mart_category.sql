-- Категории: чем торгуют и где логистика съедает цену. GMV и выручка снова раздельно.
-- переименование колонки витрины через CREATE OR REPLACE невозможно,
-- поэтому витрина пересоздаётся целиком (зависимости внутри файла создаются ниже)
DROP VIEW IF EXISTS mart.category CASCADE;
CREATE VIEW mart.category AS
WITH base AS (
    SELECT coalesce(c.display_name, 'без категории') AS category,
           i.line_total, i.price, i.freight_value, i.excluded_from_revenue,
           p.weight_kg, p.photos_qty
      FROM core.fact_order_item i
      JOIN core.dim_product  p USING (product_key)
      LEFT JOIN core.dim_category c USING (category_key)
)
SELECT category,
       count(*)                                              AS items,
       sum(line_total)                                       AS gmv,
       sum(line_total) FILTER (WHERE NOT excluded_from_revenue) AS revenue,
       (sum(freight_value) / nullif(sum(line_total),0))::numeric(6,4) AS freight_share,
       avg(price)::numeric(12,2)                             AS avg_price,
       avg(weight_kg)::numeric(10,2)                         AS avg_weight_kg,
       count(*) FILTER (WHERE photos_qty IS NULL OR photos_qty = 0) AS no_photos
FROM base GROUP BY category;

-- Товары-миллионники и длинный хвост: сколько категорий дают 80% выручки.
-- переименование колонки витрины через CREATE OR REPLACE невозможно,
-- поэтому витрина пересоздаётся целиком (зависимости внутри файла создаются ниже)
DROP VIEW IF EXISTS mart.category_pareto CASCADE;
CREATE VIEW mart.category_pareto AS
SELECT category, revenue,
       sum(revenue) OVER (ORDER BY revenue DESC)                             AS revenue_running,
       (sum(revenue) OVER (ORDER BY revenue DESC)
         / nullif(sum(revenue) OVER (), 0))::numeric(6,4)                    AS revenue_running_share,
       row_number() OVER (ORDER BY revenue DESC)                             AS rank
FROM (SELECT category, revenue FROM mart.category) x;
