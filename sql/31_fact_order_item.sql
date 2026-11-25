-- Зерно: ОДНА позиция заказа. Ключ (order_id, order_item_id) уникален (DQ-06).
CREATE TABLE IF NOT EXISTS core.fact_order_item (
    order_id text NOT NULL REFERENCES core.fact_order(order_id),
    order_item_id smallint NOT NULL,
    product_key integer NOT NULL REFERENCES core.dim_product(product_key),
    seller_key  integer NOT NULL REFERENCES core.dim_seller(seller_key),
    purchase_date_key integer NOT NULL REFERENCES core.dim_date(date_key),
    price numeric(12,2) NOT NULL, freight_value numeric(12,2) NOT NULL,
    line_total numeric(12,2) NOT NULL, freight_share numeric(5,4),
    shipping_limit_ts timestamptz,
    excluded_from_revenue boolean NOT NULL,
    PRIMARY KEY (order_id, order_item_id)
);
TRUNCATE core.fact_order_item;
INSERT INTO core.fact_order_item
SELECT i.order_id, i.order_item_id, p.product_key, s.seller_key,
       to_char(o.purchase_ts,'YYYYMMDD')::int,
       i.price, i.freight_value, i.line_total, i.freight_share, i.shipping_limit_ts,
       o.excluded_from_revenue
FROM staging.order_item i
JOIN core.fact_order o USING (order_id)
JOIN core.dim_product p USING (product_id)
JOIN core.dim_seller  s USING (seller_id);

CREATE INDEX IF NOT EXISTS ix_item_product ON core.fact_order_item (product_key);
CREATE INDEX IF NOT EXISTS ix_item_seller  ON core.fact_order_item (seller_key);
CREATE INDEX IF NOT EXISTS ix_item_date    ON core.fact_order_item (purchase_date_key);
