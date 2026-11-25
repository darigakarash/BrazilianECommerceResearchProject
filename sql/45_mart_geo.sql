-- География. Расстояние считается «от продавца до покупателя» по центрам тяжести
-- почтовых префиксов (см. dim_geolocation), в километрах по сферической формуле.
-- Разрез позиционный: у заказа с двумя продавцами будет две строки — это осознанно,
-- потому что расстояние относится к посылке, а не к заказу.
-- переименование колонки витрины через CREATE OR REPLACE невозможно,
-- поэтому витрина пересоздаётся целиком (зависимости внутри файла создаются ниже)
DROP VIEW IF EXISTS mart.geo_flow CASCADE;
CREATE VIEW mart.geo_flow AS
SELECT coalesce(cg.state, '??') AS customer_state,
       coalesce(sg.state, '??') AS seller_state,
       count(*)                 AS items,
       sum(i.line_total)        AS gmv,
       avg(i.freight_value)::numeric(12,2) AS avg_freight
FROM core.fact_order_item i
JOIN core.fact_order   f  USING (order_id)
JOIN core.dim_customer c  ON c.customer_key = f.customer_key
LEFT JOIN core.dim_geolocation cg ON cg.geo_key = c.geo_key
JOIN core.dim_seller      s  ON s.seller_key = i.seller_key
LEFT JOIN core.dim_geolocation sg ON sg.geo_key = s.geo_key
GROUP BY 1, 2;

-- переименование колонки витрины через CREATE OR REPLACE невозможно,
-- поэтому витрина пересоздаётся целиком (зависимости внутри файла создаются ниже)
DROP VIEW IF EXISTS mart.geo_distance CASCADE;
CREATE VIEW mart.geo_distance AS
WITH d AS (
    SELECT 2 * 6371 * asin(sqrt(
             power(sin(radians((cg.lat - sg.lat) / 2)), 2)
             + cos(radians(cg.lat)) * cos(radians(sg.lat))
               * power(sin(radians((cg.lng - sg.lng) / 2)), 2))) AS km,
           i.freight_value, i.line_total, f.is_late, f.has_delivery_date, f.delivery_days
      FROM core.fact_order_item i
      JOIN core.fact_order   f USING (order_id)
      JOIN core.dim_customer c ON c.customer_key = f.customer_key
      JOIN core.dim_geolocation cg ON cg.geo_key = c.geo_key
      JOIN core.dim_seller      s  ON s.seller_key = i.seller_key
      JOIN core.dim_geolocation sg ON sg.geo_key = s.geo_key
     WHERE NOT f.excluded_from_revenue
)
SELECT width_bucket(km, 0, 3000, 10)::int                  AS bucket,
       min(km)::int                                        AS from_km,
       max(km)::int                                        AS to_km,
       count(*)                                            AS items,
       avg(freight_value)::numeric(12,2)                   AS avg_freight,
       (sum(freight_value) / nullif(sum(line_total),0))::numeric(6,4) AS freight_share,
       avg(delivery_days)::numeric(6,1)                    AS avg_delivery_days,
       (count(*) FILTER (WHERE is_late)::numeric
         / nullif(count(*) FILTER (WHERE has_delivery_date), 0))::numeric(6,4) AS late_share
FROM d GROUP BY 1 ORDER BY 1;

-- Спрос по штатам покупателя: где покупают.
-- переименование колонки витрины через CREATE OR REPLACE невозможно,
-- поэтому витрина пересоздаётся целиком (зависимости внутри файла создаются ниже)
DROP VIEW IF EXISTS mart.geo_demand CASCADE;
CREATE VIEW mart.geo_demand AS
SELECT c.state,
       count(*)                          AS orders,
       sum(f.revenue)                    AS revenue,
       count(DISTINCT f.customer_key)    AS buyers,
       (count(*) FILTER (WHERE f.is_late)::numeric
         / nullif(count(*) FILTER (WHERE f.has_delivery_date),0))::numeric(6,4) AS late_share
FROM core.fact_order f
JOIN core.dim_customer c USING (customer_key)
GROUP BY c.state;
