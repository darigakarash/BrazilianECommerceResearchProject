-- Прогон правил и журнал. История важна: «было 160, стало 400» видно только если
-- предыдущие прогоны где-то хранились.
CREATE TABLE IF NOT EXISTS dq.dq_run (
    run_id       bigserial PRIMARY KEY,
    started_at   timestamptz NOT NULL DEFAULT now(),
    finished_at  timestamptz,
    note         text,
    rules_total  integer,
    rules_failed integer            -- только severity = error: они валят CI
);

CREATE TABLE IF NOT EXISTS dq.dq_result (
    run_id  bigint NOT NULL,
    rule_id text   NOT NULL,
    actual  bigint,                 -- сколько строк под подозрением сейчас
    verdict text   NOT NULL CHECK (verdict IN ('pass','fail','error')),
    message text                    -- текст ошибки, если запрос правила упал
);

CREATE OR REPLACE FUNCTION dq.run_all(p_note text DEFAULT 'cli')
RETURNS TABLE (run_id bigint, rule_id text, title text, severity text,
               actual bigint, threshold bigint, comparison text,
               verdict text, decision text)
LANGUAGE plpgsql
AS $fn$
DECLARE
    r     record;
    v     bigint;
    verdict text;
    rid   bigint;
    n_total integer := 0;
    n_fail  integer := 0;
BEGIN
    INSERT INTO dq.dq_run (note) VALUES (p_note) RETURNING dq.dq_run.run_id INTO rid;

    FOR r IN SELECT * FROM dq.dq_rule ORDER BY rule_id LOOP
        n_total := n_total + 1;
        BEGIN
            EXECUTE r.suspect_sql INTO v;
            IF (r.comparison = '='  AND v =  r.threshold)
               OR (r.comparison = '<=' AND v <= r.threshold) THEN
                verdict := 'pass';
            ELSE
                verdict := 'fail';
            END IF;
            INSERT INTO dq.dq_result (run_id, rule_id, actual, verdict)
            VALUES (rid, r.rule_id, v, verdict);
        EXCEPTION WHEN OTHERS THEN
            -- Запрос правила упал (пропала таблица, поменялся тип) — это тоже результат,
            -- а не повод молча пропустить проверку.
            verdict := 'error';
            INSERT INTO dq.dq_result (run_id, rule_id, verdict, message)
            VALUES (rid, r.rule_id, verdict, SQLERRM);
        END;

        IF verdict <> 'pass' AND r.severity = 'error' THEN
            n_fail := n_fail + 1;
        END IF;
    END LOOP;

    UPDATE dq.dq_run
       SET finished_at = now(), rules_total = n_total, rules_failed = n_fail
     WHERE dq.dq_run.run_id = rid;

    RETURN QUERY
        SELECT rid, res.rule_id, ru.title, ru.severity, res.actual, ru.threshold,
               ru.comparison, res.verdict, ru.decision
          FROM dq.dq_result res
          JOIN dq.dq_rule  ru USING (rule_id)
         WHERE res.run_id = rid
         ORDER BY CASE ru.severity WHEN 'error' THEN 1 WHEN 'warn' THEN 2 ELSE 3 END,
                  res.rule_id;
END
$fn$;

COMMENT ON FUNCTION dq.run_all(text) IS 'прогон всех правил; возвращает результат прогона одной таблицей';
COMMENT ON TABLE dq.dq_result IS 'результаты прогонов: история отклонений по правилам';
