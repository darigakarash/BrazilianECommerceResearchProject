-- Календарь-раскладка. Нужен отдельной таблицей по двум причинам:
--   1) у пустых по заказам дней должна быть строка, иначе график «съест» провал;
--   2) годы 2016 и 2018 неполные (ряд обрывается в августе) — год-флаг
--      is_partial_year не даст построить некорректное сравнение год-к-году.
CREATE TABLE IF NOT EXISTS core.dim_date (
    date_key    integer PRIMARY KEY,      -- 20180829
    date        date NOT NULL UNIQUE,
    year        smallint NOT NULL,
    quarter     smallint NOT NULL,
    month       smallint NOT NULL,
    month_name  text NOT NULL,
    month_start date NOT NULL,
    week_iso    smallint NOT NULL,
    day         smallint NOT NULL,
    day_name    text NOT NULL,
    is_weekend  boolean NOT NULL,
    is_partial_year boolean NOT NULL,     -- год покрыт рядом не целиком
    year_months_covered smallint NOT NULL -- сколько месяцев года реально есть в данных
);
TRUNCATE core.dim_date CASCADE;  -- факты пересоберём следом по порядку сборки
INSERT INTO core.dim_date
-- Границы берём по ВСЕМ событиям модели, а не только по заказам: отзывы приходят
-- через недели после доставки и иначе висели бы за пределами календаря (проверено).
WITH bounds AS (
    SELECT least((SELECT min(purchase_ts)::date FROM staging."order"),
                 (SELECT min(created_ts)::date  FROM staging.review))            AS d1,
           greatest((SELECT max(purchase_ts)::date FROM staging."order"),
                    (SELECT max(created_ts)::date  FROM staging.review))         AS d2
), covered AS (
    SELECT extract(year from purchase_ts)::smallint AS y,
           count(DISTINCT (extract(year from purchase_ts), extract(month from purchase_ts)))::smallint AS months
    FROM staging."order" GROUP BY 1
)
SELECT to_char(d.day,'YYYYMMDD')::int, d.day, extract(year from d.day)::smallint,
       extract(quarter from d.day)::smallint, extract(month from d.day)::smallint,
       to_char(d.day,'FMMonth'), date_trunc('month', d.day)::date,
       extract(week from d.day)::smallint, extract(day from d.day)::smallint,
       to_char(d.day,'FMDay'), extract(isodow from d.day) IN (6,7),
       c.months < 12, c.months
FROM bounds b
CROSS JOIN LATERAL generate_series(b.d1, b.d2, interval '1 day') AS d(day)
JOIN covered c ON c.y = extract(year from d.day)::smallint;

CREATE INDEX IF NOT EXISTS ix_dim_date_month ON core.dim_date (year, month);
