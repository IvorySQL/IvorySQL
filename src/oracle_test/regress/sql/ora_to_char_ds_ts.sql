--
-- ORA_TO_CHAR_DS_TS
-- Oracle's DS (short date) and TS (time) format elements.
--
-- DS prints month/day/year without leading zeroes, TS prints a 12-hour clock
-- with a bare hour.  Both are accepted in lower case as well.
--

SELECT TO_CHAR(DATE '2024-02-29', 'DS') AS ds_feb,
       TO_CHAR(DATE '2024-01-05', 'DS') AS ds_jan,
       TO_CHAR(DATE '2024-12-31', 'DS') AS ds_dec;

SELECT TO_CHAR(DATE '2024-02-29', 'ds') AS ds_lower;

SELECT TO_CHAR(TIMESTAMP '2024-02-29 00:00:00', 'TS') AS ts_midnight,
       TO_CHAR(TIMESTAMP '2024-02-29 12:00:00', 'TS') AS ts_noon;

SELECT TO_CHAR(TIMESTAMP '2024-02-29 13:45:56', 'TS') AS ts_pm,
       TO_CHAR(TIMESTAMP '2024-02-29 23:59:59', 'TS') AS ts_last_minute;

SELECT TO_CHAR(TIMESTAMP '2024-02-29 13:45:56', 'ts') AS ts_lower;

-- both elements combine with the ordinary ones
SELECT TO_CHAR(TIMESTAMP '2024-02-29 13:45:56', 'DS TS') AS combined;

-- PostgreSQL mode keeps treating them as literal text (preserving case and intervals)
SET ivorysql.compatible_mode = pg;
SELECT TO_CHAR(DATE '2024-02-29', 'DS') AS pg_ds,
       TO_CHAR(DATE '2024-02-29', 'ds') AS pg_ds_lower,
       TO_CHAR(TIMESTAMP '2024-02-29 13:45:56', 'TS') AS pg_ts,
       TO_CHAR(TIMESTAMP '2024-02-29 13:45:56', 'ts') AS pg_ts_lower;
SELECT TO_CHAR(INTERVAL '1 day', 'DS') AS pg_int_ds,
       TO_CHAR(INTERVAL '1 day', 'ds') AS pg_int_ds_lower,
       TO_CHAR(INTERVAL '1 day', 'TS') AS pg_int_ts,
       TO_CHAR(INTERVAL '1 day', 'ts') AS pg_int_ts_lower;
RESET ivorysql.compatible_mode;

-- Oracle mode still rejects DS and TS on pg_catalog.interval
SELECT pg_catalog.to_char('1 day'::pg_catalog.interval, 'DS');
SELECT pg_catalog.to_char('1 day'::pg_catalog.interval, 'TS');
