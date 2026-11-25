-- Слой RAW: плоское зеркало CSV от Olist (Kaggle, olistbr/brazilian-ecommerce, версия 2).
--
-- Почему все колонки TEXT, хотя часть из них числа и даты:
--   1) raw обязан отвечать на вопрос «что было в файле», а не «как мы это поняли»;
--      кастинг на входе необратим — потерянный хвост дроби или кривая дата исчезнут
--      вместе с возможностью это обнаружить;
--   2) кастинг и нормализация — работа слоя staging, где они видны в diff и проверяемы
--      правилами качества;
--   3) пустое поле CSV трактуем как NULL (см. etl/load.py) — это единственное решение,
--      которое мы принимаем на входе, и оно задокументировано.
--
-- Имена колонок повторяют исходники 1-в-1, включая опечатку источника
-- product_name_lenght / product_description_lenght: «починить» их здесь значит
-- потерять сверку с файлом. Переименование — на staging.
--
-- Скрипт идемпотентен: применяется повторно без потерь (CREATE TABLE IF NOT EXISTS).

SET search_path TO raw, public;

CREATE TABLE IF NOT EXISTS raw.customers (
    customer_id             text,   -- идентификатор заказа-владельца (не уникален на клиента!)
    customer_unique_id      text,   -- вот это идентификатор клиента: по нему считаем повторные покупки
    customer_zip_code_prefix text,  -- первые 5 символов CEP, ключ к geolocation (один-ко-многим)
    customer_city           text,
    customer_state          text,   -- UF, 2 буквы
    _loaded_at              timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS raw.geolocation (
    geolocation_zip_code_prefix text,
    geolocation_lat             text,
    geolocation_lng             text,
    geolocation_city            text,
    geolocation_state           text,
    _loaded_at                  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS raw.order_items (
    order_id          text,
    order_item_id     text,   -- порядковый номер позиции внутри заказа
    product_id        text,
    seller_id         text,
    shipping_limit_date text, -- обязательный срок передачи в перевозку, не факт доставки
    price             text,   -- цена позиции, BRL
    freight_value     text,   -- стоимость доставки по позиции, BRL
    _loaded_at        timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS raw.order_payments (
    order_id            text,
    payment_sequential  text,   -- порядковый номер платежа в заказе (у одного заказа их несколько)
    payment_type        text,   -- credit_card, boleto, voucher, not_defined
    payment_installments text,
    payment_value       text,   -- включает стоимость доставки; НЕ складывать с ценой позиции
    _loaded_at          timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS raw.order_reviews (
    review_id             text,
    order_id              text,
    review_score          text,   -- 1..5
    review_comment_title  text,
    review_comment_message text,  -- свободный текст на португальском
    review_creation_date  text,
    review_answer_timestamp text,
    _loaded_at            timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS raw.orders (
    order_id                     text,
    customer_id                  text,
    order_status                 text,   -- delivered/shipped/canceled/unavailable/invoiced/processing/created/approved
    order_purchase_timestamp     text,
    order_approved_at            text,   -- платёж одобрен; у части заказов пустой
    order_delivered_carrier_date text,   -- передан перевозчику
    order_delivered_customer_date text, -- получен клиентом; пустой у недоставленных
    order_estimated_delivery_date text, -- обещание клиенту: точка отсчёта для «просрочки»
    _loaded_at                   timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS raw.products (
    product_id              text,
    product_category_name   text,   -- на португальском, требует category_translation
    product_name_lenght     text,   -- опечатка источника сохранена намеренно
    product_description_lenght text,
    product_photos_qty      text,
    product_weight_g        text,
    product_length_cm       text,
    product_height_cm       text,
    product_width_cm        text,
    _loaded_at              timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS raw.sellers (
    seller_id             text,
    seller_zip_code_prefix text,
    seller_city           text,
    seller_state          text,
    _loaded_at            timestamptz NOT NULL DEFAULT now()
);

-- BOM в начале файла и CR в концах строк; читаются как utf-8-sig (см. etl/load.py).
CREATE TABLE IF NOT EXISTS raw.category_translation (
    product_category_name        text,
    product_category_name_english text,
    _loaded_at                   timestamptz NOT NULL DEFAULT now()
);

-- Журнал загрузок: чем доказываем, что данные не «просто как-то оказались в базе».
CREATE TABLE IF NOT EXISTS raw.load_log (
    loaded_at   timestamptz  NOT NULL DEFAULT now(),
    src_file    text         NOT NULL,
    target_table text        NOT NULL,
    row_count   bigint       NOT NULL,
    sha256      text         NOT NULL,   -- сверяется с data/MANIFEST.sha256
    file_bytes  bigint       NOT NULL,
    duration_ms integer      NOT NULL,
    loader_version text      NOT NULL
);

COMMENT ON SCHEMA raw IS 'зеркало исходных CSV; не редактируется, не чистится, не переопределяется';
COMMENT ON TABLE raw.load_log IS 'история загрузок с контрольной суммой файла';
COMMENT ON COLUMN raw.customers.customer_id IS 'уникален на заказ, НЕ на клиента: retention по нему даст 100% ложных повторов';
COMMENT ON COLUMN raw.order_payments.payment_value IS 'сумма платежа с доставкой; сумма по всем платежам заказа не равна сумме позиций';
COMMENT ON COLUMN raw.orders.order_estimated_delivery_date IS 'обещанный срок: сравнение с fact доставки даёт просрочку';
