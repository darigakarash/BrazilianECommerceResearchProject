#!/usr/bin/env python3
"""Прогон правил качества и человеческий отчёт.

Чтобы не держать «правильные цифры» в голове или в переписке, порог живёт в базе
(dq.dq_rule), а этот скрипт только запускает прогон и печатает вердикт. Ничего не
исправляет и данных не меняет — он измеряет.

Запуск: ./run.sh dq          (или ./.venv/bin/python etl/dq.py [заметка])
Код возврата: 0 — правил severity=error не нарушено, 1 — нарушено (CI валит сборку).
"""
from __future__ import annotations

import os
import sys
from pathlib import Path

import psycopg
from dotenv import load_dotenv

ROOT = Path(__file__).resolve().parent.parent
DDL_FILES = [ROOT / "sql" / "90_dq_rules.sql", ROOT / "sql" / "91_dq_run.sql"]

MARK = {"pass": "✓", "fail": "✗", "error": "!"}
ICONS = {"error": "ошибка", "warn": "внимание", "info": "справка"}


def dsn() -> str:
    load_dotenv(ROOT / ".env")
    return (
        f"host={os.getenv('PG_HOST', '127.0.0.1')} port={os.getenv('PG_PORT', '5433')} "
        f"dbname={os.getenv('POSTGRES_DB', 'olist')} user={os.getenv('POSTGRES_USER', 'postgres')} "
        f"password={os.getenv('POSTGRES_PASSWORD', 'postgres')}"
    )


def main() -> int:
    note = sys.argv[1] if len(sys.argv) > 1 else "cli"
    with psycopg.connect(dsn(), autocommit=True) as conn, conn.cursor() as cur:
        for ddl in DDL_FILES:                      # идемпотентно: определения всегда свежие
            cur.execute(ddl.read_text(encoding="utf-8"))

        cur.execute("SELECT * FROM dq.run_all(%s)", (note,))
        rows = cur.fetchall()

    print(f"прогон '{note}': правил {len(rows)}\n")
    print(f"   {'':4}{'код':7s}{'уровень':10s}{'есть':>9s}{'ждём':>14s}  что мерим")
    bad = []
    for _rid, code, title, severity, actual, threshold, cmp_, verdict, _dec in rows:
        want = f"{cmp_}{threshold:,}".replace(",", " ")
        print(f"   {MARK.get(verdict,'?')}  {code:7s}{ICONS[severity]:10s}"
              f"{(actual if actual is not None else -1):>9,}  {want:>13s}  {title}")
        if verdict != "pass":
            bad.append((code, severity, title, actual, threshold, cmp_))

    print()
    if not bad:
        print("нарушений нет")
        return 0

    print(f"вне нормы: {len(bad)}")
    for code, severity, title, actual, threshold, cmp_ in bad:
        got = "нет числа" if actual is None else f"{actual:,}"
        print(f"   {code} [{ICONS[severity]}] {title}: {got} при пороге {cmp_}{threshold:,}")
    blocking = [b for b in bad if b[1] == "error"]
    if blocking:
        print(f"\nправил уровня «ошибка» нарушено: {len(blocking)} — сборка считается неудачной")
        return 1
    print("\nнарушены только правила уровня «внимание»: данные такие, решение записано")
    return 0


if __name__ == "__main__":
    sys.exit(main())
