-- Зерно: ОДИН отзыв. Ключ (order_id, review_id): review_id не уникален (DQ-09, 789).
CREATE TABLE IF NOT EXISTS core.fact_review (
    order_id text NOT NULL REFERENCES core.fact_order(order_id),
    review_id text NOT NULL,
    customer_key integer NOT NULL REFERENCES core.dim_customer(customer_key),
    review_date_key integer NOT NULL REFERENCES core.dim_date(date_key),
    review_score smallint NOT NULL,
    has_text boolean NOT NULL,
    text_length integer NOT NULL,
    is_last_for_order boolean NOT NULL,
    created_ts timestamptz NOT NULL, answer_ts timestamptz,
    lag_after_delivery_days integer,   -- насколько отзыв «опоздал» к доставке
    answer_lag_hours numeric(10,1),
    PRIMARY KEY (order_id, review_id)
);
TRUNCATE core.fact_review;
INSERT INTO core.fact_review
SELECT r.order_id, r.review_id, o.customer_key, to_char(r.created_ts,'YYYYMMDD')::int,
       r.review_score, r.has_text, r.text_length, r.is_last_for_order,
       r.created_ts, r.answer_ts,
       CASE WHEN o.delivered_ts IS NULL THEN NULL
            ELSE (r.created_ts::date - o.delivered_ts::date)::int END,
       (extract(epoch from (r.answer_ts - r.created_ts)) / 3600)::numeric(10,1)
FROM staging.review r
JOIN core.fact_order o USING (order_id)
WHERE r.created_ts::date BETWEEN (SELECT min(date) FROM core.dim_date)
                             AND (SELECT max(date) FROM core.dim_date);

CREATE INDEX IF NOT EXISTS ix_review_score ON core.fact_review (review_score);
CREATE INDEX IF NOT EXISTS ix_review_date  ON core.fact_review (review_date_key);
