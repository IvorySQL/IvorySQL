--
-- INTERVAL YEAR TO MONTH / INTERVAL DAY TO SECOND: input formats,
-- precision handling, arithmetic, and the storage support functions
-- (binary I/O, hashing, window RANGE offsets).
--

--
-- TO_YMINTERVAL / TO_DSINTERVAL with the SQL format
--
SELECT TO_YMINTERVAL('01-02'), TO_YMINTERVAL('100 - 10'), TO_YMINTERVAL('-1-2'), TO_YMINTERVAL('+1-2') FROM dual;
SELECT TO_YMINTERVAL('1-12') FROM dual;			-- month must be 0..11
SELECT TO_YMINTERVAL('abc') FROM dual;
SELECT TO_DSINTERVAL('100 00:00:00'), TO_DSINTERVAL('1 2:3:4.5'), TO_DSINTERVAL('-1 2:3:4') FROM dual;
SELECT TO_DSINTERVAL('1 24:00:00') FROM dual;	-- hour must be 0..23
SELECT TO_DSINTERVAL('1 23:60:00') FROM dual;	-- minute must be 0..59
SELECT TO_DSINTERVAL('xyz') FROM dual;

--
-- TO_YMINTERVAL / TO_DSINTERVAL with the ISO 8601 duration format
--
SELECT TO_YMINTERVAL('P1Y2M'), TO_YMINTERVAL('P7Y'), TO_YMINTERVAL('P8M'), TO_YMINTERVAL('P0Y') FROM dual;
-- days and time fields are accepted and ignored for YEAR TO MONTH
SELECT TO_YMINTERVAL('P100Y10M100DT10H11M12.123S') FROM dual;
-- months above 11 roll up into years
SELECT TO_YMINTERVAL('P14M') FROM dual;
-- the ISO format has no '+' sign
SELECT TO_YMINTERVAL('+P100Y10M') FROM dual;
SELECT TO_YMINTERVAL('P') FROM dual;
SELECT TO_YMINTERVAL('P1X') FROM dual;
SELECT TO_DSINTERVAL('P100DT05H'), TO_DSINTERVAL('P0D'), TO_DSINTERVAL('PT3M3.141593S') FROM dual;
SELECT TO_DSINTERVAL('P1DT6H23M3.141593S') FROM dual;
-- components roll up into larger units
SELECT TO_DSINTERVAL('PT99M'), TO_DSINTERVAL('P10DT50H99M1000.365S') FROM dual;
SELECT TO_DSINTERVAL('+P1D') FROM dual;
SELECT TO_DSINTERVAL('P 1D') FROM dual;			-- no blanks allowed
SELECT TO_DSINTERVAL('PT1H2M3S4') FROM dual;
SELECT TO_CHAR(TIMESTAMP '2009-01-01 00:00:00' + TO_DSINTERVAL('P100DT05H'),
	'YYYY-MM-DD HH24:MI:SS') "Time Stamp" FROM dual;

--
-- Column precision: defaults, leading precision checks, fractional
-- second rounding
--
CREATE TABLE TEST_IV_PREC (
	ym2 interval year to month,
	ym3 interval year(3) to month,
	ym0 interval year(0) to month,
	ds2 interval day to second,
	ds_2_4 interval day(2) to second(4),
	ds_9_9 interval day(9) to second(9),
	ds_1_0 interval day(1) to second(0));
SELECT attname, format_type(atttypid, atttypmod)
	FROM pg_attribute WHERE attrelid = 'TEST_IV_PREC'::regclass AND attnum > 0 ORDER BY attnum;
INSERT INTO TEST_IV_PREC VALUES ('99-11', '999-11', '0-5', '99 23:59:59.123456',
	'99 1:2:3.12344', '123456 1:2:3.5', '9 23:59:59.4');
INSERT INTO TEST_IV_PREC VALUES ('-99-11', '-999-11', '-0-11', '-99 23:59:59.123456',
	'-1 1:2:3.12346', '-123456 1:2:3.5', '-9 23:59:58.5');
SELECT * FROM TEST_IV_PREC;
-- leading precision too small
INSERT INTO TEST_IV_PREC (ym2) VALUES ('100-0');
INSERT INTO TEST_IV_PREC (ym3) VALUES ('1000-0');
INSERT INTO TEST_IV_PREC (ym0) VALUES ('1-0');
INSERT INTO TEST_IV_PREC (ds2) VALUES ('100 0:0:0');
INSERT INTO TEST_IV_PREC (ds_1_0) VALUES ('10 0:0:0');
SELECT CAST(INTERVAL '123-4' YEAR(3) TO MONTH AS INTERVAL YEAR(2) TO MONTH) FROM dual;
SELECT CAST(INTERVAL '123-4' YEAR(3) TO MONTH AS INTERVAL YEAR(3) TO MONTH) FROM dual;
SELECT CAST(INTERVAL '5 4:3:2.987' DAY TO SECOND(3) AS INTERVAL DAY TO SECOND(0)) FROM dual;
SELECT CAST(INTERVAL '5 4:3:2.987654' DAY TO SECOND(6) AS INTERVAL DAY(1) TO SECOND(2)) FROM dual;
-- precision out of range
CREATE TABLE TEST_IV_BAD (a interval year(10) to month);
CREATE TABLE TEST_IV_BAD (a interval day(10) to second);
CREATE TABLE TEST_IV_BAD (a interval day to second(10));

--
-- Arithmetic
--
SELECT INTERVAL '1-6' YEAR TO MONTH * 2, INTERVAL '1-6' YEAR TO MONTH / 3,
	1.5 * INTERVAL '1-0' YEAR TO MONTH FROM dual;
SELECT INTERVAL '1-6' YEAR TO MONTH / 0 FROM dual;
SELECT INTERVAL '3 12:00:00' DAY TO SECOND * 0.5, INTERVAL '3 12:00:00' DAY TO SECOND / 7,
	2 * INTERVAL '0 0:0:1.5' DAY TO SECOND FROM dual;
SELECT INTERVAL '3 12:00:00' DAY TO SECOND / 0 FROM dual;
SELECT INTERVAL '1-2' YEAR TO MONTH - INTERVAL '3-4' YEAR TO MONTH,
	INTERVAL '1 2:0:0' DAY TO SECOND - INTERVAL '3 4:0:0' DAY TO SECOND FROM dual;
SELECT INTERVAL '0-0' YEAR TO MONTH, INTERVAL '0 0:0:0' DAY TO SECOND FROM dual;
SELECT GREATEST(INTERVAL '1-6' YEAR TO MONTH, INTERVAL '2-0' YEAR TO MONTH),
	LEAST(INTERVAL '1 0:0:0' DAY TO SECOND, INTERVAL '0 23:0:0' DAY TO SECOND) FROM dual;
-- datetime + interval
SELECT TIMESTAMP '2024-01-15 10:00:00' - INTERVAL '1 12:30:00' DAY TO SECOND FROM dual;
SELECT DATE '2024-01-15' + INTERVAL '1-1' YEAR TO MONTH FROM dual;
-- adding months to a month-end day that does not exist in the target month
SELECT DATE '2024-01-31' + INTERVAL '1' MONTH FROM dual;

--
-- Window frames with an interval offset
--
CREATE TABLE TEST_IV_WIN (id int, ym interval year to month, ds interval day to second);
INSERT INTO TEST_IV_WIN VALUES
	(1, '0-1', '0 1:0:0'), (2, '0-6', '0 5:0:0'), (3, '1-0', '1 0:0:0'),
	(4, '1-3', '1 3:0:0'), (5, '3-0', '3 0:0:0');
SELECT id, ym, count(*) OVER (ORDER BY ym RANGE BETWEEN INTERVAL '0-6' YEAR TO MONTH PRECEDING
	AND INTERVAL '0-3' YEAR TO MONTH FOLLOWING) c FROM TEST_IV_WIN ORDER BY id;
SELECT id, ym, count(*) OVER (ORDER BY ym DESC RANGE BETWEEN INTERVAL '1-0' YEAR TO MONTH PRECEDING
	AND CURRENT ROW) c FROM TEST_IV_WIN ORDER BY id;
SELECT id, ds, count(*) OVER (ORDER BY ds RANGE BETWEEN INTERVAL '0 12:00:00' DAY TO SECOND PRECEDING
	AND INTERVAL '0 4:00:00' DAY TO SECOND FOLLOWING) c FROM TEST_IV_WIN ORDER BY id;
SELECT id, ds, count(*) OVER (ORDER BY ds DESC RANGE BETWEEN CURRENT ROW
	AND INTERVAL '1 0:0:0' DAY TO SECOND FOLLOWING) c FROM TEST_IV_WIN ORDER BY id;
SELECT count(*) OVER (ORDER BY ym RANGE BETWEEN INTERVAL '-1-0' YEAR TO MONTH PRECEDING
	AND CURRENT ROW) FROM TEST_IV_WIN;
SELECT count(*) OVER (ORDER BY ds RANGE BETWEEN INTERVAL '-1' DAY PRECEDING
	AND CURRENT ROW) FROM TEST_IV_WIN;

--
-- Hash partitioning (extended hash support functions)
--
CREATE TABLE TEST_IV_HASH (ym interval year to month, ds interval day to second)
	PARTITION BY HASH (ym, ds);
CREATE TABLE TEST_IV_HASH_0 PARTITION OF TEST_IV_HASH FOR VALUES WITH (MODULUS 2, REMAINDER 0);
CREATE TABLE TEST_IV_HASH_1 PARTITION OF TEST_IV_HASH FOR VALUES WITH (MODULUS 2, REMAINDER 1);
INSERT INTO TEST_IV_HASH SELECT CAST(i || '-0' AS interval year to month),
	CAST(i || ' 0:0:0' AS interval day to second) FROM generate_series(1, 20) i;
SELECT (SELECT count(*) FROM TEST_IV_HASH_0) + (SELECT count(*) FROM TEST_IV_HASH_1) AS total,
	(SELECT count(*) FROM TEST_IV_HASH_0) > 0 AND (SELECT count(*) FROM TEST_IV_HASH_1) > 0 AS both_used
	FROM dual;
SELECT count(*) FROM TEST_IV_HASH WHERE ym = INTERVAL '7' YEAR AND ds = INTERVAL '7' DAY;
-- the row is routed to the same partition every time
SELECT count(*) FROM (SELECT tableoid FROM TEST_IV_HASH WHERE ym = INTERVAL '7' YEAR
	UNION SELECT tableoid FROM TEST_IV_HASH WHERE ds = INTERVAL '7' DAY) s;

--
-- Binary COPY round trip, also into columns with a smaller fractional
-- second precision
--
\getenv abs_builddir PG_ABS_BUILDDIR
\set iv_bin_file :abs_builddir '/results/ora_interval_types.data'
COPY TEST_IV_PREC TO :'iv_bin_file' WITH (FORMAT binary);
CREATE TABLE TEST_IV_PREC2 (LIKE TEST_IV_PREC);
COPY TEST_IV_PREC2 FROM :'iv_bin_file' WITH (FORMAT binary);
SELECT * FROM TEST_IV_PREC2;
SELECT count(*) FROM TEST_IV_PREC2 a JOIN TEST_IV_PREC b
	ON a.ym2 = b.ym2 AND a.ym3 = b.ym3 AND a.ds2 = b.ds2 AND a.ds_9_9 = b.ds_9_9;
CREATE TABLE TEST_IV_BIN3 (ym2 interval year(3) to month, ym3 interval year(3) to month,
	ym0 interval year(1) to month, ds2 interval day(2) to second(1),
	ds_2_4 interval day(2) to second(2), ds_9_9 interval day(9) to second(3),
	ds_1_0 interval day(2) to second(0));
COPY TEST_IV_BIN3 FROM :'iv_bin_file' WITH (FORMAT binary);
SELECT * FROM TEST_IV_BIN3;
-- leading precision is checked on binary input as well
CREATE TABLE TEST_IV_BIN4 (ym2 interval year(1) to month, ym3 interval year(3) to month,
	ym0 interval year(0) to month, ds2 interval day(2) to second,
	ds_2_4 interval day(2) to second(4), ds_9_9 interval day(9) to second(9),
	ds_1_0 interval day(1) to second(0));
COPY TEST_IV_BIN4 FROM :'iv_bin_file' WITH (FORMAT binary);

DROP TABLE TEST_IV_PREC;
DROP TABLE TEST_IV_PREC2;
DROP TABLE TEST_IV_BIN3;
DROP TABLE TEST_IV_BIN4;
DROP TABLE TEST_IV_WIN;
DROP TABLE TEST_IV_HASH;
