-- Сверка после сборки модели. Отвечает на вопрос «правки не сломали ли остальное»:
-- ни один заказ не потерялся, деньги сходятся до копейки, витрина не врёт относительно
-- модели, справочники покрывают факты.
--
-- Это ФУНКЦИЯ, а не скрипт с выводами: так её может вызвать и человек, и check_data.py,
-- и CI, и получить код возврата. Денег касаются проверки в копейках — сравнение
-- numeric после суммирований не всегда точен на уровне «просто =».
CREATE OR REPLACE FUNCTION dq.model_checks()
RETURNS TABLE (check_id text, title text, expected bigint, actual bigint, verdict text)
LANGUAGE plpgsql STABLE AS $fn$   -- plpgsql: тело проверяется при первом вызове,
                                            -- поэтому функцию можно создать и до витрин
BEGIN
  RETURN QUERY
WITH t(check_id, title, expected, actual) AS (
  VALUES
  ('MC-01','заказов в raw',
   (SELECT count(*) FROM raw.orders)::bigint,
   (SELECT count(*) FROM staging."order")::bigint),
  ('MC-02','заказов в fact_order = в staging',
   (SELECT count(*) FROM staging."order")::bigint,
   (SELECT count(*) FROM core.fact_order)::bigint),
  ('MC-03','позиций в fact_order_item = в staging',
   (SELECT count(*) FROM staging.order_item)::bigint,
   (SELECT count(*) FROM core.fact_order_item)::bigint),
  ('MC-04','платежей в fact_payment = в staging',
   (SELECT count(*) FROM staging.payment)::bigint,
   (SELECT count(*) FROM core.fact_payment)::bigint),
  ('MC-05','отзывов в fact_review = в staging',
   (SELECT count(*) FROM staging.review)::bigint,
   (SELECT count(*) FROM core.fact_review)::bigint),
  ('MC-06','GMV модели = эталон выгрузки (копейки)',
   (SELECT (sum((price::numeric + freight_value::numeric) * 100))::bigint FROM raw.order_items),
   (SELECT (sum(gmv * 100))::bigint FROM core.fact_order)),
  ('MC-07','сумма платежей модели = эталон выгрузки (копейки)',
   (SELECT (sum(payment_value::numeric * 100))::bigint FROM raw.order_payments),
   (SELECT (sum(payment_value * 100))::bigint FROM core.fact_payment)),
  ('MC-08','GMV витрины категорий = GMV модели (копейки)',
   (SELECT (sum(gmv * 100))::bigint FROM core.fact_order),
   (SELECT (sum(gmv * 100))::bigint FROM mart.category)),
  ('MC-09','заказов с revenue больше gmv', 0::bigint,
   (SELECT count(*) FROM core.fact_order WHERE revenue > gmv)::bigint),
  ('MC-10','отменённых или недоступных с revenue > 0', 0::bigint,
   (SELECT count(*) FROM core.fact_order WHERE excluded_from_revenue AND revenue > 0)::bigint),
  ('MC-11','заказов без позиции (ожидаем известный остаток)', 775::bigint,
   (SELECT count(*) FROM core.fact_order WHERE n_items = 0)::bigint),
  ('MC-12','заказов без платежа', 1::bigint,
   (SELECT count(*) FROM core.fact_order WHERE n_payments = 0)::bigint),
  ('MC-13','доставка раньше покупки в модели', 0::bigint,
   (SELECT count(*) FROM core.fact_order WHERE delivered_ts < purchase_ts)::bigint),
  ('MC-14','заказов с датой покупки вне календаря', 0::bigint,
   (SELECT count(*) FROM core.fact_order f
      LEFT JOIN core.dim_date d ON d.date_key = f.purchase_date_key
     WHERE d.date_key IS NULL)::bigint),
  ('MC-15','покупателей без координат', 268::bigint,
   (SELECT count(*) FROM core.dim_customer WHERE geo_key IS NULL)::bigint),
  ('MC-16','категория «без категории» покрывает ровно 610 товаров', 610::bigint,
   (SELECT count(*) FROM core.dim_product p JOIN core.dim_category c USING (category_key)
     WHERE c.unknown_reason = 'без категории')::bigint),
  ('MC-17','категория «нет перевода» покрывает ровно 13 товаров', 13::bigint,
   (SELECT count(*) FROM core.dim_product p JOIN core.dim_category c USING (category_key)
     WHERE c.unknown_reason = 'нет перевода')::bigint),
  ('MC-18','когорта нулевого смещения = все покупатели',
   (SELECT count(DISTINCT customer_key) FROM core.fact_order)::bigint,
   -- когорта нулевого смещения — строка на каждую когорту, поэтому суммируем по всем
   (SELECT sum(buyers) FROM mart.cohort WHERE month_offset = 0)::bigint),
  ('MC-19','отзывов не на последний отзыв в оценке заказа', 0::bigint,
   (SELECT count(*) FROM core.fact_order f JOIN core.fact_review r USING (order_id)
     WHERE f.has_review AND NOT r.is_last_for_order
       AND f.review_score IS DISTINCT FROM r.review_score
       AND f.review_score IS DISTINCT FROM (
            SELECT review_score FROM core.fact_review x
             WHERE x.order_id = f.order_id AND x.is_last_for_order))::bigint),
  ('MC-20','разрез спроса покрывает заказы с известным штатом',
   (SELECT count(*) FROM core.fact_order f JOIN core.dim_customer c USING (customer_key)
     WHERE c.state <> '??')::bigint,
   (SELECT sum(orders)::bigint FROM mart.geo_demand)::bigint)
)
-- Имена выходных параметров функции совпадают с именами колонок: в plpgsql это
-- конфликт имён, поэтому все ссылки квалифицированы таблицей t.
SELECT t.check_id, t.title, t.expected, t.actual,
       CASE WHEN t.expected = t.actual THEN 'pass' ELSE 'fail' END
  FROM t
 ORDER BY t.check_id;
END
$fn$;
