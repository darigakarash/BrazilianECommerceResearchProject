#!/bin/bash
# Роль для BI-инструментов: только чтение витрин, без прав на raw/staging и без CREATE.
# Пароль приходит из .env (BI_PASSWORD); в dev это не секрет, в проде меняется (см. docs/deploy.md).
set -euo pipefail

BI_USER="${BI_USER:-bi_readonly}"
BI_PASSWORD="${BI_PASSWORD:-bi_readonly}"

psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" <<-SQL
    DO \$\$
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = '${BI_USER}') THEN
            CREATE ROLE ${BI_USER} LOGIN PASSWORD '${BI_PASSWORD}';
        END IF;
    END
    \$\$;
    REVOKE ALL ON SCHEMA public FROM PUBLIC;
SQL

echo "[initdb] роль ${BI_USER} готова"
