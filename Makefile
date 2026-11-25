# Алиасы к ./run.sh — вся логика лежит там.
.PHONY: help up up-bi down status logs psql venv load build dq check smoke refresh seed reset
help:    ## список команд
	./run.sh help
up:      ## поднять БД
	./run.sh up
up-bi:   ## поднять БД + Metabase
	./run.sh up --bi
down:    ## остановить
	./run.sh down
status:  ## состояние контейнеров
	./run.sh status
logs:    ## логи БД
	./run.sh logs
psql:    ## зайти в psql
	./run.sh psql
venv:    ## создать окружение python
	./run.sh venv
load:    ## CSV -> raw.*
	./run.sh load
build:   ## собрать звезду и витрины
	./run.sh build
dq:      ## прогон правил качества
	./run.sh dq
check:   ## аудит связей
	./run.sh check
smoke:   ## эталонные цифры
	./run.sh smoke
refresh: ## обновить матвьюхи
	./run.sh refresh
seed:    ## дамп переносимого состояния
	./run.sh seed
reset:   ## чистый старт (CONFIRM=yes)
	./run.sh reset
