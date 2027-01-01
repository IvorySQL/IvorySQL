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
-- Package function and object method views must survive schema/package
-- renames, schema moves, and PostgreSQL-mode planning/deparsing.
--
CREATE SCHEMA pkg_view_ren_a;
CREATE SCHEMA pkg_view_ren_b;

CREATE PACKAGE pkg_view_ren_a.p1 AS
    FUNCTION f(a integer) RETURN integer;
END;
/

CREATE PACKAGE BODY pkg_view_ren_a.p1 AS
    FUNCTION f(a integer) RETURN integer IS
    BEGIN
        RETURN a + 1;
    END;
END;
/

CREATE VIEW pkg_view_ren_a.v1 AS
    SELECT pkg_view_ren_a.p1.f(10) AS r FROM dual;

SELECT * FROM pkg_view_ren_a.v1;
SELECT pg_get_viewdef('pkg_view_ren_a.v1');

-- Schema rename
ALTER SCHEMA pkg_view_ren_a RENAME TO pkg_view_ren_a2;
SELECT * FROM pkg_view_ren_a2.v1;
SELECT pg_get_viewdef('pkg_view_ren_a2.v1');

-- Package rename (first call in the same session reports discarded package
-- state; subsequent calls must resolve the renamed package via pkgoid)
ALTER PACKAGE pkg_view_ren_a2.p1 RENAME TO p2;
SELECT * FROM pkg_view_ren_a2.v1;
SELECT * FROM pkg_view_ren_a2.v1;
SELECT pg_get_viewdef('pkg_view_ren_a2.v1');

-- Package schema move
ALTER PACKAGE pkg_view_ren_a2.p2 SET SCHEMA pkg_view_ren_b;
SELECT * FROM pkg_view_ren_a2.v1;
SELECT * FROM pkg_view_ren_a2.v1;
SELECT pg_get_viewdef('pkg_view_ren_a2.v1');

-- Deparse and explain from PostgreSQL mode
SET ivorysql.compatible_mode = pg;
SELECT pg_get_viewdef('pkg_view_ren_a2.v1');
EXPLAIN (COSTS OFF) SELECT * FROM pkg_view_ren_a2.v1;
SET ivorysql.compatible_mode = oracle;

-- Object type member method view after schema rename
CREATE TYPE pkg_view_ren_a2.my_obj AS OBJECT (
    x integer,
    MEMBER FUNCTION dbl RETURN integer
);
CREATE TYPE BODY pkg_view_ren_a2.my_obj AS
    MEMBER FUNCTION dbl RETURN integer IS
    BEGIN
        RETURN self.x * 2;
    END;
END;
/
CREATE TABLE pkg_view_ren_a2.t_obj (o pkg_view_ren_a2.my_obj);
INSERT INTO pkg_view_ren_a2.t_obj VALUES (pkg_view_ren_a2.my_obj(21));
CREATE VIEW pkg_view_ren_a2.v_obj AS
    SELECT o.dbl() AS d FROM pkg_view_ren_a2.t_obj;

ALTER SCHEMA pkg_view_ren_a2 RENAME TO pkg_view_ren_a3;
SELECT * FROM pkg_view_ren_a3.v_obj;
SELECT pg_get_viewdef('pkg_view_ren_a3.v_obj');

DROP SCHEMA pkg_view_ren_a3 CASCADE;
DROP SCHEMA pkg_view_ren_b CASCADE;
