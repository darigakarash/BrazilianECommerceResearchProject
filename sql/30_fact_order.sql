-- Зерно: ОДИН заказ. Все деньги этого заказа сведены сюда агрегатами, чтобы
-- «сколько заказ принёс» можно было читать одной строкой, не помня про fan-out.
CREATE TABLE IF NOT EXISTS core.fact_order (
    order_id     text PRIMARY KEY REFERENCES staging."order"(order_id),
    customer_key integer NOT NULL REFERENCES core.dim_customer(customer_key),
    purchase_date_key integer NOT NULL REFERENCES core.dim_date(date_key),
    order_status text NOT NULL,
    status_group text NOT NULL,
    is_cancelled boolean NOT NULL, is_unavailable boolean NOT NULL,
    excluded_from_revenue boolean NOT NULL, has_delivery_date boolean NOT NULL,
    is_late boolean, promise_gap_days integer, delivery_days integer,
    promise_lead_days integer, is_long_tail boolean NOT NULL,
    is_date_conflict boolean NOT NULL, is_approved_missing boolean NOT NULL,
    is_cancelled_after_delivery boolean NOT NULL,
    purchase_ts timestamptz NOT NULL, approved_ts timestamptz,
    carrier_ts timestamptz, delivered_ts timestamptz, estimated_ts timestamptz,
    -- агрегаты по позициям
    n_items      integer NOT NULL,
    subtotal     numeric(12,2) NOT NULL,
    freight      numeric(12,2) NOT NULL,
    gmv          numeric(12,2) NOT NULL,      -- решение владельца: отменённые входят в объём
    revenue      numeric(12,2) NOT NULL,      -- но не в выручку
    n_sellers    integer NOT NULL,
    -- агрегаты по платежам (отдельный факт, сюда попадает только свёрнутое)
    n_payments   integer NOT NULL,
    payment_total numeric(12,2) NOT NULL,
    -- отзывы: оценка заказа = самый поздний отзыв (решение владельца)
    has_review   boolean NOT NULL,
    review_score smallint
);
-- CASCADE обязателен: на fact_order ссылаются внешние ключи из fact_order_item,
-- fact_payment и fact_review, обычным TRUNCATE их не очистить. Означает, что после
-- этого файла обязаны пересобраться 31, 32 и 33 — за этим следит etl/build_star.py.
TRUNCATE core.fact_order CASCADE;
-- Агрегаты считаются один раз по всей таблице и присоединяются, а не «на каждую
-- строку заказа»: вариант с коррелированными LATERAL-подзапросами на 99 441 заказе
-- не укладывался в разумное время (проверено), здесь план — два hash-джойна.
INSERT INTO core.fact_order
WITH agg_item AS (
    SELECT order_id, count(*) AS n_items, sum(price) AS subtotal, sum(freight_value) AS freight,
           sum(line_total) AS gmv, count(DISTINCT seller_id) AS n_sellers
      FROM staging.order_item GROUP BY order_id
), agg_pay AS (
    SELECT order_id, count(*) AS n_payments, sum(payment_value) AS payment_total
      FROM staging.payment GROUP BY order_id
), last_review AS (
    SELECT order_id, review_score FROM staging.review WHERE is_last_for_order
)
SELECT o.order_id, c.customer_key, to_char(o.purchase_ts,'YYYYMMDD')::int,
       o.order_status, o.status_group,
       o.is_cancelled, o.is_unavailable, o.excluded_from_revenue, o.has_delivery_date,
       o.is_late, o.promise_gap_days, o.delivery_days, o.promise_lead_days,
       o.is_long_tail, o.is_date_conflict, o.is_approved_missing, o.is_cancelled_after_delivery,
       o.purchase_ts, o.approved_ts, o.carrier_ts, o.delivered_ts, o.estimated_ts,
       coalesce(i.n_items,0), coalesce(i.subtotal,0), coalesce(i.freight,0), coalesce(i.gmv,0),
       CASE WHEN o.excluded_from_revenue THEN 0 ELSE coalesce(i.gmv,0) END,
       coalesce(i.n_sellers,0),
       coalesce(p.n_payments,0), coalesce(p.payment_total,0),
       lr.order_id IS NOT NULL, lr.review_score
FROM staging."order" o
JOIN staging.customer cu ON cu.customer_id = o.customer_id
JOIN core.dim_customer c ON c.customer_unique_id = cu.customer_unique_id
LEFT JOIN agg_item  i  USING (order_id)
LEFT JOIN agg_pay   p  USING (order_id)
LEFT JOIN last_review lr USING (order_id);

CREATE INDEX IF NOT EXISTS ix_fact_order_customer ON core.fact_order (customer_key);
CREATE INDEX IF NOT EXISTS ix_fact_order_date     ON core.fact_order (purchase_date_key);
CREATE INDEX IF NOT EXISTS ix_fact_order_status   ON core.fact_order (order_status);
CREATE INDEX IF NOT EXISTS ix_fact_order_late     ON core.fact_order (is_late) WHERE has_delivery_date;
