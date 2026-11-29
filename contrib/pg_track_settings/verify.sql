\if :upgrade
CREATE EXTENSION pg_track_settings VERSION '2.1.0';
SELECT 'upgrade-from=' || extversion FROM pg_catalog.pg_extension
  WHERE extname = 'pg_track_settings';
\else
CREATE EXTENSION pg_track_settings;
\endif

SELECT pg_track_settings_snapshot();
ALTER DATABASE :"dbname" SET work_mem = '11MB';
SELECT pg_track_settings_snapshot();

\if :upgrade
ALTER EXTENSION pg_track_settings UPDATE TO '2.1.2';
\endif

SELECT 'version=' || extversion FROM pg_catalog.pg_extension
  WHERE extname = 'pg_track_settings';
SELECT 'recorded=' || count(*) FROM pg_track_db_role_settings_log('work_mem')
  WHERE setdatabase = (SELECT oid FROM pg_catalog.pg_database WHERE datname = :'dbname')
    AND setting_exists AND setting = '11MB';

ALTER DATABASE :"dbname" RESET work_mem;
SELECT pg_track_settings_snapshot();
SELECT 'reset=' || count(*) FROM pg_track_db_role_settings_log('work_mem')
  WHERE setdatabase = (SELECT oid FROM pg_catalog.pg_database WHERE datname = :'dbname')
    AND NOT setting_exists;
