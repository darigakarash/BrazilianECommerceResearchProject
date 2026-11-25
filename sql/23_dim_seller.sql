CREATE TABLE IF NOT EXISTS core.dim_seller (
    seller_key int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    seller_id  text NOT NULL UNIQUE,
    city       text,
    state      char(2),
    zip_prefix integer,
    geo_key    integer
);
TRUNCATE core.dim_seller RESTART IDENTITY CASCADE;  -- факты пересоберём следом по порядку сборки
INSERT INTO core.dim_seller (seller_id, city, state, zip_prefix)
SELECT seller_id, city, state, zip_prefix FROM staging.seller;
UPDATE core.dim_seller d SET geo_key = g.geo_key
FROM core.dim_geolocation g WHERE g.zip_prefix = d.zip_prefix;
