--
-- Character literals read as Oracle DATE/TIMESTAMP values follow the
-- current NLS formats, also in cached plans (PL/iSQL statements and
-- expressions, prepared statements) after the format changes.
--
CREATE TABLE nls_pc (id int, d date);

CREATE OR REPLACE PROCEDURE nls_pc_ins(i int) IS
BEGIN
  INSERT INTO nls_pc VALUES (i, '03-02-2024');
END;
/

CREATE OR REPLACE FUNCTION nls_pc_cnt RETURN int IS
  n int;
BEGIN
  SELECT count(*) INTO n FROM nls_pc WHERE d = '03-02-2024';
  RETURN n;
END;
/

CREATE OR REPLACE FUNCTION nls_pc_date RETURN varchar2 IS
  d date;
BEGIN
  d := '03-02-2024';
  RETURN to_char(d, 'YYYY-MM-DD');
END;
/

CREATE OR REPLACE FUNCTION nls_pc_ts RETURN varchar2 IS
  t timestamp;
BEGIN
  t := '03-02-2024 10:11:12';
  RETURN to_char(t, 'YYYY-MM-DD HH24:MI:SS');
END;
/

CREATE OR REPLACE FUNCTION nls_pc_tstz RETURN varchar2 IS
  t timestamp with time zone;
BEGIN
  t := '03-02-2024 10:11:12 +08:00';
  RETURN to_char(t, 'YYYY-MM-DD HH24:MI:SS TZH:TZM');
END;
/

SET nls_date_format = 'DD-MM-YYYY';
SET nls_timestamp_format = 'DD-MM-YYYY HH24:MI:SS';
SET nls_timestamp_tz_format = 'DD-MM-YYYY HH24:MI:SS TZH:TZM';
CALL nls_pc_ins(1);
SELECT nls_pc_cnt() AS cnt, nls_pc_date() AS d, nls_pc_ts() AS ts,
       nls_pc_tstz() AS tstz FROM dual;
SELECT to_char(d, 'YYYY-MM-DD') AS d FROM nls_pc WHERE d = '03-02-2024' \parse nls_pc_stmt
\bind_named nls_pc_stmt \g

-- Same literals, new formats: all of them must now read 2 March 2024.
SET nls_date_format = 'MM-DD-YYYY';
SET nls_timestamp_format = 'MM-DD-YYYY HH24:MI:SS';
SET nls_timestamp_tz_format = 'MM-DD-YYYY HH24:MI:SS TZH:TZM';
CALL nls_pc_ins(2);
SELECT id, to_char(d, 'YYYY-MM-DD') AS d FROM nls_pc ORDER BY id;
SELECT nls_pc_cnt() AS cnt, nls_pc_date() AS d, nls_pc_ts() AS ts,
       nls_pc_tstz() AS tstz FROM dual;
\bind_named nls_pc_stmt \g
\close_prepared nls_pc_stmt

-- Switching NLS off for DATE input (DateStyle decides then) also takes
-- effect in cached plans.
SET datestyle = 'ISO, DMY';
SET ivorysql.datetime_ignore_nls_mask = 1;
SELECT nls_pc_date() AS d FROM dual;
RESET ivorysql.datetime_ignore_nls_mask;
SELECT nls_pc_date() AS d FROM dual;
RESET datestyle;

RESET nls_date_format;
RESET nls_timestamp_format;
RESET nls_timestamp_tz_format;
DROP FUNCTION nls_pc_tstz;
DROP FUNCTION nls_pc_ts;
DROP FUNCTION nls_pc_date;
DROP FUNCTION nls_pc_cnt;
DROP PROCEDURE nls_pc_ins;
DROP TABLE nls_pc;
