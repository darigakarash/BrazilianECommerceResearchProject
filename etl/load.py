#!/usr/bin/env python3
"""CSV от Olist -> слой raw.* зеркальным копированием.

Принципы, которые здесь держим:
  * raw = «что было в файле». Проверено на этих данных: пустые поля записаны без
    кавычек, поэтому сервер приводит их к NULL (кавычек-пустот "" в датасете нет —
    176 вхождений "" в отзывах это экранированные кавычки внутри текста комментария).
    Отсюда решение не подменять NULL пустой строкой: разницы просто нет, а вот
    3 852 комментария содержат внутри себя CRLF — их мы не «причёсываем» в raw,
    переносы уходят на staging, где это видно в diff и покрыто правилом качества.
    BOM из product_category_name_translation.csv сервер съедал вместе с заголовком
    (проверено: строк с U+FEFF в данных 0), CRLF в конце строк не прилип к последней
    колонке ни в одном файле (проверено: 0).
  * Загрузка идемпотентна: TRUNCATE + COPY в одной транзакции. Два запуска подряд
    дают одинаковое состояние, что и проверяет ./run.sh load дважды.
  * Заголовки CSV сверяются с DDL. Появится в файле колонка, которой нет в таблице,
    или исчезнет нужная — загрузка упадёт с внятным сообщением, а не потеряет данные.
  * Каждая загрузка пишется в raw.load_log вместе с sha256 файла: позже можно
    ответить, каким именно файлом загружено то, что лежит в базе.

Способ загрузки — серверный COPY из смонтированного /data/raw (том только на чтение),
а не потоковая передача строк по сокету: на миллионе строк геолокации разница
измерима, и серверный COPY читает файл теми же правилами CSV, что и сам формат.
Следствие: COPY требует прав на чтение файла сервером, то есть работает под
владельцем БД, но не под ролью bi_readonly — ей COPY и не нужен.

Запуск: ./run.sh load        (или ./.venv/bin/python etl/load.py)
"""
from __future__ import annotations

import csv
import hashlib
import os
import sys
import time
from pathlib import Path

import psycopg
from psycopg import sql
from dotenv import load_dotenv

ROOT = Path(__file__).resolve().parent.parent
DATA_DIR = ROOT / "data" / "raw"
DDL_FILE = ROOT / "sql" / "05_raw_landing.sql"
LOADER_VERSION = "1.0"
# Путь внутри контейнера с БД: том ./data/raw, примонтирован только на чтение.
CONTAINER_DATA_DIR = os.getenv("DATA_DIR_IN_CONTAINER", "/data/raw")

# Порядок важен: справочники раньше фактов, чтобы после загрузки можно было читать модель
# сверху вниз. Имена таблиц в raw отличаются от имён файлов: префикс olist_ добавлен
# издателем для различения файлов и в имени таблицы только перекрытием мешает.
REGISTRY: list[tuple[str, str]] = [
    ("olist_customers_dataset.csv",            "raw.customers"),
    ("olist_geolocation_dataset.csv",          "raw.geolocation"),
    ("olist_order_items_dataset.csv",          "raw.order_items"),
    ("olist_order_payments_dataset.csv",       "raw.order_payments"),
    ("olist_order_reviews_dataset.csv",        "raw.order_reviews"),
    ("olist_orders_dataset.csv",               "raw.orders"),
    ("olist_products_dataset.csv",             "raw.products"),
    ("olist_sellers_dataset.csv",              "raw.sellers"),
    ("product_category_name_translation.csv",  "raw.category_translation"),
]


def dsn() -> str:
    load_dotenv(ROOT / ".env")
    return (
        f"host={os.getenv('PG_HOST', '127.0.0.1')} "
        f"port={os.getenv('PG_PORT', '5433')} "
        f"dbname={os.getenv('POSTGRES_DB', 'olist')} "
        f"user={os.getenv('POSTGRES_USER', 'postgres')} "
        f"password={os.getenv('POSTGRES_PASSWORD', 'postgres')}"
    )


def sha256_of(path: Path) -> tuple[str, int]:
    """Контрольная сумма файла. Считаем по байтам, как sha256sum в data/MANIFEST.sha256."""
    h = hashlib.sha256()
    size = 0
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            size += len(chunk)
            h.update(chunk)
    return h.hexdigest(), size


def table_columns(cur, qualified: str) -> list[str]:
    schema, table = qualified.split(".")
    cur.execute(
        """
        SELECT column_name
        FROM information_schema.columns
        WHERE table_schema = %s AND table_name = %s
          AND column_name <> '_loaded_at'
        ORDER BY ordinal_position
        """,
        (schema, table),
    )
    return [r[0] for r in cur.fetchall()]


def read_header(path: Path) -> list[str]:
    # utf-8-sig: у product_category_name_translation.csv в начале BOM, иначе
    # первая колонка назовётся "\ufeffproduct_category_name" и сверка с DDL не сойдётся.
    with path.open(encoding="utf-8-sig", newline="") as fh:
        return [c.strip() for c in next(csv.reader(fh))]


def check_header(path: Path, ddl_columns: list[str], qualified: str) -> list[str]:
    csv_cols = read_header(path)
    if csv_cols == ddl_columns:
        return csv_cols
    extra = set(csv_cols) - set(ddl_columns)
    missing = set(ddl_columns) - set(csv_cols)
    raise SystemExit(
        f"Заголовки {path.name} не совпадают с DDL {qualified}.\n"
        f"  есть в файле, нет в таблице: {sorted(extra) or '-'}\n"
        f"  есть в таблице, нет в файле: {sorted(missing) or '-'}\n"
        f"Файл или DDL изменились без согласования. Правим то и другое вместе."
    )


def load_one(cur, filename: str, qualified: str) -> tuple[int, str, int, int]:
    """Один файл -> одна таблица raw. Возвращает (строк, sha256, байт, мс)."""
    path = DATA_DIR / filename
    digest, size = sha256_of(path)
    columns = check_header(path, table_columns(cur, qualified), qualified)

    started = time.perf_counter()
    cur.execute(f"TRUNCATE {qualified}")
    # HEADER true пропускает первую строку вместе с BOM (он стоит именно в ней),
    # FORMAT csv сохраняет различие NULL (пусто без кавычек) и '' (пусто в кавычках).
    # Имя файла в COPY параметром не передаётся: сервер разбирает его как часть команды,
    # поэтому путь подставляется через psycopg.sql (экранирование делает драйвер).
    stmt = sql.SQL("COPY {table} ({cols}) FROM {path} WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')").format(
        table=sql.SQL(qualified),
        cols=sql.SQL(", ").join(sql.Identifier(c) for c in columns),
        path=sql.Literal(f"{CONTAINER_DATA_DIR}/{filename}"),
    )
    cur.execute(stmt)
    return cur.rowcount, digest, size, int((time.perf_counter() - started) * 1000)


def main() -> int:
    missing = [f for f, _ in REGISTRY if not (DATA_DIR / f).exists()]
    if missing:
        print("Нет файлов в data/raw: " + ", ".join(missing), file=sys.stderr)
        print("Скачай: ./.venv/bin/python -c \"import kagglehub; "
              "kagglehub.dataset_download('olistbr/brazilian-ecommerce')\"", file=sys.stderr)
        return 1

    with psycopg.connect(dsn(), autocommit=False) as conn, conn.cursor() as cur:
        cur.execute(DDL_FILE.read_text(encoding="utf-8"))  # идемпотентно

        print(f"{'файл':38s} {'таблица':24s} {'строк':>9s} {'мс':>6s}  sha256")
        total = 0
        for filename, qualified in REGISTRY:
            rows, digest, size, ms = load_one(cur, filename, qualified)
            cur.execute(
                "INSERT INTO raw.load_log (src_file, target_table, row_count, sha256, "
                "file_bytes, duration_ms, loader_version) VALUES (%s,%s,%s,%s,%s,%s,%s)",
                (filename, qualified, rows, digest, size, ms, LOADER_VERSION),
            )
            total += rows
            print(f"{filename:38s} {qualified:24s} {rows:>9d} {ms:>6d}  {digest[:12]}…")

        cur.execute("SELECT count(*) FROM raw.load_log")
        print(f"\nитого строк загружено: {total}, записей в журнале загрузок: {cur.fetchone()[0]}")
    print("коммит транзакции выполнен — слой raw отражает файлы 1-в-1")
    return 0


if __name__ == "__main__":
    sys.exit(main())
