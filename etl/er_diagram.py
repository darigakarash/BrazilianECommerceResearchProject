#!/usr/bin/env python3
"""ER-диаграмма, собранная из самой схемы.

Рисунок руками расходится с базой неизбежно: добавили колонку — диаграмма соврала.
Здесь сущности и связи читаются из information_schema, поэтому docs/er_diagram.md
описывает то, что реально стоит в базе. Пересобрать: ./run.sh er

Zерно каждой таблицы подписано вручную (из информации из схемы этого не выжать),
остальное — из каталога.
"""
from __future__ import annotations

import os
import sys
from pathlib import Path

import psycopg
from dotenv import load_dotenv

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "docs" / "er_diagram.md"
load_dotenv(ROOT / ".env")
DSN = (f"host={os.getenv('PG_HOST','127.0.0.1')} port={os.getenv('PG_PORT','5433')} "
       f"dbname={os.getenv('POSTGRES_DB','olist')} user={os.getenv('POSTGRES_USER','postgres')} "
       f"password={os.getenv('POSTGRES_PASSWORD','postgres')}")

# Зерно подписываем сами: это знание про данные, а не про схему.
GRAIN = {
    "fact_order":      "один заказ",
    "fact_order_item": "одна позиция заказа",
    "fact_payment":    "один платёж",
    "fact_review":     "один отзыв",
    "dim_customer":    "один покупатель (customer_unique_id)",
    "dim_product":     "один товар",
    "dim_seller":      "один продавец",
    "dim_category":    "одна категория (включая два разных «не знаю»)",
    "dim_geolocation": "один почтовый префикс (центр тяжести точек)",
    "dim_date":        "один календарный день",
}
EXPLAIN = {
    "fact_order": ("Зерно «заказ». Деньги aggregated с уровня позиций, чтобы «сколько принёс заказ» "
                   "читалось одной строкой. gmv и revenue — разные колонки намеренно."),
    "fact_order_item": "Зерно «позиция». Отдельный факт, а не колонки заказа: иначе суммы размножаются на число платежей.",
    "fact_payment": ("Зерно «платёж». Держится отдельно потому, что у 99 441 заказа 103 886 платежей; "
                     "склейка с позициями подняла бы сумму на R$ 165 318,88."),
    "fact_review": "Зерно «отзыв». Ключ составной, потому что review_id не уникален (789 повторов на разных заказах).",
    "dim_geolocation": ("Центр тяжести вместо роя точек: у 94,5% префиксов больше одной координаты, "
                        "иначе гео-джойн размножает заказы."),
    "dim_category": ("Два разных «не знаю»: «без категории» (610 товаров) и «нет перевода» (13). "
                     "Склеить их — значит потерять различие между дырой в данных и дырой в словаре."),
    "dim_date": ("Полная раскладка дней, включая дни без заказов, плюс флаг неполного года: "
                 "сравнение «год к году» на обрезанном ряду врёт."),
    "dim_customer": ("Покупатель = customer_unique_id. Заказчик customer_id уникален на заказ, "
                     "удержание по нему дало бы 100%."),
}
TYPE_SHORT = {"int4": "int", "int8": "bigint", "int2": "smallint", "bpchar": "char",
              "float8": "float", "character varying": "varchar", "character": "char", "timestamp with time zone": "timestamptz",
              "numeric": "numeric", "integer": "int", "smallint": "smallint", "bigint": "bigint",
              "boolean": "bool", "text": "text", "date": "date"}


def main() -> int:
    with psycopg.connect(DSN) as conn, conn.cursor() as cur:
        cur.execute("""
            SELECT table_name, column_name, ordinal_position, is_nullable,
                   coalesce(domain_name, udt_name) AS t, character_maximum_length
              FROM information_schema.columns c
             WHERE table_schema = 'core'
             ORDER BY table_name, ordinal_position""")
        cols = cur.fetchall()

        cur.execute("""
            SELECT tc.table_name, kcu.column_name, ccu.table_name AS foreign_table, tc.constraint_name
              FROM information_schema.table_constraints tc
              JOIN information_schema.key_column_usage kcu USING (constraint_name, table_schema)
              JOIN information_schema.constraint_column_usage ccu USING (constraint_name, table_schema)
             WHERE tc.constraint_type = 'FOREIGN KEY' AND tc.table_schema = 'core'
             ORDER BY tc.table_name, kcu.column_name""")
        fks = cur.fetchall()

        cur.execute("""
            SELECT kcu.table_name, kcu.column_name
              FROM information_schema.key_column_usage kcu
              JOIN information_schema.table_constraints tc
                ON tc.constraint_name = kcu.constraint_name
               AND tc.table_schema    = kcu.table_schema
             WHERE tc.constraint_type = 'PRIMARY KEY' AND kcu.table_schema = 'core'""")
        pks = {(t, c) for t, c in cur.fetchall()}

    by_table: dict[str, list] = {}
    for table, column, _pos, nullable, t, charmax in cols:
        by_table.setdefault(table, []).append((column, nullable, t, charmax))

    fk_by_child = {}
    for child, col, parent, _c in fks:
        fk_by_child.setdefault(child, []).append((col, parent))

    lines = ["erDiagram"]
    for parent, child in sorted({(p, c) for c, pairs in fk_by_child.items() for _col, p in pairs}):
        lines.append(f"    core_{parent} ||--o{{ core_{child} : \"{_child_label(fk_by_child, child, parent)}\"")
    lines.append("")
    for table in sorted(by_table):
        lines.append(f"    core_{table} {{")
        for column, nullable, t, charmax in by_table[table]:
            mark = "PK" if (table, column) in pks else ("FK" if any(c == column for c, _ in fk_by_child.get(table, [])) else "")
            short = TYPE_SHORT.get(t, t)
            if charmax and t in ("character varying", "character"):
                short = f"{short}({charmax})"
            null = "" if nullable == "YES" else "NOT_NULL"
            lines.append(f'        {short} {column} {mark} {null}'.rstrip())
        lines.append("    }")
    mermaid = "\n".join(lines)

    md = [
        "# Модель данных (ER)",
        "",
        "Файл собран скриптом `etl/er_diagram.py` из каталога базы: сущности, типы и связи",
        "взяты из `information_schema`, поэтому не могут разойтись со схемой.",
        "Пересобрать после изменений: `./run.sh er`.",
        "",
        "## Слои и зерно",
        "",
        "```",
        "файлы CSV -> raw.* -> staging.* -> core.* (звезда) -> mart.* (витрины)",
        "                        ^",
        "                        └ dq.* правила и журнал проверок",
        "```",
        "",
        "Правило выбора зерна: **одна строка факта отвечает на один вопрос и не зависит от",
        "количества строк в другом факте.** Поэтому позиций, платежей и отзывов три разных",
        "факта, а не одна широкая таблица.",
        "",
        "| Таблица | Одна строка это |",
        "|---|---|",
    ]
    for t in sorted(GRAIN):
        if t in by_table:
            md.append(f"| `core.{t}` | {GRAIN[t]} |")
    md += ["", "## Схема", "", "```mermaid", mermaid, "```", "",
           "## Почему связи устроены именно так", ""]
    for t, note in EXPLAIN.items():
        if t in by_table:
            md.append(f"- **`core.{t}`** — {note}")
    md += ["", "## Внешние ключи, взятые из базы", "", "| Откуда | Колонка | Куда |", "|---|---|---|"]
    for child, col, parent, _c in sorted(fks):
        md.append(f"| `core.{child}` | `{col}` | `core.{parent}` |")
    md += ["", f"Всего внешних ключей: {len(fks)}.", ""]
    OUT.write_text("\n".join(md), encoding="utf-8")
    print(f"docs/er_diagram.md записан: таблиц {len(by_table)}, внешних ключей {len(fks)}")
    return 0


def _child_label(fk_by_child, child, parent):
    return next((c for c, p in fk_by_child.get(child, []) if p == parent), "")


if __name__ == "__main__":
    sys.exit(main())
