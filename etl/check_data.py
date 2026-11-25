#!/usr/bin/env python3
"""Сверка «файлы <-> база <-> предыдущий прогон».

Три независимых вопроса, на которые отвечает проверка:
  1. Целы ли файлы на диске? sha256 каждого сверяется с data/MANIFEST.sha256.
     Ответ на «рекрутер скачал репозиторий месяц спустя — те же ли данные у него».
  2. Равно ли содержимое raw количеству строк, записанному при загрузке?
     Ловит «кто-то дописал/удалил строки в обход ETL».
  3. Не поехали ли количества относительно предыдущего прогона?
     Ловит регрессию: загрузили другой файл и не заметили.

Запуск: ./run.sh check        (или ./.venv/bin/python etl/check_data.py)
Код возврата: 0 — расхождений нет, 1 — есть, 2 — проверка не выполнима.
"""
from __future__ import annotations

import hashlib
import os
import sys
from pathlib import Path

import psycopg
from dotenv import load_dotenv

ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = ROOT / "data" / "raw"
MANIFEST = ROOT / "data" / "MANIFEST.sha256"

TABLES = [
    ("olist_customers_dataset.csv", "raw.customers"),
    ("olist_geolocation_dataset.csv", "raw.geolocation"),
    ("olist_order_items_dataset.csv", "raw.order_items"),
    ("olist_order_payments_dataset.csv", "raw.order_payments"),
    ("olist_order_reviews_dataset.csv", "raw.order_reviews"),
    ("olist_orders_dataset.csv", "raw.orders"),
    ("olist_products_dataset.csv", "raw.products"),
    ("olist_sellers_dataset.csv", "raw.sellers"),
    ("product_category_name_translation.csv", "raw.category_translation"),
]


def dsn() -> str:
    load_dotenv(ROOT / ".env")
    return (
        f"host={os.getenv('PG_HOST', '127.0.0.1')} port={os.getenv('PG_PORT', '5433')} "
        f"dbname={os.getenv('POSTGRES_DB', 'olist')} user={os.getenv('POSTGRES_USER', 'postgres')} "
        f"password={os.getenv('POSTGRES_PASSWORD', 'postgres')}"
    )


def read_manifest() -> dict[str, str]:
    if not MANIFEST.exists():
        sys.exit("Нет data/MANIFEST.sha256 — сначала sha256sum *.csv > data/MANIFEST.sha256")
    out = {}
    for line in MANIFEST.read_text().splitlines():
        if line.strip():
            digest, name = line.split(maxsplit=1)
            out[name.strip()] = digest
    return out


def sha256_of(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> int:
    manifest = read_manifest()
    problems: list[str] = []
    print("1) целостность файлов по MANIFEST.sha256")
    for name, digest in sorted(manifest.items()):
        path = DATA_DIR / name
        if not path.exists():
            problems.append(f"файл отсутствует: {name}")
            print(f"   ✗ {name:38s} отсутствует")
            continue
        actual = sha256_of(path)
        ok = actual == digest
        print(f"   {'✓' if ok else '✗'} {name:38s} {actual[:12]}…")
        if not ok:
            problems.append(f"контрольная сумма не совпала: {name}")
    extra = sorted({p.name for p in DATA_DIR.glob("*.csv")} - set(manifest))
    for name in extra:
        problems.append(f"в MANIFEST не описан файл: {name}")
        print(f"   ✗ {name:38s} не описан в MANIFEST")

    print("\n2) количество строк в raw против журнала загрузки")
    with psycopg.connect(dsn()) as conn, conn.cursor() as cur:
        for name, qualified in TABLES:
            cur.execute(
                "SELECT row_count, sha256 FROM raw.load_log WHERE target_table = %s "
                "ORDER BY loaded_at DESC LIMIT 1", (qualified,),
            )
            row = cur.fetchone()
            if row is None:
                problems.append(f"{qualified}: ни одной загрузки в журнале")
                print(f"   ✗ {qualified:24s} журнал пуст")
                continue
            logged, logged_sha = row
            cur.execute(f"SELECT count(*) FROM {qualified}")
            actual = cur.fetchone()[0]
            ok = actual == logged
            print(f"   {'✓' if ok else '✗'} {qualified:24s} в таблице {actual:>8d}, в журнале {logged:>8d}")
            if not ok:
                problems.append(f"{qualified}: в таблице {actual}, загружено {logged}")
            on_disk = DATA_DIR / name
            if on_disk.exists() and sha256_of(on_disk) != logged_sha:
                problems.append(f"{qualified}: файл на диске другой, чем при последней загрузке")
                print(f"   ! {name}: файл изменился после последней загрузки — нужен ./run.sh load")

        print("\n3) стабильность относительно предыдущего прогона")
        cur.execute(
            """
            WITH runs AS (
                SELECT target_table, row_count,
                       dense_rank() OVER (ORDER BY loaded_at) AS r
                FROM raw.load_log
            )
            SELECT a.target_table, a.row_count AS первый_прогон, b.row_count AS последний
            FROM runs a JOIN runs b USING (target_table)
            WHERE a.r = 1 AND b.r = (SELECT max(r) FROM runs)
            ORDER BY 1
            """
        )
        for table, first, last in cur.fetchall():
            ok = first == last
            print(f"   {'✓' if ok else '✗'} {table:24s} {first:>8d} -> {last:>8d}")
            if not ok:
                problems.append(f"{table}: количество строк поехало между прогонами")

        print("\n4) сверка собранной модели (dq.model_checks)")
        try:
            cur.execute("SELECT * FROM dq.model_checks()")
            rows = cur.fetchall()
        except psycopg.errors.UndefinedFunction:
            conn.rollback()
            rows = []
            print("   функция ещё не создана — пропуск (./run.sh build)")
        for cid, title, expected, actual, verdict in rows:
            ok = verdict == "pass"
            print(f"   {'✓' if ok else '✗'} {cid} {title:56s} ждём {expected:>12,} получили {actual if actual is not None else -1:>12,}")
            if not ok:
                problems.append(f"{cid}: {title}: ожидалось {expected}, получено {actual}")

    if problems:
        print(f"\nРасхождений: {len(problems)}")
        for p in problems:
            print(f"  - {p}")
        return 1
    print("\nРасхождений нет: файлы, база и журнал согласованы")
    return 0


if __name__ == "__main__":
    sys.exit(main())
