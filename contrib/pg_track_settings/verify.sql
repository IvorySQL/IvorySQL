\if :upgrade
CREATE EXTENSION pg_track_settings VERSION '2.1.0';
SELECT 'upgrade-from=' || extversion FROM pg_catalog.pg_extension
  WHERE extname = 'pg_track_settings';
\else
CREATE EXTENSION pg_track_settings;
\endif

SELECT pg_track_settings_snapshot();
SELECT pg_catalog.format('ALTER DATABASE %I SET work_mem = %L', current_database(), '11MB')
\gexec
SELECT pg_track_settings_snapshot();

\if :upgrade
ALTER EXTENSION pg_track_settings UPDATE TO '2.1.2';
\endif

SELECT 'version=' || extversion FROM pg_catalog.pg_extension
  WHERE extname = 'pg_track_settings';
SELECT 'recorded=' || count(*) FROM pg_track_db_role_settings_log('work_mem')
  WHERE setdatabase = (SELECT oid FROM pg_catalog.pg_database WHERE datname = current_database())
    AND setting_exists AND setting = '11MB';

SELECT pg_catalog.format('ALTER DATABASE %I RESET work_mem', current_database())
\gexec
SELECT pg_track_settings_snapshot();
SELECT 'reset=' || count(*) FROM pg_track_db_role_settings_log('work_mem')
  WHERE setdatabase = (SELECT oid FROM pg_catalog.pg_database WHERE datname = current_database())
    AND NOT setting_exists;
