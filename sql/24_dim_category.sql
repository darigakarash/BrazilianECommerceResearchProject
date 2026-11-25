-- Категории. Здесь живут два разных «не знаю» — их путать нельзя:
--   «без категории»  — в источнике пусто (610 товаров);
--   «нет перевода»   — категория есть, но её нет в словаре (13 товаров, 2 категории).
-- Первые получают unknown, вторые не получают ничего: строки с суммами должны
-- оставаться в отчёте, иначе витрина перестанет сходиться с базой.
CREATE TABLE IF NOT EXISTS core.dim_category (
    category_key   int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name_pt        text,
    name_en        text NOT NULL,
    display_name   text NOT NULL UNIQUE,
    is_unknown     boolean NOT NULL,
    unknown_reason text CHECK (unknown_reason IS NULL OR unknown_reason IN ('без категории','нет перевода'))
);
TRUNCATE core.dim_category RESTART IDENTITY CASCADE;  -- факты пересоберём следом по порядку сборки
INSERT INTO core.dim_category (name_pt, name_en, display_name, is_unknown, unknown_reason)
SELECT category_name_pt, category_name_en, category_name_en, false, NULL FROM staging.category_translation
UNION ALL
SELECT NULL, 'без категории', 'без категории', true, 'без категории'
UNION ALL
SELECT NULL, 'нет перевода', 'нет перевода', true, 'нет перевода';
