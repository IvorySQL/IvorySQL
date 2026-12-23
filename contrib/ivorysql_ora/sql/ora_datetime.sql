--
-- ORADATE
--

--build tables and test 'nls_date_format' parameter, don't do the validity check.
CREATE TABLE TEST_DATE(a date);

SET NLS_DATE_FORMAT='YYYY-MM-DD';

INSERT INTO TEST_DATE VALUES('1990-1-19');

INSERT INTO TEST_DATE VALUES('1990-1-19 11:11:11');		-- hour/minute/second is zero 

SELECT * FROM TEST_DATE;


DELETE FROM TEST_DATE;

set nls_date_format='YYYY-MM-DD HH24:MI:SS';

INSERT INTO TEST_DATE VALUES('1990-2-19');				-- hour/minute/second is zero 	

INSERT INTO TEST_DATE VALUES('1990-2-19 11:11:11');

SELECT * FROM TEST_DATE;


-- check for leap year
INSERT INTO TEST_DATE VALUES('1989-2-30');

INSERT INTO TEST_DATE VALUES('1989-2-29');

INSERT INTO TEST_DATE VALUES('1989-2-28');

INSERT INTO TEST_DATE VALUES('2000-2-30');

INSERT INTO TEST_DATE VALUES('2000-2-29');

INSERT INTO TEST_DATE VALUES('2000-2-28');


-- The ANSI date literal contains no time portion, and must be specified in the format 'YYYY-MM-DD'
SELECT DATE'1990-1-1';

SELECT DATE'1990-1-1 11:11:11';			-- hour/minute/second is zero 


-- Comparison operator
DELETE FROM TEST_DATE;

set nls_date_format='YYYY-MM-DD HH24:MI:SS';

INSERT INTO TEST_DATE VALUES('2016-11-24');

INSERT INTO TEST_DATE VALUES('2016-11-24 11:00:00');

INSERT INTO TEST_DATE VALUES('2016-11-24 11:11:11');

INSERT INTO TEST_DATE VALUES('2016-11-25');

INSERT INTO TEST_DATE VALUES('2016-11-25 11:00:00');

INSERT INTO TEST_DATE VALUES('2016-11-25 11:11:11');


-- date/date
SELECT * FROM TEST_DATE WHERE A = '2016-11-24';

SELECT * FROM TEST_DATE WHERE A <> '2016-11-24';

SELECT * FROM TEST_DATE WHERE A > '2016-11-24';

SELECT * FROM TEST_DATE WHERE A >= '2016-11-24';

SELECT * FROM TEST_DATE WHERE A < '2016-11-24';

SELECT * FROM TEST_DATE WHERE A <= '2016-11-24';


-- date/timestamp
SELECT * FROM TEST_DATE WHERE A = TIMESTAMP'2016-11-24 00:00:00';

SELECT * FROM TEST_DATE WHERE A <> TIMESTAMP'2016-11-24 00:00:00';

SELECT * FROM TEST_DATE WHERE A > TIMESTAMP'2016-11-24 00:00:00';

SELECT * FROM TEST_DATE WHERE A >= TIMESTAMP'2016-11-24 00:00:00';

SELECT * FROM TEST_DATE WHERE A < TIMESTAMP'2016-11-24 00:00:00';

SELECT * FROM TEST_DATE WHERE A <= TIMESTAMP'2016-11-24 00:00:00';


-- date/timestamp with time zone
SELECT * FROM TEST_DATE WHERE A = TIMESTAMP'2016-11-24 00:00:00 +04:00';

SELECT * FROM TEST_DATE WHERE A <> TIMESTAMP'2016-11-24 00:00:00 +04:00';

SELECT * FROM TEST_DATE WHERE A > TIMESTAMP'2016-11-24 00:00:00 +04:00';

SELECT * FROM TEST_DATE WHERE A >= TIMESTAMP'2016-11-24 00:00:00 +04:00';

SELECT * FROM TEST_DATE WHERE A < TIMESTAMP'2016-11-24 00:00:00 +04:00';

SELECT * FROM TEST_DATE WHERE A <= TIMESTAMP'2016-11-24 00:00:00 +04:00';


-- date/timestamp with local time zone
SELECT * FROM TEST_DATE WHERE A = TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;

SELECT * FROM TEST_DATE WHERE A <> TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;

SELECT * FROM TEST_DATE WHERE A > TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;

SELECT * FROM TEST_DATE WHERE A >= TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;

SELECT * FROM TEST_DATE WHERE A < TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;

SELECT * FROM TEST_DATE WHERE A <= TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;


-- AGGREGATE
SELECT MAX(a) FROM TEST_DATE;

SELECT MIN(a) FROM TEST_DATE;


-- index 
CREATE INDEX TEST_DATE_BTREE ON TEST_DATE (A);

CREATE INDEX TEST_DATE_HASH ON TEST_DATE USING HASH (A);

CREATE INDEX TEST_DATE_BRIN ON TEST_DATE USING BRIN (A);


--
-- ORATIMESTAMP
--

-- The default precision of fractional second is 6.
-- Build tables and test 'NLS_TIMESTAMP_FORMAT' parameter, don't do the validity check.
CREATE TABLE TEST_TIMESTAMP(a TIMESTAMP);

SET NLS_TIMESTAMP_FORMAT='YYYY-MM-DD HH24:MI:SS.FF9';

-- effective number of fractional seconds is 6, the part of excess is 0
INSERT INTO TEST_TIMESTAMP VALUES('1990-1-19 11:11:11.123456789');

INSERT INTO TEST_TIMESTAMP VALUES('1990-2-19');		-- hour、minute、second、fractional second is zero.

INSERT INTO TEST_TIMESTAMP VALUES('1990-2-19 11:11:11');

SELECT * FROM TEST_TIMESTAMP;


-- check for leap year
INSERT INTO TEST_TIMESTAMP VALUES('1989-2-30');

INSERT INTO TEST_TIMESTAMP VALUES('1989-2-29');

INSERT INTO TEST_TIMESTAMP VALUES('1989-2-28');

INSERT INTO TEST_TIMESTAMP VALUES('2000-2-30');

INSERT INTO TEST_TIMESTAMP VALUES('2000-2-29');

INSERT INTO TEST_TIMESTAMP VALUES('2000-2-28');


-- TIMESTAMP literal
SELECT TIMESTAMP'1990-1-1';		-- ERROR 

SELECT TIMESTAMP'1990-1-1 11:11:11';


-- Comparison operator
DELETE FROM TEST_TIMESTAMP;

SET NLS_TIMESTAMP_FORMAT='YYYY-MM-DD HH24:MI:SS.FF9';

INSERT INTO TEST_TIMESTAMP VALUES('2016-11-24 11:00:00');

INSERT INTO TEST_TIMESTAMP VALUES('2016-11-24 11:00:00.123456789');

INSERT INTO TEST_TIMESTAMP VALUES('2016-11-24 11:11:11');

INSERT INTO TEST_TIMESTAMP VALUES('2016-11-25 11:00:00');

INSERT INTO TEST_TIMESTAMP VALUES('2016-11-25 11:00:00.123456789');

INSERT INTO TEST_TIMESTAMP VALUES('2016-11-25 11:11:11');


-- timestamp/timestamp
SELECT * FROM TEST_TIMESTAMP WHERE A = '2016-11-24 11:00:00.123456789';

SELECT * FROM TEST_TIMESTAMP WHERE A <> '2016-11-24 11:00:00.123456789';

SELECT * FROM TEST_TIMESTAMP WHERE A > '2016-11-24 11:00:00.123456789';

SELECT * FROM TEST_TIMESTAMP WHERE A >= '2016-11-24 11:00:00.123456789';

SELECT * FROM TEST_TIMESTAMP WHERE A < '2016-11-24 11:00:00.123456789';

SELECT * FROM TEST_TIMESTAMP WHERE A <= '2016-11-24 11:00:00.123456789';


-- timestamp/date
SELECT * FROM TEST_TIMESTAMP WHERE A = DATE'2016-11-24';

SELECT * FROM TEST_TIMESTAMP WHERE A <> DATE'2016-11-24';

SELECT * FROM TEST_TIMESTAMP WHERE A > DATE'2016-11-24';

SELECT * FROM TEST_TIMESTAMP WHERE A >= DATE'2016-11-24';

SELECT * FROM TEST_TIMESTAMP WHERE A < DATE'2016-11-24';

SELECT * FROM TEST_TIMESTAMP WHERE A <= DATE'2016-11-24';


-- timestamp/timestamp with time zone
SELECT * FROM TEST_TIMESTAMP WHERE A = TIMESTAMP'2016-11-24 00:00:00 +04:00';

SELECT * FROM TEST_TIMESTAMP WHERE A <> TIMESTAMP'2016-11-24 00:00:00 +04:00';

SELECT * FROM TEST_TIMESTAMP WHERE A > TIMESTAMP'2016-11-24 00:00:00 +04:00';

SELECT * FROM TEST_TIMESTAMP WHERE A >= TIMESTAMP'2016-11-24 00:00:00 +04:00';

SELECT * FROM TEST_TIMESTAMP WHERE A < TIMESTAMP'2016-11-24 00:00:00 +04:00';

SELECT * FROM TEST_TIMESTAMP WHERE A <= TIMESTAMP'2016-11-24 00:00:00 +04:00';


-- timestamp/timestamp with local time zone
SELECT * FROM TEST_TIMESTAMP WHERE A = TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;

SELECT * FROM TEST_TIMESTAMP WHERE A <> TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;

SELECT * FROM TEST_TIMESTAMP WHERE A > TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;

SELECT * FROM TEST_TIMESTAMP WHERE A >= TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;

SELECT * FROM TEST_TIMESTAMP WHERE A < TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;

SELECT * FROM TEST_TIMESTAMP WHERE A <= TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;


--
-- AGGREGATE
--
SELECT MAX(a) FROM TEST_TIMESTAMP;

SELECT MIN(a) FROM TEST_TIMESTAMP;


--
-- index 
--
CREATE INDEX TEST_TIMESTAMP_BTREE ON TEST_TIMESTAMP (A);

CREATE INDEX TEST_TIMESTAMP_HASH ON TEST_TIMESTAMP USING HASH (A);

CREATE INDEX TEST_TIMESTAMP_BRIN ON TEST_TIMESTAMP USING BRIN (A);


--
-- ORATIMESTAMPTZ
--

-- The default precision of fractional second is 6.
-- Build tables and test 'NLS_TIMESTAMP_TZ_FORMAT' parameter, don't do the validity check.
CREATE TABLE TEST_TIMESTAMPTZ(a TIMESTAMP WITH TIME ZONE);

SET NLS_TIMESTAMP_TZ_FORMAT='YYYY-MM-DD HH24:MI:SS.FF9';


-- effective number of fractional seconds is 6, the part of excess is 0
INSERT INTO TEST_TIMESTAMPTZ VALUES('1990-1-19 11:11:11.123456789');

INSERT INTO TEST_TIMESTAMPTZ VALUES('1990-2-19');		-- hour、minute、second、fractional second is zero.

INSERT INTO TEST_TIMESTAMPTZ VALUES('1990-2-19 11:11:11');

SELECT * FROM TEST_TIMESTAMPTZ;


-- check for leap year
INSERT INTO TEST_TIMESTAMPTZ VALUES('1989-2-30');	--ERROR

INSERT INTO TEST_TIMESTAMPTZ VALUES('1989-2-29');	--ERROR

INSERT INTO TEST_TIMESTAMPTZ VALUES('1989-2-28');

INSERT INTO TEST_TIMESTAMPTZ VALUES('2000-2-30');	--ERROR

INSERT INTO TEST_TIMESTAMPTZ VALUES('2000-2-29');

INSERT INTO TEST_TIMESTAMPTZ VALUES('2000-2-28');


-- TIMESTAMPTZ literal 
SELECT TIMESTAMP'1990-1-1 11:11:11 +04:30';


-- Comparison operator
DELETE FROM TEST_TIMESTAMPTZ;

SET NLS_TIMESTAMP_TZ_FORMAT='YYYY-MM-DD HH24:MI:SS.FF9';

INSERT INTO TEST_TIMESTAMPTZ VALUES('2016-11-24 11:00:00');

INSERT INTO TEST_TIMESTAMPTZ VALUES('2016-11-24 11:00:00.123456789');

INSERT INTO TEST_TIMESTAMPTZ VALUES('2016-11-24 11:11:11');

INSERT INTO TEST_TIMESTAMPTZ VALUES('2016-11-25 11:00:00');

INSERT INTO TEST_TIMESTAMPTZ VALUES('2016-11-25 11:00:00.123456789');

INSERT INTO TEST_TIMESTAMPTZ VALUES('2016-11-25 11:11:11');


-- timestamptz/timestamptz
SELECT * FROM TEST_TIMESTAMPTZ WHERE A = '2016-11-24 11:00:00.123456789';

SELECT * FROM TEST_TIMESTAMPTZ WHERE A <> '2016-11-24 11:00:00.123456789';

SELECT * FROM TEST_TIMESTAMPTZ WHERE A > '2016-11-24 11:00:00.123456789';

SELECT * FROM TEST_TIMESTAMPTZ WHERE A >= '2016-11-24 11:00:00.123456789';

SELECT * FROM TEST_TIMESTAMPTZ WHERE A < '2016-11-24 11:00:00.123456789';

SELECT * FROM TEST_TIMESTAMPTZ WHERE A <= '2016-11-24 11:00:00.123456789';


-- timestamptz/date
SELECT * FROM TEST_TIMESTAMPTZ WHERE A = DATE'2016-11-24';

SELECT * FROM TEST_TIMESTAMPTZ WHERE A <> DATE'2016-11-24';

SELECT * FROM TEST_TIMESTAMPTZ WHERE A > DATE'2016-11-24';

SELECT * FROM TEST_TIMESTAMPTZ WHERE A >= DATE'2016-11-24';

SELECT * FROM TEST_TIMESTAMPTZ WHERE A < DATE'2016-11-24';

SELECT * FROM TEST_TIMESTAMPTZ WHERE A <= DATE'2016-11-24';


-- timestamptz/timestamp
SELECT * FROM TEST_TIMESTAMPTZ WHERE A = TIMESTAMP'2016-11-24 00:00:00';

SELECT * FROM TEST_TIMESTAMPTZ WHERE A <> TIMESTAMP'2016-11-24 00:00:00';

SELECT * FROM TEST_TIMESTAMPTZ WHERE A > TIMESTAMP'2016-11-24 00:00:00';

SELECT * FROM TEST_TIMESTAMPTZ WHERE A >= TIMESTAMP'2016-11-24 00:00:00';

SELECT * FROM TEST_TIMESTAMPTZ WHERE A < TIMESTAMP'2016-11-24 00:00:00';

SELECT * FROM TEST_TIMESTAMPTZ WHERE A <= TIMESTAMP'2016-11-24 00:00:00';


-- timestamptz/timestamp with local time zone
SELECT * FROM TEST_TIMESTAMPTZ WHERE A = TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;

SELECT * FROM TEST_TIMESTAMPTZ WHERE A <> TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;

SELECT * FROM TEST_TIMESTAMPTZ WHERE A > TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;

SELECT * FROM TEST_TIMESTAMPTZ WHERE A >= TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;

SELECT * FROM TEST_TIMESTAMPTZ WHERE A < TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;

SELECT * FROM TEST_TIMESTAMPTZ WHERE A <= TIMESTAMP'2016-11-24 00:00:00'::TIMESTAMP WITH LOCAL TIME ZONE;


--
-- AGGREGATE
--
SELECT MAX(a) FROM TEST_TIMESTAMPTZ;

SELECT MIN(a) FROM TEST_TIMESTAMPTZ;


--
-- index 
--
CREATE INDEX TEST_TIMESTAMPTZ_BTREE ON TEST_TIMESTAMPTZ (A);

CREATE INDEX TEST_TIMESTAMPTZ_HASH ON TEST_TIMESTAMPTZ USING HASH (A);

CREATE INDEX TEST_TIMESTAMPTZ_BRIN ON TEST_TIMESTAMPTZ USING BRIN (A);


-- drop table
DROP TABLE TEST_DATE;

DROP TABLE TEST_TIMESTAMP;

DROP TABLE TEST_TIMESTAMPTZ;

--
-- Datetime/Interval Arithmetic
--

-- set datetime style
SET NLS_DATE_FORMAT = 'YYYY-MM-DD HH24:MI:SS';
SET NLS_TIMESTAMP_FORMAT = 'YYYY-MM-DD HH24:MI:SS.FF9';
SET NLS_TIMESTAMP_TZ_FORMAT = 'YYYY-MM-DD HH24:MI:SS.FF9';	-- now, can not support specify time zone format!

-- oradate - oradate
SELECT date'2016-11-26' - date'2015-10-26';

-- oradate - oratimestamp
SELECT date'2016-11-26' - timestamp'2015-10-26 11:11:11';

-- oradate - oratimestamptz
SELECT date'2016-11-26' - timestamp'2015-10-26 11:11:11 +06:00';

-- oradate - oratimestampltz
SELECT date'2016-11-26' - timestamp '2015-10-26 11:11:11'::timestamp with local time zone;

-- oradate - interval year to month
SELECT date'2016-11-26' - interval'10-11' year to month;

-- oradate - interval day to second 
SELECT date'2016-11-26' - interval'365 11:11:11' day(3) to second;

-- oradate - number
SELECT date'2016-11-26' - 11.11;


-- oradate + interval year to month
SELECT date'2016-11-26' + interval'10-11' year to month;

-- oradate + interval day to second 
SELECT date'2016-11-26' + interval'365 11:11:11' day(3) to second;

-- oradate + number
SELECT date'2016-11-26' + 11.11;


-- oratimestamp - oratimestamp
SELECT timestamp'2016-11-26 23:30:59.123456' - timestamp'2015-9-20 13:45:45.111111';

-- oratimestamp - oradate
SELECT timestamp'2016-11-26 23:30:59.123456' - date'2015-9-20';

-- oratimestamp - oratimestamptz
SELECT timestamp'2016-11-26 23:30:59.123456' - timestamp'2015-9-20 13:45:45.111111 +04:30';

-- oratimestamp - oratimestampltz
SELECT timestamp'2016-11-26 23:30:59.123456' - timestamp '2015-9-20 13:45:45.111111'::timestamp with local time zone;

-- oratimestamp - interval year to month
SELECT timestamp'2016-11-26 23:30:59.123456' - interval'10-11' year to month;

-- oratimestamp - interval day to second 
SELECT timestamp'2016-11-26 23:30:59.123456' - interval'365 11:11:11' day(3) to second;

-- oratimestamp - number
SELECT timestamp'2016-11-26 23:30:59.123456' - 11.11;


-- oratimestamp + interval year to month
SELECT timestamp'2016-11-26 23:30:59.123456' + interval'10-11' year to month;

-- oratimestamp + interval day to second 
SELECT timestamp'2016-11-26 23:30:59.123456' + interval'365 11:11:11' day(3) to second;

-- oratimestamp + number
SELECT timestamp'2016-11-26 23:30:59.123456' + 11.11;


-- oratimestamptz - oratimestamptz
SELECT timestamp'2016-11-26 23:30:59.123456 +06:30' - timestamp'2015-9-20 13:45:45.111111 +04:30';

-- oratimestamptz - oradate
SELECT timestamp'2016-11-26 23:30:59.123456 +06:30' - date'2015-9-20';

-- oratimestamptz - oratimestamp
SELECT timestamp'2016-11-26 23:30:59.123456 +06:30' - timestamp'2015-9-20 13:45:45.111111';

-- oratimestamptz - oratimestampltz
SELECT timestamp'2016-11-26 23:30:59.123456 +06:30' - timestamp '2015-9-20 13:45:45.111111'::timestamp with local time zone;

-- oratimestamptz - interval year to month
SELECT timestamp'2016-11-26 23:30:59.123456 +06:30' - interval'10-11' year to month;

-- oratimestamptz - interval day to second 
SELECT timestamp'2016-11-26 23:30:59.123456 +06:30' - interval'365 11:11:11' day(3) to second;

-- oratimestamptz - number
SELECT timestamp'2016-11-26 23:30:59.123456 +06:30' - 11.11;


-- oratimestamptz + interval year to month
SELECT timestamp'2016-11-26 23:30:59.123456 +06:30' + interval'10-11' year to month;

-- oratimestamptz + interval day to second 
SELECT timestamp'2016-11-26 23:30:59.123456 +06:30' + interval'365 11:11:11' day(3) to second;

-- oratimestamptz + number
SELECT timestamp'2016-11-26 23:30:59.123456 +06:30' + 11.11;


-- oratimestampltz - oratimestampltz
SELECT timestamp '2016-10-20 13:45:45.123456'::timestamp with local time zone - timestamp '2015-9-20 13:45:45.111111'::timestamp with local time zone;

-- oratimestampltz - oradate
SELECT timestamp '2016-12-12 14:41:11.123456000'::timestamp with local time zone - date'2016-11-26';

-- oratimestampltz - oratimestamp
SELECT timestamp '2016-12-12 14:41:11.123456000'::timestamp with local time zone - timestamp'2016-11-26 00:00:00';

-- oratimestampltz - oratimestamptz
SELECT timestamp '2016-10-20 13:45:45.123456'::timestamp with local time zone - timestamp'2015-9-20 13:45:45.111111 +06:30';

-- oratimestampltz - interval year to month
SELECT timestamp '2016-11-26 23:30:59.123456'::timestamp with local time zone - interval'10-11' year to month;

-- oratimestampltz - interval day to second 
SELECT timestamp '2016-11-26 23:30:59.123456'::timestamp with local time zone - interval'365 11:11:11' day(3) to second;

-- oratimestampltz - number
SELECT timestamp '2016-11-26 23:30:59.123456'::timestamp with local time zone - 11.11;


-- oratimestampltz + interval year to month
SELECT timestamp '2016-12-12 14:41:11.123456'::timestamp with local time zone + interval'10-11' year to month;

-- oratimestampltz + interval day to second 
SELECT timestamp '2016-12-12 14:41:11.123456'::timestamp with local time zone + interval'365 11:11:11' day(3) to second;

-- oratimestampltz + number
SELECT timestamp '2016-12-12 14:41:11.123456'::timestamp with local time zone + 11.11;


-- interval year to month + oradate
SELECT interval'10-11' year to month + date'2016-11-26';

-- interval day to second + oradate
SELECT interval'365 11:11:11' day(3) to second + date'2016-11-26';

-- interval year to month + oratimestamp
SELECT interval'10-11' year to month + timestamp'2016-11-26 11:11:11.123456';

-- interval day to second + oratimestamp
SELECT interval'365 11:11:11' day(3) to second + timestamp'2016-11-26 11:11:11.123456';

-- interval year to month + oratimestamptz
SELECT interval'10-11' year to month + timestamp'2016-11-26 11:11:11.123456 +06:30';

-- interval day to second + oratimestamptz
SELECT interval'365 11:11:11' day(3) to second + timestamp'2016-11-26 11:11:11.123456 +06:30';

-- interval year to month + oratimestampltz
SELECT interval'10-11' year to month + timestamp '2016-12-12 14:41:11.123456'::timestamp with local time zone;

-- interval day to second + oratimestampltz
SELECT interval'365 11:11:11' day(3) to second + timestamp '2016-12-12 14:41:11.123456'::timestamp with local time zone;

-- interval year to month * number
SELECT interval'10-11' year to month * 12.34;

-- interval year to month * huge number (overflow)
SELECT interval'10-11' year to month * 100000000000000000000;

-- interval year to month * NaN number (overflow)
SELECT interval'10-11' year to month * 'NaN'::number;

-- interval day to second * number
SELECT interval'365 11:11:11' day(3) to second * 12.34;

-- interval day to second * huge number (overflow)
SELECT interval'365 11:11:11' day(3) to second * 100000000000000000000;

-- interval day to second * NaN number (overflow)
SELECT interval'365 11:11:11' day(3) to second * 'NaN'::number;

-- interval year to month / number
SELECT interval'10-11' year to month / 12.34;

-- interval year to month / tiny number (overflow)
SELECT interval'10-11' year to month / 0.00000000000000000001;

-- interval year to month / NaN number (overflow)
SELECT interval'10-11' year to month / 'NaN'::number;

-- interval day to second / number
SELECT interval'365 11:11:11' day(3) to second / 12.34;

-- interval day to second / tiny number (overflow)
SELECT interval'365 11:11:11' day(3) to second / 0.00000000000000000001;

-- interval day to second / NaN number (overflow)
SELECT interval'365 11:11:11' day(3) to second / 'NaN'::number;

-- number + oradate
SELECT 123.456 + date'2016-11-26';

-- number + oratimestamp
SELECT 123.456 + timestamp'2016-11-26 11:11:11.123456';

-- number + oratimestamptz
SELECT 123.456 + timestamp'2016-11-26 11:11:11.123456 +06:30';

-- number + oratimestampltz
SELECT 123.456 + timestamp '2016-11-26 11:11:11.123456'::timestamp with local time zone;

-- number * interval year to month 
SELECT 123.456 * interval'10-11' year to month;

-- number * interval day to second
SELECT 123.456 * interval'365 11:11:11' day(3) to second;

-- The operator "<=" supports a comparison between the "number" type and the "varchar2" type.
SET NLS_DATE_FORMAT = 'YYYY-MM-DD';
select 25::number <= to_char('1990-01-01'::oradate, 'yyyy');

--
-- TIMESTAMP WITH LOCAL TIME ZONE: comparisons, casts, aggregates and indexes
--
SET TIME ZONE 'Asia/Shanghai';
SET NLS_DATE_FORMAT = 'YYYY-MM-DD HH24:MI:SS';
SET NLS_TIMESTAMP_FORMAT = 'YYYY-MM-DD HH24:MI:SS.FF6';
SET NLS_TIMESTAMP_TZ_FORMAT = 'YYYY-MM-DD HH24:MI:SS.FF6 TZH:TZM';
CREATE TABLE TEST_LTZ (id int, d date, ts timestamp, tz timestamp with time zone, ltz timestamp with local time zone);
INSERT INTO TEST_LTZ VALUES
 (1, date'2024-03-10', timestamp'2024-03-10 08:00:00', timestamp'2024-03-10 08:00:00 +08:00', timestamp'2024-03-10 08:00:00'),
 (2, date'2024-03-10', timestamp'2024-03-10 08:00:00', timestamp'2024-03-10 08:00:00 +00:00', timestamp'2024-03-10 07:59:59'),
 (3, date'2024-03-10', timestamp'2024-03-10 08:00:00', timestamp'2024-03-10 08:00:00 -05:00', timestamp'2024-03-11 00:00:00'),
 (4, NULL, NULL, NULL, NULL);

-- oratimestampltz op oratimestampltz
SELECT a.id, b.id, a.ltz = b.ltz AS eq, a.ltz <> b.ltz AS ne, a.ltz < b.ltz AS lt,
       a.ltz <= b.ltz AS le, a.ltz > b.ltz AS gt, a.ltz >= b.ltz AS ge
FROM TEST_LTZ a, TEST_LTZ b WHERE a.id IN (1, 2) AND b.id IN (1, 2, 4) ORDER BY 1, 2;

-- oratimestampltz op oradate, both directions
SELECT id, ltz = d AS eq, ltz <> d AS ne, ltz < d AS lt, ltz <= d AS le, ltz > d AS gt, ltz >= d AS ge,
       d = ltz AS r_eq, d < ltz AS r_lt, d > ltz AS r_gt
FROM TEST_LTZ ORDER BY id;

-- oratimestampltz op oratimestamp, both directions
SELECT id, ltz = ts AS eq, ltz <> ts AS ne, ltz < ts AS lt, ltz <= ts AS le, ltz > ts AS gt, ltz >= ts AS ge,
       ts = ltz AS r_eq, ts < ltz AS r_lt, ts > ltz AS r_gt
FROM TEST_LTZ ORDER BY id;

-- oratimestampltz op oratimestamptz, both directions (compared as instants)
SELECT id, ltz = tz AS eq, ltz <> tz AS ne, ltz < tz AS lt, ltz <= tz AS le, ltz > tz AS gt, ltz >= tz AS ge,
       tz = ltz AS r_eq, tz < ltz AS r_lt, tz > ltz AS r_gt
FROM TEST_LTZ ORDER BY id;

-- casts to oradate and oratimestamp follow the session time zone
SELECT id, CAST(ltz AS date) AS to_date, CAST(ltz AS timestamp) AS to_ts FROM TEST_LTZ ORDER BY id;
SET TIME ZONE 'UTC';
SELECT id, ltz, CAST(ltz AS date) AS to_date, CAST(ltz AS timestamp) AS to_ts, ltz = ts AS eq_ts FROM TEST_LTZ ORDER BY id;
SET TIME ZONE 'Asia/Shanghai';

-- MIN/MAX, GREATEST/LEAST, ORDER BY, DISTINCT
SELECT MIN(ltz), MAX(ltz) FROM TEST_LTZ;
SELECT GREATEST(a.ltz, b.ltz), LEAST(a.ltz, b.ltz) FROM TEST_LTZ a, TEST_LTZ b WHERE a.id = 1 AND b.id = 3;
SELECT id FROM TEST_LTZ ORDER BY ltz DESC NULLS LAST, id;
SELECT DISTINCT ltz FROM (SELECT ltz FROM TEST_LTZ UNION ALL SELECT ltz FROM TEST_LTZ) s ORDER BY 1;

-- hash support: hash aggregate, hash join and hash index
SET enable_sort = off;
SELECT ltz, count(*) FROM (SELECT ltz FROM TEST_LTZ UNION ALL SELECT ltz FROM TEST_LTZ) s GROUP BY ltz ORDER BY 1;
RESET enable_sort;
SET enable_mergejoin = off;
SET enable_nestloop = off;
SELECT a.id, b.id FROM TEST_LTZ a JOIN TEST_LTZ b ON a.ltz = b.ltz ORDER BY 1, 2;
RESET enable_mergejoin;
RESET enable_nestloop;
CREATE INDEX test_ltz_hash ON TEST_LTZ USING hash (ltz);
CREATE INDEX test_ltz_btree ON TEST_LTZ (ltz);
SET enable_seqscan = off;
SELECT id FROM TEST_LTZ WHERE ltz = timestamp'2024-03-10 08:00:00' ORDER BY id;
SELECT id FROM TEST_LTZ WHERE ltz < timestamp'2024-03-10 08:00:00' ORDER BY id;
SELECT id FROM TEST_LTZ WHERE ltz >= date'2024-03-11' ORDER BY id;
RESET enable_seqscan;
DROP TABLE TEST_LTZ;
RESET TIME ZONE;

--
-- TIMESTAMP WITH LOCAL TIME ZONE: typmod, binary I/O, cross-type index scan, infinity
--
SET TIME ZONE 'Asia/Shanghai';
-- typmod input/output and length coercion
SELECT sys.oratimestampltztypmodout(3), sys.oratimestampltztypmodout(-1);
SELECT sys.oratimestampltztypmodin('{1,2}'::cstring[]);
SELECT CAST(timestamp'2024-03-10 08:00:00.123456' AS timestamp(10) with local time zone);
SELECT sys.oratimestampltz(CAST(timestamp'2024-03-10 08:00:00.123456' AS timestamp with local time zone), -1) AS no_typmod,
       sys.oratimestampltz(CAST(timestamp'2024-03-10 08:00:00.123456' AS timestamp with local time zone), 2) AS typmod_2;
-- binary send/recv round trip, applying the target column's precision
\getenv abs_builddir PG_ABS_BUILDDIR
\set ltz_bin_file :abs_builddir '/results/ora_datetime_ltz.data'
CREATE TABLE TEST_LTZ_BIN (id int, a timestamp with local time zone, b timestamp(2) with local time zone);
INSERT INTO TEST_LTZ_BIN VALUES (1, timestamp'2024-03-10 08:00:00.123456', timestamp'2024-03-10 08:00:00.12'), (2, NULL, NULL);
COPY TEST_LTZ_BIN TO :'ltz_bin_file' WITH (FORMAT binary);
CREATE TABLE TEST_LTZ_BIN2 (id int, a timestamp(3) with local time zone, b timestamp(2) with local time zone);
COPY TEST_LTZ_BIN2 FROM :'ltz_bin_file' WITH (FORMAT binary);
SELECT * FROM TEST_LTZ_BIN2 ORDER BY id;
SET TIME ZONE 'UTC';
SELECT * FROM TEST_LTZ_BIN2 ORDER BY id;
SET TIME ZONE 'Asia/Shanghai';
SELECT a.b = b.b AS same_instant, length(sys.oratimestampltz_send(a.a)) AS send_len
FROM TEST_LTZ_BIN a JOIN TEST_LTZ_BIN2 b USING (id) ORDER BY id;
DROP TABLE TEST_LTZ_BIN;
DROP TABLE TEST_LTZ_BIN2;
-- btree index scan with a TIMESTAMP WITH TIME ZONE key
CREATE TABLE TEST_LTZ_IDX (ltz timestamp with local time zone);
INSERT INTO TEST_LTZ_IDX SELECT timestamp'2024-03-10 00:00:00' + numtodsinterval(g, 'HOUR') FROM generate_series(0, 47) g;
CREATE INDEX test_ltz_idx_btree ON TEST_LTZ_IDX (ltz);
SET enable_seqscan = off;
SET enable_bitmapscan = off;
SELECT count(*) FROM TEST_LTZ_IDX WHERE ltz >= CAST(timestamp'2024-03-11 00:00:00 +08:00' AS timestamp with time zone);
SELECT count(*) FROM TEST_LTZ_IDX WHERE ltz < CAST(timestamp'2024-03-10 06:00:00 +00:00' AS timestamp with time zone);
RESET enable_seqscan;
RESET enable_bitmapscan;
SELECT sys.oratimestampltz_cmp_oratimestamptz(CAST(timestamp'2024-03-10 08:00:00' AS timestamp with local time zone),
                                              timestamp'2024-03-10 08:00:00 +08:00') AS cmp_eq;
DROP TABLE TEST_LTZ_IDX;
-- infinity is accepted when NLS_TIMESTAMP_FORMAT is 'pg'
SET NLS_TIMESTAMP_FORMAT = 'pg';
CREATE TABLE TEST_LTZ_INF (id int, ltz timestamp with local time zone);
INSERT INTO TEST_LTZ_INF VALUES (1, 'infinity'), (2, '-infinity'), (3, '2024-03-10 08:00:00');
SELECT id, ltz = 'infinity'::timestamp AS eq_inf, ltz > date'9999-12-31' AS after_max_date,
       CAST(ltz AS timestamp) AS to_ts, CAST(ltz AS date) > date'2024-01-01' AS date_after
FROM TEST_LTZ_INF ORDER BY id;
DROP TABLE TEST_LTZ_INF;
SET NLS_TIMESTAMP_FORMAT = 'YYYY-MM-DD HH24:MI:SS.FF6';
RESET TIME ZONE;
