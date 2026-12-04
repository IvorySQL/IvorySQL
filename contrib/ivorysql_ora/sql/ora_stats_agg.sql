--
-- Oracle-compatible SKEWNESS_POP, SKEWNESS_SAMP, KURTOSIS_POP, KURTOSIS_SAMP
--

-- Empty set and all-NULL groups return NULL
SELECT skewness_pop(x), skewness_samp(x), kurtosis_pop(x), kurtosis_samp(x)
FROM (SELECT NULL::number AS x WHERE false) t;

SELECT skewness_pop(x), skewness_samp(x), kurtosis_pop(x), kurtosis_samp(x)
FROM (VALUES (NULL::number), (NULL::number), (NULL::number)) t(x);

-- 1 or 2 non-NULL rows return 0 (Oracle behavior); NULLs are ignored
SELECT skewness_pop(x), skewness_samp(x), kurtosis_pop(x), kurtosis_samp(x)
FROM (VALUES (42), (NULL)) t(x);

SELECT skewness_pop(x), skewness_samp(x), kurtosis_pop(x), kurtosis_samp(x)
FROM (VALUES (10), (20), (NULL)) t(x);

-- 3 non-NULL rows: skewness is computed; both kurtosis variants return 0 (Oracle 21c rule: n < 4)
SELECT round(skewness_pop(x), 6) AS skew_pop,
       round(skewness_samp(x), 6) AS skew_samp,
       kurtosis_pop(x) AS kurt_pop,
       kurtosis_samp(x) AS kurt_samp
FROM (VALUES (1300), (2450), (5000)) t(x);

-- Constant values (zero variance, including non-binary-exact decimals) return NULL
SELECT skewness_pop(x) IS NULL AS sp_null,
       skewness_samp(x) IS NULL AS ss_null,
       kurtosis_pop(x) IS NULL AS kp_null,
       kurtosis_samp(x) IS NULL AS ks_null
FROM (VALUES (5), (5), (5), (5), (5)) t(x);

SELECT skewness_pop(x) IS NULL AS sp_null,
       skewness_samp(x) IS NULL AS ss_null,
       kurtosis_pop(x) IS NULL AS kp_null,
       kurtosis_samp(x) IS NULL AS ks_null
FROM (VALUES (0.1::number), (0.1::number), (0.1::number), (0.1::number)) t(x);

-- Symmetric distribution: skewness = 0, exact excess kurtosis (-1.3, -1.2)
SELECT round(skewness_pop(x), 6) AS skew_pop,
       round(skewness_samp(x), 6) AS skew_samp,
       round(kurtosis_pop(x), 6) AS kurt_pop,
       round(kurtosis_samp(x), 6) AS kurt_samp
FROM (VALUES (-10), (-5), (0), (5), (10)) t(x);

-- Right-skewed vs mirrored left-skewed distribution
SELECT round(skewness_pop(x), 6) AS skew_pop,
       round(skewness_samp(x), 6) AS skew_samp,
       round(kurtosis_pop(x), 6) AS kurt_pop,
       round(kurtosis_samp(x), 6) AS kurt_samp
FROM (VALUES (1), (2), (3), (4), (5), (100)) t(x);

SELECT round(skewness_pop(-x), 6) AS skew_pop,
       round(skewness_samp(-x), 6) AS skew_samp,
       round(kurtosis_pop(-x), 6) AS kurt_pop,
       round(kurtosis_samp(-x), 6) AS kurt_samp
FROM (VALUES (1), (2), (3), (4), (5), (100)) t(x);

-- Numerical stability under large constant offset (Pebay recurrence)
SELECT round(skewness_pop(x), 6) = round(skewness_pop(x + 100000000), 6) AS sp_shift_eq,
       round(skewness_samp(x), 6) = round(skewness_samp(x + 100000000), 6) AS ss_shift_eq,
       round(kurtosis_pop(x), 6) = round(kurtosis_pop(x + 100000000), 6) AS kp_shift_eq,
       round(kurtosis_samp(x), 6) = round(kurtosis_samp(x + 100000000), 6) AS ks_shift_eq
FROM (VALUES (1), (2), (3), (4), (10)) t(x);

-- Extreme-magnitude scale invariance: 1e100, 1e-85 (including leading 0), bimodal +-1.4e76, +-1e308
SELECT round(skewness_pop(x), 6) = round(skewness_pop(x::binary_double * 1e100::binary_double), 6) AS sp_1e100_eq,
       round(skewness_samp(x), 6) = round(skewness_samp(x::binary_double * 1e100::binary_double), 6) AS ss_1e100_eq,
       round(kurtosis_pop(x), 6) = round(kurtosis_pop(x::binary_double * 1e100::binary_double), 6) AS kp_1e100_eq,
       round(kurtosis_samp(x), 6) = round(kurtosis_samp(x::binary_double * 1e100::binary_double), 6) AS ks_1e100_eq
FROM (VALUES (1), (2), (3), (4), (10)) t(x);

SELECT round(skewness_pop(x), 6) = round(skewness_pop(x::binary_double * 1e-85::binary_double), 6) AS sp_1e_85_eq,
       round(skewness_samp(x), 6) = round(skewness_samp(x::binary_double * 1e-85::binary_double), 6) AS ss_1e_85_eq,
       round(kurtosis_pop(x), 6) = round(kurtosis_pop(x::binary_double * 1e-85::binary_double), 6) AS kp_1e_85_eq,
       round(kurtosis_samp(x), 6) = round(kurtosis_samp(x::binary_double * 1e-85::binary_double), 6) AS ks_1e_85_eq
FROM (VALUES (0), (1), (2), (3), (10)) t(x);

-- Bimodal +-1.4e76 (n = 100): unscaled m2*m2 would overflow float8 (> 1.8e308)
SELECT round(skewness_pop(x), 6) AS sp_bimodal,
       round(skewness_samp(x), 6) AS ss_bimodal,
       round(kurtosis_pop(x), 6) AS kp_bimodal,
       round(kurtosis_samp(x), 6) AS ks_bimodal
FROM (
    SELECT CASE WHEN i <= 50 THEN -1.4e76::binary_double ELSE 1.4e76::binary_double END AS x
    FROM generate_series(1, 100) i
) t;

-- Extreme +-1e308: 2-row returns 0 without delta overflow; 4-row returns exact kurtosis (-2, -6)
SELECT skewness_pop(x), skewness_samp(x), kurtosis_pop(x), kurtosis_samp(x)
FROM (VALUES (1e308::binary_double), (-1e308::binary_double)) t(x);

SELECT round(skewness_pop(x), 6) AS sp_308,
       round(skewness_samp(x), 6) AS ss_308,
       round(kurtosis_pop(x), 6) AS kp_308,
       round(kurtosis_samp(x), 6) AS ks_308
FROM (VALUES (1e308::binary_double), (-1e308::binary_double), (1e308::binary_double), (-1e308::binary_double)) t(x);

-- Oracle EMP-style table: global aggregate, GROUP BY, and analytic OVER()
CREATE TABLE ora_stats_emp (
    empno number(4),
    deptno number(2),
    sal number(10, 2)
);

INSERT INTO ora_stats_emp VALUES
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

SELECT round(skewness_pop(sal), 6) AS skew_pop,
       round(skewness_samp(sal), 6) AS skew_samp,
       round(kurtosis_pop(sal), 6) AS kurt_pop,
       round(kurtosis_samp(sal), 6) AS kurt_samp
FROM ora_stats_emp;

SELECT deptno,
       round(skewness_pop(sal), 4) AS skew_pop,
       round(skewness_samp(sal), 4) AS skew_samp,
       round(kurtosis_pop(sal), 4) AS kurt_pop,
       round(kurtosis_samp(sal), 4) AS kurt_samp
FROM ora_stats_emp
GROUP BY deptno
ORDER BY deptno;

-- Analytic window usage (OVER PARTITION BY)
SELECT empno, deptno, sal, dept_skew, dept_kurt
FROM (
    SELECT empno, deptno, sal,
           round(skewness_samp(sal) OVER (PARTITION BY deptno), 4) AS dept_skew,
           round(kurtosis_samp(sal) OVER (PARTITION BY deptno), 4) AS dept_kurt
    FROM ora_stats_emp
) sub
WHERE empno IN (7934, 7369, 7900)
ORDER BY deptno, empno;

-- DISTINCT and FILTER clauses
SELECT round(skewness_pop(DISTINCT sal), 6) AS sp_dist,
       round(kurtosis_pop(DISTINCT sal), 6) AS kp_dist
FROM ora_stats_emp
WHERE deptno = 30;

SELECT round(skewness_pop(sal) FILTER (WHERE deptno = 20), 6) AS sp_d20,
       round(kurtosis_samp(sal) FILTER (WHERE deptno = 20), 6) AS ks_d20
FROM ora_stats_emp;

-- Oracle numeric datatypes: BINARY_FLOAT, BINARY_DOUBLE, VARCHAR2
SELECT round(skewness_pop(x::binary_float), 4) AS bf_sp,
       round(skewness_samp(x::binary_double), 6) AS bd_ss,
       round(kurtosis_pop(x::varchar2(20)), 6) AS vc_kp,
       round(kurtosis_samp(x::number), 6) AS num_ks
FROM (VALUES (1), (2), (3), (4), (10)) t(x);

-- Non-finite inputs propagate NaN
SELECT skewness_pop(x), skewness_samp(x), kurtosis_pop(x), kurtosis_samp(x)
FROM (VALUES (1::binary_double), (2::binary_double), ('NaN'::binary_double), (4::binary_double)) t(x);

SELECT skewness_pop(x), skewness_samp(x), kurtosis_pop(x), kurtosis_samp(x)
FROM (VALUES (1::binary_double), (2::binary_double), ('Infinity'::binary_double), (4::binary_double)) t(x);

-- Qualified sys schema invocation (PG-mode compatibility)
SELECT round(sys.skewness_pop(x), 6) AS sys_sp,
       round(sys.skewness_samp(x), 6) AS sys_ss,
       round(sys.kurtosis_pop(x), 6) AS sys_kp,
       round(sys.kurtosis_samp(x), 6) AS sys_ks
FROM (VALUES (1), (2), (3), (4), (10)) t(x);

-- Parallel aggregation combine/serialize/deserialize equivalence (global + HashAggregate GROUP BY)
CREATE TABLE ora_stats_par AS
SELECT (i % 6) AS grp,
       CASE (i % 6)
           WHEN 0 THEN ((i % 97) * (i % 97) + (i % 13))::binary_double
           WHEN 1 THEN ((i % 97) * (i % 97) + (i % 13))::binary_double * 1e100::binary_double
           WHEN 2 THEN ((i % 97) * (i % 97) + (i % 13))::binary_double * 1e-85::binary_double
           WHEN 3 THEN CASE WHEN i <= 6000 THEN ((i % 17) + 1)::binary_double ELSE ((i % 17) + 1)::binary_double * 1e50::binary_double END
           WHEN 4 THEN CASE WHEN i <= 11930 THEN 0::binary_double ELSE ((i % 19) + 1)::binary_double * 1e50::binary_double END
           ELSE CASE WHEN i = 11999 THEN 'NaN'::binary_double ELSE ((i % 23) + 1)::binary_double END
       END AS val,
       repeat('x', 200) AS pad
FROM generate_series(1, 12000) i;

ANALYZE ora_stats_par;

SET max_parallel_workers_per_gather = 0;
CREATE TEMP TABLE ora_stats_seq_res AS
SELECT round(skewness_pop(val), 6) AS sp,
       round(skewness_samp(val), 6) AS ss,
       round(kurtosis_pop(val), 6) AS kp,
       round(kurtosis_samp(val), 6) AS ks
FROM ora_stats_par
WHERE grp = 0;

CREATE TEMP TABLE ora_stats_seq_grp AS
SELECT grp,
       round(skewness_pop(val), 6) AS sp,
       round(skewness_samp(val), 6) AS ss,
       round(kurtosis_pop(val), 6) AS kp,
       round(kurtosis_samp(val), 6) AS ks
FROM ora_stats_par
GROUP BY grp;

SET max_parallel_workers_per_gather = 2;
SET parallel_setup_cost = 0;
SET parallel_tuple_cost = 0;
SET min_parallel_table_scan_size = 0;
SET parallel_leader_participation = off;

-- Verify both global and GROUP BY queries actually use parallel aggregation plans
EXPLAIN (COSTS OFF)
SELECT round(skewness_pop(val), 6) AS sp,
       round(skewness_samp(val), 6) AS ss,
       round(kurtosis_pop(val), 6) AS kp,
       round(kurtosis_samp(val), 6) AS ks
FROM ora_stats_par
WHERE grp = 0;

EXPLAIN (COSTS OFF)
SELECT grp,
       round(skewness_pop(val), 6) AS sp,
       round(skewness_samp(val), 6) AS ss,
       round(kurtosis_pop(val), 6) AS kp,
       round(kurtosis_samp(val), 6) AS ks
FROM ora_stats_par
GROUP BY grp;

CREATE TEMP TABLE ora_stats_par_res AS
SELECT round(skewness_pop(val), 6) AS sp,
       round(skewness_samp(val), 6) AS ss,
       round(kurtosis_pop(val), 6) AS kp,
       round(kurtosis_samp(val), 6) AS ks
FROM ora_stats_par
WHERE grp = 0;

CREATE TEMP TABLE ora_stats_par_grp AS
SELECT grp,
       round(skewness_pop(val), 6) AS sp,
       round(skewness_samp(val), 6) AS ss,
       round(kurtosis_pop(val), 6) AS kp,
       round(kurtosis_samp(val), 6) AS ks
FROM ora_stats_par
GROUP BY grp;

SELECT s.sp = p.sp AS sp_eq,
       s.ss = p.ss AS ss_eq,
       s.kp = p.kp AS kp_eq,
       s.ks = p.ks AS ks_eq
FROM ora_stats_seq_res s, ora_stats_par_res p;

SELECT s.grp,
       s.sp IS NOT DISTINCT FROM p.sp AS sp_eq,
       s.ss IS NOT DISTINCT FROM p.ss AS ss_eq,
       s.kp IS NOT DISTINCT FROM p.kp AS kp_eq,
       s.ks IS NOT DISTINCT FROM p.ks AS ks_eq,
       (s.grp = 5 AND p.sp = 'NaN'::number AND p.ks = 'NaN'::number) AS nan_grp_ok
FROM ora_stats_seq_grp s
JOIN ora_stats_par_grp p ON s.grp = p.grp
ORDER BY s.grp;

RESET parallel_leader_participation;
RESET max_parallel_workers_per_gather;
RESET parallel_setup_cost;
RESET parallel_tuple_cost;
RESET min_parallel_table_scan_size;

DROP TABLE ora_stats_par;
DROP TABLE ora_stats_emp;
