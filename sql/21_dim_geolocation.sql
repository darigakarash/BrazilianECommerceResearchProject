-- Одна строка на почтовый префикс. Причина появления таблицы: у 94,5% префиксов
-- в источнике больше одной точки (максимум 1 146), поэтому прямой джойн заказов к
-- точкам размножил бы строки и поднял бы суммы. ici берём центр тяжести и храним
-- число точек, чтобы читатель отчёта видел, насколько «размыт» префикс.
CREATE TABLE IF NOT EXISTS core.dim_geolocation (
    geo_key    int GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    zip_prefix integer NOT NULL UNIQUE,
    lat        numeric(12,8) NOT NULL,
    lng        numeric(12,8) NOT NULL,
    n_points   integer NOT NULL CHECK (n_points > 0),
    state      char(2),
    city       text
);
TRUNCATE core.dim_geolocation RESTART IDENTITY CASCADE;  -- факты пересоберём следом по порядку сборки
INSERT INTO core.dim_geolocation (zip_prefix, lat, lng, n_points, state, city)
SELECT geolocation_zip_code_prefix::int,
       avg(geolocation_lat::numeric(12,8))::numeric(12,8),
       avg(geolocation_lng::numeric(12,8))::numeric(12,8),
       count(*)::int,
       mode() WITHIN GROUP (ORDER BY geolocation_state),
       mode() WITHIN GROUP (ORDER BY geolocation_city)
FROM raw.geolocation
GROUP BY 1;
