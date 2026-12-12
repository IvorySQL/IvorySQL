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
-- Param evaluation use-after-free / corruption tests across nested subprograms
-- and package variable mutations.
--

-- Self-assignment of varlena (NUMBER, TEXT, VARCHAR2) via plisql_param_eval_var_check
CREATE OR REPLACE FUNCTION test_uaf_self_assign() RETURN TEXT AS
    v_sum NUMBER := 30;
    v_other NUMBER := 99999;
    v_txt TEXT := 'abcdef';
    v_vc  VARCHAR2(100) := 'world';
    FUNCTION get_num(x NUMBER) RETURN NUMBER IS BEGIN RETURN x * 3; END;
    FUNCTION get_len RETURN INT IS BEGIN RETURN 3; END;
    FUNCTION get_x RETURN TEXT IS BEGIN RETURN 'X'; END;
BEGIN
    v_sum := v_sum + get_num(10);
    v_txt := substr(v_txt, 1, get_len());
    v_vc  := v_vc || get_x();
    RETURN v_sum::text || '|' || v_txt || '|' || v_vc;
END;
/
SELECT test_uaf_self_assign() AS result FROM dual;
DROP FUNCTION test_uaf_self_assign;

-- Mid-expression mutation of enclosing varlena variable
CREATE OR REPLACE FUNCTION test_uaf_mid_expr_mutation() RETURN TEXT AS
    v_txt TEXT := 'before';
    FUNCTION mutate RETURN TEXT IS
    BEGIN
        v_txt := 'after';
        RETURN '|';
    END;
BEGIN
    v_txt := v_txt || mutate() || v_txt;
    RETURN v_txt;
END;
/
SELECT test_uaf_mid_expr_mutation() AS result FROM dual;
DROP FUNCTION test_uaf_mid_expr_mutation;

-- Expanded arrays: RO read, TRANSFER self-assignment, and INPLACE (EXCEPTION block)
CREATE OR REPLACE FUNCTION test_uaf_expanded_arrays() RETURN TEXT AS
    v_arr  INT[] := ARRAY[10, 20, 30];
    v_arr2 INT[] := ARRAY[999, 888, 777];
    v_out  INT[];
    FUNCTION get_40 RETURN INT IS BEGIN RETURN 40; END;
    FUNCTION get_arr_len RETURN INT IS
    BEGIN
        RETURN COALESCE(array_length(v_arr, 1), -1);
    END;
BEGIN
    v_arr[1] := 11;
    v_arr2[1] := 998;

    -- plisql_param_eval_var_ro on expanded array
    v_out := array_append(v_arr, get_40());

    -- Self-assignment where nested subprogram inspects the target array
    -- (must not clear v_arr to NULL via TRANSFER before get_arr_len() runs)
    v_arr := array_append(v_arr, get_arr_len());

    -- Self-assignment inside an EXCEPTION block (INPLACE path)
    BEGIN
        v_arr := array_append(v_arr, get_40());
    EXCEPTION WHEN OTHERS THEN
        RETURN 'err';
    END;

    RETURN v_out::text || '|' || v_arr::text;
END;
/
SELECT test_uaf_expanded_arrays() AS result FROM dual;
DROP FUNCTION test_uaf_expanded_arrays;

-- Fixed-length pass-by-reference (INTERVAL DAY TO SECOND), record field, and whole record
CREATE OR REPLACE FUNCTION test_uaf_byref_and_record() RETURN TEXT AS
    TYPE rec_t IS RECORD (s TEXT, n INT);
    v_iv   INTERVAL DAY TO SECOND := INTERVAL '5 03:00:00' DAY TO SECOND;
    v_iv2  INTERVAL DAY TO SECOND := INTERVAL '99 00:00:00' DAY TO SECOND;
    v_rec  rec_t;
    v_rec2 rec_t;
    v_cmp  TEXT;
    v_fld  TEXT;
    v_sum  INTERVAL DAY TO SECOND;
    FUNCTION get_1h RETURN INTERVAL DAY TO SECOND IS
    BEGIN
        RETURN INTERVAL '0 01:00:00' DAY TO SECOND;
    END;
    FUNCTION get_3 RETURN INT IS BEGIN RETURN 3; END;
    FUNCTION get_other RETURN rec_t IS
        r rec_t;
    BEGIN
        r.s := 'second';
        r.n := 2;
        RETURN r;
    END;
BEGIN
    v_rec.s := 'abcdef';
    v_rec.n := 1;
    v_rec2.s := 'second';
    v_rec2.n := 2;

    v_sum := v_iv + get_1h();
    v_fld := substr(v_rec.s, 1, get_3());
    IF v_rec = get_other() THEN
        v_cmp := 'EQUAL';
    ELSE
        v_cmp := 'NOT_EQUAL';
    END IF;

    RETURN v_sum::text || '|' || v_fld || '|' || v_cmp;
END;
/
SELECT test_uaf_byref_and_record() AS result FROM dual;
DROP FUNCTION test_uaf_byref_and_record;

-- Non-simple SQL SELECT ... INTO query referencing local variables alongside nested subprograms
CREATE OR REPLACE FUNCTION test_uaf_nonsimple_query() RETURN TEXT AS
    v_txt  TEXT := 'abcdef';
    v_txt2 TEXT := 'ZZZZZZ';
    v_arr  INT[] := ARRAY[10, 20, 30];
    v_arr2 INT[] := ARRAY[999, 888, 777];
    v_iv   INTERVAL DAY TO SECOND := INTERVAL '5 03:00:00' DAY TO SECOND;
    v_iv2  INTERVAL DAY TO SECOND := INTERVAL '99 00:00:00' DAY TO SECOND;
    v_o1   TEXT;
    v_o2   TEXT;
    v_o3   TEXT;
    FUNCTION get_3 RETURN INT IS BEGIN RETURN 3; END;
    FUNCTION get_1h RETURN INTERVAL DAY TO SECOND IS
    BEGIN
        RETURN INTERVAL '0 01:00:00' DAY TO SECOND;
    END;
BEGIN
    v_arr[1] := 11;
    v_arr2[1] := 998;
    SELECT substr(v_txt, 1, get_3()),
           array_append(v_arr, get_3())::text,
           (v_iv + get_1h())::text
      INTO v_o1, v_o2, v_o3
      FROM dual;
    RETURN v_o1 || '|' || v_o2 || '|' || v_o3;
END;
/
SELECT test_uaf_nonsimple_query() AS result FROM dual;
DROP FUNCTION test_uaf_nonsimple_query;

-- Multi-row SRF queries (ProjectSet & FunctionScan) with local array in a
-- function declaring a nested subprogram, plus read-only subscript loop
CREATE OR REPLACE FUNCTION test_uaf_srf_multirow() RETURN TEXT AS
    v_arr  INT[] := ARRAY[10, 20, 30, 40, 50];
    v_o1   TEXT;
    v_o2   TEXT;
    v_sum  INT := 0;
    FUNCTION helper RETURN INT IS BEGIN RETURN 1; END;
BEGIN
    v_arr[1] := 11;
    SELECT string_agg(x::text, ',') INTO v_o1
      FROM (SELECT unnest(v_arr) x FROM dual) s;
    SELECT string_agg(x::text, ',') INTO v_o2
      FROM unnest(v_arr) x;
    FOR i IN 1..array_length(v_arr, 1) LOOP
        v_sum := v_sum + v_arr[i];
    END LOOP;
    RETURN v_o1 || '|' || v_o2 || '|' || v_sum::text;
END;
/
SELECT test_uaf_srf_multirow() AS result FROM dual;
DROP FUNCTION test_uaf_srf_multirow;

-- Trigger promise parameters (TG_NAME via plisql_param_eval_generic and
-- TG_ARGV via plisql_param_eval_generic_ro) alongside nested subprogram calls
CREATE TABLE test_uaf_trig_tbl(id INT, info TEXT);
CREATE OR REPLACE FUNCTION test_uaf_trig_fn() RETURNS TRIGGER AS $$
DECLARE
    v_name_ok  BOOLEAN;
    v_argv_out TEXT;
    FUNCTION get_expected_name RETURN NAME IS
    BEGIN
        RETURN 'test_uaf_trig'::name;
    END;
    FUNCTION get_extra_arg RETURN TEXT IS
    BEGIN
        RETURN 'extra';
    END;
BEGIN
    v_name_ok := (TG_NAME = get_expected_name());
    v_argv_out := array_append(TG_ARGV, get_extra_arg())::text;
    NEW.info := v_name_ok::text || '|' || v_argv_out;
    RETURN NEW;
END;
$$ LANGUAGE plisql;
/
CREATE TRIGGER test_uaf_trig
    BEFORE INSERT ON test_uaf_trig_tbl
    FOR EACH ROW EXECUTE PROCEDURE test_uaf_trig_fn('arg1', 'arg2');
INSERT INTO test_uaf_trig_tbl(id) VALUES (1);
SELECT id, info FROM test_uaf_trig_tbl;
DROP TRIGGER test_uaf_trig ON test_uaf_trig_tbl;
DROP FUNCTION test_uaf_trig_fn();
DROP TABLE test_uaf_trig_tbl;

-- Package globals mutated mid-expression (both inside package and from standalone function)
CREATE OR REPLACE PACKAGE pkg_param_eval_uaf IS
    TYPE rec_t IS RECORD (s TEXT, n INT);
    g_rec rec_t;
    g_iv  INTERVAL DAY TO SECOND;
    g_arr INT[];
    FUNCTION mutate_rec RETURN INT;
    FUNCTION mutate_iv RETURN INTERVAL DAY TO SECOND;
    FUNCTION mutate_arr RETURN INT;
    FUNCTION run_in_pkg RETURN TEXT;
END;
/
CREATE OR REPLACE PACKAGE BODY pkg_param_eval_uaf IS
    FUNCTION mutate_rec RETURN INT IS
    BEGIN
        g_rec.s := 'overwritten_string_value';
        g_rec.n := 999;
        RETURN 3;
    END;
    FUNCTION mutate_iv RETURN INTERVAL DAY TO SECOND IS
    BEGIN
        g_iv := INTERVAL '99 00:00:00' DAY TO SECOND;
        RETURN INTERVAL '0 01:00:00' DAY TO SECOND;
    END;
    FUNCTION mutate_arr RETURN INT IS
    BEGIN
        g_arr := ARRAY[999, 888];
        RETURN 40;
    END;
    FUNCTION run_in_pkg RETURN TEXT IS
        v1 TEXT;
        v2 TEXT;
        v3 TEXT;
        v4 TEXT;
        v_sum INT := 0;
    BEGIN
        g_rec.s := 'abcdef';
        g_rec.n := 1;
        v1 := substr(g_rec.s, 1, mutate_rec());

        g_iv := INTERVAL '5 03:00:00' DAY TO SECOND;
        v2 := (g_iv + mutate_iv())::text;

        g_arr := ARRAY[10, 20, 30, 40];
        g_arr[1] := 11;
        FOR i IN 1..array_length(g_arr, 1) LOOP
            v_sum := v_sum + g_arr[i];
        END LOOP;
        SELECT string_agg(x::text, ',') INTO v4
          FROM (SELECT unnest(g_arr) x FROM dual) s;
        v3 := array_append(g_arr, mutate_arr())::text;

        RETURN v1 || '|' || v2 || '|' || v3 || '|' || v4 || '|' || v_sum::text;
    END;
END;
/
SELECT pkg_param_eval_uaf.run_in_pkg() AS result FROM dual;

CREATE OR REPLACE FUNCTION test_ext_pkg_mutator() RETURN INT AS
BEGIN
    pkg_param_eval_uaf.g_arr := ARRAY[777, 666];
    RETURN 50;
END;
/

CREATE OR REPLACE FUNCTION test_standalone_pkg_param_uaf() RETURN TEXT AS
    v1 TEXT;
    v2 TEXT;
    v3 TEXT;
    v4 TEXT;
BEGIN
    pkg_param_eval_uaf.g_rec.s := 'abcdef';
    pkg_param_eval_uaf.g_rec.n := 1;
    v1 := substr(pkg_param_eval_uaf.g_rec.s, 1, pkg_param_eval_uaf.mutate_rec());

    pkg_param_eval_uaf.g_iv := INTERVAL '5 03:00:00' DAY TO SECOND;
    v2 := (pkg_param_eval_uaf.g_iv + pkg_param_eval_uaf.mutate_iv())::text;

    pkg_param_eval_uaf.g_arr := ARRAY[10, 20, 30];
    pkg_param_eval_uaf.g_arr[1] := 11;
    v3 := array_append(pkg_param_eval_uaf.g_arr, pkg_param_eval_uaf.mutate_arr())::text;

    pkg_param_eval_uaf.g_arr := ARRAY[1, 2, 3];
    pkg_param_eval_uaf.g_arr[1] := 9;
    v4 := array_append(pkg_param_eval_uaf.g_arr, test_ext_pkg_mutator())::text;

    RETURN v1 || '|' || v2 || '|' || v3 || '|' || v4;
END;
/
SELECT test_standalone_pkg_param_uaf() AS result FROM dual;
DROP FUNCTION test_standalone_pkg_param_uaf;
DROP FUNCTION test_ext_pkg_mutator;
DROP PACKAGE pkg_param_eval_uaf;
