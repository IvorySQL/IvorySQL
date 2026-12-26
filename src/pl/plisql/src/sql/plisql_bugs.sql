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


-- Test 6: An error raised from inside an exception handler must not leave
-- exception_handling_estate pointing at a dead PL/iSQL stack frame.
DO $$
BEGIN
  BEGIN
    RAISE EXCEPTION 'inner boom';
  EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'rethrow from handler';
  END;
END;
$$;
SELECT sys.ora_format_error_stack() IS NULL AS error_stack_is_null FROM dual;

-- Test 7: Unwinding through nested exception handlers must restore the
-- previous exception_handling_estate at each level.
DO $$
BEGIN
  BEGIN
    RAISE EXCEPTION 'outer boom';
  EXCEPTION WHEN OTHERS THEN
    BEGIN
      RAISE EXCEPTION 'inner boom';
    EXCEPTION WHEN OTHERS THEN
      RAISE EXCEPTION 'rethrow from nested handler';
    END;
  END;
END;
$$;
SELECT sys.ora_format_error_stack() IS NULL AS error_stack_is_null FROM dual;

-- Test 8: A subsequent handler still observes its own error stack after the
-- aborted handlers have been unwound.
DO $$
DECLARE
  v text;
BEGIN
  BEGIN
    RAISE EXCEPTION 'after rethrow';
  EXCEPTION WHEN OTHERS THEN
    v := sys.ora_format_error_stack();
    IF v LIKE '%after rethrow%' THEN
      RAISE NOTICE 'handler after rethrow: OK';
    ELSE
      RAISE NOTICE 'handler after rethrow: FAILED (%)', coalesce(v, '<NULL>');
    END IF;
  END;
END;
$$;

-- Test 9: A rethrow from an inner handler can be caught by an enclosing handler.
-- The enclosing handler must observe the propagated error through the
-- DBMS_UTILITY package wrapper and restore state after returning normally.
DO $$
DECLARE
  v text;
BEGIN
  BEGIN
    BEGIN
      RAISE EXCEPTION 'inner boom';
    EXCEPTION WHEN OTHERS THEN
      RAISE EXCEPTION 'caught by outer handler';
    END;
  EXCEPTION WHEN OTHERS THEN
    v := DBMS_UTILITY.FORMAT_ERROR_STACK;
    IF v LIKE '%caught by outer handler%' THEN
      RAISE NOTICE 'outer handler: OK';
    ELSE
      RAISE NOTICE 'outer handler: FAILED (%)', coalesce(v, '<NULL>');
    END IF;
  END;
END;
$$;
SELECT sys.ora_format_error_stack() IS NULL AS error_stack_is_null FROM dual;

-- Test 10: Direct named PL/iSQL function whose exception handler raises.
CREATE OR REPLACE FUNCTION test_bug4607_func_rethrow() RETURN NUMBER IS
BEGIN
  BEGIN
    RAISE EXCEPTION 'inner in function';
  EXCEPTION WHEN OTHERS THEN
    RAISE EXCEPTION 'rethrow in function';
  END;
  RETURN 1;
END;
/
SELECT test_bug4607_func_rethrow() AS result FROM dual;
SELECT sys.ora_format_error_stack() IS NULL AS error_stack_is_null FROM dual;
DROP FUNCTION test_bug4607_func_rethrow;

-- Test 11: A handler calling another PL/iSQL function that raises must restore
-- the caller's exception_handling_estate while both function frames unwind.
CREATE OR REPLACE FUNCTION test_bug4607_helper_raise() RETURN NUMBER IS
BEGIN
  RAISE EXCEPTION 'helper boom';
END;
/
DO $$
DECLARE
  v number;
BEGIN
  BEGIN
    RAISE EXCEPTION 'inner boom';
  EXCEPTION WHEN OTHERS THEN
    v := test_bug4607_helper_raise();
  END;
END;
$$;
SELECT sys.ora_format_error_stack() IS NULL AS error_stack_is_null FROM dual;
DROP FUNCTION test_bug4607_helper_raise;
