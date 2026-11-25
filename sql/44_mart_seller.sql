-- Продавцы. Отчёт строится от позиции: один заказ может везти из разных городов,
-- поэтому «заказ одного продавца» здесь не используется как единица.
-- переименование колонки витрины через CREATE OR REPLACE невозможно,
-- поэтому витрина пересоздаётся целиком (зависимости внутри файла создаются ниже)
DROP VIEW IF EXISTS mart.seller CASCADE;
CREATE VIEW mart.seller AS
SELECT s.seller_id,
       s.city, s.state,
       count(*)                                                     AS items,
       count(DISTINCT i.order_id)                                   AS orders,
       sum(i.line_total)                                            AS gmv,
       sum(i.line_total) FILTER (WHERE NOT i.excluded_from_revenue) AS revenue,
       (sum(i.freight_value) / nullif(sum(i.line_total),0))::numeric(6,4) AS freight_share
FROM core.fact_order_item i
JOIN core.dim_seller s USING (seller_key)
GROUP BY s.seller_id, s.city, s.state;

-- Сколько продавцов дают основную массу: без этого «топ-10» выглядит убедительно
-- и ничего не значит.
-- переименование колонки витрины через CREATE OR REPLACE невозможно,
-- поэтому витрина пересоздаётся целиком (зависимости внутри файла создаются ниже)
DROP VIEW IF EXISTS mart.seller_pareto CASCADE;
CREATE VIEW mart.seller_pareto AS
SELECT seller_id, revenue,
       row_number() OVER (ORDER BY revenue DESC)                          AS rank,
       (sum(revenue) OVER (ORDER BY revenue DESC)
         / nullif(sum(revenue) OVER (), 0))::numeric(6,4)                 AS revenue_running_share,
       (count(*)   OVER () )                                              AS sellers_total
FROM mart.seller;

-- Профиль продавца: кто и откуда, чтобы «перекос предложения» был виден числом.
-- переименование колонки витрины через CREATE OR REPLACE невозможно,
-- поэтому витрина пересоздаётся целиком (зависимости внутри файла создаются ниже)
DROP VIEW IF EXISTS mart.seller_state CASCADE;
CREATE VIEW mart.seller_state AS
SELECT coalesce(state, '??') AS state,
       count(*)              AS sellers,
       sum(revenue)          AS revenue
FROM mart.seller GROUP BY 1;
