#!/usr/bin/env python3
"""Скачать датасет Olist и разложить CSV в data/raw, сверив по data/MANIFEST.sha256.

Зачем: data/raw/*.csv в git не лежат (размер и условия распространения), поэтому на
втором компьютере каталог пуст. Эта команда восстанавливает сырьё и ОДНОВРЕМЕННО
проверяет, что скачалось ровно то, на чём собран проект.

Сверка по sha256, а не «файлы пришли — ок»: если на Kaggle выйдет новая версия,
отпечатки разойдутся, и это видно до загрузки в базу, а не после «выручка выросла на 3%».

Запуск:  ./run.sh fetch   |   ./run.sh fetch --check   |   ./run.sh fetch --force
"""
from __future__ import annotations

import argparse
import hashlib
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RAW = ROOT / "data" / "raw"
MANIFEST = ROOT / "data" / "MANIFEST.sha256"
DATASET = "olistbr/brazilian-ecommerce"


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def expected() -> dict[str, str]:
    """Манифест в формате `sha256  имя_файла`, совместим с sha256sum -c."""
    out: dict[str, str] = {}
    for line in MANIFEST.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        digest, name = line.split(maxsplit=1)
        out[name.lstrip("*").strip()] = digest
    return out


def scan(exp: dict[str, str]) -> tuple[dict[str, Path], list[str]]:
    present = {p.name: p for p in RAW.glob("*.csv")}
    good = {n for n, d in exp.items() if n in present and sha256(present[n]) == d}
    return present, [n for n in exp if n not in good]


def report(exp: dict[str, str], missing: list[str]) -> None:
    for name in sorted(exp):
        print(f"  {'OK ' if name not in missing else 'NET'} {name}")
    print(f"\nв манифесте {len(exp)} файлов, хватает {len(exp) - len(missing)}")


def main() -> int:
    ap = argparse.ArgumentParser(description="восстановить data/raw по манифесту")
    ap.add_argument("--check", action="store_true", help="только сверить, не качать")
    ap.add_argument("--force", action="store_true", help="перекачать, даже если всё на месте")
    args = ap.parse_args()

    if not MANIFEST.exists():
        print(f"нет манифеста: {MANIFEST}", file=sys.stderr)
        return 2

    exp = expected()
    RAW.mkdir(parents=True, exist_ok=True)

    if args.force:
        missing = sorted(exp)
        print("режим --force: перекачиваем всё")
    else:
        _, missing = scan(exp)
        report(exp, missing)
        if not missing:
            print("сырьё на месте и совпадает с манифестом — скачивание не нужно")
            return 0
        if args.check:
            print(f"не хватает {len(missing)} файлов: запустите ./run.sh fetch")
            return 1

    print(f"\nскачиваем {DATASET} (нужно {len(missing)} файлов, ~120 МБ)...")
    try:
        import kagglehub
    except ImportError:
        print("нет пакета kagglehub: сначала ./run.sh venv", file=sys.stderr)
        return 2

    source = Path(kagglehub.dataset_download(DATASET))
    found = {p.name: p for p in source.rglob("*.csv")}
    extra = sorted(set(found) - set(exp))
    if extra:
        print(f"в выгрузке есть лишнее, не берём: {', '.join(extra)}")

    for name in missing:
        if name not in found:
            print(f"NET {name}: файла нет в выгрузке — состав датасета изменился", file=sys.stderr)
            return 2
        shutil.copy2(found[name], RAW / name)

    present, missing = scan(exp)
    print()
    report(exp, missing)
    if missing:
        print(
            "\nОтпечатки не совпали. Обычно это значит, что на Kaggle вышла новая версия.\n"
            "Проект собран на версии, зафиксированной в data/raw/README.md и\n"
            "data/MANIFEST.sha256. Молча принять новое = потерять воспроизводимость:\n"
            "сверьтесь с источником и, если решение осознанное, пересоберите манифест\n"
            "отдельным коммитом.",
            file=sys.stderr,
        )
        return 1

    total = sum(p.stat().st_size for p in RAW.glob("*.csv"))
    print(f"\nсырьё восстановлено: {len(present)} файлов, {total / 1e6:.0f} МБ")
    return 0


if __name__ == "__main__":
    sys.exit(main())
