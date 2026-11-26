-- ============================================================================
-- 96_findings_queries.sql — запросы, которыми воспроизводится каждый вывод docs/findings.md
-- ----------------------------------------------------------------------------
-- Правила:
--   * файл только читает (SELECT), ничего не меняет;
--   * каждый запрос подписан номером модуля и выводом, который он даёт;
--   * вывод в findings.md без запроса отсюда не считается выводом.
-- Запуск всех:  docker exec -i olist-db psql -U postgres -d olist -f - < sql/96_findings_queries.sql
-- ============================================================================

-- ---------------------------------------------------------------------------
-- М4.1. Кривая «просрочка -> оценка» по корзинам задержки.
-- Вывод: 4,03 балла в срок против 2,10 при просрочке 4-7 дней.
-- Зерно: один отзыв (последний по заказу) на доставленный заказ с оценкой.
-- ---------------------------------------------------------------------------
select case when o.promise_gap_days <= -8 then '1_раньше на 8+ дн'
            when o.promise_gap_days between -7 and -1 then '2_раньше на 1-7 дн'
            when o.promise_gap_days = 0 then '3_ровно в срок'
            when o.promise_gap_days between 1 and 3 then '4_просрочка 1-3 дн'
            when o.promise_gap_days between 4 and 7 then '5_просрочка 4-7 дн'
            when o.promise_gap_days between 8 and 15 then '6_просрочка 8-15 дн'
            else '7_просрочка 16+ дн' end        as корзина,
       count(*)                                  as отзывов,
       round(avg(r.review_score), 2)             as средняя_оценка,
       round(100.0 * count(*) filter (where r.review_score <= 3) / count(*), 1) as pct_оценок_3_и_ниже,
       round(100.0 * count(*) filter (where r.review_score = 5) / count(*), 1)  as pct_пятёрок
from core.fact_review r
join core.fact_order  o on o.order_id = r.order_id
where r.is_last_for_order
  and o.delivered_ts is not null
  and r.review_score is not null
group by 1
order by 1;

-- ---------------------------------------------------------------------------
-- М4.1. Точка перелома: оценка по каждому дню просрочки.
-- Вывод: ряд пересекает отметку 3,0 между 2-м и 3-м днём просрочки.
-- ---------------------------------------------------------------------------
select o.promise_gap_days                        as просрочка_дней,
       count(*)                                  as отзывов,
       round(avg(r.review_score), 2)             as средняя_оценка,
       round(100.0 * count(*) filter (where r.review_score <= 3) / count(*), 1) as pct_оценок_3_и_ниже,
       round(100.0 * count(*) filter (where r.review_score = 5) / count(*), 1)  as pct_пятёрок
from core.fact_review r
join core.fact_order  o on o.order_id = r.order_id
where r.is_last_for_order
  and o.delivered_ts is not null
  and o.promise_gap_days between -2 and 21
group by 1
order by 1;

-- ---------------------------------------------------------------------------
-- М4.1. Контроль по географии: дельта «просрочка против в срок» ВНУТРИ каждого штата.
-- Зачем: без этого показателя вывод «виновата задержка» может оказаться следствием
-- того, что поздние заказы концентрируются в дальних штатах.
-- Вывод: во всех 22 штатах с достаточной выборкой дельта отрицательная.
-- Порог выборки (>=30 просроченных и >=100 вовремя) — чтобы дельта не шумела.
-- ---------------------------------------------------------------------------
select count(*)                                            as штатов_с_выборкой,
       count(*) filter (where s.delta < 0)                 as где_просрочка_хуже,
       round(avg(s.delta), 2)                              as средняя_дельта,
       min(round(s.delta, 2))                              as худшая_дельта,
       max(round(s.delta, 2))                              as лучшая_дельта
from (
    select dc.state,
           avg(r.review_score) filter (where o.is_late)
             - avg(r.review_score) filter (where not o.is_late) as delta
    from core.fact_review   r
    join core.fact_order    o  on o.order_id = r.order_id
    join core.dim_customer  dc on dc.customer_key = o.customer_key
    where r.is_last_for_order
      and o.delivered_ts is not null
      and r.review_score is not null
    group by 1
    having count(*) filter (where o.is_late) >= 30
       and count(*) filter (where not o.is_late) >= 100
) as s;

-- ---------------------------------------------------------------------------
-- М4.1. Контроль по категориям: тот же расчёт внутри категории товара.
-- Вывод: во всех 35 категориях с выборкой >=20 просроченных отзывов дельта отрицательная.
-- ---------------------------------------------------------------------------
select count(*)                                  as категорий_с_выборкой,
       count(*) filter (where s.delta < 0)       as где_просрочка_хуже,
       round(avg(s.delta), 2)                    as средняя_дельта
from (
    select c.display_name,
           avg(r.review_score) filter (where o.is_late)
             - avg(r.review_score) filter (where not o.is_late) as delta
    from core.fact_review     r
    join core.fact_order      o on o.order_id = r.order_id
    join core.fact_order_item i on i.order_id = o.order_id and not i.excluded_from_revenue
    join core.dim_product     p on p.product_key = i.product_key
    join core.dim_category    c on c.category_key = p.category_key
    where r.is_last_for_order
      and o.delivered_ts is not null
      and r.review_score is not null
    group by 1
    having count(*) filter (where o.is_late) >= 20
) as s;

-- ---------------------------------------------------------------------------
-- М4.1. Размер «починяемого» сегмента и что даёт его ремонт.
-- Контрфакт: всем заказам с просрочкой >3 дней подставляем оценку «в срок» (4,03).
-- Вывод: 4 530 отзывов (4,73%) тянут общую оценку с 4,156 до 4,259.
-- Важно: это арифметика гипотетического ремонта, а НЕ прогноз и НЕ причинный эффект.
-- ---------------------------------------------------------------------------
with r as (
    select r.review_score, o.promise_gap_days
    from core.fact_review r
    join core.fact_order  o on o.order_id = r.order_id
    where r.is_last_for_order
      and o.delivered_ts is not null
      and r.review_score is not null
)
select round(avg(review_score), 3)                                       as оценка_сейчас,
       count(*) filter (where promise_gap_days > 3)                      as отзывов_просрочка_больше_3,
       round(100.0 * count(*) filter (where promise_gap_days > 3) / count(*), 2) as pct_таких_отзывов,
       round(avg(case when promise_gap_days > 3 then 4.03 else review_score end), 3) as оценка_если_бы_в_срок
from r;

-- ---------------------------------------------------------------------------
-- М4.1. Та же кривая по статусам заказа (для проверки «а что недовезённые»).
-- Вывод: недовезённые заказы оценивают заметно хуже доставленных.
-- ---------------------------------------------------------------------------
select o.order_status,
       count(*)                                        as отзывов,
       round(avg(r.review_score), 2)                   as средняя_оценка,
       round(100.0 * count(*) filter (where r.review_score <= 2) / count(*), 1) as pct_оценок_2_и_ниже
from core.fact_review r
join core.fact_order  o on o.order_id = r.order_id
where r.is_last_for_order
group by 1
order by 2 desc;

-- ---------------------------------------------------------------------------
-- М4.9. Текст отзыва против оценки: недовольные пишут чаще.
-- Вывод: с текстом 3,67 против 4,38 без текста; текст есть у 41% отзывов.
-- ---------------------------------------------------------------------------
select count(*)                                                        as отзывов,
       count(*) filter (where has_text)                                as с_текстом,
       round(100.0 * count(*) filter (where has_text) / count(*), 1)   as pct_с_текстом,
       round(avg(text_length) filter (where has_text), 0)              as средняя_длина_символов,
       round(avg(review_score) filter (where has_text), 2)             as оценка_с_текстом,
       round(avg(review_score) filter (where not has_text), 2)         as оценка_без_текста
from core.fact_review
where is_last_for_order;

-- ---------------------------------------------------------------------------
-- М4.2. Ловушка неполного ряда: три способа сравнить 2017 и 2018.
--   наивно (весь год с годом)          -> +21,2%   (2018 содержит только 10 месяцев)
--   сопоставимое окно 01.01-17.10      -> +81,8%   (корректная оценка роста)
--   сравнение IV квартала              -> -100,0%  (в 2018 IV квартала нет вовсе)
-- ---------------------------------------------------------------------------
select 'наивно: весь 2018 против всего 2017'                as метод,
       round(100.0 * (sum(o.revenue) filter (where o.purchase_ts >= '2018-01-01' and o.purchase_ts < '2019-01-01')
                    / nullif(sum(o.revenue) filter (where o.purchase_ts >= '2017-01-01' and o.purchase_ts < '2018-01-01'), 0)
                    - 1), 1)                                 as рост_pct
from core.fact_order o where o.purchase_ts >= '2017-01-01'
union all
select 'сопоставимое окно 01.01-17.10 обоих годов',
       round(100.0 * (sum(o.revenue) filter (where o.purchase_ts >= '2018-01-01' and o.purchase_ts < '2018-10-18')
                    / nullif(sum(o.revenue) filter (where o.purchase_ts >= '2017-01-01' and o.purchase_ts < '2017-10-18'), 0)
                    - 1), 1)
from core.fact_order o where o.purchase_ts >= '2017-01-01'
union all
select 'IV квартал 2018 против IV 2017 (заведомая ошибка)',
       round(100.0 * (sum(o.revenue) filter (where o.purchase_ts >= '2018-10-01')
                    / nullif(sum(o.revenue) filter (where o.purchase_ts >= '2017-10-01' and o.purchase_ts < '2018-01-01'), 0)
                    - 1), 1)
from core.fact_order o where o.purchase_ts >= '2017-01-01';

-- ---------------------------------------------------------------------------
-- М4.2. Реальные границы ряда по годам: сколько месяцев покрыто на самом деле.
-- Вывод: 2016 — 4 месяца и 329 заказов (предрелизный хвост), 2018 — 10 месяцев до 17.10.
-- ---------------------------------------------------------------------------
select extract(year from o.purchase_ts)::int as год,
       min(o.purchase_ts)::date              as первая_покупка,
       max(o.purchase_ts)::date              as последняя_покупка,
       count(distinct date_trunc('month', o.purchase_ts)) as месяцев_с_заказами,
       count(*)                              as заказов,
       round(sum(o.revenue))                 as выручка
from core.fact_order o
group by 1
order by 1;

-- ---------------------------------------------------------------------------
-- М4.2. 2016 как отдельная проверка: помесячно, чтобы показать непригодность хвоста.
-- Вывод: ноябрь-2016 пуст при живых октябре и декабре -> это не провал спроса, это данные.
-- ---------------------------------------------------------------------------
select to_char(date_trunc('month', o.purchase_ts), 'YYYY-MM') as месяц,
       count(*)                                               as заказов,
       round(sum(o.revenue))                                  as выручка
from core.fact_order o
where o.purchase_ts < '2017-01-01'
group by 1
order by 1;
