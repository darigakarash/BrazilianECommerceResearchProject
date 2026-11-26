#!/usr/bin/env python3
"""Контрольные цифры проекта.

Это то, что сверяет человек, склонировавший репозиторий: если числа совпали — модель
собралась на тех же данных и с теми же правилами. Цифры выбирались не «понравившиеся»,
а те, что пересекают границы между слоями: сырьё, модель, витрина.

Запуск: ./run.sh smoke
"""
from __future__ import annotations

import os
import sys

import psycopg
from dotenv import load_dotenv
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
load_dotenv(ROOT / ".env")
DSN = (f"host={os.getenv('PG_HOST','127.0.0.1')} port={os.getenv('PG_PORT','5433')} "
       f"dbname={os.getenv('POSTGRES_DB','olist')} user={os.getenv('POSTGRES_USER','postgres')} "
       f"password={os.getenv('POSTGRES_PASSWORD','postgres')}")

CHECKS = [
    ("заказов в модели",            "SELECT count(*) FROM core.fact_order"),
    ("покупателей",                 "SELECT count(*) FROM core.dim_customer"),
    ("GMV, R$",                     "SELECT round(sum(gmv),2) FROM core.fact_order"),
    ("выручка, R$",                 "SELECT round(sum(revenue),2) FROM core.fact_order"),
    ("платежей, R$",                "SELECT round(sum(payment_value),2) FROM core.fact_payment"),
    ("позиций",                     "SELECT count(*) FROM core.fact_order_item"),
    ("платежных строк",             "SELECT count(*) FROM core.fact_payment"),
    ("отзывов",                     "SELECT count(*) FROM core.fact_review"),
    ("средний чек, R$",             "SELECT round(sum(revenue)/nullif(count(*) FILTER (WHERE revenue>0),0),2) FROM core.fact_order"),
    ("доставлено, заказов",         "SELECT count(*) FROM core.fact_order WHERE has_delivery_date"),
    ("просрочено, заказов",         "SELECT count(*) FROM core.fact_order WHERE is_late"),
    ("доля просрочки",              "SELECT round((count(*) FILTER (WHERE is_late)::numeric / nullif(count(*) FILTER (WHERE has_delivery_date),0)),4) FROM core.fact_order"),
    ("покупателей с повтором",      "SELECT count(*) FROM (SELECT customer_unique_id FROM staging.customer GROUP BY 1 HAVING count(*)>1) t"),
    ("доля повторов",               "SELECT round(count(*) FILTER (WHERE c>1)::numeric/count(*),4) FROM (SELECT count(*) c FROM staging.customer GROUP BY customer_unique_id) t"),
    ("средняя оценка",              "SELECT round(avg(review_score)::numeric,3) FROM core.fact_review WHERE is_last_for_order"),
    # цифры из М4.1 — их цитирует README, поэтому они в эталоне, а не только в тексте
    ("оценка: привезли в срок",     "SELECT round(avg(r.review_score)::numeric,2) FROM core.fact_review r JOIN core.fact_order o ON o.order_id=r.order_id WHERE r.is_last_for_order AND o.delivered_ts IS NOT NULL AND NOT o.is_late"),
    ("оценка: просрочка",           "SELECT round(avg(r.review_score)::numeric,2) FROM core.fact_review r JOIN core.fact_order o ON o.order_id=r.order_id WHERE r.is_last_for_order AND o.delivered_ts IS NOT NULL AND o.is_late"),
    ("рост выручки, сопоставимое окно %", "SELECT round(100.0*(sum(revenue) FILTER (WHERE purchase_ts >= '2018-01-01' AND purchase_ts < '2018-10-18')/NULLIF(sum(revenue) FILTER (WHERE purchase_ts >= '2017-01-01' AND purchase_ts < '2017-10-18'),0)-1),1) FROM core.fact_order"),
    ("категорий в справочнике",     "SELECT count(*) FROM core.dim_category"),
    ("дней в календаре",            "SELECT count(*) FROM core.dim_date"),
    ("частичных годов",             "SELECT count(DISTINCT year) FROM core.dim_date WHERE is_partial_year"),
    ("сверка модели: провалено",    "SELECT count(*) FROM dq.model_checks() WHERE verdict <> 'pass'"),
    ("правил качества: нарушено",   "SELECT count(*) FROM dq.dq_rule r WHERE r.rule_id IN (SELECT rule_id FROM dq.dq_result WHERE verdict <> 'pass' AND run_id = (SELECT max(run_id) FROM dq.dq_result))"),
]


def main() -> int:
    with psycopg.connect(DSN) as cur_conn, cur_conn.cursor() as cur:
        print(f"{'метрика':32s}{'значение':>20s}")
        print("-" * 52)
        bad = 0
        for title, sql in CHECKS:
            try:
                cur.execute(sql)
                value = cur.fetchone()[0]
            except Exception as exc:
                cur_conn.rollback()
                print(f"{title:32s}{'ошибка: ' + str(exc).splitlines()[0][:14]:>20s}")
                bad += 1
                continue
            shown = f"{value:,}" if isinstance(value, int) else (f"{value:,.4f}".rstrip("0").rstrip(".") if isinstance(value, float) else str(value))
            print(f"{title:32s}{shown:>20s}")
            if title.startswith("сверка модели") or title.startswith("правил качества"):
                bad += int(value or 0)
    print("\n" + ("эталон сходится: расхождений нет" if bad == 0 else f"расхождений: {bad}"))
    return 0 if bad == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
