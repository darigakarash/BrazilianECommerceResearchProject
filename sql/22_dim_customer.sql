-- Покупатель = customer_unique_id (их 96 096), НЕ customer_id: последний уникален
-- на заказ, и удержание по нему дало бы 100% ложных повторов.
-- Адрес берём с самого позднего заказа: человек мог переехать, а измерение одно.
CREATE TABLE IF NOT EXISTS core.dim_customer (
    customer_key     int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_unique_id text NOT NULL UNIQUE,
    city             text NOT NULL,
    state            char(2) NOT NULL,
    zip_prefix       integer NOT NULL,
    geo_key          integer                    -- ссылка на dim_geolocation
);
TRUNCATE core.dim_customer RESTART IDENTITY CASCADE;  -- факты пересоберём следом по порядку сборки
INSERT INTO core.dim_customer (customer_unique_id, city, state, zip_prefix)
SELECT DISTINCT ON (c.customer_unique_id) c.customer_unique_id, c.city, c.state, c.zip_prefix
FROM staging.customer c
JOIN staging."order" o USING (customer_id)          -- customer_id 1:1 с заказом (проверено DQ-08)
ORDER BY c.customer_unique_id, o.purchase_ts DESC, c.customer_id;

UPDATE core.dim_customer d SET geo_key = g.geo_key
FROM core.dim_geolocation g WHERE g.zip_prefix = d.zip_prefix;
