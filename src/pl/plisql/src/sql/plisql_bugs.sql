--
-- Test for GitHub Issue #1124: Variable Reset Bug in Nested Functions
--
-- Bug: When evaluating expressions like "v_sum := v_sum + nested_func()",
-- variables show original values instead of modified ones.
--

-- Test 1: Variable modification + nested function call in expression
-- This was the core bug - v_sum's modified value (109) was being lost
-- during expression evaluation, causing v_sum + get_30(10) to be 0 + 30 = 30
-- instead of 109 + 30 = 139
CREATE OR REPLACE FUNCTION test_bug1124_basic() RETURN NUMBER AS
    v_sum NUMBER := 99;
    v_result NUMBER;

    FUNCTION get_30(p_val NUMBER) RETURN NUMBER IS
    BEGIN
        RETURN p_val * 3;
    END get_30;
BEGIN
    -- Modify v_sum
    v_sum := v_sum + 10;  -- v_sum = 109

    -- Expression with nested function - this was buggy
    v_result := v_sum + get_30(10);  -- Should be 109 + 30 = 139

    RETURN v_result;
END;
/

SELECT test_bug1124_basic() AS result FROM dual;
DROP FUNCTION test_bug1124_basic;

-- Test 2: Multiple expressions to ensure consistent behavior
CREATE OR REPLACE FUNCTION test_bug1124_multiple() RETURN NUMBER AS
    v_sum NUMBER := 99;
    v_temp NUMBER;

    FUNCTION get_30(p_val NUMBER) RETURN NUMBER IS
    BEGIN
        RETURN p_val * 3;
    END get_30;
BEGIN
    v_sum := v_sum + 10;  -- v_sum = 109

    -- First expression
    v_temp := v_sum + get_30(10);  -- Should be 139

    -- Second expression (same) - should also be 139
    v_temp := v_sum + get_30(10);

    -- Third expression
    v_temp := v_sum + get_30(10);

    RETURN v_temp;
END;
/

SELECT test_bug1124_multiple() AS result FROM dual;
DROP FUNCTION test_bug1124_multiple;

-- Test 3: Nested procedure modifying parent variable + nested function in expression
CREATE OR REPLACE FUNCTION test_bug1124_proc_and_func() RETURN NUMBER AS
    v_sum NUMBER := 99;
    v_temp NUMBER;

    PROCEDURE add_val(p_val NUMBER) IS
    BEGIN
        v_sum := v_sum + p_val;
    END add_val;

    FUNCTION get_30(p_val NUMBER) RETURN NUMBER IS
    BEGIN
        RETURN p_val * 3;
    END get_30;
BEGIN
    -- Call nested procedure to modify v_sum
    add_val(10);  -- v_sum = 109

    -- Expression with nested function
    v_temp := v_sum + get_30(10);  -- Should be 109 + 30 = 139

    RETURN v_temp;
END;
/

SELECT test_bug1124_proc_and_func() AS result FROM dual;
DROP FUNCTION test_bug1124_proc_and_func;

-- Test 4: Test with integer type (not just NUMBER)
CREATE OR REPLACE FUNCTION test_bug1124_integer() RETURN integer AS
    v_sum integer := 99;
    v_result integer;

    FUNCTION get_30(p_val integer) RETURN integer IS
    BEGIN
        RETURN p_val * 3;
    END get_30;
BEGIN
    v_sum := v_sum + 10;  -- v_sum = 109

    v_result := v_sum + get_30(10);  -- Should be 109 + 30 = 139

    RETURN v_result;
END;
/

SELECT test_bug1124_integer() AS result FROM dual;
DROP FUNCTION test_bug1124_integer;

-- Test 5: Nested function on left side of expression
CREATE OR REPLACE FUNCTION test_bug1124_order() RETURN NUMBER AS
    v_sum NUMBER := 99;
    v_temp NUMBER;

    FUNCTION get_30(p_val NUMBER) RETURN NUMBER IS
    BEGIN
        RETURN p_val * 3;
    END get_30;
BEGIN
    v_sum := v_sum + 10;  -- v_sum = 109

    -- Nested function result on left side
    v_temp := get_30(10) + v_sum;  -- Should be 30 + 109 = 139

    RETURN v_temp;
END;
/

SELECT test_bug1124_order() AS result FROM dual;
DROP FUNCTION test_bug1124_order;

--
-- Test 6: get_functup_bytypenames() must not clobber outer loop counter or
-- read past proargtypes[] when replacing overloaded functions/procedures
-- referencing package %TYPE parameters (including OUT parameters).
--
CREATE OR REPLACE PACKAGE pkg_functup_ov IS
    v1 integer;
    v2 text;
    v3 numeric;
END pkg_functup_ov;
/

CREATE OR REPLACE FUNCTION fn_functup_ov(x pkg_functup_ov.v1%TYPE) RETURN integer IS
BEGIN
    RETURN x;
END;
/

CREATE OR REPLACE FUNCTION fn_functup_ov(x pkg_functup_ov.v2%TYPE) RETURN integer IS
BEGIN
    RETURN 2;
END;
/

-- Change package member types so SearchSysCache3 misses and calls get_functup_bytypenames()
CREATE OR REPLACE PACKAGE pkg_functup_ov IS
    v1 bigint;
    v2 varchar2(100);
    v3 numeric;
END pkg_functup_ov;
/

-- Adding a third overload previously hung in an infinite loop in get_functup_bytypenames()
CREATE OR REPLACE FUNCTION fn_functup_ov(x pkg_functup_ov.v3%TYPE) RETURN integer IS
BEGIN
    RETURN 3;
END;
/

-- Replacing the second overload must find and replace the existing entry in place
CREATE OR REPLACE FUNCTION fn_functup_ov(x pkg_functup_ov.v2%TYPE) RETURN integer IS
BEGIN
    RETURN 22;
END;
/

SELECT count(*) AS overload_count
FROM pg_proc
WHERE proname = 'fn_functup_ov';

SELECT fn_functup_ov('abc'::varchar2(100)) AS res_v2,
       fn_functup_ov(10::numeric) AS res_v3,
       fn_functup_ov(x => 'abc'::varchar2(100)) AS res_v2_named,
       fn_functup_ov(x => 10::numeric) AS res_v3_named
FROM dual;

-- Nonidentity named-argument mapping: a two-argument %TYPE function with
-- distinct parameter types, called with the named arguments reversed.  The
-- package member types change after creation, so the lookup must resolve the
-- argument types through protypenames rather than assume declaration order.
CREATE OR REPLACE PACKAGE pkg_functup_named IS
    v1 integer;
    v2 text;
END pkg_functup_named;
/

CREATE OR REPLACE FUNCTION fn_functup_named2(a pkg_functup_named.v1%TYPE,
                                             b pkg_functup_named.v2%TYPE DEFAULT 'dflt')
RETURN text IS
BEGIN
    RETURN a::text || ':' || b;
END;
/

CREATE OR REPLACE PACKAGE pkg_functup_named IS
    v1 numeric;
    v2 varchar2(100);
END pkg_functup_named;
/

SELECT fn_functup_named2(b => 'bee'::varchar2(100), a => 42::numeric) AS named_reversed,
       fn_functup_named2(42::numeric, 'bee'::varchar2(100)) AS positional_control,
       fn_functup_named2(a => 7::numeric) AS named_default_omitted
FROM dual;

-- OUT parameter + package %TYPE: replacing after package type change must match
-- via proallargtypes without reading past proargtypes[]
CREATE OR REPLACE PACKAGE pkg_functup_out IS
    v1 integer;
END pkg_functup_out;
/

CREATE OR REPLACE PROCEDURE proc_functup_out(x pkg_functup_out.v1%TYPE, y OUT integer) IS
BEGIN
    y := x + 1;
END;
/

CREATE OR REPLACE PACKAGE pkg_functup_out IS
    v1 bigint;
END pkg_functup_out;
/

CREATE OR REPLACE PROCEDURE proc_functup_out(x pkg_functup_out.v1%TYPE, y OUT integer) IS
BEGIN
    y := x + 10;
END;
/

SELECT count(*) AS proc_overload_count
FROM pg_proc
WHERE proname = 'proc_functup_out';

DO $$
DECLARE
    res integer;
BEGIN
    proc_functup_out(5, res);
    RAISE NOTICE 'proc_functup_out result = %', res;
END;
$$;

DROP PROCEDURE proc_functup_out(bigint, OUT integer);
DROP FUNCTION fn_functup_named2(numeric, varchar2);
DROP PACKAGE pkg_functup_named;
DROP FUNCTION fn_functup_ov(bigint);
DROP FUNCTION fn_functup_ov(varchar2);
DROP FUNCTION fn_functup_ov(numeric);
DROP PACKAGE pkg_functup_out;
DROP PACKAGE pkg_functup_ov;

--
-- Test 7: ALTER FUNCTION ... COMPILE must not inspect the last statement of a
-- NIL body.  A function with OUT parameters and a package record return type
-- can have a body consisting solely of NULL; after DROP PACKAGE ... CASCADE,
-- the type fallback makes compilation reach the OUT-parameter check with an
-- empty statement list.
--
SET check_function_bodies = false;
CREATE SCHEMA pkg_nil_body;
CREATE OR REPLACE PACKAGE pkg_nil_body.p AS
    TYPE t IS RECORD (a int);
END p;
/
CREATE OR REPLACE FUNCTION pkg_nil_body.f(x OUT int) RETURN pkg_nil_body.p.t IS
BEGIN
    NULL;
END;
/
RESET check_function_bodies;
DROP PACKAGE pkg_nil_body.p CASCADE;
ALTER FUNCTION pkg_nil_body.f COMPILE;
SELECT proname, prostatus
FROM pg_proc
WHERE proname = 'f' AND pronamespace = 'pkg_nil_body'::regnamespace;
DROP SCHEMA pkg_nil_body CASCADE;

--
-- Test 8: a NIL body must set fn_no_return even though add_dummy_return()
-- supplies a RETURN for the OUT parameter.  Calling the function must raise
-- "Function returned without value" rather than returning through the dummy
-- RETURN added for OUT parameters.
--
CREATE OR REPLACE FUNCTION nil_body_no_return(id integer, x OUT integer) RETURN integer IS
BEGIN
    NULL;
END;
/
DECLARE
    result integer;
    outval integer;
BEGIN
    result := nil_body_no_return(1, outval);
END;
/
DROP FUNCTION nil_body_no_return(integer, integer);

--
-- Test 9: a nested function with an OUT parameter and a non-VOID return type
-- must not inspect the last statement of a NIL body during compilation.
-- plisql_set_subprocfunc_action() calls llast() on the nested body; a body
-- consisting solely of NULL is NIL, so the check must guard it and still set
-- fn_no_return.  Calling the nested function must raise "Function returned
-- without value" rather than crash the backend while creating the outer
-- function or return through the dummy RETURN added for OUT parameters.
--
CREATE OR REPLACE FUNCTION nil_subproc_body_outer() RETURNS integer AS $$
DECLARE
    FUNCTION inner_f(y OUT int) RETURN int IS
    BEGIN
        NULL;
    END;
    r integer;
BEGIN
    RETURN inner_f(r);
END;
$$ LANGUAGE plisql;
/
DECLARE
    result integer;
BEGIN
    result := nil_subproc_body_outer();
END;
/
DROP FUNCTION nil_subproc_body_outer;
