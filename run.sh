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

# v2 (`docker compose`) предпочтителен; v1 (`docker-compose`) до сих пор встречается
# в старых пакетных сборках и в Docker Toolbox на Windows.
if docker compose version >/dev/null 2>&1; then
  compose() { docker compose "$@"; }
elif command -v docker-compose >/dev/null 2>&1; then
  compose() { docker-compose "$@"; }
else
  compose() { echo "Нет docker compose — установи Docker и повтори"; exit 1; }
fi
psql_db()  { compose exec -T db psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" "$@"; }
py()       { [ -x .venv/bin/python ] || { echo "Нет .venv: ./run.sh venv"; exit 1; }; ./.venv/bin/python "$@"; }

need_stage() { echo ">> '$1' появится на этапе $2 (см. README.md, раздел «Статус этапов»)"; exit 2; }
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


# doctor: проверка окружения ДО запуска. Нужен потому, что ошибки на чужой машине
# в этом проекте выглядят как «COPY не нашёл файл» или «port is already allocated»,
# а настоящая причина — нет Docker, не создан .env, занят порт или нет сырых CSV.
port_free() { ! (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }
doctor() {
  local bad=0 warn=0
  say() { printf '  %-9s %s\n' "$1" "$2"; }
  echo "проверка окружения:"

  if command -v docker >/dev/null 2>&1; then say OK "docker $(docker --version 2>/dev/null | awk '{print $3}' | tr -d ',')"
  else say ПЛОХО "docker не найден — установи Docker (Desktop на Windows/Mac)"; bad=$((bad+1)); fi

  if docker info >/dev/null 2>&1; then say OK "демон Docker отвечает"
  else say ПЛОХО "демон Docker не отвечает — запусти Docker Desktop / systemctl start docker"; bad=$((bad+1)); fi

  if docker compose version >/dev/null 2>&1 || command -v docker-compose >/dev/null 2>&1; then say OK "compose доступен"
  else say ПЛОХО "нет docker compose"; bad=$((bad+1)); fi

  # Проверяем не только наличие python3: на macOS системный интерпретатор бывает 3.9,
  # проверка «команда есть» прошла бы, а установка библиотек упала бы позже - уже
  # непонятной ошибкой. Версию сравниваем числом 100*мажор+минор.
  if command -v python3 >/dev/null 2>&1; then
    pyv=$(python3 -c 'import sys; print(sys.version_info[0]*100 + sys.version_info[1])')
    pyshow=$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])')
    if [ "$pyv" -ge 309 ]; then
      say OK "python3 $pyshow"
    else
      say ПЛОХО "python3 $pyshow староват, нужен 3.9 и новее; на mac: brew install python@3.12"; bad=$((bad+1))
    fi
  else say ПЛОХО "python3 не найден (нужен 3.9 и новее)"; bad=$((bad+1)); fi

  if [ -f .env ]; then say OK ".env есть"
  else say ВНИМ "нет .env — выполни: cp .env.example .env"; warn=$((warn+1)); fi

  if [ -x .venv/bin/python ]; then say OK ".venv готов"
  else say ВНИМ "нет .venv — выполни: ./run.sh venv"; warn=$((warn+1)); fi

  local need have
  need=$(grep -c 'csv$' data/MANIFEST.sha256 2>/dev/null || echo 0)
  have=$(find data/raw -maxdepth 1 -name '*.csv' 2>/dev/null | wc -l | tr -d ' ')
  if [ "$have" = "$need" ] && [ "$need" != "0" ]; then say OK "сырых CSV: $have из $need"
  else say ВНИМ "сырых CSV: $have из $need — выполни ./run.sh fetch (или скопируй data/raw с другой машины)"; warn=$((warn+1)); fi

  if [ -n "$(compose ps -q db 2>/dev/null)" ]; then
    say OK "наш контейнер БД уже запущен (порт ${PG_PORT} занят им — это нормально)"
  elif port_free "$PG_PORT"; then say OK "порт ${PG_PORT} свободен"
  else say ПЛОХО "порт ${PG_PORT} занят другим процессом — поменяй PG_PORT в .env"; bad=$((bad+1)); fi

  if [ -f .env ] && grep -q '^KAGGLE_API_KEY=[^[:space:]]' .env 2>/dev/null; then
    say OK "ключ Kaggle в .env задан (для этого датасета он не обязателен)"
  else say инфо "ключа Kaggle нет — датасет публичный, скачивается без токена"; fi

  echo
  if [ "$bad" = "0" ]; then
    if [ "$warn" != "0" ]; then
      echo "критичных проблем нет; предупреждений: $warn — пройди строки ВНИМ перед bootstrap"
    else
      echo "критичных проблем нет, предупреждений нет — можно запускать ./run.sh bootstrap"
    fi
    return 0
  fi
  echo "критичных проблем: $bad — сначала устрани их (предупреждений: $warn)"
  return 1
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
  fetch)     run_py etl/fetch_data.py 1 "$@" ;;
  doctor)    doctor ;;
  bootstrap)
    # Одна команда для чистого компьютера. Порядок важен: venv нужен уже для fetch,
    # а load не может идти раньше, чем поднят контейнер и лежит сырьё.
    ./run.sh doctor && ./run.sh venv && ./run.sh up && ./run.sh fetch \
      && ./run.sh load && ./run.sh build && ./run.sh dq && ./run.sh smoke
    echo
    echo "готово: ./run.sh psql  ->  select count(*) from core.fact_order;   (ожидаем 99441)"
    ;;
  seed)
    # Переносимый слепок всей базы. Дампим именно всё, включая raw: тогда на другой
    # машине восстанавливается и слой, с которым сверяются файлы, то есть ./run.sh check
    # остаётся содержательным. В git дамп не попадает (см. .gitignore).
    mkdir -p db
    compose exec -T db pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc --compress=6 -f /seed/olist.dump
    compose exec -T db ls -lh /seed/olist.dump | awk "{print \"дамп: db/olist.dump  \" \$5}"
    ;;
  restore)
    # Обратная сторона: поднять проект на машине без Kaggle и без 121 МБ сырых CSV.
    [ -f db/olist.dump ] || { echo "нет db/olist.dump - сначала ./run.sh seed там, где проект уже собран"; exit 1; }
    compose exec -T db pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --no-owner --clean --if-exists /seed/olist.dump
    ./run.sh dq
    ./run.sh smoke
    ;;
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
  fetch   этап 1  скачать датасет с Kaggle и сверить по sha256-манифесту
  doctor         проверить окружение перед первым запуском на новой машине
  bootstrap      всё с нуля одной командой: doctor venv up fetch load build dq smoke
  seed           собрать переносимый дамп базы в db/olist.dump
  restore        восстановить базу из db/olist.dump (путь без Kaggle и без сырых CSV)
  reset          снести pgdata и поднять заново (CONFIRM=yes)
HLP
    ;;
esac
