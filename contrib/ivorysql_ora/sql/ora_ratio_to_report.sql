--
-- Oracle-compatible RATIO_TO_REPORT(expr) OVER ([PARTITION BY ...])
--

-- Basic unpartitioned ratio
SELECT x,
       round(ratio_to_report(x) OVER (), 6) AS rtr
FROM (VALUES (10), (20), (30), (40)) t(x)
ORDER BY x;

-- Empty input returns 0 rows
SELECT x, ratio_to_report(x) OVER ()
FROM (SELECT NULL::number AS x WHERE false) t;

-- All-NULL partition returns NULL for all rows
SELECT id, ratio_to_report(x) OVER () AS rtr_num,
           ratio_to_report(y) OVER () AS rtr_flt
FROM (VALUES (1, NULL::number, NULL::binary_double),
             (2, NULL::number, NULL::binary_double)) t(id, x, y)
ORDER BY id;

-- NULL rows return NULL while non-NULL rows divide by non-NULL partition sum
SELECT id, x, round(ratio_to_report(x) OVER (), 6) AS rtr
FROM (VALUES (1, 10::number), (2, NULL::number), (3, 30::number)) t(id, x)
ORDER BY id;

-- Zero partition sum returns NULL (Oracle rule: {0, 0} and {10, -10})
SELECT id, x, ratio_to_report(x) OVER () AS rtr
FROM (VALUES (1, 0::number), (2, 0::number)) t(id, x)
ORDER BY id;

SELECT id, x, ratio_to_report(x) OVER () AS rtr_num,
              ratio_to_report(x::binary_double) OVER () AS rtr_flt
FROM (VALUES (1, 10::number), (2, -10::number)) t(id, x)
ORDER BY id;

-- Negative values with non-zero sum
SELECT id, x, round(ratio_to_report(x) OVER (), 6) AS rtr
FROM (VALUES (1, -10::number), (2, 30::number)) t(id, x)
ORDER BY id;

-- Single-row partition: non-zero -> 1, zero -> NULL, NULL -> NULL
SELECT grp, x, ratio_to_report(x) OVER (PARTITION BY grp) AS rtr
FROM (VALUES (1, 42::number), (2, 0::number), (3, NULL::number)) t(grp, x)
ORDER BY grp;

-- Oracle EMP-style multi-partition query + full-partition invariance under ORDER BY
CREATE TABLE ora_rtr_emp (
    empno number(4),
    deptno number(2),
    sal number(10, 2)
);

INSERT INTO ora_rtr_emp VALUES
    (7934, 10, 1300),
    (7782, 10, 2450),
    (7839, 10, 5000),
    (7369, 20, 800),
    (7876, 20, 1100),
    (7566, 20, 2975),
    (7788, 20, 3000),
    (7902, 20, 3000),
    (7900, 30, 950),
    (7521, 30, 1250),
    (7654, 30, 1250),
    (7844, 30, 1500),
    (7499, 30, 1600),
    (7698, 30, 2850),
    (9999, 30, NULL);

SELECT deptno, empno, sal,
       round(ratio_to_report(sal) OVER (PARTITION BY deptno), 4) AS dept_rtr,
       round(ratio_to_report(sal) OVER (), 4) AS total_rtr
FROM ora_rtr_emp
ORDER BY deptno, empno;

-- Verify ratios sum to 1 per non-zero partition
SELECT deptno, round(sum(dept_rtr), 6) AS sum_rtr
FROM (
    SELECT deptno, ratio_to_report(sal) OVER (PARTITION BY deptno) AS dept_rtr
    FROM ora_rtr_emp
) sub
GROUP BY deptno
ORDER BY deptno;

-- ORDER BY and custom frame do not restrict partition sum
SELECT deptno, empno,
       round(ratio_to_report(sal) OVER (PARTITION BY deptno), 6) =
       round(ratio_to_report(sal) OVER (PARTITION BY deptno ORDER BY sal ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW), 6) AS frame_invariant
FROM ora_rtr_emp
WHERE sal IS NOT NULL
ORDER BY deptno, empno;

-- Shared WINDOW clause alongside aggregate and ranking window functions
SELECT deptno, empno, sal,
       sum(sal) OVER w AS running_sum,
       row_number() OVER w AS rn,
       round(ratio_to_report(sal) OVER w, 4) AS dept_rtr
FROM ora_rtr_emp
WHERE deptno = 10
WINDOW w AS (PARTITION BY deptno ORDER BY empno)
ORDER BY empno;

-- Exact arbitrary-precision NUMBER arithmetic (exceeds float8 53-bit precision)
SELECT id,
       ratio_to_report(x) OVER () AS exact_num_rtr
FROM (VALUES
    (1, '100000000000000000001'::number),
    (2, '-100000000000000000000'::number)
) t(id, x)
ORDER BY id;

-- Extreme magnitudes: 1e308, 1e-308, subnormal 5e-324, 1e1000, and 1e16 + 1 - 1e16 cancellation
SELECT id, round(ratio_to_report(x) OVER (), 6) AS rtr_308
FROM (VALUES (1, 1e308::binary_double), (2, 1e308::binary_double)) t(id, x)
ORDER BY id;

SELECT id, round(ratio_to_report(x) OVER (), 6) AS rtr_neg308
FROM (VALUES (1, 0::binary_double), (2, 1e-308::binary_double), (3, 1e-308::binary_double)) t(id, x)
ORDER BY id;

SELECT id, round(ratio_to_report(x) OVER (), 6) AS rtr_subnorm
FROM (VALUES (1, 5e-324::binary_double), (2, 5e-324::binary_double)) t(id, x)
ORDER BY id;

SELECT id, round(ratio_to_report(x) OVER (), 6) AS rtr_1e1000
FROM (VALUES (1, '1e1000'::number), (2, '3e1000'::number)) t(id, x)
ORDER BY id;

SELECT id, ratio_to_report(x) OVER () AS rtr_cancel
FROM (VALUES (1, 1e16::binary_double), (2, 1::binary_double), (3, -1e16::binary_double)) t(id, x)
ORDER BY id;

-- Non-finite inputs: NaN, +Inf, -Inf, +Inf + -Inf
SELECT id, ratio_to_report(x) OVER () AS rtr_nan
FROM (VALUES (1, 10::binary_double), (2, 'NaN'::binary_double), (3, NULL::binary_double)) t(id, x)
ORDER BY id;

SELECT id, ratio_to_report(x) OVER () AS rtr_pos_inf
FROM (VALUES (1, 10::binary_double), (2, 'Infinity'::binary_double), (3, NULL::binary_double)) t(id, x)
ORDER BY id;

SELECT id, ratio_to_report(x) OVER () AS rtr_mixed_inf
FROM (VALUES (1, 'Infinity'::binary_double), (2, '-Infinity'::binary_double), (3, 10::binary_double)) t(id, x)
ORDER BY id;

-- Unambiguous overload resolution across all Oracle datatypes
SELECT id,
       round(ratio_to_report(x::binary_float) OVER (), 4) AS bf_rtr,
       round(ratio_to_report(x::binary_double) OVER (), 6) AS bd_rtr,
       round(ratio_to_report(x::varchar2(10 char)) OVER (), 6) AS vcc_rtr,
       round(ratio_to_report(x::varchar2(10 byte)) OVER (), 6) AS vcb_rtr,
       round(ratio_to_report(x::char(10 char)) OVER (), 6) AS chc_rtr,
       round(ratio_to_report(x::char(10 byte)) OVER (), 6) AS chb_rtr,
       round(ratio_to_report(x::numeric) OVER (), 6) AS pgnum_rtr,
       ratio_to_report(NULL) OVER () AS null_lit_rtr
FROM (VALUES (1, 10), (2, 30)) t(id, x)
ORDER BY id;

-- Multi-partition volume check with computed expressions (exercises scan_cxt reset and WinSetMarkPosition)
SELECT grp,
       count(*) AS cnt,
       round(sum(rtr), 6) AS sum_rtr,
       round(sum(expr_rtr), 6) AS sum_expr_rtr
FROM (
    SELECT (i % 5) AS grp,
           ratio_to_report(((i % 19) + 1)::number) OVER (PARTITION BY (i % 5)) AS rtr,
           ratio_to_report((((i % 19) + 1)::text || '.5')::varchar2(20)) OVER (PARTITION BY (i % 5)) AS expr_rtr
    FROM generate_series(1, 2000) i
) sub
GROUP BY grp
ORDER BY grp;

-- Volatile argument consistency: volatile expressions (nextval, random) must be
-- evaluated once per row so every numerator matches the partition total and
-- ratios sum exactly to 1.
CREATE TEMP SEQUENCE ora_rtr_seq;
SELECT id, round(r, 6) AS rtr_seq
FROM (
    SELECT g AS id, ratio_to_report(nextval('ora_rtr_seq')) OVER () AS r
    FROM generate_series(1, 5) g
) sub
ORDER BY id;
SELECT currval('ora_rtr_seq') AS seq_eval_count;
DROP SEQUENCE ora_rtr_seq;

-- Correlated subquery containing a volatile function: exercises the
-- contain_subplans() caching branch in ratio_to_report_arg_needs_cache().
CREATE TEMP SEQUENCE ora_rtr_sub_seq;
SELECT id, round(r, 6) AS rtr_sub_seq, round(sum(r) OVER (), 6) AS sum_rtr_sub_seq
FROM (
    SELECT g AS id,
           ratio_to_report((SELECT nextval('ora_rtr_sub_seq') + 0 * g)) OVER () AS r
    FROM generate_series(1, 5) g
) sub
ORDER BY id;
SELECT currval('ora_rtr_sub_seq') AS sub_seq_eval_count;
DROP SEQUENCE ora_rtr_sub_seq;

-- Volatile random() across multiple partitions + mixed NULLs
SELECT grp, round(sum(r), 6) AS sum_random_rtr
FROM (
    SELECT (g % 3) AS grp,
           ratio_to_report(CASE WHEN g % 7 = 0 THEN NULL ELSE random() + 1.0 END)
               OVER (PARTITION BY (g % 3)) AS r
    FROM generate_series(1, 30) g
) sub
GROUP BY grp
ORDER BY grp;

-- Error cases: missing OVER clause and unsupported IGNORE NULLS
SELECT ratio_to_report(sal) FROM ora_rtr_emp;
SELECT ratio_to_report(sal) IGNORE NULLS OVER () FROM ora_rtr_emp;

DROP TABLE ora_rtr_emp;
