#!/usr/bin/env python3
"""Пересборка модели: staging -> справочники -> факты -> витрины -> правила.

Порядок файлов задан вручную, а не «сортировкой по имени»: dim_customer ссылается на
dim_geolocation, dim_product — на dim_category, факты — на справочники. Каждый файл
выполняется в своей транзакции: либо слой собран целиком, либо остался прошлым.

Запуск: ./run.sh build            (вся цепочка)
        ./run.sh build 3          (только файлы с префиксом 3 — пересобрать факты)
"""
from __future__ import annotations

import os
import sys
import time
from pathlib import Path

import psycopg
from dotenv import load_dotenv

ROOT = Path(__file__).resolve().parent.parent
SQL = ROOT / "sql"

CHAIN = [
    "05_raw_landing.sql",
    "10_staging.sql",
    "20_dim_date.sql", "21_dim_geolocation.sql", "22_dim_customer.sql",
    "23_dim_seller.sql", "24_dim_category.sql", "25_dim_product.sql",
    "30_fact_order.sql", "31_fact_order_item.sql", "32_fact_payment.sql", "33_fact_review.sql",
    "40_mart_kpi_month.sql", "41_mart_cohort.sql", "42_mart_delivery_sla.sql",
    "43_mart_category.sql", "44_mart_seller.sql", "45_mart_geo.sql",
    "90_dq_rules.sql", "91_dq_run.sql", "95_integrity.sql",
]


def dsn() -> str:
    load_dotenv(ROOT / ".env")
    return (
        f"host={os.getenv('PG_HOST', '127.0.0.1')} port={os.getenv('PG_PORT', '5433')} "
        f"dbname={os.getenv('POSTGRES_DB', 'olist')} user={os.getenv('POSTGRES_USER', 'postgres')} "
        f"password={os.getenv('POSTGRES_PASSWORD', 'postgres')}"
    )


def main() -> int:
    only = sys.argv[1] if len(sys.argv) > 1 else None
    files = [f for f in CHAIN if only is None or f.startswith(only)]
    missing = [f for f in files if not (SQL / f).exists()]
    if missing:
        print("нет файлов: " + ", ".join(missing), file=sys.stderr)
        return 1

    total = time.perf_counter()
    with psycopg.connect(dsn()) as conn:
        for name in files:
            started = time.perf_counter()
            try:
                with conn.cursor() as cur:
                    cur.execute((SQL / name).read_text(encoding="utf-8"))
                conn.commit()
            except Exception as exc:
                conn.rollback()
                print(f"✗ {name}\n  {exc}", file=sys.stderr)
                return 1
            print(f"✓ {name:28s} {(time.perf_counter()-started)*1000:8.0f} мс", flush=True)
    print(f"\nмодель собрана за {time.perf_counter()-total:.1f} с", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
