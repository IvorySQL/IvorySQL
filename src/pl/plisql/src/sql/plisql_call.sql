--
-- Tests for procedures / CALL syntax
--

CREATE PROCEDURE test_proc0()
LANGUAGE plisql
AS $$
BEGIN
    RAISE NOTICE 'test_proc0 called';
END;
$$;
/

CALL test_proc0();
CALL test_proc0;

DO
LANGUAGE plisql
$$
BEGIN
  test_proc0();
  test_proc0;
END;
$$;
/

CREATE PROCEDURE test_proc1()
LANGUAGE plisql
AS $$
BEGIN
    NULL;
END;
$$;
/

CALL test_proc1();
CALL test_proc1;

-- error: can't return non-NULL
CREATE PROCEDURE test_proc2()
LANGUAGE plisql
AS $$
BEGIN
    RETURN 5;
END;
$$;
/


CREATE TABLE test1 (a int);

CREATE PROCEDURE test_proc3(x int)
LANGUAGE plisql
AS $$
BEGIN
    INSERT INTO test1 VALUES (x);
END;
$$;
/

CALL test_proc3(55);

SELECT * FROM test1;


-- Check that plan revalidation doesn't prevent setting transaction properties
-- (bug #18059).  This test must include the first temp-object creation in
-- this script, or it won't exercise the bug scenario.  Hence we put it early.
CREATE PROCEDURE test_proc3a()
LANGUAGE plisql
AS $$
BEGIN
   COMMIT;
   SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;
   RAISE NOTICE 'done';
END;
$$;
/

CALL test_proc3a();
CREATE TEMP TABLE tt1(f1 int);
CALL test_proc3a();


-- nested CALL
TRUNCATE TABLE test1;

CREATE PROCEDURE test_proc4(y int)
LANGUAGE plisql
AS $$
BEGIN
     test_proc3(y);
     test_proc3($1);
END;
$$;
/

CALL test_proc4(66);

SELECT * FROM test1;

CALL test_proc4(66);

SELECT * FROM test1;


-- output arguments

CREATE PROCEDURE test_proc5(INOUT a text)
LANGUAGE plisql
AS $$
BEGIN
    a := a || '+' || a;
END;
$$;
/

CALL test_proc5('abc');


CREATE PROCEDURE test_proc6(a int, INOUT b int, INOUT c int)
LANGUAGE plisql
AS $$
BEGIN
    b := b * a;
    c := c * a;
END;
$$;
/

CALL test_proc6(2, 3, 4);


DO
LANGUAGE plisql
$$
DECLARE
    x int := 3;
    y int := 4;
BEGIN
     test_proc6(2, x, y);
    RAISE INFO 'x = %, y = %', x, y;
     test_proc6(2, c => y, b => x);
    RAISE INFO 'x = %, y = %', x, y;
END;
$$;


DO
LANGUAGE plisql
$$
DECLARE
    x int := 3;
    y int := 4;
BEGIN
     test_proc6(2, x + 1, y);  -- error
    RAISE INFO 'x = %, y = %', x, y;
END;
$$;


DO
LANGUAGE plisql
$$
DECLARE
    x constant int := 3;
    y int := 4;
BEGIN
     test_proc6(2, x, y);  -- error because x is constant
END;
$$;


DO
LANGUAGE plisql
$$
DECLARE
    x int := 3;
    y int := 4;
BEGIN
    FOR i IN 1..5 LOOP
        CALL test_proc6(i, x, y);
        RAISE INFO 'x = %, y = %', x, y;
    END LOOP;
END;
$$;


-- recursive with output arguments

CREATE PROCEDURE test_proc7(x int, INOUT a int, INOUT b numeric)
LANGUAGE plisql
AS $$
BEGIN
IF x > 1 THEN
    a := x / 10;
    b := x / 2;
     test_proc7(b::int, a, b);
END IF;
END;
$$;
/

CALL test_proc7(100, -1, -1);

-- inner COMMIT with output arguments

CREATE PROCEDURE test_proc7c(x int, INOUT a int, INOUT b numeric)
LANGUAGE plisql
AS $$
BEGIN
  a := x / 10;
  b := x / 2;
  COMMIT;
END;
$$;
/

CREATE PROCEDURE test_proc7cc(_x int)
LANGUAGE plisql
AS $$
DECLARE _a int; _b numeric;
BEGIN
   test_proc7c(_x, _a, _b);
  RAISE NOTICE '_x: %,_a: %, _b: %', _x, _a, _b;
END
$$;
/

CALL test_proc7cc(10);


-- named parameters and defaults

CREATE PROCEDURE test_proc8a(INOUT a int, INOUT b int)
LANGUAGE plisql
AS $$
BEGIN
  RAISE NOTICE 'a: %, b: %', a, b;
  a := a * 10;
  b := b + 10;
END;
$$;
/

CALL test_proc8a(10, 20);
CALL test_proc8a(b => 20, a => 10);

DO $$
DECLARE _a int; _b int;
BEGIN
  _a := 10; _b := 30;
   test_proc8a(_a, _b);
  RAISE NOTICE '_a: %, _b: %', _a, _b;
   test_proc8a(b => _b, a => _a);
  RAISE NOTICE '_a: %, _b: %', _a, _b;
END
$$;


CREATE PROCEDURE test_proc8b(INOUT a int, INOUT b int, INOUT c int)
LANGUAGE plisql
AS $$
BEGIN
  RAISE NOTICE 'a: %, b: %, c: %', a, b, c;
  a := a * 10;
  b := b + 10;
  c := c * -10;
END;
$$;
/

DO $$
DECLARE _a int; _b int; _c int;
BEGIN
  _a := 10; _b := 30; _c := 50;
   test_proc8b(_a, _b, _c);
  RAISE NOTICE '_a: %, _b: %, _c: %', _a, _b, _c;
   test_proc8b(_a, c => _c, b => _b);
  RAISE NOTICE '_a: %, _b: %, _c: %', _a, _b, _c;
END
$$;


CREATE PROCEDURE test_proc8c(INOUT a int, INOUT b int, INOUT c int)
LANGUAGE plisql
AS $$
BEGIN
  RAISE NOTICE 'a: %, b: %, c: %', a, b, c;
  a := a * 10;
  b := b + 10;
  c := c * -10;
END;
$$;
/

DO $$
DECLARE _a int; _b int; _c int;
BEGIN
  _a := 10; _b := 30; _c := 50;
   test_proc8c(_a, _b, _c);
  RAISE NOTICE '_a: %, _b: %, _c: %', _a, _b, _c;
  _a := 10; _b := 30; _c := 50;
   test_proc8c(_a, c => _c, b => _b);
  RAISE NOTICE '_a: %, _b: %, _c: %', _a, _b, _c;
  _a := 10; _b := 30; _c := 50;
   test_proc8c(c => _c, b => _b, a => _a);
  RAISE NOTICE '_a: %, _b: %, _c: %', _a, _b, _c;
END
$$;

DO $$
DECLARE _a int; _b int; _c int;
BEGIN
  _a := 10; _b := 30; _c := 50;
   test_proc8c(_a, _b);  -- fail, no output argument for c
  RAISE NOTICE '_a: %, _b: %, _c: %', _a, _b, _c;
END
$$;

DO $$
DECLARE _a int; _b int; _c int;
BEGIN
  _a := 10; _b := 30; _c := 50;
   test_proc8c(_a, b => _b);  -- fail, no output argument for c
  RAISE NOTICE '_a: %, _b: %, _c: %', _a, _b, _c;
END
$$;


-- OUT parameters

CREATE PROCEDURE test_proc9(IN a int, OUT b int)
LANGUAGE plisql
AS $$
BEGIN
  RAISE NOTICE 'a: %, b: %', a, b;
  b := a * 2;
END;
$$;
/

DO $$
DECLARE _a int; _b int;
BEGIN
  _a := 10; _b := 30;
   test_proc9(_a, _b);
  RAISE NOTICE '_a: %, _b: %', _a, _b;
END
$$;

CREATE PROCEDURE test_proc10(IN a int, OUT b int, IN c int DEFAULT 11)
LANGUAGE plisql
AS $$
BEGIN
  RAISE NOTICE 'a: %, b: %, c: %', a, b, c;
  b := a - c;
END;
$$;
/

DO $$
DECLARE _a int; _b int; _c int;
BEGIN
  _a := 10; _b := 30; _c := 7;
   test_proc10(_a, _b, _c);
  RAISE NOTICE '_a: %, _b: %, _c: %', _a, _b, _c;

  _a := 10; _b := 30; _c := 7;
   test_proc10(_a, _b, c => _c);
  RAISE NOTICE '_a: %, _b: %, _c: %', _a, _b, _c;

  _a := 10; _b := 30; _c := 7;
   test_proc10(a => _a, b => _b, c => _c);
  RAISE NOTICE '_a: %, _b: %, _c: %', _a, _b, _c;

  _a := 10; _b := 30; _c := 7;
   test_proc10(_a, c => _c, b => _b);
  RAISE NOTICE '_a: %, _b: %, _c: %', _a, _b, _c;

  _a := 10; _b := 30; _c := 7;
   test_proc10(_a, _b);
  RAISE NOTICE '_a: %, _b: %, _c: %', _a, _b, _c;

  _a := 10; _b := 30; _c := 7;
   test_proc10(_a, b => _b);
  RAISE NOTICE '_a: %, _b: %, _c: %', _a, _b, _c;

  _a := 10; _b := 30; _c := 7;
   test_proc10(b => _b, a => _a);
  RAISE NOTICE '_a: %, _b: %, _c: %', _a, _b, _c;
END
$$;

-- Implicit casts on OUT and IN OUT arguments must preserve the target variable.
CREATE PROCEDURE test_proc_out_cast(p IN OUT NUMBER, old_p OUT NUMBER)
AS
BEGIN
  old_p := p;
  p := p + 5;
END;
/

DO $$
DECLARE x integer := 110; y integer;
BEGIN
  test_proc_out_cast(x, y);
  RAISE NOTICE 'x = %, y = %', x, y;
END
$$;

-- An explicit cast is still an expression, not an assignment target.
DO $$
DECLARE x integer := 110; y integer;
BEGIN
  test_proc_out_cast(CAST(x AS NUMBER), y);
END
$$;

DROP PROCEDURE test_proc_out_cast;

-- OUT + VARIADIC

CREATE PROCEDURE test_proc11(a OUT int, VARIADIC b int[])
LANGUAGE plisql
AS $$
BEGIN
  RAISE NOTICE 'a: %, b: %', a, b;
  a := b[1] + b[2];
END;
$$;
/

DO $$
DECLARE _a int; _b int; _c int;
BEGIN
  _a := 10; _b := 30; _c := 7;
   test_proc11(_a, _b, _c);
  RAISE NOTICE '_a: %, _b: %, _c: %', _a, _b, _c;
END
$$;

-- polymorphic OUT arguments

CREATE PROCEDURE test_proc12(a anyelement, OUT b anyelement, OUT c anyarray)
LANGUAGE plisql
AS $$
BEGIN
  RAISE NOTICE 'a: %', a;
  b := a;
  c := array[a];
END;
$$;
/

DO $$
DECLARE _a int; _b int; _c int[];
BEGIN
  _a := 10;
  CALL test_proc12(_a, _b, _c);
  RAISE NOTICE '_a: %, _b: %, _c: %', _a, _b, _c;
END
$$;

DO $$
DECLARE _a int; _b int; _c text[];
BEGIN
  _a := 10;
  CALL test_proc12(_a, _b, _c);  -- error
  RAISE NOTICE '_a: %, _b: %, _c: %', _a, _b, _c;
END
$$;


-- transition variable assignment

TRUNCATE test1;

CREATE FUNCTION triggerfunc1() RETURNS trigger
LANGUAGE plisql
AS $$
DECLARE
    z int := 0;
BEGIN
     test_proc6(2, NEW.a, NEW.a);
    RETURN NEW;
END;
$$;
/

CREATE TRIGGER t1 BEFORE INSERT ON test1 EXECUTE PROCEDURE triggerfunc1();

INSERT INTO test1 VALUES (1), (2), (3);

UPDATE test1 SET a = 22 WHERE a = 2;

SELECT * FROM test1 ORDER BY a;


DROP PROCEDURE test_proc1;
DROP PROCEDURE test_proc3;
DROP PROCEDURE test_proc4;

DROP TABLE test1;


-- more checks for named-parameter handling

CREATE PROCEDURE p1(v_cnt int, v_Text inout text)
AS $$
BEGIN
  v_Text := 'v_cnt = ' || v_cnt;
END
$$ LANGUAGE plisql;
/

DO $$
DECLARE
  v_Text text;
  v_cnt  integer := 42;
BEGIN
   p1(v_cnt := v_cnt);  -- error, must supply something for v_Text
  RAISE NOTICE '%', v_Text;
END;
$$;

DO $$
DECLARE
  v_Text text;
  v_cnt  integer := 42;
BEGIN
   p1(v_cnt := v_cnt, v_Text := v_Text);
  RAISE NOTICE '%', v_Text;
END;
$$;

DO $$
DECLARE
  v_Text text;
BEGIN
   p1(10, v_Text := v_Text);
  RAISE NOTICE '%', v_Text;
END;
$$;

DO $$
DECLARE
  v_Text text;
  v_cnt  integer;
BEGIN
   p1(v_Text := v_Text, v_cnt := v_cnt);
  RAISE NOTICE '%', v_Text;
END;
$$;


-- check that we detect change of dependencies in CALL
-- atomic and non-atomic call sites used to do this differently, so check both

CREATE PROCEDURE inner_p (f1 int)
AS $$
BEGIN
  RAISE NOTICE 'inner_p(%)', f1;
END
$$ LANGUAGE plisql;
/
CREATE FUNCTION f(int) RETURNS int AS $$ SELECT $1 + 1 $$ LANGUAGE sql;
/

CREATE PROCEDURE outer_p (f1 int)
AS $$
BEGIN
  RAISE NOTICE 'outer_p(%)', f1;
  CALL inner_p(f(f1));
END
$$ LANGUAGE plisql;
/
CREATE FUNCTION outer_f (f1 int) RETURNS void
AS $$
BEGIN
  RAISE NOTICE 'outer_f(%)', f1;
  CALL inner_p(f(f1));
END
$$ LANGUAGE plisql;
/
CALL outer_p(42);
SELECT outer_f(42);

DROP FUNCTION f(int);
CREATE FUNCTION f(int) RETURNS int AS $$ SELECT $1 + 2 $$ LANGUAGE sql;
/
CALL outer_p(42);
SELECT outer_f(42);

-- Check that stable functions in CALL see the correct snapshot

CREATE TABLE t_test (x int);
INSERT INTO t_test VALUES (0);

CREATE FUNCTION f_get_x () RETURNS int
AS $$
DECLARE l_result int;
BEGIN
  SELECT x INTO l_result FROM t_test;
  RETURN l_result;
END
$$ LANGUAGE plisql STABLE;
/
CREATE PROCEDURE f_print_x (x int)
AS $$
BEGIN
  RAISE NOTICE 'f_print_x(%)', x;
END
$$ LANGUAGE plisql;
/
-- test in non-atomic context
DO $$
BEGIN
  UPDATE t_test SET x = x + 1;
  RAISE NOTICE 'f_get_x(%)', f_get_x();
  CALL f_print_x(f_get_x());
  UPDATE t_test SET x = x + 1;
  RAISE NOTICE 'f_get_x(%)', f_get_x();
  CALL f_print_x(f_get_x());
  ROLLBACK;
END
$$;

-- test in non-atomic context, except exception block is locally atomic
DO $$
BEGIN
 BEGIN
  UPDATE t_test SET x = x + 1;
  RAISE NOTICE 'f_get_x(%)', f_get_x();
  CALL f_print_x(f_get_x());
  UPDATE t_test SET x = x + 1;
  RAISE NOTICE 'f_get_x(%)', f_get_x();
  CALL f_print_x(f_get_x());
 EXCEPTION WHEN division_by_zero THEN
   RAISE NOTICE '%', SQLERRM;
 END;
  ROLLBACK;
END
$$;

-- test in atomic context
BEGIN;

DO $$
BEGIN
  UPDATE t_test SET x = x + 1;
  RAISE NOTICE 'f_get_x(%)', f_get_x();
  CALL f_print_x(f_get_x());
  UPDATE t_test SET x = x + 1;
  RAISE NOTICE 'f_get_x(%)', f_get_x();
  CALL f_print_x(f_get_x());
END
$$;

ROLLBACK;

-- Test for issue #1006: Mixed positional and named parameters with variables
-- calling package procedures with default parameters

CREATE OR REPLACE PACKAGE test_mixed_params_pkg AS
  PROCEDURE proc_with_defaults(
    p1 VARCHAR2,
    p2 VARCHAR2 DEFAULT 'default_p2',
    p3 VARCHAR2 DEFAULT 'default_p3'
  );
END test_mixed_params_pkg;
/

CREATE OR REPLACE PACKAGE BODY test_mixed_params_pkg AS
  PROCEDURE proc_with_defaults(
    p1 VARCHAR2,
    p2 VARCHAR2 DEFAULT 'default_p2',
    p3 VARCHAR2 DEFAULT 'default_p3'
  ) IS
  BEGIN
    RAISE NOTICE 'p1=%, p2=%, p3=%', p1, p2, p3;
  END;
END test_mixed_params_pkg;
/

-- Test 1: All positional parameters (should work)
DO $$
BEGIN
  test_mixed_params_pkg.proc_with_defaults('a', 'b', 'c');
END;
$$;

-- Test 2: All named parameters with variable (should work)
DO $$
DECLARE
  v_val VARCHAR2(20) := 'var_value';
BEGIN
  test_mixed_params_pkg.proc_with_defaults(p1=>'a', p2=>'b', p3=>v_val);
END;
$$;

-- Test 3: Mixed positional and named with literal (should work)
DO $$
BEGIN
  test_mixed_params_pkg.proc_with_defaults('a', p3=>'c');
END;
$$;

-- Test 4: Mixed positional and named with variable (issue #1006)
-- This would fail before the fix with:
-- ERROR: failed to find conversion function from unknown to varchar2
DO $$
DECLARE
  v_val VARCHAR2(20) := 'var_value';
BEGIN
  test_mixed_params_pkg.proc_with_defaults('a', p3=>v_val);
END;
$$;

-- Test 5: Multiple variables with mixed notation
DO $$
DECLARE
  v1 VARCHAR2(20) := 'value1';
  v2 VARCHAR2(20) := 'value2';
BEGIN
  test_mixed_params_pkg.proc_with_defaults(v1, p3=>v2);
END;
$$;

DROP PACKAGE test_mixed_params_pkg;

-- Test subprocedures with mixed positional and named parameters (Issue #1006)
-- This tests the same bug scenario but for subprocedures instead of packages
DO $$
DECLARE
    v_name VARCHAR2(100) := 'Test Name';
    v_value NUMBER := 42;
    v_result VARCHAR2(200);

    PROCEDURE test_subproc(p_id NUMBER, p_name VARCHAR2, p_value NUMBER DEFAULT 0) AS
    BEGIN
        RAISE NOTICE 'test_subproc called: id=%, name=%, value=%', p_id, p_name, p_value;
    END;

    FUNCTION test_subfunc(p_id NUMBER, p_name VARCHAR2, p_value NUMBER DEFAULT 0) RETURN VARCHAR2 AS
    BEGIN
        RETURN 'id=' || p_id || ', name=' || p_name || ', value=' || p_value;
    END;
BEGIN
    -- Test 1: All positional parameters
    test_subproc(1, 'literal', 10);

    -- Test 2: All named parameters with variables
    test_subproc(p_id => 2, p_name => v_name, p_value => v_value);

    -- Test 3: Mixed positional and named with literals
    test_subproc(3, p_name => 'mixed literal');

    -- Test 4: Mixed positional and named with variables (the bug case)
    test_subproc(4, p_name => v_name);

    -- Test 5: Multiple variables with mixed notation
    test_subproc(5, p_name => v_name, p_value => v_value);

    -- Test 6: Function with mixed parameters and variables
    v_result := test_subfunc(6, p_name => v_name, p_value => v_value);
    RAISE NOTICE 'Function result: %', v_result;
END;
$$ LANGUAGE plisql;

-- Test subprocedure overloading still works with the fix
DO $$
DECLARE
    v_int INTEGER := 10;
    v_str VARCHAR2(50) := 'hello';
    v_result INTEGER;

    FUNCTION overloaded(p_val INTEGER) RETURN INTEGER AS
    BEGIN
        RAISE NOTICE 'overloaded(INTEGER) called with %', p_val;
        RETURN p_val * 2;
    END;

    FUNCTION overloaded(p_val VARCHAR2) RETURN INTEGER AS
    BEGIN
        RAISE NOTICE 'overloaded(VARCHAR2) called with %', p_val;
        RETURN LENGTH(p_val);
    END;

    FUNCTION overloaded(p_id INTEGER, p_name VARCHAR2) RETURN INTEGER AS
    BEGIN
        RAISE NOTICE 'overloaded(INTEGER, VARCHAR2) called with %, %', p_id, p_name;
        RETURN p_id + LENGTH(p_name);
    END;
BEGIN
    -- Test overload resolution with different types
    v_result := overloaded(v_int);
    RAISE NOTICE 'Result 1: %', v_result;

    v_result := overloaded(v_str);
    RAISE NOTICE 'Result 2: %', v_result;

    -- Test overload with multiple args
    v_result := overloaded(5, 'test');
    RAISE NOTICE 'Result 3: %', v_result;

    -- Test overload with named parameters
    v_result := overloaded(p_id => v_int, p_name => v_str);
    RAISE NOTICE 'Result 4: %', v_result;
END;
$$ LANGUAGE plisql;

-- Minimal test case for issue #1006 subprocedure fix
-- This is the exact bug scenario: mixed positional + named params with variable
-- The bug occurs when argument types need coercion after reordering
-- Before fix: ERROR: failed to find conversion function from unknown to varchar2
DO $$
DECLARE
    v_str VARCHAR2(50) := 'test_value';
    v_num NUMBER := 99;

    -- Test with different type combinations that require proper type alignment
    PROCEDURE test_types(p_num NUMBER, p_str VARCHAR2, p_extra NUMBER DEFAULT 0) AS
    BEGIN
        RAISE NOTICE 'test_types: num=%, str=%, extra=%', p_num, p_str, p_extra;
    END;
BEGIN
    -- Case 1: Mixed positional + named with variable (varchar arg)
    -- Call order: (1, p_str => v_str)
    -- Declared order: (p_num NUMBER, p_str VARCHAR2, p_extra NUMBER)
    test_types(1, p_str => v_str);

    -- Case 2: Mixed positional + named with variable (number arg)
    test_types(2, p_str => 'literal', p_extra => v_num);

    -- Case 3: Named parameters in different order than declared
    test_types(p_str => v_str, p_num => 3);

    -- Case 4: All named with variables
    test_types(p_num => v_num, p_str => v_str, p_extra => 10);
END;
$$ LANGUAGE plisql;

-- OUT and IN OUT arguments must be writable, including through a cast.
DO $$
DECLARE
    cap CONSTANT NUMBER := 100;
    total NUMBER := 100;
    result NUMBER;

    PROCEDURE bump(x IN OUT NUMBER) IS
    BEGIN
        x := x + 5;
    END;

    FUNCTION add_fee(x IN OUT NUMBER) RETURN NUMBER IS
    BEGIN
        x := x + 5;
        RETURN x;
    END;

    PROCEDURE invoice(due IN NUMBER, qty IN INTEGER) IS
    BEGIN
        BEGIN
            bump(due);
        EXCEPTION WHEN SQLSTATE 'P0000' THEN
            RAISE NOTICE 'rejected IN parameter: %', due;
        END;
        BEGIN
            bump(qty);
        EXCEPTION WHEN SQLSTATE 'P0000' THEN
            RAISE NOTICE 'rejected implicit cast of IN parameter: %', qty;
        END;
        BEGIN
            result := add_fee(due);
        EXCEPTION WHEN SQLSTATE 'P0000' THEN
            RAISE NOTICE 'rejected function IN target: %', due;
        END;
    END;
BEGIN
    invoice(total, 10);
    BEGIN
        result := add_fee(cap);
    EXCEPTION WHEN SQLSTATE '22005' THEN
        RAISE NOTICE 'rejected constant: %', cap;
    END;
    bump(total);
    result := add_fee(total);
    RAISE NOTICE 'writable: %, %', total, result;
END;
$$ LANGUAGE plisql;
