--
-- Oracle join (+) operator test queries
--

-- Create test tables
CREATE TABLE t1 (
    c1 NUMBER PRIMARY KEY,
    c2 VARCHAR2(50)
);

CREATE TABLE t2 (
    c1 NUMBER PRIMARY KEY,
    c2 VARCHAR2(50),
    c3 NUMBER
);

CREATE TABLE t3 (
    c1 NUMBER,
    c2 NUMBER,
    c3 VARCHAR2(50)
);

-- Insert sample data
INSERT INTO t1 VALUES (10, 't1_a');
INSERT INTO t1 VALUES (20, 't1_b');
INSERT INTO t1 VALUES (30, 't1_c');
INSERT INTO t1 VALUES (40, 't1_d');

INSERT INTO t2 VALUES (1, 't2_a', 10);
INSERT INTO t2 VALUES (2, 't2_b', 10);
INSERT INTO t2 VALUES (3, 't2_c', 20);
INSERT INTO t2 VALUES (4, 't2_d', NULL);
INSERT INTO t2 VALUES (5, 't2_e', 50);

INSERT INTO t3 VALUES (1, 1, 't3_a');
INSERT INTO t3 VALUES (2, 2, 't3_b');
INSERT INTO t3 VALUES (3, 99, 't3_c');

-- Test: Basic left outer join (+ on right side)
SELECT t2.c2 AS t2_c2, t1.c2 AS t1_c2
FROM t2, t1
WHERE t2.c3 = t1.c1(+)
ORDER BY t2.c2;

-- Test: Basic left outer join (+ on right side) with spaces and comments between the operator
SELECT t2.c2 AS t2_c2, t1.c2 AS t1_c2
FROM t2, t1
WHERE t2.c3 = t1.c1(  + -- comment
)
ORDER BY t2.c2;

-- Test: Filtered left outer join
SELECT t2.c2 AS t2_c2, t1.c2 AS t1_c2
FROM t2, t1
WHERE t2.c3 = t1.c1(+)
AND t2.c2 LIKE 't2_a%'
ORDER BY t2.c2;

-- Test: Multiple conditions with left outer join
SELECT t2.c2 AS t2_c2, t1.c2 AS t1_c2
FROM t2, t1
WHERE t2.c3 = t1.c1(+)
AND (t2.c2 IN ('t2_a', 't2_c', 't2_d') OR t1.c2 = 't1_a')
ORDER BY t2.c2;

-- Test: Basic right outer join (+ on left side)
SELECT t1.c2 AS t1_c2, t2.c2 AS t2_c2
FROM t2, t1
WHERE t2.c3(+) = t1.c1;

-- Test: Filtered right outer join
SELECT t1.c2 AS t1_c2, t2.c2 AS t2_c2
FROM t2, t1
WHERE t2.c3(+) = t1.c1
AND t1.c2 = 't1_c';

-- Test: Complex WHERE clause with right outer join
SELECT t1.c2 AS t1_c2, t2.c2 AS t2_c2
FROM t2, t1
WHERE t2.c3(+) = t1.c1
AND (t1.c2 IN ('t1_a', 't1_b') OR t2.c2 IS NULL)
ORDER BY t1.c2;

-- AGGREGATION TESTS WITH OUTER JOINS
-- Test: Row count per t1 row using right outer join
SELECT t1.c2 AS t1_c2, COUNT(t2.c1) AS t2_count
FROM t2, t1
WHERE t2.c3(+) = t1.c1
GROUP BY t1.c2
ORDER BY t1.c2;

-- Test: Complex filtering with outer join
SELECT t2.c2 AS t2_c2, t1.c2 AS t1_c2
FROM t2, t1
WHERE t2.c3 = t1.c1(+)
AND (t1.c2 = 't1_a' OR t2.c3 IS NULL)
ORDER BY t2.c2;

-- EDGE CASE TESTS
-- Test: Multiple outer joins

SELECT t2.c2 AS t2_c2, t1.c2 AS t1_c2, t3.c3 AS t3_c3
FROM t2, t1, t3
WHERE t2.c3 = t1.c1(+)
AND t2.c1 = t3.c2(+)
ORDER BY t2.c2;

SELECT t2.c2, t1.c2
FROM t2, t1
WHERE t2.c3 = t1.c1(+) AND t1.c2(+) = 't1_a'
ORDER BY t2.c2;

SELECT t2.c2, t1.c2
FROM t2, t1
WHERE t2.c3 = t1.c1(+) AND t1.c2(+) IS NULL
ORDER BY t2.c2;

SELECT t2.c2, t1.c2
FROM t2, t1
WHERE t2.c3 = t1.c1(+) + 0
ORDER BY t2.c2;

SELECT t2.c2, t1.c2
FROM t2, t1
WHERE t2.c2 = upper(t1.c2(+))
ORDER BY t2.c2;

SELECT t3.c3, t1.c2, t2.c2 FROM t1 JOIN t2 ON t1.c1 = t2.c3, t3 WHERE t2.c1 = t3.c2(+);
SELECT count(*) FROM (t1 CROSS JOIN t3), t2 WHERE t2.c3 = t1.c1(+);
SELECT t1.c2(+) FROM t1;
SELECT count(*) FROM t2, t1 WHERE t1.c1(+) IN (10, 20);
SELECT count(*) FROM t2, t1 WHERE t2.c3 = t1.c1(+) AND t1.c1(+) NOT BETWEEN 1 AND 5;
SELECT t1.c2, t2.c2, t3.c3 FROM t1, t2, t3 WHERE t1.c1 = t2.c3(+) AND t3.c1 = t2.c1(+) ORDER BY 1, 2, 3;

-- NON-RELATION FROM ITEM TESTS
-- These exercise get_orajoin_fromclause_node(): the (+) join operand is
-- a CTE / VALUES list / subquery / set-returning function, none of which
-- have a usable pg_class relid, so the original FROM node must be
-- preserved rather than rebuilt from relid.

-- Test: Oracle join operator with a CTE as the (+) operand (RTE_CTE)
WITH t1_cte AS (
    SELECT c1, c2 FROM t1
)
SELECT t2.c2 AS t2_c2, t1_cte.c2 AS t1_cte_c2
FROM t2, t1_cte
WHERE t2.c3 = t1_cte.c1(+)
ORDER BY t2.c2;

-- Test: Oracle join operator with the CTE on the (+) side itself
WITH t2_cte AS (
    SELECT c1, c2, c3 FROM t2
)
SELECT t1.c2 AS t1_c2, t2_cte.c2 AS t2_cte_c2
FROM t2_cte, t1
WHERE t2_cte.c3(+) = t1.c1
ORDER BY t1.c2;

-- Test: Oracle join operator with a VALUES list as the (+) operand (RTE_VALUES)
SELECT t2.c2 AS t2_c2, v.v_c2 AS v_c2
FROM t2, (VALUES (10, 't1_a'), (20, 't1_b'), (30, 't1_c'), (40, 't1_d')) AS v(v_c1, v_c2)
WHERE t2.c3 = v.v_c1(+)
ORDER BY t2.c2;

-- Test: Oracle join operator with a subquery as the (+) operand (RTE_SUBQUERY)
SELECT t2.c2 AS t2_c2, s.c2 AS s_c2
FROM t2, (SELECT c1, c2 FROM t1) s
WHERE t2.c3 = s.c1(+)
ORDER BY t2.c2;

-- Test: Oracle join operator with a set-returning function as the (+) operand (RTE_FUNCTION)
CREATE OR REPLACE FUNCTION t1_rows() RETURNS TABLE(c1 NUMBER, c2 VARCHAR2(50)) AS
$$
BEGIN
    RETURN QUERY SELECT t1.c1, t1.c2 FROM t1;
END;
$$ LANGUAGE plpgsql;
/

SELECT t2.c2 AS t2_c2, f.c2 AS f_c2
FROM t2, t1_rows() AS f
WHERE t2.c3 = f.c1(+)
ORDER BY t2.c2;

-- Test: Multiple non-relation operands combined in one query (CTE + subquery)
WITH t3_cte AS (
    SELECT c1, c2, c3 FROM t3
)
SELECT t2.c2 AS t2_c2, s.c2 AS t1_c2, t3_cte.c3 AS t3_c3
FROM t2, (SELECT c1, c2 FROM t1) s, t3_cte
WHERE t2.c3 = s.c1(+)
AND t2.c1 = t3_cte.c2(+)
ORDER BY t2.c2;

-- JOIN GRAPH IDENTITY TESTS
-- These exercise extractOraJoins()'s graph-by-rtindex construction:
-- multiple predicates for the same relation pair, independent join pairs
-- in a single query, and repeated aliases of the same relation.

CREATE TABLE t4 (
    id NUMBER,
    code NUMBER,
    label VARCHAR2(50)
);

CREATE TABLE t5 (
    id NUMBER,
    code NUMBER,
    label VARCHAR2(50)
);

INSERT INTO t4 VALUES (1, 100, 't4_a');
INSERT INTO t4 VALUES (2, 200, 't4_b');
INSERT INTO t4 VALUES (3, 300, 't4_c');

INSERT INTO t5 VALUES (1, 100, 't5_a');   -- id AND code both match t4 row 1
INSERT INTO t5 VALUES (2, 999, 't5_b');   -- id matches t4 row 2, code does not
INSERT INTO t5 VALUES (4, 400, 't5_d');   -- matches nothing in t4

-- Test: Two (+) predicates for the SAME relation pair must fold into one
-- JoinExpr ON clause (id AND code both required), not create a second
-- JoinExpr that reintroduces t5 as a duplicate operand.
-- Expected: t4_a -> t5_a (both columns match); t4_b -> NULL (code 200 !=
-- 999, so despite id matching this must NOT be treated as a match);
-- t4_c -> NULL (no id match at all).
SELECT t4.label AS t4_label, t5.label AS t5_label
FROM t4, t5
WHERE t4.id = t5.id(+)
AND t4.code = t5.code(+)
ORDER BY t4.label;

-- Test: Two INDEPENDENT (+) join pairs in the same query must not be
-- chained onto each other. (t4 outer-joined to t5) and (t1 preserved,
-- t2 outer-joined) are unrelated pairs; since nothing connects the two
-- groups, they combine as an implicit cross join between the two
-- outer-join results -- exactly like an ordinary comma-separated FROM
-- list would, just with each pair independently outer-joined.
-- Expected: 3 rows from the t4/t5 outer join (t4_a/t5_a, t4_b/NULL,
-- t4_c/NULL) crossed with 5 rows from the t1/t2 outer join (t1_a paired
-- with both t2 rows whose c3=10, t1_b/t2_c, t1_c/NULL, t1_d/NULL) = 15
-- rows total. What matters here is that the query parses and executes
-- without error and without either pair leaking rows/aliases into the
-- other -- not any specific row ordering within the 15.
SELECT t4.label AS t4_label, t5.label AS t5_label,
       t1.c2 AS t1_c2, t2.c2 AS t2_c2
FROM t4, t5, t1, t2
WHERE t4.id = t5.id(+)
AND t1.c1 = t2.c3(+)
ORDER BY t4.label, t1.c2, t2.c2;

-- Test: Self join using two aliases of the same relation. Alias identity
-- (rtindex), not relation name, must distinguish "a" from "b" -- both
-- have relname 't1', which the old relname-based logic would confuse.
-- Expected: t1_a has no predecessor row (c1-10 = 0, no match) -> NULL;
-- t1_b's predecessor is t1_a; t1_c's predecessor is t1_b; t1_d's
-- predecessor is t1_c.
SELECT a.c2 AS a_c2, b.c2 AS prev_c2
FROM t1 a, t1 b
WHERE b.c1(+) = a.c1 - 10
ORDER BY a.c1;

-- SCHEMA-QUALIFIED COLUMN REFERENCE TESTS
-- These exercise the parse_expr.c fix: OraJoinState must be populated in
-- the three-part (schema.table.col) and four-part (db.schema.table.col)
-- ColumnRef resolution branches too, not just the one-part/two-part
-- cases, or a predicate like "t2.c3 = public.t1.c1(+)" silently falls
-- through to an ordinary WHERE condition instead of becoming a join.

-- Test: three-part reference (schema.table.col) as the (+) operand.
-- Expected: identical to the very first basic-left-outer-join test,
-- since public.t1 is the same table as t1.
-- t2_a -> t1_a, t2_b -> t1_a, t2_c -> t1_b, t2_d -> NULL, t2_e -> NULL
SELECT t2.c2 AS t2_c2, t1.c2 AS t1_c2
FROM t2, t1
WHERE t2.c3 = public.t1.c1(+)
ORDER BY t2.c2;

-- Test: three-part reference marked with (+) on the LEFT side (right
-- outer join), and the other operand also three-part qualified.
-- Expected: t1_a matches two t2 rows (c3=10 twice) so it appears twice;
-- t1_b -> t2_c; t1_c and t1_d have no matching t2 row -> NULL.
SELECT t1.c2 AS t1_c2, t2.c2 AS t2_c2
FROM t2, t1
WHERE public.t2.c3(+) = public.t1.c1
ORDER BY t1.c2;

-- Test: four-part reference (database.schema.table.col) as the (+)
-- operand. The database name isn't known ahead of time, so this builds
-- the query dynamically with current_database() and captures the result
-- in a temp table for display, rather than hardcoding a database name.
-- Expected result set: same as the three-part test above.
DO $$
DECLARE
    dbname text := current_database();
BEGIN
    EXECUTE format($f$
        CREATE TEMP TABLE fourpart_orajoin_result AS
        SELECT t2.c2 AS t2_c2, t1.c2 AS t1_c2
        FROM t2, t1
        WHERE t2.c3 = %I.public.t1.c1(+)
        ORDER BY t2.c2
    $f$, dbname);
END $$;

SELECT * FROM fourpart_orajoin_result;
DROP TABLE fourpart_orajoin_result;

--OR/NOT rejection, pair-direction conflict detection, and the multi-table chain refold
-- Test: (+) inside OR must throw error
SELECT t2.c2, t1.c2
FROM t2, t1
WHERE t2.c3 = t1.c1(+) OR t2.c2 = 't2_a';

-- Test: (+) inside NOT must throw error
SELECT t1.c2, t2.c2
FROM t1, t2
WHERE NOT (t2.c3 = t1.c1(+))
ORDER BY t1.c2;

-- Test: A top-level OR with no (+) at all must still filter correctly
SELECT t2.c2, t2.c3
FROM t2
WHERE t2.c1 = 1 OR t2.c1 = 2
ORDER BY t2.c2;

-- Test:Conflicting outer-join direction for the same pair must throw error
SELECT t4.label, t5.label
FROM t4, t5
WHERE t4.id = t5.id(+)
AND t4.code(+) = t5.code
ORDER BY t4.label;

-- Test:Three-table chain where a later predicate must refold into the first pair, not the second
-- Needs fresh data to make it unambiguous:
CREATE TABLE ta (id NUMBER, code NUMBER, label VARCHAR2(50));
CREATE TABLE tb (id NUMBER, code NUMBER, ta_id NUMBER, label VARCHAR2(50));
CREATE TABLE tc (id NUMBER, tb_id NUMBER, label VARCHAR2(50));

INSERT INTO ta VALUES (1, 10, 'ta_1');
INSERT INTO ta VALUES (2, 20, 'ta_2');
INSERT INTO tb VALUES (1, 10, 1, 'tb_1');   -- matches ta_1 on id AND code
INSERT INTO tb VALUES (2, 99, 2, 'tb_2');   -- matches ta_2 on id only, not code
INSERT INTO tc VALUES (1, 1, 'tc_1');       -- matches tb_1

SELECT ta.label AS ta_label, tb.label AS tb_label, tc.label AS tc_label
FROM ta, tb, tc
WHERE ta.id = tb.ta_id(+)
AND tb.id = tc.tb_id(+)
AND ta.code = tb.code(+)
ORDER BY ta.label;

-- SELECT DISTINCT must honour (+): the DISTINCT grammar production used to
-- leave ora_join_op_exists unset, so the query silently ran as an inner
-- join. t2.c3 values 50 and NULL have no match in t1 and must still appear.
SELECT DISTINCT t2.c3
FROM t2, t1
WHERE t2.c3 = t1.c1(+)
ORDER BY t2.c3;

-- A (+) join predicate nested inside a parenthesised AND must not also be
-- left behind as a WHERE filter (which degraded the outer join to an inner
-- one). Row t2_d (c3 IS NULL) must survive, NULL-extended.
SELECT t2.c2 AS t2_c2, t1.c2 AS t1_c2
FROM t2, t1
WHERE t2.c1 <= 4 AND (t2.c3 = t1.c1(+) AND t2.c2 IS NOT NULL)
ORDER BY t2.c2;

-- "col(+) = constant" is an outer-join filter on the nullable table and
-- belongs in the ON clause, not in WHERE where it would drop the
-- NULL-extended rows.
SELECT t2.c2 AS t2_c2, t1.c2 AS t1_c2
FROM t2, t1
WHERE t2.c3 = t1.c1(+) AND t1.c2(+) = 't1_a'
ORDER BY t2.c2;

-- "t.a(+) = t.b" references a single table: an outer-join filter, not a
-- self-join of the table with itself.
SELECT t2.c2 AS t2_c2, t1.c2 AS t1_c2
FROM t2, t1
WHERE t2.c3 = t1.c1(+) AND t1.c1(+) = t1.c1
ORDER BY t2.c2;

-- A (+) inside a subquery is that subquery's own business; the outer query
-- (which has no (+) of its own) must still run normally, not be dragged
-- into the rewrite. Inner query is t3 LEFT JOIN t1 on t3.c2 = t1.c1.
SELECT t2.c2
FROM t2
WHERE t2.c1 IN (SELECT t3.c1 FROM t3, t1 WHERE t3.c2 = t1.c1(+))
ORDER BY t2.c2;

-- Several one-table (+) filters on the same nullable relation all fold
-- into that outer join's ON clause.
SELECT t2.c2 AS t2_c2, t1.c2 AS t1_c2
FROM t2, t1
WHERE t2.c3 = t1.c1(+) AND t1.c2(+) = 't1_a' AND t1.c1(+) < 100
ORDER BY t2.c2;

-- (+) on a CTE column, together with a one-table (+) filter on the CTE.
WITH t1c AS (SELECT * FROM t1)
SELECT t2.c2 AS t2_c2, t1c.c2 AS t1c_c2
FROM t2, t1c
WHERE t2.c3 = t1c.c1(+) AND t1c.c2(+) = 't1_a'
ORDER BY t2.c2;

-- "(+ n)" is a parenthesised unary plus, not the outer-join operator; the
-- lexer's (+) lookahead must not disturb it.
SELECT (+ 1) AS a, (+t2.c1) AS b
FROM t2
WHERE t2.c1 = 2 AND (+1) = 1;

\set VERBOSITY terse
-- An unresolved (+) column must raise a clean error, not crash the backend.
SELECT * FROM t1, t2 WHERE t1.c1 = t2.nosuchcol(+);

-- A bare "(+)" that is not attached to a column is a syntax error.
SELECT t2.c2 FROM t2, t1 WHERE (+) = t1.c1;

-- "( + <non-')'>" is not the (+) operator: the "(" and "+" are handed
-- back and this parses as an ordinary parenthesised unary plus.
SELECT t2.c2 FROM t2, t1
WHERE t2.c3 = t1.c1 AND (+ t1.c1) = t1.c1
ORDER BY t2.c2;

-- (+) buried inside a larger expression is rejected, not silently ignored.
SELECT t2.c2, t1.c2 FROM t2, t1 WHERE t2.c3 = t1.c1(+) + 0 ORDER BY t2.c2;
SELECT t2.c2, t1.c2 FROM t2, t1 WHERE t2.c3 = abs(t1.c1(+)) ORDER BY t2.c2;

-- (+) is not allowed outside the WHERE clause of a SELECT.
DELETE FROM t2 WHERE t2.c1 = t2.c3(+);
UPDATE t2 SET c3 = 1 WHERE t2.c1 = t2.c3(+);

-- (+) may not be combined with explicit ANSI JOIN syntax.
SELECT t2.c2, t1.c2
FROM t2 JOIN t3 ON t2.c1 = t3.c1, t1
WHERE t2.c3 = t1.c1(+);

-- (+) in HAVING is rejected.
SELECT t2.c3, count(*)
FROM t2, t1
WHERE t2.c3 = t1.c1(+)
GROUP BY t2.c3
HAVING count(t1.c1(+)) > 0;

\set VERBOSITY default

-- Outer join on correlation column is rejected under terse verbosity.
SELECT * FROM t1 WHERE EXISTS (SELECT 1 FROM t2 WHERE t2.c1 = t1.c1(+));
SELECT * FROM t1 WHERE EXISTS (SELECT 1 FROM t2 WHERE t2.c1(+) = t1.c1);

-- Outer join on correlation column is not allowed (ORA-01705)
CREATE TABLE oj_d (deptno INTEGER, dname VARCHAR2(10));
CREATE TABLE oj_e (empno INTEGER, deptno INTEGER, ename VARCHAR2(10), flag VARCHAR2(1));
CREATE TABLE oj_l (deptno INTEGER, loc VARCHAR2(10));
INSERT INTO oj_d VALUES (10, 'sales');
INSERT INTO oj_d VALUES (20, 'ops');
INSERT INTO oj_d VALUES (30, 'hr');
INSERT INTO oj_e VALUES (1, 10, 'ann', 'Y');
INSERT INTO oj_e VALUES (2, 10, 'bob', 'N');
INSERT INTO oj_e VALUES (3, 20, 'cid', 'Y');
INSERT INTO oj_e VALUES (4, NULL, 'dee', 'Y');
INSERT INTO oj_l VALUES (10, 'rome');
INSERT INTO oj_l VALUES (40, 'oslo');

SELECT l.loc FROM oj_l l, oj_d d
WHERE EXISTS (SELECT 1 FROM oj_e e WHERE e.deptno = d.deptno(+));

SELECT l.loc FROM oj_l l, oj_d d
WHERE EXISTS (SELECT 1 FROM oj_e e WHERE e.deptno(+) = d.deptno);

SELECT l.loc FROM oj_l l, oj_d d
WHERE EXISTS (SELECT 1 FROM oj_e e WHERE d.deptno(+) = 10);

SELECT l.loc FROM oj_l l, oj_d d
WHERE EXISTS (SELECT 1 FROM oj_e e WHERE d.deptno(+) IS NULL);

-- Chained outer joins with multiple conditions on nullable table
SELECT d.dname, e.ename, l.loc FROM oj_d d, oj_e e, oj_l l
WHERE d.deptno = e.deptno(+) AND e.empno = l.deptno(+) AND d.deptno = l.deptno(+)
ORDER BY 1, 2, 3;

SELECT COUNT(*) FROM oj_d d, oj_e e, oj_l l
WHERE d.deptno = e.deptno(+) AND e.empno = l.deptno(+) AND d.deptno = l.deptno(+);

-- Order B
SELECT d.dname, e.ename, l.loc FROM oj_d d, oj_e e, oj_l l
WHERE d.deptno = e.deptno(+) AND d.deptno = l.deptno(+) AND e.empno = l.deptno(+)
ORDER BY 1, 2, 3;

-- Order C
SELECT d.dname, e.ename, l.loc FROM oj_d d, oj_e e, oj_l l
WHERE e.empno = l.deptno(+) AND d.deptno = l.deptno(+) AND d.deptno = e.deptno(+)
ORDER BY 1, 2, 3;

-- Multiple preserved tables outer joined to the same nullable table
SELECT d.dname, e.ename, l.loc FROM oj_d d, oj_e e, oj_l l
WHERE d.deptno(+) = e.deptno AND d.deptno(+) = l.deptno
ORDER BY 2, 3;

SELECT COUNT(*) FROM oj_d d, oj_e e, oj_l l
WHERE d.deptno(+) = e.deptno AND d.deptno(+) = l.deptno;

-- Permutation 2: reversed predicate order
SELECT COUNT(*) FROM oj_d d, oj_e e, oj_l l
WHERE d.deptno(+) = l.deptno AND d.deptno(+) = e.deptno;

-- Permutation 3: (+) on the right side of equality
SELECT COUNT(*) FROM oj_d d, oj_e e, oj_l l
WHERE e.deptno = d.deptno(+) AND l.deptno = d.deptno(+);

-- Permutation 4: mixed (+) sides
SELECT COUNT(*) FROM oj_d d, oj_e e, oj_l l
WHERE e.deptno = d.deptno(+) AND d.deptno(+) = l.deptno;

-- Permutation 5: mixed (+) sides reversed
SELECT COUNT(*) FROM oj_d d, oj_e e, oj_l l
WHERE d.deptno(+) = e.deptno AND l.deptno = d.deptno(+);

-- Outer join with LIKE operator
SELECT d.dname, e.ename FROM oj_d d, oj_e e WHERE e.ename(+) LIKE d.dname ORDER BY 1, 2;

-- LIKE with (+) on the right operand
SELECT d.dname, e.ename FROM oj_d d, oj_e e WHERE d.dname LIKE e.ename(+) ORDER BY 1, 2;

-- Single-table LIKE filter on nullable table
SELECT d.dname, e.ename FROM oj_d d, oj_e e WHERE d.deptno = e.deptno(+) AND e.ename(+) LIKE 'a%' ORDER BY 1, 2;

-- Outer join with BETWEEN operator
SELECT d.dname, e.ename FROM oj_d d, oj_e e
WHERE e.deptno(+) BETWEEN d.deptno AND d.deptno + 5 ORDER BY 1, 2;

-- Single-table BETWEEN filter on nullable table
SELECT d.dname, e.ename FROM oj_d d, oj_e e
WHERE d.deptno = e.deptno(+) AND e.deptno(+) BETWEEN 10 AND 15 ORDER BY 1, 2;

-- Complex arithmetic join conditions referencing preserved and nullable tables
SELECT d.dname, e.ename FROM oj_d d, oj_e e
WHERE d.deptno = e.deptno(+) + 0 * d.deptno ORDER BY 1, 2;

SELECT d.dname, e.ename
FROM oj_d d, oj_e e
WHERE d.deptno = e.deptno(+) + 1 * d.deptno
ORDER BY d.deptno;

-- Outer join to a subquery must throw ORA-01799
SELECT d.dname, e.ename FROM oj_d d, oj_e e
WHERE e.deptno(+) = (SELECT MAX(deptno) FROM oj_l);

-- Valid Order D permutation of chained outer joins with shared nullable table
SELECT d.dname, e.ename, l.loc FROM oj_d d, oj_e e, oj_l l
WHERE d.deptno = l.deptno(+) AND e.empno = l.deptno(+) AND d.deptno = e.deptno(+)
ORDER BY 1, 2, 3;

-- Valid non-cyclic BETWEEN with (+) on upper bound, lower bound, and both bounds of same table
SELECT d.dname, e.ename FROM oj_d d, oj_e e
WHERE d.deptno BETWEEN 0 AND e.deptno(+)
ORDER BY 1, 2;

SELECT d.dname, e.ename FROM oj_d d, oj_e e
WHERE d.deptno BETWEEN e.deptno(+) AND 15
ORDER BY 1, 2;

SELECT d.dname, e.ename FROM oj_d d, oj_e e
WHERE d.deptno BETWEEN e.deptno(+) AND e.deptno(+) + 5
ORDER BY 1, 2;

-- Valid chained outer join with BETWEEN ... AND col(+) in reversed order
SELECT d.dname, e.ename, l.loc FROM oj_d d, oj_e e, oj_l l
WHERE e.deptno BETWEEN 0 AND l.deptno(+) AND d.deptno = e.deptno(+)
ORDER BY 1, 2, 3;

-- Invalid BETWEEN with (+) on two different tables in bounds
SELECT * FROM oj_d d, oj_e e, oj_l l
WHERE d.deptno BETWEEN e.deptno(+) AND l.deptno(+);

SELECT * FROM oj_d d, oj_e e, oj_l l
WHERE d.deptno = d.deptno AND d.deptno BETWEEN e.deptno(+) AND l.deptno(+);

-- Cyclic outer join detection: must raise clean syntax error (no SIGSEGV / XX000)
-- 2-table cycles and reversed orders
SELECT * FROM oj_d d, oj_e e
WHERE d.deptno = e.deptno(+) AND e.deptno = d.deptno(+);
\echo :SQLSTATE

SELECT * FROM oj_d d, oj_e e
WHERE d.deptno(+) = e.deptno AND e.deptno(+) = d.deptno;

SELECT * FROM oj_d d, oj_e e
WHERE d.deptno = e.deptno(+) AND e.deptno BETWEEN 0 AND d.deptno(+);

-- 3-table plain '=' cycles, reversed order, and COALESCE
SELECT * FROM oj_d d, oj_e e, oj_l l
WHERE d.deptno = e.deptno(+) AND e.deptno = l.deptno(+) AND l.deptno = d.deptno(+);
\echo :SQLSTATE

SELECT * FROM oj_d d, oj_e e, oj_l l
WHERE l.deptno = d.deptno(+) AND e.deptno = l.deptno(+) AND d.deptno = e.deptno(+);

SELECT * FROM oj_d d, oj_e e, oj_l l
WHERE COALESCE(d.deptno, 0) = e.deptno(+)
  AND COALESCE(e.deptno, 0) = l.deptno(+)
  AND COALESCE(l.deptno, 0) = d.deptno(+);

-- 4-table and 5-table cycles including BETWEEN shared-nullable cycles
CREATE TEMP TABLE oc1 (id int);
CREATE TEMP TABLE oc2 (id int);
CREATE TEMP TABLE oc3 (id int);
CREATE TEMP TABLE oc4 (id int);
CREATE TEMP TABLE oc5 (id int);
INSERT INTO oc1 VALUES (1), (2);
INSERT INTO oc2 VALUES (1);
INSERT INTO oc3 VALUES (1);
INSERT INTO oc4 VALUES (1), (3);
INSERT INTO oc5 VALUES (1);

SELECT * FROM oc1, oc2, oc3, oc4, oc5
WHERE oc1.id = oc2.id(+) AND oc2.id = oc3.id(+) AND oc3.id = oc4.id(+)
  AND oc4.id BETWEEN 0 AND oc2.id(+) AND oc5.id BETWEEN 0 AND oc2.id(+);
\echo :SQLSTATE

SELECT * FROM oc1, oc2, oc3, oc4, oc5
WHERE oc5.id BETWEEN 0 AND oc2.id(+) AND oc4.id BETWEEN 0 AND oc2.id(+)
  AND oc3.id = oc4.id(+) AND oc2.id = oc3.id(+) AND oc1.id = oc2.id(+);

SELECT * FROM oc1, oc2, oc3, oc4
WHERE oc1.id = oc2.id(+) AND oc2.id = oc3.id(+) AND oc3.id = oc4.id(+)
  AND oc4.id BETWEEN oc2.id(+) AND 100;

SELECT * FROM oc1, oc2, oc3, oc4
WHERE oc1.id = oc2.id(+) AND oc2.id = oc3.id(+) AND oc3.id = oc4.id(+)
  AND oc4.id = oc2.id(+);

SELECT * FROM oc1, oc2, oc3, oc4
WHERE (oc1.id = oc2.id(+) AND oc2.id = oc3.id(+))
  AND oc4.id = oc2.id(+) AND oc3.id = oc4.id(+);

-- Cyclic case exercising nested shared->join widening (top_node != shared->join)
SELECT * FROM oc1, oc2, oc3, oc4, oc5
WHERE oc1.id = oc2.id(+) AND oc2.id = oc3.id(+)
  AND oc4.id = oc2.id(+) AND oc4.id = oc5.id(+) AND oc3.id = oc4.id(+);
\echo :SQLSTATE

-- Valid non-cyclic nested-AND shared-nullable followed by another outer join
SELECT oc1.id, oc2.id, oc3.id, oc4.id, oc5.id
FROM oc1, oc2, oc3, oc4, oc5
WHERE (oc1.id = oc2.id(+) AND oc2.id = oc3.id(+))
  AND oc4.id = oc2.id(+) AND oc4.id = oc5.id(+)
ORDER BY 1, 2, 3, 4, 5;

SELECT oc1.id, oc2.id, oc3.id, oc4.id, oc5.id
FROM oc1, oc2, oc3, oc4, oc5
WHERE oc1.id = oc2.id(+) AND oc2.id = oc3.id(+)
  AND (oc4.id = oc2.id(+) AND oc4.id = oc5.id(+))
ORDER BY 1, 2, 3, 4, 5;

-- Valid acyclic nested-AND group with independent outer-joined pair
SELECT x.id AS x_id, a.id AS a_id, b.id AS b_id, c.id AS c_id, y.id AS y_id
FROM oc4 x, oc1 a, oc2 b, oc3 c, oc5 y
WHERE a.id = b.id(+) AND (b.id = c.id(+) AND 1 = 1)
  AND x.id = y.id(+) AND a.id = c.id(+)
ORDER BY 1, 2, 3, 4, 5;

-- Valid BETWEEN referencing two preserved tables where upper bound is nullable in another join
CREATE TEMP TABLE oc_empty (id int);
SELECT a.id AS a_id, c.id AS c_id, d.id AS d_id, b.id AS b_id
FROM oc1 a, oc3 c, oc4 d, oc_empty b
WHERE d.id = b.id(+) AND c.id(+) BETWEEN a.id AND b.id
ORDER BY 1, 2, 3, 4;
DROP TABLE oc_empty;

DROP TABLE oc5;
DROP TABLE oc4;
DROP TABLE oc3;
DROP TABLE oc2;
DROP TABLE oc1;

DROP TABLE oj_e;
DROP TABLE oj_d;
DROP TABLE oj_l;

-- Clean up
DROP FUNCTION t1_rows();

DROP TABLE tc;
DROP TABLE tb;
DROP TABLE ta;
DROP TABLE t5;
DROP TABLE t4;
DROP TABLE t3;
DROP TABLE t2;
DROP TABLE t1;
