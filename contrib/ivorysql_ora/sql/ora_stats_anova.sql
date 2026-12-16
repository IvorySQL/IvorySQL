--
-- Oracle-compatible STATS_ONE_WAY_ANOVA(expr1, expr2 [, return_value])
--

-- =========================================================================
-- 1. Empty sets, all-NULL, return type, single group, N = k, zero variance
-- =========================================================================
SELECT pg_typeof(stats_one_way_anova(g, x, 'DF_BETWEEN')) AS dfb_type,
       pg_typeof(stats_one_way_anova(g, x, 'F_RATIO')) AS f_type,
       pg_typeof(stats_one_way_anova(g, x)) AS sig_type,
       round(stats_one_way_anova(g, x, 'SIG'), 6) AS sig_no_cast
FROM (VALUES ('A', 0), ('A', 2), ('B', 4)) t(g, x);

SELECT stats_one_way_anova(g, x) AS def_empty,
       stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN') AS ssb_empty,
       stats_one_way_anova(g, x, 'SUM_SQUARES_WITHIN') AS ssw_empty,
       stats_one_way_anova(g, x, 'DF_BETWEEN') AS dfb_empty,
       stats_one_way_anova(g, x, 'DF_WITHIN') AS dfw_empty,
       stats_one_way_anova(g, x, 'F_RATIO') AS f_empty,
       stats_one_way_anova(g, x, 'F_' || 'RATIO') AS expr_empty
FROM (SELECT NULL::varchar2(10) AS g, NULL::number AS x WHERE false) t;

SELECT stats_one_way_anova(g, x) AS all_null_sig,
       stats_one_way_anova(g, x, 'DF_BETWEEN') AS all_null_dfb
FROM (VALUES (NULL::varchar2(10), 10::number),
             ('A'::varchar2(10), NULL::number),
             (NULL::varchar2(10), NULL::number)) t(g, x);

-- Single group (k = 1, N = 3): DF_BETWEEN = 0, SSB = 0, SSW = 200, MSW = 100;
-- MSB, F_RATIO, SIG return NULL
SELECT stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN') AS ssb,
       stats_one_way_anova(g, x, 'SUM_SQUARES_WITHIN') AS ssw,
       stats_one_way_anova(g, x, 'DF_BETWEEN') AS dfb,
       stats_one_way_anova(g, x, 'DF_WITHIN') AS dfw,
       stats_one_way_anova(g, x, 'MEAN_SQUARES_BETWEEN') IS NULL AS msb_null,
       stats_one_way_anova(g, x, 'MEAN_SQUARES_WITHIN') AS msw,
       stats_one_way_anova(g, x, 'F_RATIO') IS NULL AS f_null,
       stats_one_way_anova(g, x, 'SIG') IS NULL AS sig_null
FROM (VALUES ('A', 10), ('A', 20), ('A', 30)) t(g, x);

-- One observation per group (k = 2, N = 2 -> DF_WITHIN = 0):
-- MSW, F_RATIO, SIG return NULL while SSB, DF_BETWEEN, MSB are defined
SELECT stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN') AS ssb,
       stats_one_way_anova(g, x, 'SUM_SQUARES_WITHIN') AS ssw,
       stats_one_way_anova(g, x, 'DF_BETWEEN') AS dfb,
       stats_one_way_anova(g, x, 'DF_WITHIN') AS dfw,
       stats_one_way_anova(g, x, 'MEAN_SQUARES_BETWEEN') AS msb,
       stats_one_way_anova(g, x, 'MEAN_SQUARES_WITHIN') IS NULL AS msw_null,
       stats_one_way_anova(g, x, 'F_RATIO') IS NULL AS f_null,
       stats_one_way_anova(g, x, 'SIG') IS NULL AS sig_null
FROM (VALUES ('A', 10), ('B', 20)) t(g, x);

-- Zero within-group variance (including non-binary-exact 0.1 and 0.2):
-- SSW = 0, MSW = 0, F_RATIO and SIG return NULL
SELECT round(stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN')::numeric, 6) AS ssb,
       stats_one_way_anova(g, x, 'SUM_SQUARES_WITHIN') AS ssw,
       stats_one_way_anova(g, x, 'MEAN_SQUARES_WITHIN') AS msw,
       stats_one_way_anova(g, x, 'F_RATIO') IS NULL AS f_null,
       stats_one_way_anova(g, x, 'SIG') IS NULL AS sig_null
FROM (VALUES ('A', 0.1::number), ('A', 0.1::number),
             ('B', 0.2::number), ('B', 0.2::number)) t(g, x);

-- Identical group means with positive within-group variance: F = 0, SIG = 1
SELECT stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN') AS ssb,
       stats_one_way_anova(g, x, 'SUM_SQUARES_WITHIN') AS ssw,
       stats_one_way_anova(g, x, 'F_RATIO') AS f_ratio,
       stats_one_way_anova(g, x, 'SIG') AS sig
FROM (VALUES ('A', 10), ('A', 20), ('B', 10), ('B', 20)) t(g, x);

-- =========================================================================
-- 2. Exact closed-form F-distribution verification
-- =========================================================================
-- F(1, 1): A = {0, 2} (mean 1, m2 = 2), B = {4} (mean 4, m2 = 0)
-- Grand mean = 2, SSB = 2*1 + 1*4 = 6, SSW = 2, df_b = 1, df_w = 1
-- F = 6 / 2 = 3; P(F_{1,1} >= 3) = (2/pi)*atan(1/sqrt(3)) = 1/3 = 0.333333
SELECT round(stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN')::numeric, 6) AS ssb,
       round(stats_one_way_anova(g, x, 'SUM_SQUARES_WITHIN')::numeric, 6) AS ssw,
       stats_one_way_anova(g, x, 'DF_BETWEEN') AS dfb,
       stats_one_way_anova(g, x, 'DF_WITHIN') AS dfw,
       round(stats_one_way_anova(g, x, 'MEAN_SQUARES_BETWEEN')::numeric, 6) AS msb,
       round(stats_one_way_anova(g, x, 'MEAN_SQUARES_WITHIN')::numeric, 6) AS msw,
       round(stats_one_way_anova(g, x, 'F_RATIO')::numeric, 6) AS f_ratio,
       round(stats_one_way_anova(g, x, 'SIG')::numeric, 6) AS sig,
       round(stats_one_way_anova(g, x)::numeric, 6) AS sig_default
FROM (VALUES ('A', 0), ('A', 2), ('B', 4), (NULL, 999), ('B', NULL)) t(g, x);

-- F(2, 2): exact closed form P(F_{2,2} >= F) = 1 / (1 + F)
-- A = {0, 2} (mean 1, m2 = 2), B = {3, 5} (mean 4, m2 = 2), C = {7} (mean 7, m2 = 0)
-- N = 5, k = 3, df_b = 2, df_w = 2; grand mean = 17/5 = 3.4
-- SSB = 2*(2.4)^2 + 2*(0.6)^2 + 1*(3.6)^2 = 11.52 + 0.72 + 12.96 = 25.2
-- SSW = 4, MSB = 12.6, MSW = 2, F = 6.3, SIG = 1 / 7.3 = 0.136986
SELECT round(stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN')::numeric, 6) AS ssb,
       round(stats_one_way_anova(g, x, 'SUM_SQUARES_WITHIN')::numeric, 6) AS ssw,
       stats_one_way_anova(g, x, 'DF_BETWEEN') AS dfb,
       stats_one_way_anova(g, x, 'DF_WITHIN') AS dfw,
       round(stats_one_way_anova(g, x, 'F_RATIO')::numeric, 6) AS f_ratio,
       round(stats_one_way_anova(g, x, 'SIG')::numeric, 6) AS sig
FROM (VALUES ('A', 0), ('A', 2), ('B', 3), ('B', 5), ('C', 7)) t(g, x);

-- F(2, 6): exact closed form P(F_{2,d} >= F) = (1 + 2*F/d)^(-d/2)
-- Groups {0,2,4} (mean 2, m2=8), {5,7,9} (mean 7, m2=8), {10,12,14} (mean 12, m2=8)
-- SSB = 3*25 + 0 + 3*25 = 150, SSW = 24, df_b = 2, df_w = 6
-- MSB = 75, MSW = 4, F = 18.75, SIG = (1 + 37.5/6)^(-3) = 7.25^(-3) = 0.002624
SELECT round(stats_one_way_anova(g, x, 'F_RATIO')::numeric, 6) AS f_ratio,
       round(stats_one_way_anova(g, x, 'SIG')::numeric, 6) AS sig
FROM (VALUES (1, 0), (1, 2), (1, 4),
             (2, 5), (2, 7), (2, 9),
             (3, 10), (3, 12), (3, 14)) t(g, x);

-- =========================================================================
-- 3. Oracle EMP-style 3-department ANOVA & polymorphic grouping types
-- =========================================================================
CREATE TABLE ora_anova_emp (
    empno number(4),
    deptno number(2),
    dcode char(6 char) COLLATE "C",
    dname varchar2(12 char) COLLATE "C",
    sal number(10, 2)
);

INSERT INTO ora_anova_emp VALUES
    (7782, 10, 'D10',    'ACCOUNTING', 2450),
    (7839, 10, 'D10   ', 'ACCOUNTING', 5000),
    (7934, 10, 'D10',    'ACCOUNTING', 1300),
    (7369, 20, 'D20',    'RESEARCH',    800),
    (7566, 20, 'D20   ', 'RESEARCH',   2975),
    (7788, 20, 'D20',    'RESEARCH',   3000),
    (7876, 20, 'D20',    'RESEARCH',   1100),
    (7902, 20, 'D20',    'RESEARCH',   3000),
    (7499, 30, 'D30',    'SALES',      1600),
    (7521, 30, 'D30   ', 'SALES',      1250),
    (7654, 30, 'D30',    'SALES',      1250),
    (7698, 30, 'D30',    'SALES',      2850),
    (7844, 30, 'D30',    'SALES',      1500),
    (7900, 30, 'D30',    'SALES',       950),
    (9999, 30, 'D30',    'SALES',      NULL);

-- All 8 selectors on NUMBER, CHAR(blank-padded), and VARCHAR2 grouping columns must agree
SELECT stats_one_way_anova(deptno, sal, 'DF_BETWEEN') AS dfb,
       stats_one_way_anova(deptno, sal, 'DF_WITHIN') AS dfw,
       round(stats_one_way_anova(deptno, sal, 'SUM_SQUARES_BETWEEN')::numeric, 2) AS ssb,
       round(stats_one_way_anova(deptno, sal, 'SUM_SQUARES_WITHIN')::numeric, 2) AS ssw,
       round(stats_one_way_anova(deptno, sal, 'MEAN_SQUARES_BETWEEN')::numeric, 2) AS msb,
       round(stats_one_way_anova(deptno, sal, 'MEAN_SQUARES_WITHIN')::numeric, 2) AS msw,
       round(stats_one_way_anova(deptno, sal, 'F_RATIO')::numeric, 6) AS f_ratio,
       round(stats_one_way_anova(deptno, sal, 'SIG')::numeric, 6) AS sig
FROM ora_anova_emp;

SELECT round(stats_one_way_anova(deptno, sal, 'F_RATIO')::numeric, 6) =
       round(stats_one_way_anova(dcode, sal, 'F_RATIO')::numeric, 6) AS char_matches_num,
       round(stats_one_way_anova(deptno, sal, 'SIG')::numeric, 6) =
       round(stats_one_way_anova(dname, sal, 'SIG')::numeric, 6) AS vchar_matches_num
FROM ora_anova_emp;

-- Canonical numeric grouping: 10 and 10.00 belong to the same group
SELECT stats_one_way_anova(g, x, 'DF_BETWEEN') AS dfb,
       stats_one_way_anova(g, x, 'DF_WITHIN') AS dfw,
       round(stats_one_way_anova(g, x, 'F_RATIO')::numeric, 6) AS f_ratio
FROM (VALUES (10::number, 1), (10.00::number, 3),
             (20::number, 5), (20.000::number, 7)) t(g, x);

-- DATE grouping column and VARCHAR2 return_value selector
SELECT stats_one_way_anova(d, x, 'DF_BETWEEN'::varchar2(20)) AS dfb,
       round(stats_one_way_anova(d, x, 'F_RATIO'::varchar2(20))::numeric, 6) AS f_ratio
FROM (VALUES (to_date('2026-01-01', 'YYYY-MM-DD'), 10),
             (to_date('2026-01-01', 'YYYY-MM-DD'), 14),
             (to_date('2026-01-02', 'YYYY-MM-DD'), 20),
             (to_date('2026-01-02', 'YYYY-MM-DD'), 24)) t(d, x);

-- Hashable grouping key without a default B-tree comparator (xid)
SELECT stats_one_way_anova(g, x, 'DF_BETWEEN') AS dfb_xid,
       stats_one_way_anova(g, x, 'DF_WITHIN') AS dfw_xid
FROM (VALUES ('10'::xid, 1), ('10'::xid, 2), ('11'::xid, 3)) t(g, x);

-- Selector collation must not override or conflict with expr1 grouping collation
DO $$
DECLARE
    has_icu   boolean;
    dfb_def   number;
    dfb_c     number;
    dfb_exp   number;
    dfb_dbl   number;
    dfb_pgnum number;
    dfb_int8  number;
    dfb_inner number;
    dfb_win   number;
    dfb_mix   number;
    dfb_mix_c number;
    dfb_k_c   number;
    n_mix     bigint;
    dfb_par   number;
BEGIN
    SELECT EXISTS (SELECT 1 FROM pg_collation WHERE collprovider = 'i')
      INTO has_icu;
    IF NOT has_icu THEN
        RETURN;
    END IF;

    EXECUTE 'CREATE COLLATION ora_anova_ci (provider = icu, locale = ''und-u-ks-level2'', deterministic = false)';
    EXECUTE 'CREATE TABLE ora_anova_ci_t (k text COLLATE ora_anova_ci, v number)';
    EXECUTE 'INSERT INTO ora_anova_ci_t VALUES (''a'', 1), (''A'', 2), (''b'', 3), (''B'', 4)';

    EXECUTE 'SELECT stats_one_way_anova(k, v, ''DF_BETWEEN''), '
         || 'stats_one_way_anova(k, v, ''DF_BETWEEN''::text COLLATE "C") '
         || 'FROM ora_anova_ci_t'
      INTO dfb_def, dfb_c;
    IF dfb_def IS DISTINCT FROM 1 OR dfb_c IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'expected DF_BETWEEN = 1, got % and %', dfb_def, dfb_c;
    END IF;

    EXECUTE 'SELECT stats_one_way_anova(k COLLATE ora_anova_ci, v, ''DF_BETWEEN''::text COLLATE "C"), '
         || 'stats_one_way_anova(k COLLATE ora_anova_ci, v::binary_double, ''DF_BETWEEN''::text COLLATE "C"), '
         || 'stats_one_way_anova(k COLLATE ora_anova_ci, v::pg_catalog.numeric, ''DF_BETWEEN''::text COLLATE "C"), '
         || 'stats_one_way_anova(k COLLATE ora_anova_ci, v::int8, ''DF_BETWEEN''::text COLLATE "C"), '
         || 'stats_one_way_anova(k COLLATE ora_anova_ci, v, (''DF_'' COLLATE "C" || ''BETWEEN'')) '
         || 'FROM ora_anova_ci_t'
      INTO dfb_exp, dfb_dbl, dfb_pgnum, dfb_int8, dfb_inner;
    IF dfb_exp IS DISTINCT FROM 1 OR dfb_dbl IS DISTINCT FROM 1 OR
       dfb_pgnum IS DISTINCT FROM 1 OR dfb_int8 IS DISTINCT FROM 1 OR
       dfb_inner IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'expected explicit-collation DF_BETWEEN = 1, got %, %, %, %, %',
            dfb_exp, dfb_dbl, dfb_pgnum, dfb_int8, dfb_inner;
    END IF;

    EXECUTE 'SELECT DISTINCT stats_one_way_anova(k, v, ''DF_BETWEEN''::text COLLATE "C") OVER () FROM ora_anova_ci_t'
      INTO dfb_win;
    IF dfb_win IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'expected window DF_BETWEEN = 1, got %', dfb_win;
    END IF;

    EXECUTE 'SELECT DISTINCT stats_one_way_anova(k, v, ''DF_BETWEEN'') OVER (), '
         || 'stats_one_way_anova(k, v, ''DF_BETWEEN''::text COLLATE "C") OVER (), '
         || 'stats_one_way_anova(k COLLATE "C", v, ''DF_BETWEEN'') OVER (), '
         || 'count(k COLLATE "C") OVER () FROM ora_anova_ci_t'
      INTO STRICT dfb_mix, dfb_mix_c, dfb_k_c, n_mix;
    IF dfb_mix IS DISTINCT FROM 1 OR dfb_mix_c IS DISTINCT FROM 1 OR
       dfb_k_c IS DISTINCT FROM 3 OR n_mix IS DISTINCT FROM 4 THEN
        RAISE EXCEPTION 'expected DF_BETWEEN = 1/1/3 with sibling C window, got %/%/% (rows %)',
            dfb_mix, dfb_mix_c, dfb_k_c, n_mix;
    END IF;

    EXECUTE 'INSERT INTO ora_anova_ci_t '
         || 'SELECT CASE (i % 4) WHEN 0 THEN ''a'' WHEN 1 THEN ''A'' WHEN 2 THEN ''b'' ELSE ''B'' END, i::number '
         || 'FROM generate_series(1, 2000) i';
    PERFORM set_config('max_parallel_workers_per_gather', '2', true);
    PERFORM set_config('parallel_setup_cost', '0', true);
    PERFORM set_config('parallel_tuple_cost', '0', true);
    PERFORM set_config('min_parallel_table_scan_size', '0', true);
    EXECUTE 'SELECT stats_one_way_anova(k, v, ''DF_BETWEEN''::text COLLATE "C") FROM ora_anova_ci_t'
      INTO dfb_par;
    IF dfb_par IS DISTINCT FROM 1 THEN
        RAISE EXCEPTION 'expected parallel DF_BETWEEN = 1, got %', dfb_par;
    END IF;

    EXECUTE 'DROP TABLE ora_anova_ci_t';
    EXECUTE 'DROP COLLATION ora_anova_ci';
END $$;

-- =========================================================================
-- 4. Numerical stability: NUMBER >2^53, 1-ULP Welford, zero-mean spread,
--    half-ULP midpoint, log-domain Beta tail, 1e200, 1e-200, 1e15+x, NaN/Inf
-- =========================================================================
-- Exact NUMBER and int8 precision above 2^53 (must not coerce to float8 early)
SELECT stats_one_way_anova(g, x, 'SUM_SQUARES_WITHIN') AS ssw_num53,
       stats_one_way_anova(g, x, 'F_RATIO') AS f_num53
FROM (VALUES ('A', 9007199254740992::number),
             ('A', 9007199254740993::number),
             ('B', 9007199254740996::number),
             ('B', 9007199254740997::number)) t(g, x);

SELECT stats_one_way_anova(g, x, 'SUM_SQUARES_WITHIN') AS ssw_int8,
       stats_one_way_anova(g, x, 'F_RATIO') AS f_int8
FROM (VALUES ('A', 9007199254740992::int8),
             ('A', 9007199254740993::int8),
             ('B', 9007199254740996::int8),
             ('B', 9007199254740997::int8)) t(g, x);

-- Extreme NUMBER magnitudes outside float8 range (1e500)
SELECT round(stats_one_way_anova(g, x, 'F_RATIO'), 6) AS f_num_1e500,
       round(stats_one_way_anova(g, x, 'SIG'), 6) AS sig_num_1e500
FROM (VALUES ('A', 0::number),
             ('A', ('2' || repeat('0', 500))::number),
             ('B', ('4' || repeat('0', 500))::number)) t(g, x);

-- 1-ULP within-group variance (u = 2^-52): ascending, descending, and identical
WITH u AS (SELECT power(2::binary_double, -52) AS u)
SELECT stats_one_way_anova(g, x, 'F_RATIO') AS f_ulp_asc
FROM (
    SELECT 'A' AS g, (1 + u)::binary_double AS x FROM u
    UNION ALL SELECT 'A', (1 + 2*u)::binary_double FROM u
    UNION ALL SELECT 'B', (1 + 3*u)::binary_double FROM u
    UNION ALL SELECT 'B', (1 + 4*u)::binary_double FROM u
) t;

WITH u AS (SELECT power(2::binary_double, -52) AS u)
SELECT stats_one_way_anova(g, x, 'F_RATIO') AS f_ulp_desc
FROM (
    SELECT 'A' AS g, (1 + 2*u)::binary_double AS x FROM u
    UNION ALL SELECT 'A', (1 + u)::binary_double FROM u
    UNION ALL SELECT 'B', (1 + 4*u)::binary_double FROM u
    UNION ALL SELECT 'B', (1 + 3*u)::binary_double FROM u
) t;

SELECT stats_one_way_anova(g, x, 'SUM_SQUARES_WITHIN') AS ssw_ulp_ident,
       stats_one_way_anova(g, x, 'F_RATIO') IS NULL AS f_ulp_ident_null
FROM (VALUES ('A', (1 + power(2::binary_double, -52))::binary_double),
             ('A', (1 + power(2::binary_double, -52))::binary_double),
             ('B', (1 + 2*power(2::binary_double, -52))::binary_double),
             ('B', (1 + 2*power(2::binary_double, -52))::binary_double)) t(g, x);

-- Zero-mean huge-spread group [-2^500, 2^500] paired with [2^-100]:
-- SSB = (2/3) * 2^-200; equal zero means still yield SSB = 0
SELECT round(stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN') * power(2::binary_double, 200)::number, 10) AS ssb_scaled_2p200
FROM (VALUES ('A', -power(2::binary_double, 500)),
             ('A',  power(2::binary_double, 500)),
             ('B',  power(2::binary_double, -100))) t(g, x);

SELECT stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN') AS ssb_zero_equal
FROM (VALUES ('A', -power(2::binary_double, 500)),
             ('A',  power(2::binary_double, 500)),
             ('B',  0::binary_double)) t(g, x);

-- Half-ULP grand-mean midpoint: [1-u, 1+u] (mean 1) vs [1, 1+2u] (mean 1+u) -> F = 0.5
WITH u AS (SELECT power(2::binary_double, -52) AS u)
SELECT stats_one_way_anova(g, x, 'F_RATIO') AS f_midpoint
FROM (
    SELECT 'A' AS g, (1 - u)::binary_double AS x FROM u
    UNION ALL SELECT 'A', (1 + u)::binary_double FROM u
    UNION ALL SELECT 'B', 1::binary_double FROM u
    UNION ALL SELECT 'B', (1 + 2*u)::binary_double FROM u
) t;

-- Extreme-ratio log-domain Beta tail: [-2^-300, 2^-300] vs [2^300]
-- df_b = 1, df_w = 1, SIG = (2 * sqrt(3) / pi) * 2^-600 (~1.102658 * 2^-600)
SELECT stats_one_way_anova(g, x, 'SIG') > 0 AS sig_log_pos,
       round((stats_one_way_anova(g, x, 'SIG')::float8 * power(2::binary_double, 600))::numeric, 6) AS sig_times_2p600
FROM (VALUES ('A', -power(2::binary_double, -300)),
             ('A',  power(2::binary_double, -300)),
             ('B',  power(2::binary_double,  300))) t(g, x);
SELECT round(stats_one_way_anova(g, x, 'F_RATIO')::numeric, 6) AS f_1e200,
       round(stats_one_way_anova(g, x, 'SIG')::numeric, 6) AS sig_1e200
FROM (VALUES ('A', 0::binary_double), ('A', 2e200::binary_double),
             ('B', 4e200::binary_double)) t(g, x);

SELECT round(stats_one_way_anova(g, x, 'F_RATIO')::numeric, 6) AS f_1e_neg200,
       round(stats_one_way_anova(g, x, 'SIG')::numeric, 6) AS sig_1e_neg200
FROM (VALUES ('A', 0::binary_double), ('A', 2e-200::binary_double),
             ('B', 4e-200::binary_double)) t(g, x);

-- Zero-only group paired with tiny 1e-200 group (exercises has_nonzero scale tracking)
SELECT round(stats_one_way_anova(g, x, 'F_RATIO')::numeric, 6) AS f_zero_tiny,
       round(stats_one_way_anova(g, x, 'SIG')::numeric, 6) AS sig_zero_tiny
FROM (VALUES ('A', 0::binary_double), ('A', 0::binary_double),
             ('B', 1e-200::binary_double), ('B', 3e-200::binary_double)) t(g, x);

-- Large offset cancellation check: {1e15+1, 1e15+3} vs {1e15+5, 1e15+7}
-- SSB = 16, SSW = 4, df_b = 1, df_w = 2, F = 8
SELECT round(stats_one_way_anova(g, x, 'F_RATIO')::numeric, 6) AS f_offset,
       round(stats_one_way_anova(g, x, 'SIG')::numeric, 6) AS sig_offset
FROM (VALUES ('A', (1e15 + 1)::binary_double), ('A', (1e15 + 3)::binary_double),
             ('B', (1e15 + 5)::binary_double), ('B', (1e15 + 7)::binary_double)) t(g, x);

-- Tiny F_RATIO = 2^-53 (~1.11e-16) with df_b = 1, df_w = 2:
-- x = SSW / (SSW + SSB) rounds to 1.0 in float8, while complementary
-- y = SSB / (SSW + SSB) = 2^-54 / (1 + 2^-54) preserves full precision.
-- Exact closed form: 1 - P(F_{1,2} >= F) = sqrt(y) = 2^-27 = 7.450580597e-9.
SELECT round((stats_one_way_anova(g, x, 'F_RATIO') * 1e16)::numeric, 6) AS f_tiny_e16,
       round(((1.0 - stats_one_way_anova(g, x, 'SIG')) * 1e9)::numeric, 6) AS one_minus_sig_e9
FROM (VALUES ('A', -1.0::binary_double),
             ('A', 1.0::binary_double),
             ('B', (-1.0 + power(2::binary_double, -26))::binary_double),
             ('B', (1.0 + power(2::binary_double, -26))::binary_double)) t(g, x);

-- Huge inter-group magnitude spread: {1e200, 1e200} vs {1, 3}
-- SSW = 2, MSW = 1 (must not underflow under group A's 1e200 scale), SIG = 0;
-- F_RATIO overflows cleanly rather than returning NULL.
SELECT stats_one_way_anova(g, x, 'SUM_SQUARES_WITHIN') AS ssw_spread,
       stats_one_way_anova(g, x, 'MEAN_SQUARES_WITHIN') AS msw_spread,
       stats_one_way_anova(g, x, 'SIG') AS sig_spread
FROM (VALUES ('A', 1e200::binary_double), ('A', 1e200::binary_double),
             ('B', 1::binary_double), ('B', 3::binary_double)) t(g, x);

SELECT stats_one_way_anova(g, x, 'F_RATIO') AS f_spread_overflow
FROM (VALUES ('A', 1e200::binary_double), ('A', 1e200::binary_double),
             ('B', 1::binary_double), ('B', 3::binary_double)) t(g, x);

-- NaN / Infinity inputs return NULL cleanly (even when paired with NULL grouping key)
SELECT stats_one_way_anova(g, x) IS NULL AS nan_null
FROM (VALUES ('A', 1::binary_double), ('A', 'NaN'::binary_double),
             ('B', 3::binary_double), ('B', 4::binary_double)) t(g, x);

SELECT stats_one_way_anova(g, x, 'F_RATIO') IS NULL AS inf_null
FROM (VALUES ('A', 1::binary_double), ('A', 'Infinity'::binary_double),
             ('B', 3::binary_double), ('B', 4::binary_double)) t(g, x);

SELECT stats_one_way_anova(g, x, 'F_RATIO') IS NULL AS nan_null_key_last
FROM (VALUES ('A', 0::binary_double), ('A', 2::binary_double),
             ('B', 4::binary_double), (NULL, 'NaN'::binary_double)) t(g, x);

SELECT stats_one_way_anova(g, x, 'F_RATIO') IS NULL AS nan_null_key_first
FROM (VALUES (NULL, 'NaN'::binary_double), ('A', 0::binary_double),
             ('A', 2::binary_double), ('B', 4::binary_double)) t(g, x);

SELECT stats_one_way_anova(g, x, 'F_RATIO') IS NULL AS num_nan_null_key_first
FROM (VALUES (NULL, 'NaN'::pg_catalog.numeric), ('A', 0::pg_catalog.numeric),
             ('A', 2::pg_catalog.numeric), ('B', 4::pg_catalog.numeric)) t(g, x);

-- Float8 catastrophic cancellation [2^100, 1, -2^100] vs [0] -> SSB = 1/12
SELECT round(stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN'), 12) AS ssb_cancel_1_12
FROM (VALUES ('A',  power(2::binary_double, 100)),
             ('A',  1::binary_double),
             ('A', -power(2::binary_double, 100)),
             ('B',  0::binary_double)) t(g, x);

-- Cross-band float8 cancellation [1, -(1 - 2^-53)] vs [0] -> SSB = (1/6) * 2^-106
SELECT round(stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN') * power(2::binary_double, 106), 10) AS ssb_cross_band
FROM (VALUES ('A',  1.0::binary_double),
             ('A', -(1.0 - power(2::binary_double, -53))::binary_double),
             ('B',  0.0::binary_double)) t(g, x);

-- Subnormal mean midpoint preservation: t = 2^-1074, A = [0, t], B = [t] -> F_RATIO = 1/3
SELECT round(stats_one_way_anova(g, x, 'F_RATIO'), 12) AS f_subnormal_1_3
FROM (VALUES ('A', 0::binary_double),
             ('A', power(2::binary_double, -1074)),
             ('B', power(2::binary_double, -1074))) t(g, x);

-- Numeric common-denominator mean difference: H = 10^20 (scale-0)
-- A = [0, H, 1-H] vs B = [H, 0, 1-H] -> exact SSB = 0; A = [0, H, 2-H] -> SSB = 1/6
WITH h AS (SELECT ('1' || repeat('0', 20))::pg_catalog.numeric AS h)
SELECT stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN') AS ssb_num_h20_eq
FROM (
    SELECT 'A' AS g, 0::pg_catalog.numeric AS x FROM h
    UNION ALL SELECT 'A', h FROM h
    UNION ALL SELECT 'A', 1 - h FROM h
    UNION ALL SELECT 'B', h FROM h
    UNION ALL SELECT 'B', 0::pg_catalog.numeric FROM h
    UNION ALL SELECT 'B', 1 - h FROM h
) t;

WITH h AS (SELECT ('1' || repeat('0', 20))::pg_catalog.numeric AS h)
SELECT round(stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN'), 12) AS ssb_num_h20_neq
FROM (
    SELECT 'A' AS g, 0::pg_catalog.numeric AS x FROM h
    UNION ALL SELECT 'A', h FROM h
    UNION ALL SELECT 'A', 2 - h FROM h
    UNION ALL SELECT 'B', h FROM h
    UNION ALL SELECT 'B', 0::pg_catalog.numeric FROM h
    UNION ALL SELECT 'B', 1 - h FROM h
) t;

-- Extreme finite Numeric: DF_BETWEEN/DF_WITHIN must not overflow on 9e131071 vs -9e131071
SELECT stats_one_way_anova(g, x, 'DF_BETWEEN') AS dfb_ext_num,
       stats_one_way_anova(g, x, 'DF_WITHIN') AS dfw_ext_num
FROM (VALUES ('A', ('9' || repeat('0', 131071))::pg_catalog.numeric),
             ('A', ('-9' || repeat('0', 131071))::pg_catalog.numeric),
             ('B', 0::pg_catalog.numeric)) t(g, x);

SELECT stats_one_way_anova(g, x, 'DF_WITHIN') IS NULL AS dfw_ext_nan_null
FROM (VALUES ('A', ('9' || repeat('0', 131071))::pg_catalog.numeric),
             ('A', 'NaN'::pg_catalog.numeric),
             ('B', 0::pg_catalog.numeric)) t(g, x);

-- Extreme between-group Numeric separation must not fail SSW / MSW
SELECT stats_one_way_anova(g, x, 'SUM_SQUARES_WITHIN') AS ssw_ext_1row,
       stats_one_way_anova(g, x, 'MEAN_SQUARES_WITHIN') IS NULL AS msw_ext_1row_null
FROM (VALUES ('A', ('9' || repeat('0', 131071))::pg_catalog.numeric),
             ('B', ('-9' || repeat('0', 131071))::pg_catalog.numeric)) t(g, x);

SELECT stats_one_way_anova(g, x, 'SUM_SQUARES_WITHIN') AS ssw_ext_2row,
       stats_one_way_anova(g, x, 'MEAN_SQUARES_WITHIN') AS msw_ext_2row
FROM (VALUES ('A', ('9' || repeat('0', 131071))::pg_catalog.numeric),
             ('A', ('9' || repeat('0', 131071))::pg_catalog.numeric),
             ('B', ('-9' || repeat('0', 131071))::pg_catalog.numeric),
             ('B', ('-9' || repeat('0', 131071))::pg_catalog.numeric)) t(g, x);

-- Finite observations may have an unrepresentable difference while the
-- requested statistics are exact and small. Force the observation order.
WITH h(v) AS (VALUES ('9e131071'::pg_catalog.numeric)),
s(g, x, i) AS (
  SELECT 'A', -v, 1 FROM h UNION ALL SELECT 'A', v, 2 FROM h
  UNION ALL SELECT 'B', 0::pg_catalog.numeric, 3)
SELECT stats_one_way_anova(g, x, 'F_RATIO' ORDER BY i) AS f,
       stats_one_way_anova(g, x, 'SIG' ORDER BY i) AS sig FROM s;

-- The two group means differ by one half, despite their large common offset.
WITH h(v) AS (VALUES ('9e131071'::pg_catalog.numeric)),
s(g, x, i) AS (
  SELECT 'A', 0::pg_catalog.numeric, 1 UNION ALL SELECT 'A', v, 2 FROM h
  UNION ALL SELECT 'B', 0::pg_catalog.numeric, 3
  UNION ALL SELECT 'B', v + 1, 4 FROM h)
SELECT stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN' ORDER BY i) AS ssb,
       stats_one_way_anova(g, x, 'MEAN_SQUARES_BETWEEN' ORDER BY i) AS msb FROM s;

-- Unequal counts and group sums beyond the Numeric range. Group A's mean
-- is H and group B's mean is H + 1/3, giving a between-group SS of 2/15.
WITH h(v) AS (VALUES ('9e131071'::pg_catalog.numeric)),
s(g, x, i) AS (
  SELECT g, h.v + d, i FROM h CROSS JOIN
    (VALUES ('A', 0, 1), ('A', 0, 2), ('B', 0, 3), ('B', 0, 4),
            ('B', 1, 5)) t(g, d, i))
SELECT abs(stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN' ORDER BY i)
           * 15 - 2) < 1e-13 AS unequal_counts FROM s;

-- =========================================================================
-- 5. Many distinct groups (rehash) + Parallel aggregation (datumSerialize/Restore)
-- =========================================================================
CREATE TABLE ora_anova_par (
    part int4,
    grp_num number(6),
    grp_str varchar2(16 char) COLLATE "C",
    grp_chr char(8 char) COLLATE "C",
    grp_date date,
    grp_iv interval day(4) to second(0),
    grp_utf8 varchar2(16 char) COLLATE "C",
    grp_bit bit(8),
    val binary_double
);

-- 60 distinct groups per partition (group index independent of part = i % 2)
-- -> forces both 16- and 32-group open-addressing rehashes in every partition.
-- Also covers by-value (date), fixed-length by-ref (dsinterval), varlena UTF-8,
-- and non-hashable linear-fallback (bit) grouping types in parallel workers.
INSERT INTO ora_anova_par
SELECT (i % 2) AS part,
       ((i / 2) % 60)::number AS grp_num,
       ('g' || lpad(((i / 2) % 60)::text, 3, '0'))::varchar2(16 char) AS grp_str,
       ('c' || lpad(((i / 2) % 60)::text, 3, '0'))::char(8 char) AS grp_chr,
       (to_date('2026-01-01', 'YYYY-MM-DD') + ((i / 2) % 60)) AS grp_date,
       (((i / 2) % 60) * interval '1' day) AS grp_iv,
       (chr(19968 + ((i / 2) % 60)) || lpad(((i / 2) % 60)::text, 3, '0'))::varchar2(16 char) AS grp_utf8,
       (((i / 2) % 16)::bit(8)) AS grp_bit,
       (((i / 2) % 60) * 1.5 + (i % 7) * 0.25)::binary_double AS val
FROM generate_series(1, 24000) i;

-- Serial baseline
SET max_parallel_workers_per_gather = 0;
CREATE TEMP TABLE ora_anova_serial AS
SELECT part,
       stats_one_way_anova(grp_num, val, 'DF_BETWEEN') AS dfb_n,
       stats_one_way_anova(grp_num, val, 'DF_WITHIN') AS dfw_n,
       round(stats_one_way_anova(grp_num, val, 'F_RATIO')::numeric, 6) AS f_n,
       round(stats_one_way_anova(grp_str, val, 'F_RATIO')::numeric, 6) AS f_s,
       round(stats_one_way_anova(grp_chr, val, 'SIG')::numeric, 6) AS sig_c,
       round(stats_one_way_anova(grp_date, val, 'F_RATIO')::numeric, 6) AS f_d,
       round(stats_one_way_anova(grp_iv, val, 'F_RATIO')::numeric, 6) AS f_iv,
       round(stats_one_way_anova(grp_utf8, val, 'F_RATIO')::numeric, 6) AS f_u,
       round(stats_one_way_anova(grp_bit, val, 'F_RATIO')::numeric, 6) AS f_b
FROM ora_anova_par
GROUP BY part;

-- Forced parallel aggregation (exercises datumSerialize, datumRestore, combine)
SET max_parallel_workers_per_gather = 2;
SET parallel_setup_cost = 0;
SET parallel_tuple_cost = 0;
SET min_parallel_table_scan_size = 0;

EXPLAIN (COSTS OFF)
SELECT part, stats_one_way_anova(grp_str, val, 'F_RATIO')
FROM ora_anova_par
GROUP BY part;

SELECT s.part,
       s.dfb_n = p.dfb_n AS dfb_ok,
       s.dfw_n = p.dfw_n AS dfw_ok,
       s.f_n = p.f_n AS f_num_ok,
       s.f_s = p.f_s AS f_str_ok,
       s.sig_c = p.sig_c AS sig_chr_ok,
       s.f_d = p.f_d AS f_date_ok,
       s.f_iv = p.f_iv AS f_iv_ok,
       s.f_b = p.f_b AS f_bit_ok,
       p.dfb_n, p.dfw_n, p.f_n
FROM ora_anova_serial s
JOIN (
    SELECT part,
           stats_one_way_anova(grp_num, val, 'DF_BETWEEN') AS dfb_n,
           stats_one_way_anova(grp_num, val, 'DF_WITHIN') AS dfw_n,
           round(stats_one_way_anova(grp_num, val, 'F_RATIO')::numeric, 6) AS f_n,
           round(stats_one_way_anova(grp_str, val, 'F_RATIO')::numeric, 6) AS f_s,
           round(stats_one_way_anova(grp_chr, val, 'SIG')::numeric, 6) AS sig_c,
           round(stats_one_way_anova(grp_date, val, 'F_RATIO')::numeric, 6) AS f_d,
           round(stats_one_way_anova(grp_iv, val, 'F_RATIO')::numeric, 6) AS f_iv,
           round(stats_one_way_anova(grp_bit, val, 'F_RATIO')::numeric, 6) AS f_b
    FROM ora_anova_par
    GROUP BY part
) p ON s.part = p.part
ORDER BY s.part;

-- Parallel UTF-8 CJK grouping keys under narrower client_encoding = 'LATIN1'
-- (verifies internal datumSerialize performs no client_encoding transcoding)
BEGIN;
SET LOCAL client_encoding = 'LATIN1';
SELECT s.part,
       s.f_u = p.f_u AS f_utf8_latin1_ok,
       p.f_u
FROM ora_anova_serial s
JOIN (
    SELECT part,
           round(stats_one_way_anova(grp_utf8, val, 'F_RATIO')::numeric, 6) AS f_u
    FROM ora_anova_par
    GROUP BY part
) p ON s.part = p.part
ORDER BY s.part;
COMMIT;

-- Parallel ungrouped aggregate + parallel NUMBER (>2^53) + parallel 1-ULP + parallel 0-row validation
SELECT stats_one_way_anova(grp_str, val, 'DF_BETWEEN') AS total_dfb,
       stats_one_way_anova(grp_str, val, 'DF_WITHIN') AS total_dfw
FROM ora_anova_par;

CREATE TABLE ora_anova_num_par (g varchar2(4), x number, d binary_double);
INSERT INTO ora_anova_num_par
SELECT CASE WHEN i % 2 = 0 THEN 'A' ELSE 'B' END,
       CASE WHEN i % 2 = 0
            THEN 9007199254740992::number + ((i / 2) % 2)
            ELSE 9007199254740996::number + ((i / 2) % 2)
       END,
       CASE WHEN i % 2 = 0
            THEN (1 + (1 + ((i / 2) % 2)) * power(2::binary_double, -52))::binary_double
            ELSE (1 + (3 + ((i / 2) % 2)) * power(2::binary_double, -52))::binary_double
       END
FROM generate_series(0, 3999) i;

SELECT stats_one_way_anova(g, x, 'SUM_SQUARES_WITHIN') AS par_num_ssw,
       stats_one_way_anova(g, x, 'F_RATIO') AS par_num_f,
       stats_one_way_anova(g, d, 'F_RATIO') AS par_ulp_f
FROM ora_anova_num_par;

-- Parallel float8 Shewchuk cancellation, subnormal midpoint, and extreme-Numeric DF
CREATE TABLE ora_anova_r2_par (
    g varchar2(4),
    x_cancel binary_double,
    x_sub binary_double,
    x_ext pg_catalog.numeric
);
INSERT INTO ora_anova_r2_par
SELECT 'A',
       CASE WHEN i % 3 = 0 THEN power(2::binary_double, 100)
            WHEN i % 3 = 1 THEN 1::binary_double
            ELSE -power(2::binary_double, 100) END,
       CASE WHEN i % 2 = 0 THEN 0::binary_double
            ELSE power(2::binary_double, -1074) END,
       CASE WHEN i % 500 = 0 THEN ('9' || repeat('0', 131071))::pg_catalog.numeric
            WHEN i % 500 = 1 THEN ('-9' || repeat('0', 131071))::pg_catalog.numeric
            ELSE 0::pg_catalog.numeric END
FROM generate_series(0, 2999) i
UNION ALL
SELECT 'B', 0::binary_double, power(2::binary_double, -1074), 0::pg_catalog.numeric
FROM generate_series(1, 1000);

EXPLAIN (COSTS OFF)
SELECT round(stats_one_way_anova(g, x_cancel, 'SUM_SQUARES_BETWEEN')::numeric, 10),
       round(stats_one_way_anova(g, x_sub, 'F_RATIO')::numeric, 10),
       stats_one_way_anova(g, x_ext, 'DF_BETWEEN'),
       stats_one_way_anova(g, x_ext, 'DF_WITHIN')
FROM ora_anova_r2_par;

SELECT round(stats_one_way_anova(g, x_cancel, 'SUM_SQUARES_BETWEEN')::numeric, 10) AS par_cancel_ssb,
       round(stats_one_way_anova(g, x_sub, 'F_RATIO')::numeric, 10) AS par_sub_f,
       stats_one_way_anova(g, x_ext, 'DF_BETWEEN') AS par_ext_dfb,
       stats_one_way_anova(g, x_ext, 'DF_WITHIN') AS par_ext_dfw
FROM ora_anova_r2_par;

DROP TABLE ora_anova_r2_par;

-- Keep the opposite signs in separate partitions so partial aggregation
-- can combine A's two origins without first packing their difference.
CREATE TABLE ora_anova_r3_parts (p integer, g text, x pg_catalog.numeric)
    PARTITION BY LIST (p);
CREATE TABLE ora_anova_r3_left PARTITION OF ora_anova_r3_parts FOR VALUES IN (0)
    WITH (parallel_workers = 1);
CREATE TABLE ora_anova_r3_right PARTITION OF ora_anova_r3_parts FOR VALUES IN (1)
    WITH (parallel_workers = 1);
INSERT INTO ora_anova_r3_parts VALUES
    (0, 'A', '-9e131071'), (0, 'B', 0), (1, 'A', '9e131071');
INSERT INTO ora_anova_r3_parts
    SELECT i % 2, NULL, NULL FROM generate_series(1, 8000) i;
ANALYZE ora_anova_r3_parts;
SET enable_partitionwise_aggregate = on;
SELECT stats_one_way_anova(g, x, 'F_RATIO') AS f,
       stats_one_way_anova(g, x, 'SIG') AS sig FROM ora_anova_r3_parts;
RESET enable_partitionwise_aggregate;
DROP TABLE ora_anova_r3_parts;

-- NUMBER-mode between-group outputs beyond float8 range (~1.8e308) return
-- exact sys.number without premature IEEE-754 overflow, while results truly
-- exceeding sys.number range (~10^131072) still raise numeric overflow.
SELECT stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN')::pg_catalog.numeric = '2.5e399'::pg_catalog.numeric AS num_ssb_2_5e399,
       stats_one_way_anova(g, x, 'MEAN_SQUARES_BETWEEN')::pg_catalog.numeric = '2.5e399'::pg_catalog.numeric AS num_msb_2_5e399
FROM (VALUES ('A', 0::pg_catalog.numeric), ('A', '9e131071'::pg_catalog.numeric),
             ('B', 0::pg_catalog.numeric), ('B', ('9e131071'::pg_catalog.numeric + '1e200'::pg_catalog.numeric))) t(g, x);

SELECT stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN') AS num_ssb_overflow
FROM (VALUES ('A', 0::pg_catalog.numeric), ('A', '9e131071'::pg_catalog.numeric),
             ('B', 0::pg_catalog.numeric), ('B', 0::pg_catalog.numeric)) t(g, x);

-- Partitionwise partial aggregation combining an extreme-origin group across
-- partitions (A=[H, H+1] in p0 + A=[H], B=[H, H] in p1 -> SSB = 2/15).
CREATE TABLE ora_anova_r3_pw_parts (p integer, g text, x pg_catalog.numeric)
    PARTITION BY LIST (p);
CREATE TABLE ora_anova_r3_pw_left PARTITION OF ora_anova_r3_pw_parts FOR VALUES IN (0)
    WITH (parallel_workers = 1);
CREATE TABLE ora_anova_r3_pw_right PARTITION OF ora_anova_r3_pw_parts FOR VALUES IN (1)
    WITH (parallel_workers = 1);
INSERT INTO ora_anova_r3_pw_parts VALUES
    (0, 'A', '9e131071'), (0, 'A', '9e131071'::pg_catalog.numeric + 1),
    (1, 'A', '9e131071'), (1, 'B', '9e131071'), (1, 'B', '9e131071');
INSERT INTO ora_anova_r3_pw_parts
    SELECT i % 2, NULL, NULL FROM generate_series(1, 8000) i;
ANALYZE ora_anova_r3_pw_parts;
SET enable_partitionwise_aggregate = on;
SET enable_parallel_append = off;
EXPLAIN (COSTS OFF)
SELECT round(stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN')::pg_catalog.numeric, 10)
FROM ora_anova_r3_pw_parts;
SELECT round(stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN')::pg_catalog.numeric, 10) AS pw_extreme_ssb
FROM ora_anova_r3_pw_parts;
RESET enable_parallel_append;
RESET enable_partitionwise_aggregate;
DROP TABLE ora_anova_r3_pw_parts;

-- Parallel empty scan validates invalid/NULL selectors and returns NULL for valid
SELECT stats_one_way_anova(grp_str, val, 'F_RATIO') AS par_empty_valid
FROM ora_anova_par
WHERE val < -999999;
SELECT stats_one_way_anova(grp_str, val, 'INVALID')
FROM ora_anova_par
WHERE val < -999999;
SELECT stats_one_way_anova(grp_str, val, NULL)
FROM ora_anova_par
WHERE val < -999999;

DROP TABLE ora_anova_num_par;

RESET max_parallel_workers_per_gather;
RESET parallel_setup_cost;
RESET parallel_tuple_cost;
RESET min_parallel_table_scan_size;

-- =========================================================================
-- 6. Error handling: invalid, lowercase, NULL, empty-input, and non-constant
-- =========================================================================
SELECT stats_one_way_anova(deptno, sal, 'INVALID') FROM ora_anova_emp;
SELECT stats_one_way_anova(deptno, sal, 'sig') FROM ora_anova_emp;
SELECT stats_one_way_anova(deptno, sal, NULL) FROM ora_anova_emp;
SELECT stats_one_way_anova(g, x, 'INVALID')
FROM (SELECT NULL::varchar2(10) AS g, NULL::number AS x WHERE false) t;
SELECT stats_one_way_anova(g, x, NULL)
FROM (SELECT NULL::varchar2(10) AS g, NULL::number AS x WHERE false) t;
SELECT stats_one_way_anova(g, x, lower('SIG'))
FROM (SELECT NULL::varchar2(10) AS g, NULL::number AS x WHERE false) t;
SELECT stats_one_way_anova(g, x, 'INVALID') FILTER (WHERE false)
FROM (VALUES ('A', 10)) t(g, x);
DO $$
DECLARE
    rv text := 'F_RATIO';
    ans number;
BEGIN
    SELECT stats_one_way_anova(g, x, rv) INTO ans
    FROM (SELECT NULL::varchar2(10) AS g, NULL::number AS x WHERE false) t;
    IF ans IS NOT NULL THEN
        RAISE EXCEPTION 'expected NULL for empty input with valid bind parameter';
    END IF;
END $$;
DO $$
DECLARE
    rv text := 'INVALID';
    ans number;
BEGIN
    SELECT stats_one_way_anova(g, x, rv) INTO ans
    FROM (SELECT NULL::varchar2(10) AS g, NULL::number AS x WHERE false) t;
END $$;
SELECT stats_one_way_anova(g, x, rv)
FROM (VALUES ('A', 10, 'F_RATIO'), ('B', 20, 'SIG')) t(g, x, rv);
SELECT rv, stats_one_way_anova(g, x, rv)
FROM (VALUES ('F_RATIO', 'A', 0), ('F_RATIO', 'A', 2), ('F_RATIO', 'B', 4),
             ('SIG', 'A', 0), ('SIG', 'A', 2), ('SIG', 'B', 4)) t(rv, g, x)
GROUP BY rv;
SELECT rv, stats_one_way_anova(g, x, rv) OVER (PARTITION BY rv)
FROM (VALUES ('F_RATIO', 'A', 0), ('F_RATIO', 'A', 2), ('F_RATIO', 'B', 4)) t(rv, g, x);
SELECT stats_one_way_anova(deptno, sal, dname)
FROM ora_anova_emp
WHERE false;

-- A volatile selector is invalid even when the aggregate sees a single row
-- or when wrapped inside a scalar subquery (InitPlan).
DO $$
BEGIN
    BEGIN
        PERFORM stats_one_way_anova(g, x,
            CASE WHEN random() < 2 THEN 'SIG' ELSE 'F_RATIO' END)
        FROM (VALUES ('A', 1)) t(g, x);
        RAISE EXCEPTION 'expected a volatile ANOVA selector to be rejected';
    EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
END $$;
SELECT stats_one_way_anova(g, x, (SELECT CASE WHEN random() < 2 THEN 'SIG' ELSE 'F_RATIO' END))
FROM (VALUES ('A', 1)) t(g, x);
SELECT stats_one_way_anova(g, x, (SELECT CASE WHEN random() < 2 THEN 'SIG' ELSE 'F_RATIO' END))
FROM (VALUES ('A', 1)) t(g, x) WHERE false;
SELECT stats_one_way_anova(g, x, (SELECT CASE WHEN random() < 2 THEN 'SIG' ELSE 'F_RATIO' END)) OVER ()
FROM (VALUES ('A', 1), ('B', 2)) t(g, x);
SELECT stats_one_way_anova(g, x, (SELECT c FROM (VALUES (CASE WHEN random() < 2 THEN 'SIG' ELSE 'F_RATIO' END)) v(c)))
FROM (VALUES ('A', 1), ('B', 2)) t(g, x);
SELECT stats_one_way_anova(g, x, (SELECT 'SUM_SQUARES_BETWEEN' FROM (VALUES (1)) v))::pg_catalog.numeric AS nonvol_initplan_ssb
FROM (VALUES ('A', 1), ('A', 3), ('B', 5)) t(g, x);

-- Ordinary correlated SubPlans and join predicates (joinqual) inside selector
-- InitPlans must also be checked for volatility while keeping nonvolatile ones
-- accepted.
SELECT stats_one_way_anova(deptno, sal,
    (SELECT CASE WHEN (SELECT random() + e.empno::float8) > 0
                 THEN 'DF_BETWEEN' ELSE 'SIG' END
     FROM ora_anova_emp e LIMIT 1))
FROM ora_anova_emp;

SELECT stats_one_way_anova(deptno, sal,
    (SELECT CASE WHEN (SELECT e.empno + v.x FROM (VALUES (1)) v(x) OFFSET 0) > 0
                 THEN 'DF_BETWEEN' ELSE 'SIG' END
     FROM ora_anova_emp e ORDER BY e.empno LIMIT 1)) AS nonvol_subplan_dfb
FROM ora_anova_emp;

SELECT stats_one_way_anova(deptno, sal,
    (SELECT CASE WHEN r.empno IS NOT NULL THEN 'DF_BETWEEN' ELSE 'SIG' END
     FROM ora_anova_emp l LEFT JOIN ora_anova_emp r
       ON l.empno::float8 + r.empno::float8 > random()
     LIMIT 1))
FROM ora_anova_emp;

DO $$
DECLARE
    join_mode text;
    expect_node text;
    plan_line text;
    plan_txt text;
    q text := $q$
        SELECT stats_one_way_anova(deptno, sal,
            (SELECT CASE WHEN r.empno IS NOT NULL THEN 'DF_BETWEEN' ELSE 'SIG' END
             FROM ora_anova_emp l LEFT JOIN ora_anova_emp r
               ON l.deptno = r.deptno
              AND l.empno::float8 + r.empno::float8 > random()
             LIMIT 1))
        FROM ora_anova_emp
    $q$;
    caught int := 0;
BEGIN
    FOREACH join_mode IN ARRAY ARRAY['nestloop', 'mergejoin', 'hashjoin'] LOOP
        PERFORM set_config('enable_nestloop', CASE WHEN join_mode = 'nestloop' THEN 'on' ELSE 'off' END, true);
        PERFORM set_config('enable_mergejoin', CASE WHEN join_mode = 'mergejoin' THEN 'on' ELSE 'off' END, true);
        PERFORM set_config('enable_hashjoin', CASE WHEN join_mode = 'hashjoin' THEN 'on' ELSE 'off' END, true);
        expect_node := CASE join_mode
            WHEN 'nestloop' THEN 'Nested Loop Left Join'
            WHEN 'mergejoin' THEN 'Merge Left Join'
            ELSE 'Hash Left Join'
        END;
        plan_txt := '';
        FOR plan_line IN EXECUTE 'EXPLAIN (COSTS OFF) ' || q LOOP
            plan_txt := plan_txt || plan_line || E'\n';
        END LOOP;
        IF position(expect_node in plan_txt) = 0 THEN
            RAISE EXCEPTION 'expected % in plan for %, got: %', expect_node, join_mode, plan_txt;
        END IF;
        BEGIN
            EXECUTE q;
            RAISE EXCEPTION 'expected volatile % joinqual to be rejected', join_mode;
        EXCEPTION WHEN invalid_parameter_value THEN
            caught := caught + 1;
        END;
    END LOOP;
    IF caught <> 3 THEN
        RAISE EXCEPTION 'expected 3 volatile join modes rejected, got %', caught;
    END IF;
END $$;

SELECT stats_one_way_anova(deptno, sal,
    (SELECT CASE WHEN r.empno IS NOT NULL THEN 'DF_BETWEEN' ELSE 'SIG' END
     FROM ora_anova_emp l LEFT JOIN ora_anova_emp r
       ON l.deptno = r.deptno AND l.empno = r.empno
     ORDER BY l.empno LIMIT 1)) AS nonvol_joinqual_dfb
FROM ora_anova_emp;

-- Count calls to a test-only STABLE selector. A non-inlined PL function and
-- an uncached sequence make repeated evaluations visible.
CREATE SEQUENCE ora_anova_selector_evals NOCACHE;
CREATE FUNCTION ora_anova_counted_selector(i integer) RETURNS text
    LANGUAGE plisql STABLE AS $$
BEGIN
    PERFORM nextval('ora_anova_selector_evals');
    RETURN 'DF_BETWEEN';
END $$;
/
SELECT stats_one_way_anova(g, x, ora_anova_counted_selector(1))
           FILTER (WHERE false) OVER () IS NULL AS empty1,
       stats_one_way_anova(g, x, 'DF_BETWEEN') OVER () AS nonempty,
       stats_one_way_anova(g, x, ora_anova_counted_selector(2))
           FILTER (WHERE false) OVER () IS NULL AS empty2,
       stats_one_way_anova(g, x) OVER () IS NULL AS default_one_group,
       stats_one_way_anova(g, x, ora_anova_counted_selector(3))
           FILTER (WHERE false) OVER () IS NULL AS empty3
FROM (VALUES ('A', 1)) t(g, x);
SELECT last_value AS selector_evaluations FROM ora_anova_selector_evals;
DROP FUNCTION ora_anova_counted_selector(integer);
DROP SEQUENCE ora_anova_selector_evals;

-- Small NUMBER results near NUMERIC_DSCALE_MAX (16383): round to supported
-- decimal scale instead of failing numeric_in() and returning 0, while still
-- returning 0 when the value genuinely rounds to 0 at scale 16383.
SELECT stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN') = 5.1e-16382::number AS tiny_ssb_rounded,
       stats_one_way_anova(g, x, 'MEAN_SQUARES_BETWEEN') = 5.1e-16382::number AS tiny_msb_rounded
FROM (VALUES ('A', 0::number), ('A', 0::number),
             ('B', 2.25e-8191::number), ('B', 2.25e-8191::number)) t(g, x);

SELECT stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN') = 0::number AS underflow_ssb_zero
FROM (VALUES ('A', 0::number), ('A', 0::number),
             ('B', 1e-8193::number), ('B', 1e-8193::number)) t(g, x);

-- Numeric-mode SIG below the binary64 range (~1.102658e-400) remains positive
-- and accurate, while binary_double keeps the binary64 underflow cutoff (0)
-- and equal group means still return exact SIG = 1.
SELECT stats_one_way_anova(g, x, 'SIG') > 0::number AS sub_f8_sig_pos,
       round((stats_one_way_anova(g, x, 'SIG') * 1e400::number)::pg_catalog.numeric, 6) AS sub_f8_sig_scaled
FROM (VALUES ('A', -1e-200::number), ('A', 1e-200::number),
             ('B',  1e200::number)) t(g, x);

SELECT stats_one_way_anova(g, x, 'SIG') = 0::number AS f8_cutoff_zero
FROM (VALUES ('A', -1e-200::binary_double), ('A', 1e-200::binary_double),
             ('B',  1e200::binary_double)) t(g, x);

SELECT stats_one_way_anova(g, x, 'SIG') = 1::number AS equal_means_sig_one
FROM (VALUES ('A', -1e-200::number), ('A', 1e-200::number),
             ('B',  0::number)) t(g, x);

DROP TABLE ora_anova_par;
DROP TABLE ora_anova_emp;
