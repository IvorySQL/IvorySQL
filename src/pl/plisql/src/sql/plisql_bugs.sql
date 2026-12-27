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

-- Number Oracle bind variables in a WITH clause before the outer statement.
CREATE TEMP TABLE bind_order (id int, amount int);
INSERT INTO bind_order VALUES (1, 10), (2, 20);
DO $$
DECLARE
    k int;
    v int;
BEGIN
    EXECUTE 'WITH src AS (SELECT :a AS x FROM dual)
             SELECT x, :b FROM src'
        INTO k, v USING 1, 2;
    RAISE NOTICE 'select: %, %', k, v;

    EXECUTE 'WITH src AS (SELECT :a AS x FROM dual)
             INSERT INTO bind_order SELECT x, :b FROM src RETURNING id, amount'
        INTO k, v USING 3, 30;
    RAISE NOTICE 'insert: %, %', k, v;

    EXECUTE 'WITH src AS (SELECT :a AS x FROM dual)
             UPDATE bind_order SET amount = :b WHERE id = (SELECT x FROM src)
             RETURNING id, amount'
        INTO k, v USING 1, 2;
    RAISE NOTICE 'update: %, %', k, v;

    EXECUTE 'WITH src AS (SELECT :a AS x FROM dual)
             DELETE FROM bind_order WHERE id = (SELECT x FROM src) AND amount >= :b
             RETURNING id, amount'
        INTO k, v USING 1, 2;
    RAISE NOTICE 'delete: %, %', k, v;

    EXECUTE 'WITH src AS (SELECT :a AS x FROM dual)
             SELECT x FROM src UNION ALL SELECT :b FROM dual
             ORDER BY 1 OFFSET :c ROWS'
        INTO k USING 11, 22, 1;
    RAISE NOTICE 'offset: %', k;

    EXECUTE 'WITH src AS (SELECT :id AS id FROM dual)
             INSERT INTO bind_order SELECT id, 20 FROM src RETURNING id, :tag'
        INTO k, v USING 5, 101;
    RAISE NOTICE 'stored id and tag: %, %', k, v;

    EXECUTE 'SELECT count(*), min(id) FROM
             (SELECT :a AS id FROM dual UNION ALL SELECT :b FROM dual
              ORDER BY id FETCH FIRST :n ROWS ONLY) s'
        INTO k, v USING 7, 8, 1;
    RAISE NOTICE 'row count and first id: %, %', k, v;

    EXECUTE 'SELECT id FROM bind_order WHERE id < 5 ORDER BY id OFFSET :skip ROWS FETCH FIRST :n ROWS ONLY'
        INTO k USING 1, 2;
    EXECUTE 'SELECT id FROM bind_order WHERE id < 5 ORDER BY id LIMIT :n OFFSET :skip'
        INTO v USING 2, 1;
    RAISE NOTICE 'page: %, %', k, v;

    EXECUTE 'SELECT id FROM bind_order WHERE id < 5 ORDER BY id
             OFFSET :skip LIMIT (ARRAY[:n])[1]'
        INTO k USING 1, 2;
    EXECUTE 'SELECT id FROM bind_order WHERE id < 5 ORDER BY id
             LIMIT :n OFFSET (ARRAY[:skip])[1]'
        INTO v USING 2, 1;
    RAISE NOTICE 'array limits: %, %', k, v;
END;
$$;
DROP TABLE bind_order;
