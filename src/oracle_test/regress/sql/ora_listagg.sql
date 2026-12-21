--
-- ORA_LISTAGG
-- Test Oracle-compatible LISTAGG aggregate function
-- Syntax: LISTAGG([DISTINCT] measure_expr [, 'delimiter']) WITHIN GROUP (ORDER BY sort_expr)
--

-- Setup
CREATE TABLE listagg_test (
    deptno  INTEGER,
    ename   varchar2(20),
    sal     NUMERIC
);

INSERT INTO listagg_test VALUES
    (10, 'CLARK',  2450),
    (10, 'KING',   5000),
    (10, 'MILLER', 1300),
    (20, 'ADAMS',  1100),
    (20, 'FORD',   3000),
    (20, 'JONES',  2975),
    (30, 'ALLEN',  1600),
    (30, 'BLAKE',  2850),
    (30, 'MARTIN', 1250);

-- Test 1: basic ordered concatenation (measure == sort key)
SELECT LISTAGG(ename, ',') WITHIN GROUP (ORDER BY ename)
FROM listagg_test WHERE deptno = 10;

-- Test 2: sort column differs from measure column (sort by salary DESC)
SELECT LISTAGG(ename, ', ') WITHIN GROUP (ORDER BY sal DESC)
FROM listagg_test WHERE deptno = 10;

-- Test 3: grouped aggregation
SELECT deptno, LISTAGG(ename, '|') WITHIN GROUP (ORDER BY ename)
FROM listagg_test GROUP BY deptno ORDER BY deptno;

-- Test 4: no delimiter (single-argument form, defaults to empty string)
SELECT LISTAGG(ename) WITHIN GROUP (ORDER BY ename)
FROM listagg_test WHERE deptno = 10;

-- Test 5: NULL measure values are ignored (string_agg skips NULLs)
INSERT INTO listagg_test VALUES (10, NULL, 999);
SELECT LISTAGG(ename, ',') WITHIN GROUP (ORDER BY ename)
FROM listagg_test WHERE deptno = 10;

-- Test 6: multi-column ORDER BY
SELECT LISTAGG(ename, ',') WITHIN GROUP (ORDER BY deptno, ename)
FROM listagg_test;

-- Test 7: empty result set returns NULL
SELECT LISTAGG(ename, ',') WITHIN GROUP (ORDER BY ename)
FROM listagg_test WHERE deptno = 99;

-- Test 8: schema-qualified call
SELECT sys.ora_listagg_check(string_agg(ename, ',' ORDER BY ename))
FROM listagg_test WHERE deptno = 10;

-- Test 9: aggregate with FILTER clause
SELECT LISTAGG(ename, ',') WITHIN GROUP (ORDER BY ename)
    FILTER (WHERE sal > 1500)
FROM listagg_test WHERE deptno IS NOT NULL;

-- Test 10: 4000-byte overflow raises an error
DO $$
BEGIN
    PERFORM sys.ora_listagg_check(repeat('x', 4001));
    RAISE EXCEPTION 'Expected error was not raised';
EXCEPTION
    WHEN string_data_right_truncation THEN
        RAISE NOTICE 'ORA-01489: result of string concatenation is too long (expected)';
END;
$$;

-- Test 11: exactly 4000 bytes is allowed
SELECT length(sys.ora_listagg_check(repeat('x', 4000)));

-- Test 12: LISTAGG with GROUP BY and multi-column ORDER BY
SELECT deptno,
       LISTAGG(ename ORDER by ename ) WITHIN GROUP(ORDER BY ename) AS employees
FROM listagg_test
GROUP BY deptno
ORDER BY deptno;

-- Test 13: LISTAGG with GROUP BY and multi-column ORDER BY, with delimiter
SELECT deptno,
       LISTAGG(ename, ',' ORDER BY ename) WITHIN GROUP(ORDER BY ename) AS employees
FROM listagg_test
GROUP BY deptno
ORDER BY deptno;

-- Test 14: numeric measure is implicitly converted to VARCHAR2
SELECT LISTAGG(sal, ',') WITHIN GROUP (ORDER BY sal)
FROM listagg_test WHERE deptno = 10;

-- Test 15: integer measure
SELECT LISTAGG(deptno, ',') WITHIN GROUP (ORDER BY deptno)
FROM listagg_test;

-- Test 16: numeric measure with GROUP BY
SELECT deptno, LISTAGG(sal, ';') WITHIN GROUP (ORDER BY sal DESC)
FROM listagg_test GROUP BY deptno ORDER BY deptno;

-- Test 17: NULL values of a non-character measure are ignored
SELECT LISTAGG(CASE WHEN sal > 2000 THEN sal END, ',') WITHIN GROUP (ORDER BY sal)
FROM listagg_test WHERE deptno = 20;

-- Test 18: DATE measure
SELECT LISTAGG(d, ',') WITHIN GROUP (ORDER BY d)
FROM (SELECT DATE '2026-01-02' d FROM dual
      UNION ALL SELECT DATE '2026-01-01' FROM dual) sub;

-- Test 19: Oracle NUMBER measure
\pset format unaligned
SELECT LISTAGG(CAST(sal AS NUMBER), ',')
    WITHIN GROUP (ORDER BY sal) AS result
FROM listagg_test WHERE deptno = 10;

-- Test 20: DATE measure respects NLS_DATE_FORMAT
BEGIN;
SET LOCAL nls_date_format = 'DD/MM/YYYY';
SELECT LISTAGG(d, ',') WITHIN GROUP (ORDER BY d) AS result
FROM (SELECT TO_DATE('2026-01-02', 'YYYY-MM-DD') d FROM dual
      UNION ALL
      SELECT TO_DATE('2026-01-01', 'YYYY-MM-DD') FROM dual) sub;
ROLLBACK;
\pset format aligned

-- DISTINCT skips duplicate and NULL measures and respects sort order per group.
INSERT INTO listagg_test VALUES (10, 'CLARK', 900), (20, 'FORD', 800), (40, NULL, 700);
\pset format unaligned
SELECT LISTAGG(DISTINCT ename, ',') WITHIN GROUP (ORDER BY ename) AS employees,
       LISTAGG(DISTINCT ename) WITHIN GROUP (ORDER BY ename) AS no_delimiter
FROM listagg_test WHERE deptno = 10;

SELECT deptno, LISTAGG(DISTINCT ename, '|') WITHIN GROUP (ORDER BY ename DESC) AS employees
FROM listagg_test WHERE deptno IN (10, 20) GROUP BY deptno ORDER BY deptno;

SELECT LISTAGG(DISTINCT ename, ',') WITHIN GROUP (ORDER BY ename) IS NULL AS all_null
FROM listagg_test WHERE deptno = 40;
\pset format aligned

-- Test 21: DISTINCT non-character measures
CREATE TABLE listagg_distinct_test (
    n NUMERIC, o NUMBER, i INTEGER, d DATE
);

INSERT INTO listagg_distinct_test VALUES
    (9, 9, 9, DATE '2026-01-01'),
    (10, 10, 10, DATE '2026-01-02'),
    (9, 9, 9, DATE '2026-01-01'),
    (NULL, NULL, NULL, NULL);

\pset format unaligned
SELECT LISTAGG(DISTINCT n, ',') WITHIN GROUP (ORDER BY n) AS asc_result,
       LISTAGG(DISTINCT n, ',') WITHIN GROUP (ORDER BY n DESC) AS desc_result
FROM listagg_distinct_test;

SELECT LISTAGG(DISTINCT o, ',') WITHIN GROUP (ORDER BY o) AS number_result,
       LISTAGG(DISTINCT i, ',') WITHIN GROUP (ORDER BY i) AS integer_result,
       LISTAGG(DISTINCT n) WITHIN GROUP (ORDER BY n) AS no_delimiter
FROM listagg_distinct_test;

SELECT LISTAGG(DISTINCT d, ',') WITHIN GROUP (ORDER BY d) AS date_result
FROM listagg_distinct_test;

SELECT LISTAGG(DISTINCT n, ',') WITHIN GROUP (ORDER BY n) IS NULL AS all_null
FROM listagg_distinct_test WHERE n IS NULL;
\pset format aligned

DROP TABLE listagg_distinct_test;

-- Test 22: DISTINCT removes duplicates after DATE conversion
BEGIN;
SET LOCAL nls_date_format = 'YYYY-MM-DD';

\pset format unaligned
SELECT LISTAGG(DISTINCT d, ',') WITHIN GROUP (ORDER BY d) AS date_result
FROM (
    SELECT TO_DATE('2026-12-10 10:00:00', 'YYYY-MM-DD HH24:MI:SS') d FROM dual
    UNION ALL
    SELECT TO_DATE('2026-12-10 15:00:00', 'YYYY-MM-DD HH24:MI:SS') FROM dual
    UNION ALL
    SELECT TO_DATE('2026-12-11 10:00:00', 'YYYY-MM-DD HH24:MI:SS') FROM dual
) sub;
\pset format aligned

ROLLBACK;


-- Test 23: Non-adjacent duplicates and independent groups
BEGIN;
SET LOCAL nls_date_format = 'DD';

\pset format unaligned
SELECT grp, LISTAGG(DISTINCT d, ',') WITHIN GROUP (ORDER BY d) AS result
FROM (
    SELECT 1 grp, DATE '2026-01-31' d FROM dual
    UNION ALL
    SELECT 1, DATE '2026-02-01' FROM dual
    UNION ALL
    SELECT 1, DATE '2026-03-31' FROM dual
    UNION ALL
    SELECT 2, DATE '2026-01-31' FROM dual
    UNION ALL
    SELECT 2, DATE '2026-02-02' FROM dual
) sub
GROUP BY grp ORDER BY grp;
\pset format aligned

ROLLBACK;

-- Cleanup
DROP TABLE listagg_test;

