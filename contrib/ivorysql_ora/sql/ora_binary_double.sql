--
-- BINARY_DOUBLE
--

set ivorysql.enable_emptystring_to_NULL = on;
set extra_float_digits = 0;

CREATE TABLE BINARY_DOUBLE_TBL(f1 binary_double);

INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('    0.0   ');
INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('1004.30  ');
INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('   -34.84');
INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('1.2345678901234e+200');
INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('1.2345678901234e-200');

-- test for underflow and overflow handling
SELECT '10e400'::binary_double;
SELECT '-10e400'::binary_double;
SELECT '10e-400'::binary_double;
SELECT '-10e-400'::binary_double;

-- bad input
INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('');
INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('     ');
INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('xyz');
INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('5.0.0');
INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('5 . 0');
INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('5.   0');
INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('    - 3');
INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('123           5');

-- special inputs
SELECT 'NaN'::binary_double;
SELECT 'nan'::binary_double;
SELECT '   NAN  '::binary_double;
SELECT 'infinity'::binary_double;
SELECT '          -INFINiTY   '::binary_double;
-- bad special inputs
SELECT 'N A N'::binary_double;
SELECT 'NaN x'::binary_double;
SELECT ' INFINITY    x'::binary_double;

SELECT 'Infinity'::binary_double + 100.0;
SELECT 'Infinity'::binary_double / 'Infinity'::binary_double;
SELECT 'nan'::binary_double / 'nan'::binary_double;
SELECT 'nan'::number::binary_double;

SELECT '' AS five, * FROM BINARY_DOUBLE_TBL;

SELECT '' AS four, f.* FROM BINARY_DOUBLE_TBL f WHERE f.f1 <> '1004.3';

SELECT '' AS one, f.* FROM BINARY_DOUBLE_TBL f WHERE f.f1 = '1004.3';

SELECT '' AS three, f.* FROM BINARY_DOUBLE_TBL f WHERE '1004.3' > f.f1;

SELECT '' AS three, f.* FROM BINARY_DOUBLE_TBL f WHERE  f.f1 < '1004.3';

SELECT '' AS four, f.* FROM BINARY_DOUBLE_TBL f WHERE '1004.3' >= f.f1;

SELECT '' AS four, f.* FROM BINARY_DOUBLE_TBL f WHERE  f.f1 <= '1004.3';

SELECT '' AS three, f.f1, f.f1 * '-10' AS x
   FROM BINARY_DOUBLE_TBL f
   WHERE f.f1 > '0.0';

SELECT '' AS three, f.f1, f.f1 + '-10' AS x
   FROM BINARY_DOUBLE_TBL f
   WHERE f.f1 > '0.0';

SELECT '' AS three, f.f1, f.f1 / '-10' AS x
   FROM BINARY_DOUBLE_TBL f
   WHERE f.f1 > '0.0';

SELECT '' AS three, f.f1, f.f1 - '-10' AS x
   FROM BINARY_DOUBLE_TBL f
   WHERE f.f1 > '0.0';

SELECT '' AS one, f.f1 ^ '2.0' AS square_f1
   FROM BINARY_DOUBLE_TBL f where f.f1 = '1004.3';

-- absolute value
SELECT '' AS five, f.f1, @f.f1 AS abs_f1
   FROM BINARY_DOUBLE_TBL f;

-- truncate
SELECT '' AS five, f.f1, trunc(f.f1) AS trunc_f1
   FROM BINARY_DOUBLE_TBL f;

-- round
SELECT '' AS five, f.f1, round(f.f1) AS round_f1
   FROM BINARY_DOUBLE_TBL f;

-- ceil / ceiling
select ceil(f1) as ceil_f1 from BINARY_DOUBLE_TBL f;
select ceiling(f1) as ceiling_f1 from BINARY_DOUBLE_TBL f;

-- floor
select floor(f1) as floor_f1 from BINARY_DOUBLE_TBL f;

-- sign
select sign(f1) as sign_f1 from BINARY_DOUBLE_TBL f;

-- square root
SELECT sqrt(binary_double '64') AS eight;

SELECT |/ binary_double '64' AS eight;

SELECT '' AS three, f.f1, |/f.f1 AS sqrt_f1
   FROM BINARY_DOUBLE_TBL f
   WHERE f.f1 > '0.0';

-- power
SELECT power(binary_double '144', binary_double '0.5');

-- take exp of ln(f.f1)
SELECT '' AS three, f.f1, exp(ln(f.f1)) AS exp_ln_f1
   FROM BINARY_DOUBLE_TBL f
   WHERE f.f1 > '0.0';

-- cube root
SELECT ||/ binary_double '27' AS three;

SELECT '' AS five, f.f1, ||/f.f1 AS cbrt_f1 FROM BINARY_DOUBLE_TBL f;

SELECT '' AS five, * FROM BINARY_DOUBLE_TBL;

UPDATE BINARY_DOUBLE_TBL
   SET f1 = BINARY_DOUBLE_TBL.f1 * '-1'
   WHERE BINARY_DOUBLE_TBL.f1 > '0.0';

SELECT '' AS bad, f.f1 * '1e200' from BINARY_DOUBLE_TBL f;

SELECT '' AS bad, f.f1 ^ '1e200' from BINARY_DOUBLE_TBL f;

SELECT 0 ^ 0 + 0 ^ 1 + 0 ^ 0.0 + 0 ^ 0.5;

SELECT '' AS bad, ln(f.f1) from BINARY_DOUBLE_TBL f where f.f1 = '0.0' ;

SELECT '' AS bad, ln(f.f1) from BINARY_DOUBLE_TBL f where f.f1 < '0.0' ;

SELECT '' AS bad, exp(f.f1) from BINARY_DOUBLE_TBL f;

SELECT '' AS bad, f.f1 / '0.0' from BINARY_DOUBLE_TBL f;

SELECT '' AS five, * FROM BINARY_DOUBLE_TBL;

-- test for over- and underflow
INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('10e400');

INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('-10e400');

INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('10e-400');

INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('-10e-400');

-- maintain external table consistency across platforms
-- delete all values and reinsert well-behaved ones

DELETE FROM BINARY_DOUBLE_TBL;

INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('0.0');

INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('-34.84');

INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('-1004.30');

INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('-1.2345678901234e+200');

INSERT INTO BINARY_DOUBLE_TBL(f1) VALUES ('-1.2345678901234e-200');

SELECT '' AS five, * FROM BINARY_DOUBLE_TBL;

-- drop table 
DROP TABLE BINARY_DOUBLE_TBL;

create table test_bd(a binary_double);
insert into test_bd values(1.79769313486231E+308D);		-- ok
insert into test_bd values(-1.79769313486231E+308D);	-- ok
insert into test_bd values(1.79769313486231E+309D);		-- error
insert into test_bd values(-1.79769313486231E+309D);	-- error
insert into test_bd values(1.79769313486231E+309);		-- inf
insert into test_bd values(-1.79769313486231E+309);		-- inf
insert into test_bd values('1.79769313486231E+309');	-- inf
insert into test_bd values('-1.79769313486231E+309');	-- -inf
select * from test_bd;

delete from test_bd;
insert into test_bd values(2.22507485850720E-308D);		-- ok
insert into test_bd values(-2.22507485850720E-308D);	-- ok
insert into test_bd values(2.22507485850720E-309D);		-- ok
insert into test_bd values(-2.22507485850720E-309D);	-- ok
insert into test_bd values(2.22507485850720E-400D);		-- error
insert into test_bd values(-2.22507485850720E-400D);	-- error
insert into test_bd values(2.22507485850720E-400);		-- 0
insert into test_bd values(-2.22507485850720E-400);		-- 0
insert into test_bd values('2.22507485850720E-400');	-- 0
insert into test_bd values('-2.22507485850720E-400');	-- 0
select * from test_bd;
drop table test_bd;

create table float_point_condition(a binary_double);
insert into float_point_condition values(1.79769313486231E+308D);
insert into float_point_condition values(-1.79769313486231E+308D);
insert into float_point_condition values('inf');
insert into float_point_condition values('+inf');
insert into float_point_condition values('-inf');
insert into float_point_condition values('+nan');
insert into float_point_condition values('-nan');
select * from float_point_condition where a is nan;
select * from float_point_condition where a is not nan;
select * from float_point_condition where a is infinite;
select * from float_point_condition where a is not infinite;
drop table float_point_condition;

create table binaryd_tb(binaryd_clo binary_double);
insert into binaryd_tb values (BINARY_DOUBLE_NAN);
insert into binaryd_tb values (binary_double_nan);
insert into binaryd_tb values (Binary_Double_Nan);
insert into binaryd_tb values (BINARY_DOUBLE_INFINITY);
insert into binaryd_tb values (binary_double_infinity);
insert into binaryd_tb values (Binary_Double_Infinity);
select * from binaryd_tb;
drop table binaryd_tb;

-- Oracle-compatible TO_BINARY_DOUBLE function
-- Single-argument form, text input
SELECT to_binary_double('0.0');
SELECT to_binary_double('3.14');
SELECT to_binary_double('   -34.84   ');
SELECT to_binary_double('1.2345678901234e+200');
SELECT to_binary_double('1.2345678901234e-200');

-- Two-argument form with a number format model
SELECT to_binary_double('1,234.5', '9,999.9');
SELECT to_binary_double('  1234.5', '9999.9');

-- Empty format model returns NULL instead of crashing
SELECT to_binary_double('123', '');

-- Oracle special values: NaN and Infinity
SELECT to_binary_double('NaN');
SELECT to_binary_double('nan');
SELECT to_binary_double('Infinity');
SELECT to_binary_double('inf');
SELECT to_binary_double('-Infinity');
SELECT to_binary_double('-inf');

-- Conversion overloads from other numeric types
SELECT to_binary_double(42::numeric);
SELECT to_binary_double(42::sys.binary_double);
SELECT to_binary_double(42::sys.binary_float);
--
-- IEEE 754 exception semantics
--
-- Oracle returns Infinity, zero or NaN where PostgreSQL raises. Expected
-- values measured against Oracle Database 21c Express Edition.
--

-- overflow
SELECT 1e308d * 10;
SELECT 1e308d + 1e308d;

-- underflow
SELECT 1e-320d / 1e10;
SELECT 1e308d * 0;

-- Underflow of a negative value, and underflow via multiplication. The first
-- would be -0 under pure IEEE; Oracle keeps a single zero, so both are 0.
SELECT (0d - 1e-320d) / 1e10;
SELECT 1e-200d * 1e-200d;

-- division by zero
SELECT 1d / 0d;
SELECT (0d - 1d) / 0d;
SELECT 0d / 0d;

-- ordinary arithmetic, unaffected
SELECT 2d * 3d;
SELECT 7d / 2d;
SELECT (0d - 1e308d) * 10;

-- Oracle coerces negative zero to positive zero on text input.
-- Check the bits because displaying zero does not distinguish its sign.
SELECT pg_catalog.encode(sys.binary_double_send(CAST('-0' AS BINARY_DOUBLE)), 'hex') = '0000000000000000'
   AND pg_catalog.encode(sys.binary_double_send(CAST('-0.0' AS BINARY_DOUBLE)), 'hex') = '0000000000000000'
   AND pg_catalog.encode(sys.binary_double_send(CAST('-0e10' AS BINARY_DOUBLE)), 'hex') = '0000000000000000'
   AND pg_catalog.encode(sys.binary_double_send(CAST('  -0  ' AS BINARY_DOUBLE)), 'hex') = '0000000000000000'
   AND pg_catalog.encode(sys.binary_double_send(CAST('0' AS BINARY_DOUBLE)), 'hex') = '0000000000000000'
       AS "positive_zero";

-- The sign of an input zero must not change the sign of its reciprocal.
SELECT CAST(1 AS BINARY_DOUBLE) / CAST('-0' AS BINARY_DOUBLE)
       = CAST('Inf' AS BINARY_DOUBLE) AS "positive_infinity";
SELECT CAST(1 AS BINARY_DOUBLE) / to_binary_double('-0')
       = CAST('Inf' AS BINARY_DOUBLE) AS "positive_infinity";

-- Preserve nonzero values and NULLs.
SELECT CAST(1 AS BINARY_DOUBLE) / CAST('-2' AS BINARY_DOUBLE)
       = CAST('-0.5' AS BINARY_DOUBLE) AS "negative_value";
SELECT CAST(NULL AS BINARY_DOUBLE) IS NULL
   AND to_binary_double(NULL::text) IS NULL AS "null_input";

-- Normalization must not accept trailing junk.
SELECT to_binary_double('-0junk');

-- PostgreSQL floating-point types retain IEEE negative zero.
SELECT pg_catalog.encode(pg_catalog.float8send(pg_catalog.float8in('-0')), 'hex')
       = '8000000000000000' AS "pg_negative_zero";
