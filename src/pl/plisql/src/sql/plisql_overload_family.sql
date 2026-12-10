--
-- Overload resolution of nested subprograms and package routines follows
-- the PL/SQL data type families: an argument is matched within its own
-- family (NUMBER -> INTEGER) before it is converted to another family
-- (NUMBER -> VARCHAR2), and an exact numeric argument prefers NUMBER over
-- BINARY_FLOAT / BINARY_DOUBLE.
--
-- NUMBER vs BINARY_DOUBLE
DECLARE
  FUNCTION hh(x BINARY_DOUBLE) RETURN VARCHAR2 IS BEGIN RETURN 'binary_double'; END;
  FUNCTION hh(x NUMBER) RETURN VARCHAR2 IS BEGIN RETURN 'number'; END;
  n NUMBER := 2;
  b BINARY_DOUBLE := 2;
  f BINARY_FLOAT := 2;
BEGIN
  RAISE NOTICE 'hh(1) = %', hh(1);
  RAISE NOTICE 'hh(1.5) = %', hh(1.5);
  RAISE NOTICE 'hh(number) = %', hh(n);
  RAISE NOTICE 'hh(bigint) = %', hh(CAST(3 AS BIGINT));
  RAISE NOTICE 'hh(binary_double) = %', hh(b);
  RAISE NOTICE 'hh(binary_float) = %', hh(f);
END;
/
-- the chosen overload decides the result
DECLARE
  FUNCTION third(x BINARY_DOUBLE) RETURN NUMBER IS BEGIN RETURN x / 3; END;
  FUNCTION third(x NUMBER) RETURN NUMBER IS BEGIN RETURN x / 3; END;
BEGIN
  RAISE NOTICE 'third(1) = %', third(1);
END;
/
-- INTEGER vs VARCHAR2
DECLARE
  FUNCTION kk(x INTEGER) RETURN VARCHAR2 IS BEGIN RETURN 'integer:' || x; END;
  FUNCTION kk(x VARCHAR2) RETURN VARCHAR2 IS BEGIN RETURN 'varchar2:' || x; END;
  n NUMBER := 7;
  v VARCHAR2(10) := '7';
  d DATE := DATE '2020-01-02';
BEGIN
  RAISE NOTICE 'kk(number) = %', kk(n);
  RAISE NOTICE 'kk(1.7) = %', kk(1.7);
  RAISE NOTICE 'kk(7) = %', kk(7);
  RAISE NOTICE 'kk(''7'') = %', kk('7');
  RAISE NOTICE 'kk(varchar2) = %', kk(v);
  RAISE NOTICE 'kk(date) = %', kk(d) IS NOT NULL;
END;
/
-- several arguments, named notation, procedures with OUT
DECLARE
  r VARCHAR2(20);
  n NUMBER := 3;
  FUNCTION m2(a INTEGER, b VARCHAR2) RETURN VARCHAR2 IS BEGIN RETURN 'integer,varchar2'; END;
  FUNCTION m2(a VARCHAR2, b VARCHAR2) RETURN VARCHAR2 IS BEGIN RETURN 'varchar2,varchar2'; END;
  PROCEDURE pp(x INTEGER, o OUT VARCHAR2) IS BEGIN o := 'integer:' || x; END;
  PROCEDURE pp(x VARCHAR2, o OUT VARCHAR2) IS BEGIN o := 'varchar2:' || x; END;
BEGIN
  RAISE NOTICE 'm2(number, ''x'') = %', m2(n, 'x');
  RAISE NOTICE 'm2(''3'', ''x'') = %', m2('3', 'x');
  RAISE NOTICE 'm2(b => ''x'', a => number) = %', m2(b => 'x', a => n);
  n := 2.6;
  pp(n, r);
  RAISE NOTICE 'pp(2.6) = %', r;
END;
/
-- NUMBER vs VARCHAR2 with a numeric literal is no longer ambiguous
DECLARE
  FUNCTION sd(x NUMBER) RETURN VARCHAR2 IS BEGIN RETURN 'number'; END;
  FUNCTION sd(x VARCHAR2) RETURN VARCHAR2 IS BEGIN RETURN 'varchar2'; END;
BEGIN
  RAISE NOTICE 'sd(42) = %', sd(42);
  RAISE NOTICE 'sd(42.5) = %', sd(42.5);
  RAISE NOTICE 'sd(''42'') = %', sd('42');
END;
/
-- Oracle documentation example 8-34: both calls compile in Oracle
DECLARE
  PROCEDURE proc1 (a NUMBER, b VARCHAR2) IS BEGIN RAISE NOTICE 'proc1(number, varchar2)'; END;
  PROCEDURE proc1 (a NUMBER, b NUMBER) IS BEGIN RAISE NOTICE 'proc1(number, number)'; END;
BEGIN
  proc1(1, '2');
  proc1(1, 2);
END;
/
-- BINARY_FLOAT comes before BINARY_DOUBLE for exact numeric arguments
DECLARE
  FUNCTION q(x BINARY_FLOAT) RETURN VARCHAR2 IS BEGIN RETURN 'binary_float'; END;
  FUNCTION q(x BINARY_DOUBLE) RETURN VARCHAR2 IS BEGIN RETURN 'binary_double'; END;
  n NUMBER := 1;
  b BINARY_DOUBLE := 1;
BEGIN
  RAISE NOTICE 'q(number) = %, q(1) = %, q(binary_double) = %', q(n), q(1), q(b);
END;
/
-- package routines, called from SQL and from PL/iSQL
CREATE OR REPLACE PACKAGE ovl_family_pkg IS
  FUNCTION h(x BINARY_DOUBLE) RETURN VARCHAR2;
  FUNCTION h(x NUMBER) RETURN VARCHAR2;
  FUNCTION k(x INTEGER) RETURN VARCHAR2;
  FUNCTION k(x VARCHAR2) RETURN VARCHAR2;
END;
/
CREATE OR REPLACE PACKAGE BODY ovl_family_pkg IS
  FUNCTION h(x BINARY_DOUBLE) RETURN VARCHAR2 IS BEGIN RETURN 'binary_double'; END;
  FUNCTION h(x NUMBER) RETURN VARCHAR2 IS BEGIN RETURN 'number'; END;
  FUNCTION k(x INTEGER) RETURN VARCHAR2 IS BEGIN RETURN 'integer'; END;
  FUNCTION k(x VARCHAR2) RETURN VARCHAR2 IS BEGIN RETURN 'varchar2'; END;
END;
/
SELECT ovl_family_pkg.h(1) AS h_1, ovl_family_pkg.h(1.5) AS h_15,
       ovl_family_pkg.k(CAST(7 AS NUMBER)) AS k_number,
       ovl_family_pkg.k(7) AS k_7, ovl_family_pkg.k('7') AS k_str
FROM dual;
DECLARE
  n NUMBER := 7;
BEGIN
  RAISE NOTICE 'pkg k(number) = %, pkg h(1) = %', ovl_family_pkg.k(n), ovl_family_pkg.h(1);
END;
/
DROP PACKAGE ovl_family_pkg;
