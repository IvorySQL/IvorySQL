--
-- BINARY_FLOAT
--

set ivorysql.enable_emptystring_to_NULL = on;
set extra_float_digits = 0;

CREATE TABLE BINARY_FLOAT_TBL (f1 binary_float);

INSERT INTO BINARY_FLOAT_TBL(f1) VALUES ('    0.0');
INSERT INTO BINARY_FLOAT_TBL(f1) VALUES ('1004.30   ');
INSERT INTO BINARY_FLOAT_TBL(f1) VALUES ('     -34.84    ');
INSERT INTO BINARY_FLOAT_TBL(f1) VALUES ('1.2345678901234e+20');
INSERT INTO BINARY_FLOAT_TBL(f1) VALUES ('1.2345678901234e-20');

-- test for over and under flow
INSERT INTO BINARY_FLOAT_TBL(f1) VALUES ('10e70');
INSERT INTO BINARY_FLOAT_TBL(f1) VALUES ('-10e70');
INSERT INTO BINARY_FLOAT_TBL(f1) VALUES ('10e-70');
INSERT INTO BINARY_FLOAT_TBL(f1) VALUES ('-10e-70');

-- bad input
INSERT INTO BINARY_FLOAT_TBL(f1) VALUES ('');
INSERT INTO BINARY_FLOAT_TBL(f1) VALUES ('       ');
INSERT INTO BINARY_FLOAT_TBL(f1) VALUES ('xyz');
INSERT INTO BINARY_FLOAT_TBL(f1) VALUES ('5.0.0');
INSERT INTO BINARY_FLOAT_TBL(f1) VALUES ('5 . 0');
INSERT INTO BINARY_FLOAT_TBL(f1) VALUES ('5.   0');
INSERT INTO BINARY_FLOAT_TBL(f1) VALUES ('     - 3.0');
INSERT INTO BINARY_FLOAT_TBL(f1) VALUES ('123            5');

-- special inputs
SELECT 'NaN'::binary_float;
SELECT 'nan'::binary_float;
SELECT '   NAN  '::binary_float;
SELECT 'infinity'::binary_float;
SELECT '          -INFINiTY   '::binary_float;

-- bad special inputs
SELECT 'N A N'::binary_float;
SELECT 'NaN x'::binary_float;
SELECT ' INFINITY    x'::binary_float;

SELECT 'Infinity'::binary_float + 100.0;
SELECT 'Infinity'::binary_float / 'Infinity'::binary_float;
SELECT 'nan'::binary_float / 'nan'::binary_float;
SELECT 'nan'::number::binary_float;

SELECT '' AS five, * FROM BINARY_FLOAT_TBL;

SELECT '' AS four, f.* FROM BINARY_FLOAT_TBL f WHERE f.f1 <> '1004.3';

SELECT '' AS one, f.* FROM BINARY_FLOAT_TBL f WHERE f.f1 = '1004.3';

SELECT '' AS three, f.* FROM BINARY_FLOAT_TBL f WHERE '1004.3' > f.f1;

SELECT '' AS three, f.* FROM BINARY_FLOAT_TBL f WHERE  f.f1 < '1004.3';

SELECT '' AS four, f.* FROM BINARY_FLOAT_TBL f WHERE '1004.3' >= f.f1;

SELECT '' AS four, f.* FROM BINARY_FLOAT_TBL f WHERE  f.f1 <= '1004.3';

SELECT '' AS three, f.f1, f.f1 * '-10' AS x FROM BINARY_FLOAT_TBL f
   WHERE f.f1 > '0.0';

SELECT '' AS three, f.f1, f.f1 + '-10' AS x FROM BINARY_FLOAT_TBL f
   WHERE f.f1 > '0.0';

SELECT '' AS three, f.f1, f.f1 / '-10' AS x FROM BINARY_FLOAT_TBL f
   WHERE f.f1 > '0.0';

SELECT '' AS three, f.f1, f.f1 - '-10' AS x FROM BINARY_FLOAT_TBL f
   WHERE f.f1 > '0.0';

-- test divide by zero
SELECT '' AS bad, f.f1 / '0.0' from BINARY_FLOAT_TBL f;

SELECT '' AS five, * FROM BINARY_FLOAT_TBL;

-- test the unary abs operator
SELECT '' AS five, f.f1, @f.f1 AS abs_f1 FROM BINARY_FLOAT_TBL f;

UPDATE BINARY_FLOAT_TBL
   SET f1 = BINARY_FLOAT_TBL.f1 * '-1'
   WHERE BINARY_FLOAT_TBL.f1 > '0.0';

SELECT '' AS five, * FROM BINARY_FLOAT_TBL;

-- drop table
DROP TABLE BINARY_FLOAT_TBL;

--SIMPLE_FLOAT
CREATE TABLE SIMPLE_FLOAT_TBL (f1 binary_float);

INSERT INTO SIMPLE_FLOAT_TBL(f1) VALUES ('    0.0');
INSERT INTO SIMPLE_FLOAT_TBL(f1) VALUES ('1004.30   ');
INSERT INTO SIMPLE_FLOAT_TBL(f1) VALUES ('     -34.84    ');
INSERT INTO SIMPLE_FLOAT_TBL(f1) VALUES ('1.2345678901234e+20');
INSERT INTO SIMPLE_FLOAT_TBL(f1) VALUES ('1.2345678901234e-20');
SELECT * FROM SIMPLE_FLOAT_TBL;
DROP TABLE SIMPLE_FLOAT_TBL;

--SIMPLE_DOUBLE
CREATE TABLE SIMPLE_DOUBLE_TBL(f1 binary_double);

INSERT INTO SIMPLE_DOUBLE_TBL(f1) VALUES ('    0.0   ');
INSERT INTO SIMPLE_DOUBLE_TBL(f1) VALUES ('1004.30  ');
INSERT INTO SIMPLE_DOUBLE_TBL(f1) VALUES ('   -34.84');
INSERT INTO SIMPLE_DOUBLE_TBL(f1) VALUES ('1.2345678901234e+200');
INSERT INTO SIMPLE_DOUBLE_TBL(f1) VALUES ('1.2345678901234e-200');
SELECT * FROM SIMPLE_DOUBLE_TBL;
DROP TABLE SIMPLE_DOUBLE_TBL;

create table test_bf(a binary_float);
insert into test_bf values(3.40282E+38F);	-- ok
insert into test_bf values(-3.40282E+38F);	-- ok
insert into test_bf values(3.40282E+39F);	-- overflow
insert into test_bf values(-3.40282E+39F);	-- overflow
insert into test_bf values(3.40282E+39);	-- inf
insert into test_bf values(-3.40282E+39);	-- -inf
insert into test_bf values('3.40282E+39');	-- inf
insert into test_bf values('-3.40282E+39');-- -inf
select * from test_bf;

delete from test_bf;
insert into test_bf values(1.17549E-38F);	-- ok
insert into test_bf values(-1.17549E-38F);	-- ok
insert into test_bf values(1.17549E-39F);	-- ok
insert into test_bf values(-1.17549E-39F);	-- ok
insert into test_bf values(1.17549E-70F);	-- overflow
insert into test_bf values(-1.17549E-70F); -- overflow
insert into test_bf values(1.17549E-70);	-- 0
insert into test_bf values(-1.17549E-70);	-- 0
insert into test_bf values('1.17549E-70');	-- 0
insert into test_bf values('-1.17549E-70'); -- 0
select * from test_bf;
drop table test_bf;

create table float_point_conditions(a binary_float);
insert into float_point_conditions values(1.17549E-38F);
insert into float_point_conditions values(-1.17549E-38F);
insert into float_point_conditions values('inf');
insert into float_point_conditions values('+inf');
insert into float_point_conditions values('-inf');
insert into float_point_conditions values('+nan');
insert into float_point_conditions values('-nan');
select * from float_point_conditions where a is nan;
select * from float_point_conditions where a is not nan;
select * from float_point_conditions where a is infinite;
select * from float_point_conditions where a is not infinite;
drop table float_point_conditions;

create table binaryf_tb(binaryf_clo binary_float);
insert into binaryf_tb values (BINARY_FLOAT_NAN);
insert into binaryf_tb values (binary_float_nan);
insert into binaryf_tb values (Binary_Float_Nan);
insert into binaryf_tb values (BINARY_FLOAT_INFINITY);
insert into binaryf_tb values (binary_float_infinity);
insert into binaryf_tb values (Binary_Float_Infinity);
select * from binaryf_tb;
drop table binaryf_tb;
create table binaryf_tbtidb002145521(a binary_float, b binary_double);
insert into binaryf_tbtidb002145521 values(-3.40282e39, -3.40282e666);
insert into binaryf_tbtidb002145521 values(-3.40283e38, -3.40282e666);
select * from binaryf_tbtidb002145521;

-- Oracle-compatible TO_BINARY_FLOAT function
-- Single-argument form, text input
SELECT to_binary_float('0.0');
SELECT to_binary_float('1.23');
SELECT to_binary_float('   -34.84   ');
SELECT to_binary_float('1.2345678901234e+20');
SELECT to_binary_float('1.2345678901234e-20');

-- Two-argument form with a number format model
SELECT to_binary_float('1,234.5', '9,999.9');
SELECT to_binary_float('  1234.5', '9999.9');

-- Empty format model returns NULL instead of crashing
SELECT to_binary_float('123', '');

-- Oracle special values: NaN and Infinity
SELECT to_binary_float('NaN');
SELECT to_binary_float('nan');
SELECT to_binary_float('Infinity');
SELECT to_binary_float('inf');
SELECT to_binary_float('-Infinity');
SELECT to_binary_float('-inf');

-- Conversion overloads from other numeric types
SELECT to_binary_float(42::numeric);
SELECT to_binary_float(42::sys.binary_float);
SELECT to_binary_float(42::sys.binary_double);
--
-- IEEE 754 exception semantics
--
-- See ora_binary_double.sql. Expected values measured against Oracle
-- Database 21c Express Edition.
--

-- overflow and underflow
SELECT 3.4e38f * 10;
SELECT 1e-45f / 1e10;

-- Underflow of a negative value, and underflow via multiplication. The first
-- would be -0 under pure IEEE; Oracle keeps a single zero, so both are 0
-- (measured: dividing one by each result yields Inf, never -Inf).
SELECT (0f - 1e-45f) / 1e10;
SELECT 1e-20f * 1e-30f;

-- division by zero
SELECT 1f / 0f;
SELECT 0f / 0f;

-- Signed results. The sign of an operand has to survive into the exception
-- value: a rule that returned +Inf for these would still pass every case
-- above. Written as a subtraction from zero rather than as unary minus,
-- which resolves to float8 on these types and would take the expression out
-- of binary_float arithmetic altogether.
SELECT (0f - 3.4e38f) * 10;
SELECT (0f - 3.4e38f) - 3.4e38f;
SELECT (0f - 1f) / 0f;

-- ordinary arithmetic, and mixed precision promoting to binary_double
SELECT 1.5f + 2.5f;
SELECT 1f + 1d;

-- Mixed precision in both operand orders. BINARY_DOUBLE outranks BINARY_FLOAT,
-- so every combination yields binary_double; the operand order matters because
-- each direction is a separate operator.
SELECT pg_typeof(1f + 1d), pg_typeof(1d + 1f);
SELECT pg_typeof(1f - 1d), pg_typeof(1d - 1f);
SELECT pg_typeof(1f * 1d), pg_typeof(1d * 1f);
SELECT pg_typeof(1f / 1d), pg_typeof(1d / 1f);

-- The result must also keep binary_double range and precision, not merely be
-- labelled with the type. A binary_float result would overflow the first two,
-- and would round the third to exactly 1.
SELECT 3.4e38f * 10d;
SELECT 10d * 3.4e38f;
SELECT 1f + 1e-10d;

-- Oracle coerces negative zero to positive zero on text input.
-- Check the bits because displaying zero does not distinguish its sign.
SELECT pg_catalog.encode(sys.binary_float_send(CAST('-0' AS BINARY_FLOAT)), 'hex') = '00000000'
   AND pg_catalog.encode(sys.binary_float_send(CAST('-0.0' AS BINARY_FLOAT)), 'hex') = '00000000'
   AND pg_catalog.encode(sys.binary_float_send(CAST('-0e10' AS BINARY_FLOAT)), 'hex') = '00000000'
   AND pg_catalog.encode(sys.binary_float_send(CAST('  -0  ' AS BINARY_FLOAT)), 'hex') = '00000000'
   AND pg_catalog.encode(sys.binary_float_send(CAST('0' AS BINARY_FLOAT)), 'hex') = '00000000'
       AS "positive_zero";

-- The sign of an input zero must not change the sign of its reciprocal.
SELECT CAST(1 AS BINARY_FLOAT) / CAST('-0' AS BINARY_FLOAT)
       = CAST('Inf' AS BINARY_FLOAT) AS "positive_infinity";
SELECT CAST(1 AS BINARY_FLOAT) / to_binary_float('-0')
       = CAST('Inf' AS BINARY_FLOAT) AS "positive_infinity";

-- Preserve nonzero values and NULLs.
SELECT CAST(1 AS BINARY_FLOAT) / CAST('-2' AS BINARY_FLOAT)
       = CAST('-0.5' AS BINARY_FLOAT) AS "negative_value";
SELECT CAST(NULL AS BINARY_FLOAT) IS NULL
   AND to_binary_float(NULL::text) IS NULL AS "null_input";

-- Normalization must not accept trailing junk.
SELECT to_binary_float('-0junk');

-- PostgreSQL floating-point types retain IEEE negative zero.
SELECT pg_catalog.encode(pg_catalog.float4send(pg_catalog.float4in('-0')), 'hex')
       = '80000000' AS "pg_negative_zero";

-- Unary signs must preserve the Oracle type, including in mixed expressions.
\pset format unaligned
SELECT pg_typeof(+1f), pg_typeof(-1f), pg_typeof(+1d), pg_typeof(-1d);
SELECT pg_typeof(1f + (-1f)), pg_typeof((-1f) + 1d);
SELECT pg_catalog.encode(sys.binary_float_send(-0f), 'hex'),
       pg_catalog.encode(sys.binary_double_send(-0d), 'hex'),
       1f / (-0f), 1d / (-0d);
SELECT -2.5f = (0f - 2.5f), -(-2.5d) = 2.5d,
       +CAST('Inf' AS BINARY_FLOAT), -CAST('Inf' AS BINARY_DOUBLE),
       -CAST('NaN' AS BINARY_FLOAT), +CAST(NULL AS BINARY_DOUBLE) IS NULL;
-- Storing the result must not turn the columns into PostgreSQL float8.
CREATE TEMP TABLE unary_results AS
    SELECT +f AS pf, -f AS nf, +d AS pd, -d AS nd
    FROM (SELECT CAST(0 AS BINARY_FLOAT) AS f, CAST(0 AS BINARY_DOUBLE) AS d) s;
SELECT attname, atttypid::regtype FROM pg_catalog.pg_attribute
WHERE attrelid = 'unary_results'::regclass AND attnum > 0 ORDER BY attnum;
DROP TABLE unary_results;
SELECT pg_typeof(-CAST(1 AS pg_catalog.float4)), pg_typeof(+CAST(1 AS pg_catalog.float8)),
       pg_typeof(-CAST(1 AS NUMBER));
\pset format aligned
