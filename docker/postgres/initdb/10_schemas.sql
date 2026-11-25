-- Слои данных. Логика одна: чем дальше слой, тем ближе он к человеку.
--   raw     плоское зеркало CSV: типы как в источнике, ничего не правим;
--   staging чистка и нормализация (trim, кастинги, справочники, дедуп гео);
--   core    звёздная модель: fact_* + dim_* с PK/FK и нормальными типами;
--   mart    витрины под BI: одна метрика = одно определение;
--   dq      журнал качества: правила, прогоны, отклонения.
CREATE SCHEMA IF NOT EXISTS raw    ;
CREATE SCHEMA IF NOT EXISTS staging ;
CREATE SCHEMA IF NOT EXISTS core    ;
CREATE SCHEMA IF NOT EXISTS mart    ;
CREATE SCHEMA IF NOT EXISTS dq      ;

COMMENT ON SCHEMA raw     IS 'зеркало исходных CSV, не редактируется';
COMMENT ON SCHEMA staging IS 'очистка и нормализация';
COMMENT ON SCHEMA core    IS 'звёздная модель (fact_*, dim_*)';
COMMENT ON SCHEMA mart    IS 'витрины для BI, единственный слой для bi_readonly';
COMMENT ON SCHEMA dq      IS 'правила и журнал качества данных';

-- BI видит только витрины: USAGE на mart плюс SELECT на будущие объекты (default privileges
-- действуют на объекты, созданные после этой команды, то есть на все витрины этапов 3+).
GRANT USAGE ON SCHEMA mart TO bi_readonly;
GRANT USAGE ON SCHEMA dq   TO bi_readonly;
ALTER DEFAULT PRIVILEGES IN SCHEMA mart GRANT SELECT ON TABLES TO bi_readonly;
ALTER DEFAULT PRIVILEGES IN SCHEMA dq   GRANT SELECT ON TABLES TO bi_readonly;
