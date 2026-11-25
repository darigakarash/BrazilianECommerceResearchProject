#!/usr/bin/env bash
# Единая точка входа проекта. Makefile только переадресует сюда.
#
# Конструкция «слои собираются из sql/ по номерам» и python-скрипты появляются вместе
# с этапами; у команд, которым ещё рано, честное сообщение и код возврата 2 —
# вместо тихого «ok», которое потом оказывается враньём в README.
set -euo pipefail
cd "$(dirname "$0")"

[ -f .env ] && { set -a; . ./.env; set +a; }
POSTGRES_DB="${POSTGRES_DB:-olist}"
POSTGRES_USER="${POSTGRES_USER:-postgres}"
PG_PORT="${PG_PORT:-5433}"
METABASE_PORT="${METABASE_PORT:-3001}"

compose()  { docker compose "$@"; }
psql_db()  { compose exec -T db psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" "$@"; }
py()       { [ -x .venv/bin/python ] || { echo "Нет .venv: ./run.sh venv"; exit 1; }; ./.venv/bin/python "$@"; }

need_stage() { echo ">> '$1' появится на этапе $2 (см. plan/PLAN_SHORT.md)"; exit 2; }
run_py() {  # run_py <файл> <этап> [аргументы]
  local script="$1" stage="$2"; shift 2
  if [ -f "$script" ]; then py "$script" "$@"; else need_stage "$(basename "$script" .py)" "$stage"; fi
}
# Прогон sql/NN_*.sql по порядку имён. Фильтр по префиксу: run_sql 1 / run_sql ""
run_sql() {
  local prefix="$1" f
  for f in $(ls sql/${prefix}*.sql 2>/dev/null | sort); do
    echo "--> $f"
    compose exec -T db psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f - < "$f"
  done
}

cmd="${1:-help}"; shift || true
case "$cmd" in
  up)
    if [ "${1:-}" = "--bi" ]; then shift; compose --profile bi up -d "$@"
    else compose up -d "$@"; fi
    echo "ожидание готовности БД..."
    for _ in $(seq 1 40); do
      compose exec -T db pg_isready -U "$POSTGRES_USER" -d "$POSTGRES_DB" >/dev/null 2>&1 && break
      sleep 2
    done
    echo "БД:      localhost:${PG_PORT}  (${POSTGRES_DB}, пользователь ${POSTGRES_USER})"
    [ "${1:-}" != "--bi" ] && echo "Metabase: ./run.sh up --bi  ->  http://localhost:${METABASE_PORT}"
    ;;
  down)      compose --profile bi down "$@" ;;
  status)    compose --profile bi ps ;;
  logs)      compose logs -f db ;;
  psql)      psql_db "$@" ;;
  sql)       run_sql "${1:-}" ;;
  venv)
    # python3.12-venv на хосте не установлен (ensurepip отсутствует), поэтому
    # предпочитаем uv: он создаёт окружение без ensurepip и ставит быстрее.
    UV_BIN="$(command -v uv || true)"; [ -x "$UV_BIN" ] || UV_BIN="$HOME/.local/bin/uv"
    if [ -x "$UV_BIN" ]; then
      [ -d .venv ] || "$UV_BIN" venv .venv --python 3.12
      "$UV_BIN" pip install --python .venv/bin/python -r requirements.txt
    else
      python3 -m venv .venv
      .venv/bin/pip install -q --upgrade pip
      .venv/bin/pip install -q -r requirements.txt
    fi
    echo "venv готов: $(.venv/bin/python -c 'import sys; print(sys.version.split()[0])')"
    ;;
  load)      run_py etl/load.py 1 "$@" ;;
  build)     py etl/build_star.py "$@" ;;
  dq)        run_py etl/dq.py 2 "$@" ;;
  check)     run_sql 9; run_py etl/check_data.py 2 "$@" ;;
  smoke)     run_py etl/smoke.py 3 "$@" ;;
  refresh)   run_py etl/refresh_marts.py 3 "$@" ;;
  er)        py etl/er_diagram.py ;;
  seed)      need_stage seed 6 ;;
  reset)
    [ "${CONFIRM:-}" = "yes" ] || { echo "Стереть pgdata и поднять кластер заново? CONFIRM=yes ./run.sh reset"; exit 1; }
    compose --profile bi down -v; rm -rf pgdata metabase; ./run.sh up
    ;;
  help|*)
    cat <<'HLP'
./run.sh <команда>

  up [--bi]      поднять БД (с --bi вместе с Metabase)
  down           остановить
  status         состояние контейнеров
  logs           логи БД
  psql           интерактивный psql внутри контейнера
  sql [префикс]  прогнать sql/NN_*.sql по порядку (например: ./run.sh sql 3)
  venv           создать .venv и поставить requirements.txt

  load    этап 1  CSV -> raw.*
  dq      этап 2  прогон правил качества
  build   этап 3  staging -> core (звезда) -> mart
  check   этап 3+ аудит связей и сверка итогов
  smoke   этап 3  эталонные цифры для README
  er      этап 3  пересобрать docs/er_diagram.md из схемы
  seed    этап 6  pg_dump переносимого состояния
  reset          снести pgdata и поднять заново (CONFIRM=yes)
HLP
    ;;
esac
