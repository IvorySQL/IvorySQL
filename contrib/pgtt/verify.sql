CREATE EXTENSION pgtt;
LOAD 'pgtt';
SELECT 'version=' || extversion FROM pg_catalog.pg_extension WHERE extname = 'pgtt';
SELECT 'enabled=' || current_setting('pgtt.enabled');
CREATE /*GLOBAL*/ TEMPORARY TABLE gtt_keep (id integer) ON COMMIT PRESERVE ROWS;
CREATE /*GLOBAL*/ TEMPORARY TABLE gtt_clear (id integer) ON COMMIT DELETE ROWS;
BEGIN;
INSERT INTO gtt_keep VALUES (1), (2);
INSERT INTO gtt_clear VALUES (3), (4), (5);
SELECT 'keep-before=' || count(*) FROM gtt_keep;
SELECT 'clear-before=' || count(*) FROM gtt_clear;
COMMIT;
SELECT 'keep-after=' || count(*) FROM gtt_keep;
SELECT 'clear-after=' || count(*) FROM gtt_clear;
SELECT 'registered=' || count(*) FROM pgtt_schema.pg_global_temp_tables
WHERE nspname = 'pgtt_schema' AND relname IN ('gtt_keep', 'gtt_clear');