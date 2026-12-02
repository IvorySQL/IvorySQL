--
-- Oracle-compatible STATS_ONE_WAY_ANOVA(expr1, expr2 [, return_value])
--

-- =========================================================================
-- 1. Empty sets, all-NULL, single group, N = k, and zero-variance edge cases
-- =========================================================================
SELECT stats_one_way_anova(g, x) AS def_empty,
       stats_one_way_anova(g, x, 'SUM_SQUARES_BETWEEN') AS ssb_empty,
       stats_one_way_anova(g, x, 'SUM_SQUARES_WITHIN') AS ssw_empty,
       stats_one_way_anova(g, x, 'DF_BETWEEN') AS dfb_empty,
       stats_one_way_anova(g, x, 'DF_WITHIN') AS dfw_empty,
       stats_one_way_anova(g, x, 'F_RATIO') AS f_empty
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

-- =========================================================================
-- 4. Numerical stability: 1e200, 1e-200, {0,0} vs {1e-200,3e-200}, 1e15+x, NaN/Inf
-- =========================================================================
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

-- NaN / Infinity inputs return NULL cleanly
SELECT stats_one_way_anova(g, x) IS NULL AS nan_null
FROM (VALUES ('A', 1::binary_double), ('A', 'NaN'::binary_double),
             ('B', 3::binary_double), ('B', 4::binary_double)) t(g, x);

SELECT stats_one_way_anova(g, x, 'F_RATIO') IS NULL AS inf_null
FROM (VALUES ('A', 1::binary_double), ('A', 'Infinity'::binary_double),
             ('B', 3::binary_double), ('B', 4::binary_double)) t(g, x);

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

-- 60 distinct groups per partition -> forces multiple open-addressing rehashes
-- Also covers by-value (date), fixed-length by-ref (dsinterval), varlena UTF-8,
-- and non-hashable linear-fallback (bit) grouping types in parallel workers.
INSERT INTO ora_anova_par
SELECT (i % 2) AS part,
       (i % 60)::number AS grp_num,
       ('g' || lpad((i % 60)::text, 3, '0'))::varchar2(16 char) AS grp_str,
       ('c' || lpad((i % 60)::text, 3, '0'))::char(8 char) AS grp_chr,
       (to_date('2026-01-01', 'YYYY-MM-DD') + (i % 60)) AS grp_date,
       ((i % 60) * interval '1' day) AS grp_iv,
       (chr(19968 + (i % 60)) || lpad((i % 60)::text, 3, '0'))::varchar2(16 char) AS grp_utf8,
       ((i % 16)::bit(8)) AS grp_bit,
       ((i % 60) * 1.5 + (i % 7) * 0.25)::binary_double AS val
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

-- Parallel ungrouped aggregate
SELECT stats_one_way_anova(grp_str, val, 'DF_BETWEEN') AS total_dfb,
       stats_one_way_anova(grp_str, val, 'DF_WITHIN') AS total_dfw
FROM ora_anova_par;

RESET max_parallel_workers_per_gather;
RESET parallel_setup_cost;
RESET parallel_tuple_cost;
RESET min_parallel_table_scan_size;

-- =========================================================================
-- 6. Error handling: invalid, lowercase, NULL, and non-constant return_value
-- =========================================================================
SELECT stats_one_way_anova(deptno, sal, 'INVALID') FROM ora_anova_emp;
SELECT stats_one_way_anova(deptno, sal, 'sig') FROM ora_anova_emp;
SELECT stats_one_way_anova(deptno, sal, NULL) FROM ora_anova_emp;
SELECT stats_one_way_anova(g, x, rv)
FROM (VALUES ('A', 10, 'F_RATIO'), ('B', 20, 'SIG')) t(g, x, rv);

DROP TABLE ora_anova_par;
DROP TABLE ora_anova_emp;
