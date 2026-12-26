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

-- Reuse the same picture across modes.  In PostgreSQL, D is the day of
-- the week, T is literal, and neither should consume the first S of SS.
SET ivorysql.compatible_mode = pg;
SELECT TO_CHAR(TIMESTAMP '2024-02-29 13:45:56', 'DS TS') AS pg_combined;
SELECT TO_CHAR(TIMESTAMP '2024-02-29 13:45:56', 'ds ts DSS TSS') AS pg_tokens;
SELECT TO_CHAR(INTERVAL '56 seconds', 'ts TSS') AS pg_interval;
SELECT TO_CHAR(TO_TIMESTAMP('2024-02-29T56', 'YYYY-MM-DDTSS'), 'SS') AS pg_seconds;

-- Fill the datetime cache with pictures whose first field reads up to
-- a separator.  A recycled slot must read exactly four digits for YYYY.
SELECT COUNT(TO_DATE('060-2024', 'DDD-YYYY' || repeat(' ', i)))
  FROM generate_series(1, 30) AS g(i);
SELECT TO_CHAR(TO_DATE('202402', 'YYYYMM'), 'YYYY-MM-DD') AS pg_month,
       TO_CHAR(TO_TIMESTAMP('202402T56', 'YYYYMMTSS'),
               'YYYY-MM-DD HH24:MI:SS') AS pg_month_seconds;
RESET ivorysql.compatible_mode;
SELECT TO_CHAR(TIMESTAMP '2024-02-29 13:45:56', 'DS TS') AS combined;
