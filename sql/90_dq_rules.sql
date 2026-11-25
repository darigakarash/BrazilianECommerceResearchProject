-- Каталог правил качества данных.
--
-- Логика порога: мы НЕ утверждаем «должно быть красиво». Мы фиксируем измеренное значение
-- и требуем, чтобы оно неросло. Порог с comparison '<=' означает «не больше того, что мы
-- увидели и разобрали»: данные обновят, отклонение станет больше — правило закричит.
-- Для эталонных объёмов comparison '=' — любое изменение значит, что
-- изменились данные, а не качество.
--
-- severity:
--   error       — нарушает логику модели, CI валит сборку;
--   warn        — данные такие, решение принято и записано, следим за ростом;
--   info        — не дефект, а свойство данных или эталон объёма.
--
-- Каждый rule_id появляется в docs/data_quality.md с тем же числом и тем же решением.

CREATE TABLE IF NOT EXISTS dq.dq_rule (
    rule_id    text PRIMARY KEY,
    title      text NOT NULL,
    severity   text NOT NULL CHECK (severity IN ('error','warn','info')),
    suspect_sql text NOT NULL,   -- запрос, возвращающий ровно одно целое: сколько строк под подозрением
    threshold  bigint NOT NULL,  -- известное и разобранное значение
    comparison text NOT NULL DEFAULT '<=' CHECK (comparison IN ('<=','=')),
    decision   text NOT NULL     -- что с этим делаем (та же формулировка, что в docs)
);

-- Определения правил — это код: перезаписываем целиком, чтобы файл и база не разъезжались.
TRUNCATE dq.dq_rule;

INSERT INTO dq.dq_rule (rule_id, title, severity, suspect_sql, threshold, comparison, decision) VALUES
-- ── Ссылочная целостность: здесь всегда ноль, любое отклонение = сломанная загрузка ──
('DQ-01','позиции без заказа','error',
 $q$SELECT count(*) FROM raw.order_items i LEFT JOIN raw.orders o USING(order_id) WHERE o.order_id IS NULL$q$,
 0,'=','нет: проверять после каждой загрузки'),
('DQ-02','платежи без заказа','error',
 $q$SELECT count(*) FROM raw.order_payments p LEFT JOIN raw.orders o USING(order_id) WHERE o.order_id IS NULL$q$,
 0,'=','нет: проверять после каждой загрузки'),
('DQ-03','отзывы без заказа','error',
 $q$SELECT count(*) FROM raw.order_reviews r LEFT JOIN raw.orders o USING(order_id) WHERE o.order_id IS NULL$q$,
 0,'=','нет: проверять после каждой загрузки'),
('DQ-04','позиции с товаром, которого нет в справочнике','error',
 $q$SELECT count(*) FROM raw.order_items i LEFT JOIN raw.products p USING(product_id) WHERE p.product_id IS NULL$q$,
 0,'=','нет'),
('DQ-05','позиции с продавцом, которого нет в справочнике','error',
 $q$SELECT count(*) FROM raw.order_items i LEFT JOIN raw.sellers s USING(seller_id) WHERE s.seller_id IS NULL$q$,
 0,'=','нет'),
('DQ-06','дубли ключа заказа и номера позиции','error',
 $q$SELECT count(*) FROM (SELECT order_id,order_item_id FROM raw.order_items GROUP BY 1,2 HAVING count(*)>1) t$q$,
 0,'=','ключ fact_order_item = (order_id, order_item_id)'),
('DQ-07','дубли ключа заказа и номера платежа','error',
 $q$SELECT count(*) FROM (SELECT order_id,payment_sequential FROM raw.order_payments GROUP BY 1,2 HAVING count(*)>1) t$q$,
 0,'=','ключ fact_payment = (order_id, payment_sequential)'),
('DQ-08','дубли order_id в таблице заказов','error',
 $q$SELECT count(*) FROM (SELECT order_id FROM raw.orders GROUP BY 1 HAVING count(*)>1) t$q$,
 0,'=','ключ fact_order = order_id'),
('DQ-10','позиции с ценой ноль или минус','error',
 $q$SELECT count(*) FROM raw.order_items WHERE price::numeric <= 0$q$, 0,'=','нет'),
('DQ-11','оценка отзыва вне диапазона 1..5','error',
 $q$SELECT count(*) FROM raw.order_reviews WHERE review_score::int NOT BETWEEN 1 AND 5$q$, 0,'=','CHECK на core.fact_review'),
('DQ-12','гео-точка с координатами 0,0','error',
 $q$SELECT count(*) FROM raw.geolocation WHERE geolocation_lat::numeric=0 AND geolocation_lng::numeric=0$q$, 0,'=','исключить из центроида, если появится'),

-- ── review_id не является уникальным ключом ──
('DQ-09','review_id встретился на нескольких заказах','warn',
 $q$SELECT count(*) FROM (SELECT review_id FROM raw.order_reviews GROUP BY review_id HAVING count(DISTINCT order_id)>1) t$q$,
 789,'<=','review_id НЕ первичный ключ: в fact_review ключ (order_id, review_id); по review_id не дедупицируем'),

-- ── Заказы без деталей ──
('DQ-13','заказы без ни одной позиции','warn',
 $q$SELECT count(*) FROM raw.orders o WHERE NOT EXISTS (SELECT 1 FROM raw.order_items i WHERE i.order_id=o.order_id)$q$,
 775,'<=','в основном отменённые и unavailable; остаются в витрине заказов, в GMV по позициям не попадают'),
('DQ-14','без позиции, но статус НЕ отменён и НЕ unavailable','error',
 $q$SELECT count(*) FROM raw.orders o WHERE o.order_status NOT IN ('canceled','unavailable') AND NOT EXISTS (SELECT 1 FROM raw.order_items i WHERE i.order_id=o.order_id)$q$,
 8,'<=','разобрано поштучно (created 5, invoiced 2, shipped 1); в GMV не участвуют, число не должно расти'),
('DQ-15','заказы без ни одного платежа','warn',
 $q$SELECT count(*) FROM raw.orders o WHERE NOT EXISTS (SELECT 1 FROM raw.order_payments p WHERE p.order_id=o.order_id)$q$,
 1,'<=','исключены из платёжного микса, на GMV по позициям не влияет'),

-- ── Хронология: ноль там, где нарушение означало бы поломку данных ──
('DQ-16','одобрен раньше покупки','error',
 $q$SELECT count(*) FROM raw.orders WHERE NULLIF(order_approved_at,'')::timestamp < NULLIF(order_purchase_timestamp,'')::timestamp$q$,
 0,'=','нет'),
('DQ-17','обещанная дата доставки раньше покупки','error',
 $q$SELECT count(*) FROM raw.orders WHERE NULLIF(order_estimated_delivery_date,'')::timestamp < NULLIF(order_purchase_timestamp,'')::timestamp$q$,
 0,'=','нет'),
-- ── Хронология: измеренные конфликты, остаются в данных, не участвуют в части расчётов ──
('DQ-18','передан перевозчику раньше покупки','warn',
 $q$SELECT count(*) FROM raw.orders WHERE NULLIF(order_delivered_carrier_date,'')::timestamp < NULLIF(order_purchase_timestamp,'')::timestamp$q$,
 166,'<=','флаг is_date_conflict; в расчётах от «передан перевозчику» не участвует, в общих числах остаётся'),
('DQ-19','доставлен раньше, чем передан перевозчику','warn',
 $q$SELECT count(*) FROM raw.orders WHERE NULLIF(order_delivered_customer_date,'')::timestamp < NULLIF(order_delivered_carrier_date,'')::timestamp$q$,
 23,'<=','флаг is_date_conflict'),
('DQ-20','доставлен, но перевозчику не передавался','warn',
 $q$SELECT count(*) FROM raw.orders WHERE NULLIF(order_delivered_customer_date,'')::timestamp IS NOT NULL AND NULLIF(order_delivered_carrier_date,'')::timestamp IS NULL$q$,
 1,'<=','флаг is_date_conflict'),
('DQ-21','статус delivered, но даты доставки нет','warn',
 $q$SELECT count(*) FROM raw.orders WHERE order_status='delivered' AND NULLIF(order_delivered_customer_date,'')::timestamp IS NULL$q$,
 8,'<=','в знаменатель доли просрочек не входят'),
('DQ-22','отменён, но дата доставки стоит','warn',
 $q$SELECT count(*) FROM raw.orders WHERE order_status='canceled' AND NULLIF(order_delivered_customer_date,'')::timestamp IS NOT NULL$q$,
 6,'<=','флаг is_cancelled_after_delivery; в выручку не входит (решение владельца проекта)'),

-- ── Полнота ──
('DQ-23','нет даты одобрения платежа','warn',
 $q$SELECT count(*) FROM raw.orders WHERE NULLIF(order_approved_at,'')::timestamp IS NULL$q$,
 160,'<=','SLA «покупка->одобрение» считается только по заполненным, покрытие публикуем'),
('DQ-39','доставка дольше 60 календарных дней','info',
 $q$SELECT count(*) FROM raw.orders WHERE NULLIF(order_delivered_customer_date,'')::date - order_purchase_timestamp::date > 60$q$,
 298,'<=','определение приведено к целым календарным дням (по меткам времени было 306): считается один раз, в staging.is_long_tail'),
('DQ-24','нет даты доставки клиенту','info',
 $q$SELECT count(*) FROM raw.orders WHERE NULLIF(order_delivered_customer_date,'')::timestamp IS NULL$q$,
 2965,'<=','недоставленные и отменённые: SLA по факту только по доставленным'),
('DQ-25','товар без категории','warn',
 $q$SELECT count(*) FROM raw.products WHERE NULLIF(product_category_name,'') IS NULL$q$,
 610,'<=','в dim_category получает значение «без категории», суммы не теряются'),
('DQ-26','товар с категорией без перевода на английский','warn',
 $q$SELECT count(*) FROM raw.products p LEFT JOIN raw.category_translation t USING(product_category_name) WHERE NULLIF(p.product_category_name,'') IS NOT NULL AND t.product_category_name IS NULL$q$,
 13,'<=','получает «нет перевода» отдельно от «без категории»: 13 товаров и 2 категории'),
('DQ-27','почтовый префикс с несколькими точками','info',
 $q$SELECT count(*) FROM (SELECT geolocation_zip_code_prefix FROM raw.geolocation GROUP BY 1 HAVING count(*)>1) t$q$,
 17972,'<=','dim_geolocation = центр тяжести + число точек; проверка «число заказов до и после джойна равны»'),
('DQ-28','текст отзыва с переводом строки внутри','info',
 $q$SELECT count(*) FROM raw.order_reviews WHERE review_comment_message ~ E'[\r\n]'$q$,
 3852,'<=','review_message_clean в staging; «был ли текст» считаем после нормализации'),
('DQ-29','позиция со стоимостью доставки ноль','warn',
 $q$SELECT count(*) FROM raw.order_items WHERE freight_value::numeric = 0$q$,
 383,'<=','акции/ошибки: оставляем, долю держим на виду'),
('DQ-30','платёж на ноль','warn',
 $q$SELECT count(*) FROM raw.order_payments WHERE payment_value::numeric = 0$q$,
 9,'<=','похоже на отменённые/ваучерные операции; в средний чек не входят'),

-- ── Эталонные объёмы: сравнение '=', любое изменение = изменились данные ──
('DQ-31','число заказов','info',
 $q$SELECT count(*) FROM raw.orders$q$, 99441,'=','эталон выгрузки версии 2'),
('DQ-32','число уникальных покупателей','info',
 $q$SELECT count(DISTINCT customer_unique_id) FROM raw.customers$q$, 96096,'=','эталон; повторные = 2997'),
('DQ-33','число записей отзывов','info',
 $q$SELECT count(*) FROM raw.order_reviews$q$, 99224,'=','не путать со 104719 строками файла'),
('DQ-34','GMV по позициям, в копейках','info',
 $q$SELECT (sum((price::numeric + freight_value::numeric)*100))::bigint FROM raw.order_items$q$,
 1584355324,'=','эталон сверки витрин: mart должен давать то же число'),
('DQ-35','сумма платежей, в копейках','info',
 $q$SELECT (sum(payment_value::numeric*100))::bigint FROM raw.order_payments$q$,
 1600887212,'=','платежей на 165 318,88 больше, чем GMV по позициям: объяснено мульти-платежами, данные не меняем'),
('DQ-36','покупателей с более чем одним заказом','info',
 $q$SELECT count(*) FROM (SELECT customer_unique_id FROM raw.customers GROUP BY 1 HAVING count(*)>1) t$q$,
 2997,'=','3,12% покупателей: retention считаем только по customer_unique_id'),
('DQ-38','платёж с числом рассрочек ноль','warn',
 $q$SELECT count(*) FROM raw.order_payments WHERE payment_installments::int = 0$q$,
 2,'<=','значение не выдумываем: обе строки — вторая часть разделённого платежа, в разбивке идёт в «не указана»'),
('DQ-40','префиксов покупателей нет в геофайле','warn',
 $q$WITH cp AS (SELECT DISTINCT customer_zip_code_prefix::int p FROM raw.customers), gp AS (SELECT DISTINCT geolocation_zip_code_prefix::int p FROM raw.geolocation) SELECT count(*) FROM cp LEFT JOIN gp USING (p) WHERE gp.p IS NULL$q$,
 157,'<=','ведущие нули не при чём (проверено): точек для этих префиксов в источнике нет; покупатель остаётся, координата NULL'),
('DQ-41','покупателей без координат','warn',
 $q$SELECT count(*) FROM core.dim_customer WHERE geo_key IS NULL$q$,
 268,'<=','гео-разрезы строятся по 96 096 - 268 покупателям и это подписывается в отчёте'),
('DQ-42','продавцов без координат','warn',
 $q$SELECT count(*) FROM core.dim_seller WHERE geo_key IS NULL$q$,
 7,'<=','измерено при сборке модели: 7 продавцов (253 позиции, R$ 31 186 = 0,2% оборота), префиксов нет в геофайле. Порог был выставлен «на глаз» как 0 и нарушился на первой же сборке — это урок: порог обязан быть измеренным, а не желаемым'),
('DQ-37','позиций сверх первой в заказе','info',
 $q$SELECT count(*) FROM raw.order_items WHERE order_item_id::int > 1$q$,
 13984,'=','колонки «количество» в датасете нет: позиция = одна единица товара');

COMMENT ON TABLE dq.dq_rule IS 'правила качества: что мерим, чего ждём, какое решение принято';
COMMENT ON COLUMN dq.dq_rule.threshold IS 'измеренное и разобранное значение, а не желаемое';
COMMENT ON COLUMN dq.dq_rule.decision IS 'решение по отклонению; дублирует docs/data_quality.md';
