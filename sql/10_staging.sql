-- Слой STAGING: данные получают типы, имена и признаки. Сырьё не меняется, здесь
-- строится КОПИЯ. Каждое решение из docs/data_quality.md реализовано одним полем,
-- и в подписи поля указано правило, из которого оно выросло.
--
-- Почему DROP ... CASCADE: слой пересобирается целиком вместе со всем, что ниже по
-- потоку (./run.sh build), поэтому висящих зависимостей оставаться не может.
-- Без CASCADE пересборка падала бы на первой же вьюхе ниже по потоку.

-- ─── заказы ───────────────────────────────────────────────────────────────────
DROP TABLE IF EXISTS staging."order" CASCADE;
CREATE TABLE staging."order" (
    order_id            text PRIMARY KEY,
    customer_id         text NOT NULL,
    order_status        text NOT NULL,
    status_group        text NOT NULL CHECK (status_group IN ('delivered','in_progress','cancelled','unavailable')),
    purchase_ts         timestamptz NOT NULL,
    approved_ts         timestamptz,
    carrier_ts          timestamptz,
    delivered_ts        timestamptz,
    estimated_ts        timestamptz NOT NULL,
    -- деньги считаются на уровне позиций (fact_order_item); здесь только даты и статусы
    is_cancelled               boolean NOT NULL,   -- DQ: 625
    is_unavailable             boolean NOT NULL,   -- DQ: 609
    excluded_from_revenue      boolean NOT NULL,   -- решение владельца: в GMV да, в выручку нет
    has_delivery_date          boolean NOT NULL,   -- DQ-21: 8 заказов без даты доставки
    is_late                    boolean,            -- DQ: 7 827; NULL если доставлено неизвестно
    promise_gap_days           integer,            -- >0 = просрочка относительно обещания
    delivery_days              integer,            -- покупка -> доставка в днях
    promise_lead_days          integer,            -- сколько дней мы клиенту пообещали
    is_long_tail               boolean NOT NULL,   -- доставка >60 дней (306)
    is_date_conflict           boolean NOT NULL,   -- DQ-18/19/20: 166+23+1
    is_approved_missing        boolean NOT NULL,   -- DQ-23: 160
    is_cancelled_after_delivery boolean NOT NULL   -- DQ-22: 6
);

INSERT INTO staging."order"
SELECT
    order_id,
    customer_id,
    order_status,
    CASE WHEN order_status = 'delivered' THEN 'delivered'
         WHEN order_status = 'canceled'  THEN 'cancelled'
         WHEN order_status = 'unavailable' THEN 'unavailable'
         ELSE 'in_progress' END,
    order_purchase_timestamp::timestamptz,
    NULLIF(order_approved_at,'')::timestamptz,
    NULLIF(order_delivered_carrier_date,'')::timestamptz,
    NULLIF(order_delivered_customer_date,'')::timestamptz,
    NULLIF(order_estimated_delivery_date,'')::timestamptz::timestamptz,
    order_status = 'canceled',
    order_status = 'unavailable',
    order_status IN ('canceled','unavailable'),
    NULLIF(order_delivered_customer_date,'') IS NOT NULL,
    CASE WHEN NULLIF(order_delivered_customer_date,'') IS NULL THEN NULL
         ELSE NULLIF(order_delivered_customer_date,'')::timestamptz > NULLIF(order_estimated_delivery_date,'')::timestamptz END,
    CASE WHEN NULLIF(order_delivered_customer_date,'') IS NULL THEN NULL
         ELSE (NULLIF(order_delivered_customer_date,'')::date - NULLIF(order_estimated_delivery_date,'')::date)::int END,
    CASE WHEN NULLIF(order_delivered_customer_date,'') IS NULL THEN NULL
         ELSE (NULLIF(order_delivered_customer_date,'')::date - order_purchase_timestamp::date)::int END,
    (NULLIF(order_estimated_delivery_date,'')::date - order_purchase_timestamp::date)::int,
    COALESCE((NULLIF(order_delivered_customer_date,'')::date - order_purchase_timestamp::date) > 60, false),
    -- coalesce обязателен: когда обеих дат нет, все три сравнения дают NULL, а не false
    COALESCE(
      (NULLIF(order_delivered_carrier_date,'')::timestamptz < order_purchase_timestamp::timestamptz)
      OR (NULLIF(order_delivered_customer_date,'')::timestamptz < NULLIF(order_delivered_carrier_date,'')::timestamptz)
      OR (NULLIF(order_delivered_customer_date,'') IS NOT NULL AND NULLIF(order_delivered_carrier_date,'') IS NULL),
      false),
    NULLIF(order_approved_at,'') IS NULL,
    order_status = 'canceled' AND NULLIF(order_delivered_customer_date,'') IS NOT NULL
FROM raw.orders;

-- ─── позиции ──────────────────────────────────────────────────────────────────
DROP TABLE IF EXISTS staging.order_item CASCADE;
CREATE TABLE staging.order_item (
    order_id     text NOT NULL,
    order_item_id smallint NOT NULL,
    product_id   text NOT NULL,
    seller_id    text NOT NULL,
    shipping_limit_ts timestamptz,
    price        numeric(12,2) NOT NULL CHECK (price > 0),      -- DQ-10
    freight_value numeric(12,2) NOT NULL CHECK (freight_value >= 0),
    line_total   numeric(12,2) NOT NULL,
    freight_share numeric(5,4),   -- доля доставки в чеке: где логистика съедает цену
    PRIMARY KEY (order_id, order_item_id)                        -- DQ-06
);
INSERT INTO staging.order_item
SELECT order_id, order_item_id::smallint, product_id, seller_id,
       NULLIF(shipping_limit_date,'')::timestamptz,
       price::numeric(12,2), freight_value::numeric(12,2),
       (price::numeric + freight_value::numeric)::numeric(12,2),
       (freight_value::numeric / NULLIF(price::numeric + freight_value::numeric, 0))::numeric(5,4)
FROM raw.order_items;

-- ─── платежи ──────────────────────────────────────────────────────────────────
DROP TABLE IF EXISTS staging.payment CASCADE;
CREATE TABLE staging.payment (
    order_id   text NOT NULL,
    seq        smallint NOT NULL,
    payment_type text NOT NULL,
    installments smallint NOT NULL CHECK (installments BETWEEN 0 AND 24),
    -- 0 встречается 2 раза, обе строки — вторая часть разделённого платежа: это
    -- «рассрочка неприменима», а не «0 рассрочек». Значение сохраняем как есть
    -- (DQ-38), в разбивке по рассрочкам оно идёт в «не указана».
    payment_value numeric(12,2) NOT NULL CHECK (payment_value >= 0),
    PRIMARY KEY (order_id, seq)                                  -- DQ-07
);
INSERT INTO staging.payment
SELECT order_id, payment_sequential::smallint,
       coalesce(nullif(trim(payment_type),''), 'not_defined'),
       payment_installments::smallint, payment_value::numeric(12,2)
FROM raw.order_payments;

-- ─── отзывы ───────────────────────────────────────────────────────────────────
DROP TABLE IF EXISTS staging.review CASCADE;
CREATE TABLE staging.review (
    order_id   text NOT NULL,
    review_id  text NOT NULL,
    review_score smallint NOT NULL CHECK (review_score BETWEEN 1 AND 5),   -- DQ-11
    comment_title_raw  text,
    comment_text_raw   text,          -- оригинал остаётся как доказательство
    comment_text_clean text,          -- DQ-28: переводы строк -> пробелы
    has_text   boolean NOT NULL,      -- считается ПОСЛЕ нормализации
    text_length integer NOT NULL,
    created_ts timestamptz NOT NULL,
    answer_ts  timestamptz,
    is_last_for_order boolean NOT NULL,   -- решение: оценка заказа = самый поздний отзыв
    PRIMARY KEY (order_id, review_id)      -- DQ-09: review_id НЕ уникален (789)
);
INSERT INTO staging.review
SELECT order_id, review_id, review_score::smallint,
       NULLIF(review_comment_title,''),
       review_comment_message,
       NULLIF(btrim(translate(coalesce(review_comment_message,''), E'\r\n', E'  ')), ''),
       coalesce(nullif(btrim(translate(coalesce(review_comment_message,''), E'\r\n', E'  ')), ''), '') <> '',
       length(coalesce(nullif(btrim(translate(coalesce(review_comment_message,''), E'\r\n', E'  ')), ''), '')),
       NULLIF(review_creation_date,'')::timestamptz,
       NULLIF(review_answer_timestamp,'')::timestamptz,
       ROW_NUMBER() OVER (PARTITION BY order_id
                          ORDER BY NULLIF(review_creation_date,'')::timestamptz DESC, review_id) = 1
FROM raw.order_reviews;

-- ─── покупатели, товары, продавцы, переводы ───────────────────────────────────
DROP TABLE IF EXISTS staging.customer CASCADE;
CREATE TABLE staging.customer (
    customer_id text PRIMARY KEY,
    customer_unique_id text NOT NULL,      -- по нему считаем удержание
    zip_prefix integer NOT NULL,
    city text NOT NULL,                    -- нормализовано: lower + btrim + схлопнутые пробелы
    state char(2) NOT NULL
);
INSERT INTO staging.customer
SELECT customer_id, customer_unique_id, customer_zip_code_prefix::int,
       btrim(regexp_replace(lower(customer_city), '\s+', ' ', 'g')),
       upper(coalesce(nullif(trim(customer_state),''), '??'))
FROM raw.customers;

DROP TABLE IF EXISTS staging.product CASCADE;
CREATE TABLE staging.product (
    product_id text PRIMARY KEY,
    category_name_pt text,                 -- NULL = категории нет вообще (DQ-25: 610)
    product_name_length integer,
    description_length  integer,
    photos_qty smallint,
    weight_g   integer,
    length_cm  integer, height_cm integer, width_cm integer
);
INSERT INTO staging.product
SELECT product_id, NULLIF(product_category_name,''),
       NULLIF(product_name_lenght,'')::int, NULLIF(product_description_lenght,'')::int,
       NULLIF(product_photos_qty,'')::smallint, NULLIF(product_weight_g,'')::int,
       NULLIF(product_length_cm,'')::int, NULLIF(product_height_cm,'')::int,
       NULLIF(product_width_cm,'')::int
FROM raw.products;

DROP TABLE IF EXISTS staging.seller CASCADE;
CREATE TABLE staging.seller (
    seller_id text PRIMARY KEY,
    zip_prefix integer,
    city text,
    state char(2)
);
INSERT INTO staging.seller
SELECT seller_id, NULLIF(seller_zip_code_prefix,'')::int,
       NULLIF(btrim(regexp_replace(lower(seller_city), '\s+', ' ', 'g')),''),
       NULLIF(upper(trim(seller_state)),'')
FROM raw.sellers;

DROP TABLE IF EXISTS staging.category_translation CASCADE;
CREATE TABLE staging.category_translation (
    category_name_pt text PRIMARY KEY,
    category_name_en text NOT NULL
);
INSERT INTO staging.category_translation
SELECT product_category_name, product_category_name_english FROM raw.category_translation;

CREATE INDEX IF NOT EXISTS ix_order_purchase ON staging."order" (purchase_ts);
CREATE INDEX IF NOT EXISTS ix_item_product   ON staging.order_item (product_id);
CREATE INDEX IF NOT EXISTS ix_item_seller    ON staging.order_item (seller_id);
CREATE INDEX IF NOT EXISTS ix_customer_uniq  ON staging.customer (customer_unique_id);
