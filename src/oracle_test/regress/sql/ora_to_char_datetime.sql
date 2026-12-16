--
-- ORA_TO_CHAR_DATETIME
-- Oracle-compatible TO_CHAR() output for datetime format elements
--
-- Oracle's SSSSS (seconds past midnight) is a five-character field: the value
-- is padded with leading zeroes.  SSSS is a PostgreSQL-only alias and keeps
-- the unpadded output.
--
SELECT TO_CHAR(TIMESTAMP '2024-02-29 00:00:00', 'SSSSS') AS midnight,
       TO_CHAR(TIMESTAMP '2024-02-29 00:00:05', 'SSSSS') AS five_seconds,
       TO_CHAR(TIMESTAMP '2024-02-29 01:02:03', 'SSSSS') AS one_am,
       TO_CHAR(TIMESTAMP '2024-02-29 13:04:05', 'SSSSS') AS afternoon;

-- DATE has the same five-character field
SELECT TO_CHAR(DATE '2024-02-29', 'SSSSS') AS from_date;

-- a non-zero time on a DATE
SELECT TO_CHAR(TO_DATE('2024-02-29 00:00:05', 'YYYY-MM-DD HH24:MI:SS'),
               'SSSSS') AS date_five_seconds;

-- the PostgreSQL-only alias stays unpadded
SELECT TO_CHAR(TIMESTAMP '2024-02-29 01:02:03', 'SSSS') AS pg_alias;

-- FM suppresses the padding of the field
SELECT TO_CHAR(TIMESTAMP '2024-02-29 00:00:05', 'FMSSSSS') AS fm_short,
       TO_CHAR(TIMESTAMP '2024-02-29 01:02:03', 'FMSSSSS') AS fm_one_am;

-- In Oracle, FM carries over to the following elements until another FM
-- toggles it off again
SELECT TO_CHAR(TIMESTAMP '2024-02-29 00:00:05', 'FMHH24:SSSSS') AS fm_carried,
       TO_CHAR(TIMESTAMP '2024-02-29 00:00:05', 'FMHH24:FMSSSSS') AS fm_toggled_off,
       TO_CHAR(TIMESTAMP '2024-02-29 00:00:05', 'HH24:SSSSS') AS no_fm;

-- ----------
-- TZR and TZD (Oracle time zone region and daylight-saving abbreviation)
-- ----------
SET timezone = 'UTC';
-- TZR prints the UTC offset of the value; it does not keep a region name
SELECT TO_CHAR(TIMESTAMP '2024-01-15 10:30:00 +08:00', 'TZR') AS tzr_utc;
SELECT TO_CHAR(TIMESTAMP '2024-01-15 10:30:00 +08:00', 'YYYY-MM-DD HH24:MI TZR') AS tzr_full,
       TO_CHAR(TIMESTAMP '2024-01-15 10:30:00 +08:00', 'tzr') AS tzr_lower;
SET timezone = 'Asia/Kolkata';
SELECT TO_CHAR(TIMESTAMP '2024-01-15 10:30:00 +00:00', 'TZR') AS tzr_half_hour;
SET timezone = 'America/St_Johns';
SELECT TO_CHAR(TIMESTAMP '2024-01-15 10:30:00 +00:00', 'TZR') AS tzr_negative;
SET timezone = 'America/New_York';
-- TZD is the abbreviation; it was parsed as TZ followed by D (day of week)
SELECT TO_CHAR(TIMESTAMP '2024-01-15 10:30:00 America/New_York', 'TZD') AS tzd_winter,
       TO_CHAR(TIMESTAMP '2024-07-15 10:30:00 America/New_York', 'TZD') AS tzd_summer;
SELECT TO_CHAR(TIMESTAMP '2024-01-15 10:30:00 America/New_York', 'HH24:MI TZD D') AS tzd_then_d;
-- TZ, TZH and TZM are unchanged
SELECT TO_CHAR(TIMESTAMP '2024-01-15 10:30:00 America/New_York', 'TZ TZH:TZM') AS tz_unchanged;
-- input formats do not support TZR or TZD
SELECT TO_TIMESTAMP('2024-01-15 10:30 +00:00', 'YYYY-MM-DD HH24:MI TZR');
-- PostgreSQL mode keeps parsing TZD as TZ followed by D.  The cache is
-- keyed by compatible mode as well, so the same strings may be reused
-- across modes (see the cache tests below).
SET ivorysql.compatible_mode = pg;
SELECT TO_CHAR('2024-01-15 10:30:00-05'::timestamptz, 'HH24 TZD') AS pg_tzd,
       TO_CHAR('2024-01-15 10:30:00-05'::timestamptz, 'HH24 TZR') AS pg_tzr;

-- ----------
-- The parsed format is cached by its text; switching compatible mode must
-- not reuse a parse made in the other mode.
-- ----------
SET ivorysql.compatible_mode = oracle;
SELECT TO_CHAR(TIMESTAMP '2024-01-15 10:30:00 America/New_York', 'HH24 TZD') AS cache_ora_tzd;
SET ivorysql.compatible_mode = pg;
SELECT TO_CHAR('2024-01-15 10:30:00-05'::timestamptz, 'HH24 TZD') AS cache_pg_tzd;
SELECT TO_CHAR('2024-01-15 10:30:00-05'::timestamptz, 'HH24:MI TZD') AS cache_pg_tzd2;
SET ivorysql.compatible_mode = oracle;
SELECT TO_CHAR(TIMESTAMP '2024-01-15 10:30:00 America/New_York', 'HH24:MI TZD') AS cache_ora_tzd2;
SELECT TO_CHAR(TIMESTAMP '2024-01-15 10:30:00 +08:00', 'HH24 TZR') AS cache_ora_tzr;
SET ivorysql.compatible_mode = pg;
SELECT TO_CHAR('2024-01-15 10:30:00-05'::timestamptz, 'HH24 TZR') AS cache_pg_tzr;
SET ivorysql.compatible_mode = oracle;
-- to_timestamp must reject a trailing TZR/TZD even when the input string
-- is already consumed by the earlier fields
SELECT TO_TIMESTAMP('2024-01-15', 'YYYY-MM-DD TZR');
SELECT TO_TIMESTAMP('2024-01-15', 'YYYY-MM-DD TZD');

SET ivorysql.compatible_mode = oracle;
RESET timezone;
