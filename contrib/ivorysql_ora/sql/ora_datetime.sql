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
-- Datetime arithmetic with character / string literal operands
-- (Oracle implicitly converts CHAR/VARCHAR2/string literals to NUMBER)
--
SET NLS_DATE_FORMAT = 'YYYY-MM-DD HH24:MI:SS';
SET timezone = 'UTC';

-- DATE +/- string literal
SELECT date'2024-01-01' + '5' AS add_lit,
       '5' + date'2024-01-01' AS lit_add,
       date'2024-01-01' - '5' AS sub_lit;
SELECT date'2024-01-01' + '0.5' AS add_frac,
       date'2024-01-01' - '0.5' AS sub_frac;

-- DATE +/- VARCHAR2 and CHAR
SELECT date'2024-01-01' + CAST('5' AS VARCHAR2(10)) AS add_vc2,
       CAST('5' AS VARCHAR2(10)) + date'2024-01-01' AS vc2_add,
       date'2024-01-01' - CAST('5' AS VARCHAR2(10)) AS sub_vc2;
SELECT date'2024-01-01' + CAST('5' AS CHAR(10)) AS add_ch,
       CAST('5' AS CHAR(10)) + date'2024-01-01' AS ch_add,
       date'2024-01-01' - CAST('5' AS CHAR(10)) AS sub_ch;

-- TIMESTAMP +/- string literal and VARCHAR2
SELECT timestamp'2024-01-01 00:00:00' + '5' AS ts_add_lit,
       '5' + timestamp'2024-01-01 00:00:00' AS lit_add_ts,
       timestamp'2024-01-01 00:00:00' - '5' AS ts_sub_lit;
SELECT timestamp'2024-01-01 00:00:00' + CAST('5' AS VARCHAR2(10)) AS ts_add_vc2,
       timestamp'2024-01-01 00:00:00' - CAST('5' AS VARCHAR2(10)) AS ts_sub_vc2;

-- TIMESTAMP WITH TIME ZONE +/- string literal and VARCHAR2
SELECT timestamp'2024-01-01 00:00:00 +00:00' + '5' AS tstz_add_lit,
       '5' + timestamp'2024-01-01 00:00:00 +00:00' AS lit_add_tstz,
       timestamp'2024-01-01 00:00:00 +00:00' - '5' AS tstz_sub_lit;
SELECT timestamp'2024-01-01 00:00:00 +00:00' + CAST('5' AS VARCHAR2(10)) AS tstz_add_vc2,
       timestamp'2024-01-01 00:00:00 +00:00' - CAST('5' AS VARCHAR2(10)) AS tstz_sub_vc2;

-- TIMESTAMP WITH LOCAL TIME ZONE +/- string literal and VARCHAR2
SELECT timestamp'2024-01-01 00:00:00'::timestamp with local time zone + '5' AS tsltz_add_lit,
       '5' + timestamp'2024-01-01 00:00:00'::timestamp with local time zone AS lit_add_tsltz,
       timestamp'2024-01-01 00:00:00'::timestamp with local time zone - '5' AS tsltz_sub_lit;
SELECT timestamp'2024-01-01 00:00:00'::timestamp with local time zone + CAST('5' AS VARCHAR2(10)) AS tsltz_add_vc2,
       timestamp'2024-01-01 00:00:00'::timestamp with local time zone - CAST('5' AS VARCHAR2(10)) AS tsltz_sub_vc2;

-- Non-numeric string operands raise a numeric conversion error
SELECT date'2024-01-01' + 'abc';
SELECT date'2024-01-01' - 'abc';
SELECT date'2024-01-01' - CAST('2023-12-31' AS VARCHAR2(20));

-- NULL arithmetic preserves DATE result type
SELECT date'2024-01-01' + NULL AS add_null,
       pg_typeof(date'2024-01-01' + NULL) AS add_null_type,
       pg_typeof(date'2024-01-01' - NULL) AS sub_null_type;

-- Non-arithmetic comparisons and concatenation remain unaffected
SELECT date'2024-01-01' = '2024-01-01 00:00:00' AS eq_lit,
       date'2024-01-01' || 'x' AS concat_lit;

-- Out-of-range day offsets raise an error instead of overflowing Timestamp
SELECT date'2024-01-01' - '100000000000000000000';
SELECT date'2024-01-01' + '100000000000000000000';
SELECT timestamp'2024-01-01 00:00:00' - '100000000000000000000';
SELECT timestamp'2024-01-01 00:00:00 +00:00' + '100000000000000000000';

-- Controls: PostgreSQL-typed operands with string literals in both orders
SELECT 1 + '5' AS pg_int_add_lit,
       pg_typeof(1 + '5') AS pg_int_add_lit_type,
       '5' + 1 AS lit_add_pg_int,
       pg_typeof('5' + 1) AS lit_add_pg_int_type;
SELECT pg_catalog.date '2024-01-01' - '5';

-- Controls: sys.oracharbyte equality with string literal in both orders
SELECT CAST('abc' AS CHAR(5 BYTE)) = 'abc' AS cb_eq_lit,
       'abc' = CAST('abc' AS CHAR(5 BYTE)) AS lit_eq_cb,
       CAST('10' AS CHAR(5 BYTE)) + '5' AS cb_add_lit,
       pg_typeof(CAST('10' AS CHAR(5 BYTE)) + '5') AS cb_add_lit_type;

-- Controls: custom comparison operator on domain over Oracle DATE still wins
CREATE DOMAIN oradate_dom AS sys.oradate;
CREATE FUNCTION oradate_dom_eq(oradate_dom, oradate_dom) RETURNS boolean
  LANGUAGE sql IMMUTABLE AS 'SELECT false';
/
CREATE OPERATOR = (LEFTARG = oradate_dom, RIGHTARG = oradate_dom, FUNCTION = oradate_dom_eq);
SELECT CAST(date'2024-01-01' AS oradate_dom) = '2024-01-01 00:00:00' AS dom_eq_lit,
       '2024-01-01 00:00:00' = CAST(date'2024-01-01' AS oradate_dom) AS lit_eq_dom;
DROP OPERATOR = (oradate_dom, oradate_dom);
DROP FUNCTION oradate_dom_eq(oradate_dom, oradate_dom);
DROP DOMAIN oradate_dom;

-- Controls: switching compatible_mode within a session does not reuse stale cached operator
SET ivorysql.compatible_mode = pg;
SELECT sys.oradate '2024-01-01 00:00:00' - '2023-12-31 00:00:00' AS pg_mode_diff;
SET ivorysql.compatible_mode = oracle;
SELECT date'2024-01-01' - '5' AS ora_mode_sub_days;
SET ivorysql.compatible_mode = pg;
SELECT sys.oradate '2024-01-01 00:00:00' - '2023-12-31 00:00:00' AS pg_mode_diff_again;
SET ivorysql.compatible_mode = oracle;

RESET timezone;
