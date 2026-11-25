-- Зерно: ОДИН платёж. Отдельно от позиций сознательно: у 99 441 заказа 103 886
-- платежных строк, и склейка их с позициями в одну таблицу подняла бы сумму
-- на R$ 165 318,88 на пустом месте (это и есть fan-out).
CREATE TABLE IF NOT EXISTS core.fact_payment (
    order_id text NOT NULL REFERENCES core.fact_order(order_id),
    payment_sequential smallint NOT NULL,
    customer_key integer NOT NULL REFERENCES core.dim_customer(customer_key),
    purchase_date_key integer NOT NULL REFERENCES core.dim_date(date_key),
    payment_type text NOT NULL,
    installments smallint NOT NULL,        -- 0 = «не указана» (2 строки, DQ-38)
    payment_value numeric(12,2) NOT NULL,
    excluded_from_revenue boolean NOT NULL,
    PRIMARY KEY (order_id, payment_sequential)
);
TRUNCATE core.fact_payment;
INSERT INTO core.fact_payment
SELECT p.order_id, p.seq, o.customer_key, o.purchase_date_key,
       p.payment_type, p.installments, p.payment_value, o.excluded_from_revenue
FROM staging.payment p
JOIN core.fact_order o USING (order_id);

CREATE INDEX IF NOT EXISTS ix_payment_type ON core.fact_payment (payment_type);
CREATE INDEX IF NOT EXISTS ix_payment_date ON core.fact_payment (purchase_date_key);
