--
-- Oracle-compatible DATE and TIMESTAMP values keep their full value when
-- they go through postgres_fdw, whatever the NLS formats of the local
-- session are.  Their text form follows nls_date_format and friends, and the
-- default nls_date_format has no time of day, so postgres_fdw moves them in
-- lossless formats on both ends.
--
SET client_min_messages = warning;
CREATE EXTENSION IF NOT EXISTS postgres_fdw;
RESET client_min_messages;

SELECT current_database() AS current_database,
  current_setting('ivorysql.port') AS current_port
\gset

CREATE SERVER nls_loopback FOREIGN DATA WRAPPER postgres_fdw
	OPTIONS (dbname :'current_database', port :'current_port');
CREATE USER MAPPING FOR CURRENT_USER SERVER nls_loopback;

CREATE TABLE nls_src (id int, d date, ts timestamp,
                      tz timestamp with time zone);
CREATE FOREIGN TABLE nls_ft (id int, d date, ts timestamp,
                             tz timestamp with time zone)
	SERVER nls_loopback OPTIONS (table_name 'nls_src');

INSERT INTO nls_src VALUES
  (1, to_date('2049-06-01 10:11:12', 'YYYY-MM-DD HH24:MI:SS'),
      to_timestamp('2049-06-01 10:11:12.123456', 'YYYY-MM-DD HH24:MI:SS.FF6'),
      to_timestamp_tz('2049-06-01 10:11:12.5 +05:30', 'YYYY-MM-DD HH24:MI:SS.FF TZH:TZM')),
  (2, to_date('-4712-01-01 12:00:00', 'SYYYY-MM-DD HH24:MI:SS'), NULL, NULL);

-- reads keep the time of day and the era
SELECT id, to_char(d, 'SYYYY-MM-DD HH24:MI:SS') AS d,
       to_char(ts, 'YYYY-MM-DD HH24:MI:SS.FF6') AS ts,
       to_char(tz, 'YYYY-MM-DD HH24:MI:SS.FF2 TZH:TZM') AS tz
  FROM nls_ft ORDER BY id;

-- conditions compare the full value
SELECT id FROM nls_ft
 WHERE d = to_date('2049-06-01 10:11:12', 'YYYY-MM-DD HH24:MI:SS');
SELECT id FROM nls_ft
 WHERE d < to_date('2049-06-01 10:00:00', 'YYYY-MM-DD HH24:MI:SS') ORDER BY id;

-- writes keep the time of day
INSERT INTO nls_ft (id, d, ts) VALUES
  (3, to_date('2050-02-03 04:05:06', 'YYYY-MM-DD HH24:MI:SS'),
      to_timestamp('2050-02-03 04:05:06.5', 'YYYY-MM-DD HH24:MI:SS.FF'));
UPDATE nls_ft SET d = d + 1 WHERE id = 3;
SELECT id, to_char(d, 'SYYYY-MM-DD HH24:MI:SS') AS d,
       to_char(ts, 'YYYY-MM-DD HH24:MI:SS.FF6') AS ts
  FROM nls_src WHERE id = 3;

-- a common NLS format with month names and a two-digit year
SET nls_date_format = 'DD-MON-RR';
SET nls_timestamp_format = 'DD-MON-RR HH24:MI';
SET nls_timestamp_tz_format = 'DD-MON-RR HH24:MI TZH:TZM';
SELECT id, to_char(d, 'SYYYY-MM-DD HH24:MI:SS') AS d,
       to_char(ts, 'YYYY-MM-DD HH24:MI:SS.FF6') AS ts
  FROM nls_ft ORDER BY id;
INSERT INTO nls_ft (id, d) VALUES
  (4, to_date('2070-02-03 04:05:06', 'YYYY-MM-DD HH24:MI:SS'));
-- the local session still prints values with its own formats
SELECT id, d FROM nls_ft WHERE id = 4;
UPDATE nls_ft SET d = d + 1 WHERE id = 4
  RETURNING id, to_char(d, 'SYYYY-MM-DD HH24:MI:SS') AS d;
SELECT id, to_char(d, 'SYYYY-MM-DD HH24:MI:SS') AS d
  FROM nls_src WHERE id = 4;
RESET nls_date_format;
RESET nls_timestamp_format;
RESET nls_timestamp_tz_format;

DROP FOREIGN TABLE nls_ft;
DROP TABLE nls_src;
DROP USER MAPPING FOR CURRENT_USER SERVER nls_loopback;
DROP SERVER nls_loopback;
