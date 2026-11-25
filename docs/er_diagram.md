# Модель данных (ER)

Файл собран скриптом `etl/er_diagram.py` из каталога базы: сущности, типы и связи
взяты из `information_schema`, поэтому не могут разойтись со схемой.
Пересобрать после изменений: `./run.sh er`.

## Слои и зерно

```
файлы CSV -> raw.* -> staging.* -> core.* (звезда) -> mart.* (витрины)
                        ^
                        └ dq.* правила и журнал проверок
```

Правило выбора зерна: **одна строка факта отвечает на один вопрос и не зависит от
количества строк в другом факте.** Поэтому позиций, платежей и отзывов три разных
факта, а не одна широкая таблица.

| Таблица | Одна строка это |
|---|---|
| `core.dim_category` | одна категория (включая два разных «не знаю») |
| `core.dim_customer` | один покупатель (customer_unique_id) |
| `core.dim_date` | один календарный день |
| `core.dim_geolocation` | один почтовый префикс (центр тяжести точек) |
| `core.dim_product` | один товар |
| `core.dim_seller` | один продавец |
| `core.fact_order` | один заказ |
| `core.fact_order_item` | одна позиция заказа |
| `core.fact_payment` | один платёж |
| `core.fact_review` | один отзыв |

## Схема

```mermaid
erDiagram
    core_dim_category ||--o{ core_dim_product : "category_key"
    core_dim_customer ||--o{ core_fact_order : "customer_key"
    core_dim_customer ||--o{ core_fact_payment : "customer_key"
    core_dim_customer ||--o{ core_fact_review : "customer_key"
    core_dim_date ||--o{ core_fact_order : "purchase_date_key"
    core_dim_date ||--o{ core_fact_order_item : "purchase_date_key"
    core_dim_date ||--o{ core_fact_payment : "purchase_date_key"
    core_dim_date ||--o{ core_fact_review : "review_date_key"
    core_dim_product ||--o{ core_fact_order_item : "product_key"
    core_dim_seller ||--o{ core_fact_order_item : "seller_key"
    core_fact_order ||--o{ core_fact_order_item : "order_id"
    core_fact_order ||--o{ core_fact_payment : "order_id"
    core_fact_order ||--o{ core_fact_review : "order_id"

    core_dim_category {
        int category_key PK NOT_NULL
        text name_pt
        text name_en  NOT_NULL
        text display_name  NOT_NULL
        bool is_unknown  NOT_NULL
        text unknown_reason
    }
    core_dim_customer {
        int customer_key PK NOT_NULL
        text customer_unique_id  NOT_NULL
        text city  NOT_NULL
        char state  NOT_NULL
        int zip_prefix  NOT_NULL
        int geo_key
    }
    core_dim_date {
        int date_key PK NOT_NULL
        date date  NOT_NULL
        smallint year  NOT_NULL
        smallint quarter  NOT_NULL
        smallint month  NOT_NULL
        text month_name  NOT_NULL
        date month_start  NOT_NULL
        smallint week_iso  NOT_NULL
        smallint day  NOT_NULL
        text day_name  NOT_NULL
        bool is_weekend  NOT_NULL
        bool is_partial_year  NOT_NULL
        smallint year_months_covered  NOT_NULL
    }
    core_dim_geolocation {
        int geo_key PK NOT_NULL
        int zip_prefix  NOT_NULL
        numeric lat  NOT_NULL
        numeric lng  NOT_NULL
        int n_points  NOT_NULL
        char state
        text city
    }
    core_dim_product {
        int product_key PK NOT_NULL
        text product_id  NOT_NULL
        int category_key FK NOT_NULL
        int name_length
        int description_length
        smallint photos_qty
        int weight_g
        int length_cm
        int height_cm
        int width_cm
        bigint volume_cm3
        numeric weight_kg
    }
    core_dim_seller {
        int seller_key PK NOT_NULL
        text seller_id  NOT_NULL
        text city
        char state
        int zip_prefix
        int geo_key
    }
    core_fact_order {
        text order_id PK NOT_NULL
        int customer_key FK NOT_NULL
        int purchase_date_key FK NOT_NULL
        text order_status  NOT_NULL
        text status_group  NOT_NULL
        bool is_cancelled  NOT_NULL
        bool is_unavailable  NOT_NULL
        bool excluded_from_revenue  NOT_NULL
        bool has_delivery_date  NOT_NULL
        bool is_late
        int promise_gap_days
        int delivery_days
        int promise_lead_days
        bool is_long_tail  NOT_NULL
        bool is_date_conflict  NOT_NULL
        bool is_approved_missing  NOT_NULL
        bool is_cancelled_after_delivery  NOT_NULL
        timestamptz purchase_ts  NOT_NULL
        timestamptz approved_ts
        timestamptz carrier_ts
        timestamptz delivered_ts
        timestamptz estimated_ts
        int n_items  NOT_NULL
        numeric subtotal  NOT_NULL
        numeric freight  NOT_NULL
        numeric gmv  NOT_NULL
        numeric revenue  NOT_NULL
        int n_sellers  NOT_NULL
        int n_payments  NOT_NULL
        numeric payment_total  NOT_NULL
        bool has_review  NOT_NULL
        smallint review_score
    }
    core_fact_order_item {
        text order_id PK NOT_NULL
        smallint order_item_id PK NOT_NULL
        int product_key FK NOT_NULL
        int seller_key FK NOT_NULL
        int purchase_date_key FK NOT_NULL
        numeric price  NOT_NULL
        numeric freight_value  NOT_NULL
        numeric line_total  NOT_NULL
        numeric freight_share
        timestamptz shipping_limit_ts
        bool excluded_from_revenue  NOT_NULL
    }
    core_fact_payment {
        text order_id PK NOT_NULL
        smallint payment_sequential PK NOT_NULL
        int customer_key FK NOT_NULL
        int purchase_date_key FK NOT_NULL
        text payment_type  NOT_NULL
        smallint installments  NOT_NULL
        numeric payment_value  NOT_NULL
        bool excluded_from_revenue  NOT_NULL
    }
    core_fact_review {
        text order_id PK NOT_NULL
        text review_id PK NOT_NULL
        int customer_key FK NOT_NULL
        int review_date_key FK NOT_NULL
        smallint review_score  NOT_NULL
        bool has_text  NOT_NULL
        int text_length  NOT_NULL
        bool is_last_for_order  NOT_NULL
        timestamptz created_ts  NOT_NULL
        timestamptz answer_ts
        int lag_after_delivery_days
        numeric answer_lag_hours
    }
```

## Почему связи устроены именно так

- **`core.fact_order`** — Зерно «заказ». Деньги aggregated с уровня позиций, чтобы «сколько принёс заказ» читалось одной строкой. gmv и revenue — разные колонки намеренно.
- **`core.fact_order_item`** — Зерно «позиция». Отдельный факт, а не колонки заказа: иначе суммы размножаются на число платежей.
- **`core.fact_payment`** — Зерно «платёж». Держится отдельно потому, что у 99 441 заказа 103 886 платежей; склейка с позициями подняла бы сумму на R$ 165 318,88.
- **`core.fact_review`** — Зерно «отзыв». Ключ составной, потому что review_id не уникален (789 повторов на разных заказах).
- **`core.dim_geolocation`** — Центр тяжести вместо роя точек: у 94,5% префиксов больше одной координаты, иначе гео-джойн размножает заказы.
- **`core.dim_category`** — Два разных «не знаю»: «без категории» (610 товаров) и «нет перевода» (13). Склеить их — значит потерять различие между дырой в данных и дырой в словаре.
- **`core.dim_date`** — Полная раскладка дней, включая дни без заказов, плюс флаг неполного года: сравнение «год к году» на обрезанном ряду врёт.
- **`core.dim_customer`** — Покупатель = customer_unique_id. Заказчик customer_id уникален на заказ, удержание по нему дало бы 100%.

## Внешние ключи, взятые из базы

| Откуда | Колонка | Куда |
|---|---|---|
| `core.dim_product` | `category_key` | `core.dim_category` |
| `core.fact_order` | `customer_key` | `core.dim_customer` |
| `core.fact_order` | `purchase_date_key` | `core.dim_date` |
| `core.fact_order_item` | `order_id` | `core.fact_order` |
| `core.fact_order_item` | `product_key` | `core.dim_product` |
| `core.fact_order_item` | `purchase_date_key` | `core.dim_date` |
| `core.fact_order_item` | `seller_key` | `core.dim_seller` |
| `core.fact_payment` | `customer_key` | `core.dim_customer` |
| `core.fact_payment` | `order_id` | `core.fact_order` |
| `core.fact_payment` | `purchase_date_key` | `core.dim_date` |
| `core.fact_review` | `customer_key` | `core.dim_customer` |
| `core.fact_review` | `order_id` | `core.fact_order` |
| `core.fact_review` | `review_date_key` | `core.dim_date` |

Всего внешних ключей: 13.
