CREATE TABLE IF NOT EXISTS core.dim_product (
    product_key   int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id    text NOT NULL UNIQUE,
    category_key  integer NOT NULL REFERENCES core.dim_category(category_key),
    name_length   integer,
    description_length integer,
    photos_qty    smallint,
    weight_g      integer,
    length_cm integer, height_cm integer, width_cm integer,
    volume_cm3    bigint,          -- габарит: связка «тяжёлый товар -> дорогая доставка»
    weight_kg     numeric(10,3)
);
TRUNCATE core.dim_product RESTART IDENTITY CASCADE;  -- факты пересоберём следом по порядку сборки
WITH lk AS (
    SELECT max(category_key) FILTER (WHERE unknown_reason = 'без категории') AS k_none,
           max(category_key) FILTER (WHERE unknown_reason = 'нет перевода')  AS k_untranslated
    FROM core.dim_category WHERE is_unknown
)
INSERT INTO core.dim_product
    (product_id, category_key, name_length, description_length, photos_qty,
     weight_g, length_cm, height_cm, width_cm, volume_cm3, weight_kg)
SELECT p.product_id,
       CASE WHEN p.category_name_pt IS NULL THEN lk.k_none
            WHEN t.category_key IS NULL     THEN lk.k_untranslated
            ELSE t.category_key END,
       p.product_name_length, p.description_length, p.photos_qty, p.weight_g,
       p.length_cm, p.height_cm, p.width_cm,
       (p.length_cm::bigint * p.height_cm * p.width_cm),
       (p.weight_g::numeric / 1000)::numeric(10,3)
FROM lk
CROSS JOIN staging.product p
LEFT JOIN core.dim_category t ON t.name_pt = p.category_name_pt AND NOT t.is_unknown;
