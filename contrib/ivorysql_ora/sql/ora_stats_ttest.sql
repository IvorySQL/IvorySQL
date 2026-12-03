--
-- Oracle-compatible STATS_T_TEST_ONE, STATS_T_TEST_PAIRED,
-- STATS_T_TEST_INDEP, and STATS_T_TEST_INDEPU statistical aggregates
--

-- =========================================================================
-- 1. Empty sets, all-NULL, insufficient rows, and zero variance
-- =========================================================================
SELECT stats_t_test_one(x),
       stats_t_test_one(x, 10),
       stats_t_test_one(x, 10, 'STATISTIC'),
       stats_t_test_one(x, 10, 'DF'),
       stats_t_test_paired(x, x),
       stats_t_test_indep(g, x),
       stats_t_test_indepu(g, x)
FROM (SELECT NULL::varchar2(4) AS g, NULL::number AS x WHERE false) t;

SELECT stats_t_test_one(x),
       stats_t_test_paired(x, y),
       stats_t_test_indep(g, x),
       stats_t_test_indepu(g, x)
FROM (VALUES (NULL::varchar2(4), NULL::number, NULL::number),
             (NULL::varchar2(4), NULL::number, NULL::number)) t(g, x, y);

-- Single observation (n = 1): all return NULL
SELECT stats_t_test_one(x, 0, 'DF') AS one_df,
       stats_t_test_one(x, 0, 'STATISTIC') AS one_t,
       stats_t_test_paired(x, y, 'DF') AS pair_df,
       stats_t_test_paired(x, y, 'TWO_SIDED_SIG') AS pair_p2
FROM (VALUES (42, 10), (NULL, 20), (NULL, NULL)) t(x, y);

-- Zero variance (constant values including non-binary-exact 0.1):
-- DF is n - 1, STATISTIC / ONE_SIDED_SIG / TWO_SIDED_SIG return NULL
SELECT stats_t_test_one(x, 5, 'DF') AS df_const,
       stats_t_test_one(x, 5, 'STATISTIC') IS NULL AS t_null,
       stats_t_test_one(x, 5, 'ONE_SIDED_SIG') IS NULL AS p1_null,
       stats_t_test_one(x, 5, 'TWO_SIDED_SIG') IS NULL AS p2_null
FROM (VALUES (5), (5), (5), (5)) t(x);

SELECT stats_t_test_one(x, 0.1, 'DF') AS df_dec,
       stats_t_test_one(x, 0.1, 'STATISTIC') IS NULL AS t_null,
       stats_t_test_one(x, 0.2, 'STATISTIC') IS NULL AS t_diff_null
FROM (VALUES (0.1::number), (0.1::number), (0.1::number), (0.1::number)) t(x);

-- =========================================================================
-- 2. STATS_T_TEST_ONE accuracy, return type, overloads, NULLs, and edge cases
-- =========================================================================
-- Oracle-compatible NUMBER return type without explicit SQL cast
SELECT pg_typeof(stats_t_test_one(x)) = 'sys.number'::regtype AS one_is_num,
       pg_typeof(stats_t_test_one(x, 0, 'DF')) = 'sys.number'::regtype AS one_df_is_num,
       pg_typeof(stats_t_test_paired(x, y)) = 'sys.number'::regtype AS pair_is_num,
       pg_typeof(stats_t_test_indep(g, x)) = 'sys.number'::regtype AS indep_is_num,
       pg_typeof(stats_t_test_indepu(g, x)) = 'sys.number'::regtype AS indepu_is_num,
       pg_typeof(stats_t_test_one(x)) AS one_type,
       pg_typeof(stats_t_test_paired(x, y)) AS pair_type,
       pg_typeof(stats_t_test_indep(g, x)) AS indep_type,
       pg_typeof(stats_t_test_indepu(g, x)) AS indepu_type,
       round(stats_t_test_one(x, 0, 'STATISTIC'), 6) AS one_t_no_cast
FROM (VALUES ('A', 0, 1), ('A', 2, 2), ('B', 4, 3), ('B', 6, 5)) t(g, x, y);

-- Exact Cauchy closed form (df = 1): x = {0, 2}, mean = 1, s = sqrt(2), se = 1
-- Against mu0 = 0 -> t = 1, p2 = 0.5, p1 = 0.25
-- Against mu0 = 2 -> t = -1, p2 = 0.5, p1 = 0.75 (upper tail)
SELECT stats_t_test_one(x, 0, 'DF') AS df,
       round(stats_t_test_one(x, 0, 'STATISTIC')::numeric, 6) AS t_pos,
       round(stats_t_test_one(x)::numeric, 6) AS p2_default,
       round(stats_t_test_one(x, 0)::numeric, 6) AS p2_2arg,
       round(stats_t_test_one(x, 0, 'TWO_SIDED_SIG')::numeric, 6) AS p2_pos,
       round(stats_t_test_one(x, 0, 'ONE_SIDED_SIG')::numeric, 6) AS p1_pos,
       round(stats_t_test_one(x, 2, 'STATISTIC')::numeric, 6) AS t_neg,
       round(stats_t_test_one(x, 2, 'TWO_SIDED_SIG')::numeric, 6) AS p2_neg,
       round(stats_t_test_one(x, 2, 'ONE_SIDED_SIG')::numeric, 6) AS p1_neg
FROM (VALUES (0), (2), (NULL)) t(x);

-- Exact df = 2 closed form and t = 0 symmetry (p2 = 1, p1 = 0.5)
SELECT stats_t_test_one(x, 2, 'DF') AS df2,
       round(stats_t_test_one(x, 2, 'STATISTIC')::numeric, 6) AS t_zero,
       round(stats_t_test_one(x, 2, 'TWO_SIDED_SIG')::numeric, 6) AS p2_zero,
       round(stats_t_test_one(x, 2, 'ONE_SIDED_SIG')::numeric, 6) AS p1_zero,
       round(stats_t_test_one(x, 0, 'STATISTIC')::numeric, 6) AS t_df2,
       round(stats_t_test_one(x, 0, 'TWO_SIDED_SIG')::numeric, 6) AS p2_df2
FROM (VALUES (1), (2), (3)) t(x);

-- General df = 4: x = {10, 12, 14, 16, 18}, mu0 = 10 -> t = 2*sqrt(2) = 2.828427
SELECT stats_t_test_one(x, 10, 'DF') AS df4,
       round(stats_t_test_one(x, 10, 'STATISTIC')::numeric, 6) AS t_stat,
       round(stats_t_test_one(x, 10, 'TWO_SIDED_SIG')::numeric, 6) AS p2,
       round(stats_t_test_one(x, 10, 'ONE_SIDED_SIG')::numeric, 6) AS p1
FROM (VALUES (10), (12), (14), (16), (18)) t(x);

-- NULL expr2 and NaN/Infinity inputs return NULL
SELECT stats_t_test_one(x, NULL::number) IS NULL AS null_mu0,
       stats_t_test_one(x, 'NaN'::binary_double) IS NULL AS nan_mu0,
       stats_t_test_one(x, 'Infinity'::binary_double) IS NULL AS inf_mu0
FROM (VALUES (1), (2), (3)) t(x);

SELECT stats_t_test_one(x, 0, 'STATISTIC') IS NULL AS nan_x,
       stats_t_test_one(y, 0, 'STATISTIC') IS NULL AS inf_x
FROM (VALUES (1::binary_double, 1::binary_double),
             (2::binary_double, 2::binary_double),
             ('NaN'::binary_double, 'Infinity'::binary_double)) t(x, y);

-- Numerical stability: large offset, extreme magnitudes (1e200, 1e-200)
SELECT round(stats_t_test_one(x, 10, 'STATISTIC')::numeric, 6) =
       round(stats_t_test_one(x + 1000000000, 1000000010, 'STATISTIC')::numeric, 6) AS shift_t_eq,
       round(stats_t_test_one(x, 10, 'TWO_SIDED_SIG')::numeric, 6) =
       round(stats_t_test_one(x + 1000000000, 1000000010, 'TWO_SIDED_SIG')::numeric, 6) AS shift_p_eq,
       round(stats_t_test_one(x, 10, 'STATISTIC')::numeric, 6) =
       round(stats_t_test_one(x::binary_double * 1e200::binary_double,
                              10e200::binary_double, 'STATISTIC')::numeric, 6) AS scale_hi_eq,
       round(stats_t_test_one(x, 10, 'STATISTIC')::numeric, 6) =
       round(stats_t_test_one(x::binary_double * 1e-200::binary_double,
                              10e-200::binary_double, 'STATISTIC')::numeric, 6) AS scale_lo_eq
FROM (VALUES (10), (12), (14), (16), (18)) t(x);

-- Extreme scale separation between sample (~1e-200) and mu0 (~1e200)
SELECT stats_t_test_one(x::binary_double * 1e-200::binary_double,
                        1e200::binary_double, 'TWO_SIDED_SIG') AS p2_extreme,
       stats_t_test_one(x::binary_double * 1e-200::binary_double,
                        1e200::binary_double, 'ONE_SIDED_SIG') AS p1_extreme
FROM (VALUES (1), (2), (3)) t(x);

-- Preserve small (sub-ULP) deviations from a large sample offset (2^52):
-- {4503599627370496, 4503599627370497} with mu0 = 4503599627370496 has exact
-- mean = 2^52 + 0.5, se = 0.5, statistic = 1 in both input orders and when
-- combined from two 1-row partial states.
SELECT stats_t_test_one(x, 4503599627370496::binary_double, 'STATISTIC') AS off_asc_t
FROM (VALUES (4503599627370496::binary_double), (4503599627370497::binary_double)) t(x);

SELECT stats_t_test_one(x, 4503599627370496::binary_double, 'STATISTIC') AS off_desc_t
FROM (VALUES (4503599627370497::binary_double), (4503599627370496::binary_double)) t(x);

CREATE TABLE ora_ttest_off_part (
    part_id int,
    x binary_double
) PARTITION BY RANGE (part_id);
CREATE TABLE ora_ttest_off_part_p1 PARTITION OF ora_ttest_off_part FOR VALUES FROM (1) TO (2);
CREATE TABLE ora_ttest_off_part_p2 PARTITION OF ora_ttest_off_part FOR VALUES FROM (2) TO (3);
INSERT INTO ora_ttest_off_part VALUES (1, 4503599627370496::binary_double);
INSERT INTO ora_ttest_off_part SELECT 1, NULL::binary_double FROM generate_series(1, 50);
INSERT INTO ora_ttest_off_part VALUES (2, 4503599627370497::binary_double);
INSERT INTO ora_ttest_off_part SELECT 2, NULL::binary_double FROM generate_series(1, 50);
ANALYZE ora_ttest_off_part;

SET enable_partitionwise_aggregate = on;
SET max_parallel_workers_per_gather = 0;

EXPLAIN (COSTS OFF)
SELECT stats_t_test_one(x, 4503599627370496::binary_double, 'STATISTIC')
FROM ora_ttest_off_part;

SELECT stats_t_test_one(x, 4503599627370496::binary_double, 'STATISTIC') AS off_part_asc_t
FROM ora_ttest_off_part;

TRUNCATE ora_ttest_off_part;
INSERT INTO ora_ttest_off_part VALUES (1, 4503599627370497::binary_double);
INSERT INTO ora_ttest_off_part SELECT 1, NULL::binary_double FROM generate_series(1, 50);
INSERT INTO ora_ttest_off_part VALUES (2, 4503599627370496::binary_double);
INSERT INTO ora_ttest_off_part SELECT 2, NULL::binary_double FROM generate_series(1, 50);
ANALYZE ora_ttest_off_part;

SELECT stats_t_test_one(x, 4503599627370496::binary_double, 'STATISTIC') AS off_part_desc_t
FROM ora_ttest_off_part;

-- Compensated summation: retain small mu0 and low-order partial-merge residuals
-- when large opposite-sign sample terms cancel ([2^100, -2^100], mu0 = 1 -> -2^-100;
-- partial merge [1] + [2^100, -2^100] in BOTH orders -> mean = 1/3, t = 2^-100/sqrt(3)).
SELECT round(stats_t_test_one(x, 1::binary_double, 'STATISTIC') * power(2::binary_double, 100)::number, 10) AS cancel_mu0_scaled
FROM (VALUES (power(2::binary_double, 100)::binary_double),
             (-power(2::binary_double, 100)::binary_double)) t(x);

TRUNCATE ora_ttest_off_part;
INSERT INTO ora_ttest_off_part VALUES (1, 1::binary_double);
INSERT INTO ora_ttest_off_part SELECT 1, NULL::binary_double FROM generate_series(1, 50);
INSERT INTO ora_ttest_off_part VALUES (2, power(2::binary_double, 100)::binary_double),
                                      (2, -power(2::binary_double, 100)::binary_double);
INSERT INTO ora_ttest_off_part SELECT 2, NULL::binary_double FROM generate_series(1, 50);
ANALYZE ora_ttest_off_part;

SELECT round(stats_t_test_one(x, 0::binary_double, 'STATISTIC') * power(2::binary_double, 100)::number, 10) AS merge_cancel_ab_scaled
FROM ora_ttest_off_part;

TRUNCATE ora_ttest_off_part;
INSERT INTO ora_ttest_off_part VALUES (1, power(2::binary_double, 100)::binary_double),
                                      (1, -power(2::binary_double, 100)::binary_double);
INSERT INTO ora_ttest_off_part SELECT 1, NULL::binary_double FROM generate_series(1, 50);
INSERT INTO ora_ttest_off_part VALUES (2, 1::binary_double);
INSERT INTO ora_ttest_off_part SELECT 2, NULL::binary_double FROM generate_series(1, 50);
ANALYZE ora_ttest_off_part;

SELECT round(stats_t_test_one(x, 0::binary_double, 'STATISTIC') * power(2::binary_double, 100)::number, 10) AS merge_cancel_ba_scaled
FROM ora_ttest_off_part;

-- The two non-NULL pairs reside in different partial aggregation states.
TRUNCATE ora_ttest_off_part;
INSERT INTO ora_ttest_off_part VALUES (1, 0::binary_double),
    (2, 0.000000000000000000867361737988403547205962240695953369140625::binary_double);
INSERT INTO ora_ttest_off_part SELECT p, NULL::binary_double
  FROM generate_series(1, 2) p, generate_series(1, 50);
ANALYZE ora_ttest_off_part;
EXPLAIN (COSTS OFF)
SELECT stats_t_test_paired(1::binary_double, x, 'STATISTIC') FROM ora_ttest_off_part;
SELECT stats_t_test_paired(1::binary_double, x, 'STATISTIC') = 2305843009213693951
       AS paired_partial_residual FROM ora_ttest_off_part;

RESET enable_partitionwise_aggregate;
RESET max_parallel_workers_per_gather;
DROP TABLE ora_ttest_off_part;

-- df = 1 far tail where |t| overflows float8: [0, 1] with mu0 = -1e308 has
-- se = 0.5, t ~= 2e308 (overflows float8), representable Cauchy p2 ~= 3.183099e-309
SELECT stats_t_test_one(x, -1e308::binary_double, 'TWO_SIDED_SIG') > 0 AS df1_tail_pos,
       round(stats_t_test_one(x, -1e308::binary_double, 'TWO_SIDED_SIG') * 1e309::number, 6) AS df1_p2_e309,
       round(stats_t_test_one(x, -1e308::binary_double, 'ONE_SIDED_SIG') * 1e309::number, 6) AS df1_p1_e309,
       stats_t_test_one(x, 1e308::binary_double, 'ONE_SIDED_SIG') AS df1_p1_neg_t
FROM (VALUES (0::binary_double), (1::binary_double)) t(x);

-- df = 2 far tail: {-1, 0, 1} with mu0 = -1e151 gives t ~= 1.732e151 and
-- representable two-sided probability ~= 3.333333e-303 (must not flush to 0)
SELECT stats_t_test_one(x, -1e151::binary_double, 'TWO_SIDED_SIG') > 0 AS df2_tail_pos,
       round(stats_t_test_one(x, -1e151::binary_double, 'TWO_SIDED_SIG') * 1e303::number, 6) AS df2_p2_e303,
       round(stats_t_test_one(x, -1e151::binary_double, 'ONE_SIDED_SIG') * 1e303::number, 6) AS df2_p1_e303
FROM (VALUES (-1::binary_double), (0::binary_double), (1::binary_double)) t(x);

-- Tiny |t| where x = df / (df + t^2) rounds to 1.0 in float8 (r^2 < DBL_EPSILON/2):
-- x = {-1, 1, -1, 1} has mean = 0, df = 3, se = 1/sqrt(3); mu0 = -1e-8/sqrt(3)
-- gives t = 1e-8, r^2 = 3.33e-17, exact 1 - p2 = (4 / (pi * sqrt(3))) * 1e-8 = 7.351052e-9.
SELECT round(((1.0 - stats_t_test_one(x, -1.0e-8 / sqrt(3.0), 'TWO_SIDED_SIG')) * 1.0e9)::numeric, 6) AS tiny_t_1mp2_e9
FROM (VALUES (-1::binary_double), (1::binary_double), (-1::binary_double), (1::binary_double)) t(x);

-- Large DF (>= 1e5, Hill Algorithm 395 path) with tiny |t| = 1e-3 and moderate |t| = 1.96
SELECT stats_t_test_one(x, -1.0e-3 / sqrt(100001.0), 'DF') AS big_df,
       round(stats_t_test_one(x, -1.0e-3 / sqrt(100001.0), 'STATISTIC')::numeric, 6) AS big_t_small,
       round(stats_t_test_one(x, -1.0e-3 / sqrt(100001.0), 'TWO_SIDED_SIG')::numeric, 9) AS big_p2_small,
       round(stats_t_test_one(x, -1.96 / sqrt(100001.0), 'TWO_SIDED_SIG')::numeric, 9) AS big_p2_196
FROM (
    SELECT CASE WHEN g % 2 = 0 THEN 1.0::binary_double ELSE -1.0::binary_double END AS x
    FROM generate_series(1, 100002) g
) t;

-- =========================================================================
-- 3. STATS_T_TEST_PAIRED accuracy, NULL pair filtering, and symmetry
-- =========================================================================
SELECT stats_t_test_paired(x, y, 'DF') AS df,
       round(stats_t_test_paired(x, y, 'STATISTIC')::numeric, 6) AS t_xy,
       round(stats_t_test_paired(y, x, 'STATISTIC')::numeric, 6) AS t_yx,
       round(stats_t_test_paired(x, y)::numeric, 6) AS p2_default,
       round(stats_t_test_paired(x, y, 'TWO_SIDED_SIG')::numeric, 6) AS p2_xy,
       round(stats_t_test_paired(x, y, 'ONE_SIDED_SIG'), 6) AS p1_xy,
       round(stats_t_test_paired(y, x, 'ONE_SIDED_SIG'), 6) AS p1_yx,
       round((stats_t_test_paired(x, y, 'ONE_SIDED_SIG') +
              stats_t_test_paired(y, x, 'ONE_SIDED_SIG'))::numeric, 6) AS p1_sum_one
FROM (VALUES
    (10, 8),
    (12, 9),
    (14, 15),
    (16, 10),
    (18, 12),
    (NULL, 5),
    (5, NULL)
) t(x, y);

-- Paired large sample offset preservation (both orders):
-- y = 0 so accumulated differences are 2^52 and 2^52 + 1 -> exact statistic = 9007199254740993
SELECT stats_t_test_paired(x, y, 'STATISTIC') AS pair_off_asc_t
FROM (VALUES
    (4503599627370496::binary_double, 0::binary_double),
    (4503599627370497::binary_double, 0::binary_double)
) t(x, y);

SELECT stats_t_test_paired(x, y, 'STATISTIC') AS pair_off_desc_t
FROM (VALUES
    (4503599627370497::binary_double, 0::binary_double),
    (4503599627370496::binary_double, 0::binary_double)
) t(x, y);

-- Paired difference overflow safety: x = 1e308, y = -1e308
SELECT stats_t_test_paired(x, y, 'DF') AS df_big,
       round(stats_t_test_paired(x, y, 'STATISTIC')::numeric, 6) AS t_big,
       round(stats_t_test_paired(x, y, 'TWO_SIDED_SIG')::numeric, 6) AS p2_big
FROM (VALUES
    (1.0e308::binary_double, -1.0e308::binary_double),
    (1.1e308::binary_double, -1.0e308::binary_double),
    (1.2e308::binary_double, -1.0e308::binary_double),
    (1.3e308::binary_double, -1.0e308::binary_double)
) t(x, y);

-- =========================================================================
-- 4. STATS_T_TEST_INDEP (pooled) & STATS_T_TEST_INDEPU (Welch unpooled)
-- =========================================================================
CREATE TEMP TABLE ora_ttest_samples (
    grp varchar2(10),
    val number
);
INSERT INTO ora_ttest_samples VALUES
    ('A', 10), ('A', 12), ('A', 14), ('A', 16),
    ('B', 20), ('B', 25), ('B', 30), ('B', 35), ('B', 40),
    (NULL, 999), ('A', NULL), ('B', NULL);

-- Pooled INDEP: default 2-arg, 3-arg, and 4-arg high-group orientation
SELECT stats_t_test_indep(grp, val, 'DF') AS df_p,
       round(stats_t_test_indep(grp, val)::numeric, 6) AS p2_def,
       round(stats_t_test_indep(grp, val, 'TWO_SIDED_SIG')::numeric, 6) AS p2_p,
       round(stats_t_test_indep(grp, val, 'STATISTIC')::numeric, 6) AS t_canon,
       round(stats_t_test_indep(grp, val, 'STATISTIC', 'B')::numeric, 6) AS t_b,
       round(stats_t_test_indep(grp, val, 'STATISTIC', 'A')::numeric, 6) AS t_a,
       round(stats_t_test_indep(grp, val, 'ONE_SIDED_SIG', 'B')::numeric, 6) AS p1_b,
       round(stats_t_test_indep(grp, val, 'ONE_SIDED_SIG', 'A')::numeric, 6) AS p1_a
FROM ora_ttest_samples;

-- Unpooled Welch INDEPU: fractional Welch-Satterthwaite DF and orientation
SELECT round(stats_t_test_indepu(grp, val, 'DF')::numeric, 6) AS df_u,
       round(stats_t_test_indepu(grp, val)::numeric, 6) AS p2_def,
       round(stats_t_test_indepu(grp, val, 'TWO_SIDED_SIG')::numeric, 6) AS p2_u,
       round(stats_t_test_indepu(grp, val, 'STATISTIC')::numeric, 6) AS t_canon,
       round(stats_t_test_indepu(grp, val, 'STATISTIC', 'B')::numeric, 6) AS t_b,
       round(stats_t_test_indepu(grp, val, 'STATISTIC', 'A')::numeric, 6) AS t_a,
       round(stats_t_test_indepu(grp, val, 'ONE_SIDED_SIG', 'B')::numeric, 6) AS p1_b,
       round(stats_t_test_indepu(grp, val, 'ONE_SIDED_SIG', 'A')::numeric, 6) AS p1_a
FROM ora_ttest_samples;

-- Polymorphic grouping types: CHAR(n) blank-padded equality, NUMBER + int4 expr3, INTEGER, DATE
SELECT stats_t_test_indep(g, x, 'DF') AS char_df,
       round(stats_t_test_indep(g, x, 'STATISTIC', 'A')::numeric, 6) AS char_t
FROM (VALUES
    ('A'::char(5), 10), ('A   '::char(5), 12), ('A '::char(5), 14),
    ('B'::char(5), 20), ('B  '::char(5), 22), ('B    '::char(5), 24)
) t(g, x);

SELECT stats_t_test_indep(g, x, 'DF') AS num_df,
       round(stats_t_test_indep(g, x, 'STATISTIC', 10)::numeric, 6) AS num_t,
       round(stats_t_test_indepu(g, x, 'DF')::numeric, 6) AS num_df_u
FROM (VALUES
    (10::number, 100), (10.00::number, 110), (10.0::number, 120),
    (20::number, 200), (20.00::number, 215), (20.0::number, 230)
) t(g, x);

SELECT stats_t_test_indep(g, x, 'DF') AS date_df,
       round(stats_t_test_indep(g, x, 'STATISTIC', DATE '2026-01-01')::numeric, 6) AS date_t
FROM (VALUES
    (DATE '2026-01-01', 10), (DATE '2026-01-01', 14), (DATE '2026-01-01', 18),
    (DATE '2026-01-02', 20), (DATE '2026-01-02', 24), (DATE '2026-01-02', 28)
) t(g, x);

-- Edge cases: n1 = 1 (valid for INDEP, NULL for INDEPU), single group, unmatched/NULL expr3
SELECT stats_t_test_indep(g, x, 'DF') AS p_n1_df,
       round(stats_t_test_indep(g, x, 'STATISTIC', 'A')::numeric, 6) AS p_n1_t,
       stats_t_test_indepu(g, x, 'DF') IS NULL AS u_n1_null,
       stats_t_test_indepu(g, x, 'STATISTIC', 'A') IS NULL AS u_n1_t_null
FROM (VALUES ('A', 10), ('B', 20), ('B', 22), ('B', 24)) t(g, x);

SELECT stats_t_test_indep(g, x) IS NULL AS one_grp_p,
       stats_t_test_indepu(g, x) IS NULL AS one_grp_u
FROM (VALUES ('A', 10), ('A', 12), ('A', 14)) t(g, x);

SELECT stats_t_test_indep(grp, val, 'STATISTIC', 'NONEXISTENT') IS NULL AS missing_high_p,
       stats_t_test_indepu(grp, val, 'ONE_SIDED_SIG', 'NONEXISTENT') IS NULL AS missing_high_u,
       stats_t_test_indep(grp, val, 'STATISTIC', NULL::varchar2(10)) IS NULL AS null_high_p,
       stats_t_test_indepu(grp, val, 'ONE_SIDED_SIG', NULL::varchar2(10)) IS NULL AS null_high_u
FROM ora_ttest_samples;

-- One group constant (zero variance), other group non-zero variance
SELECT stats_t_test_indep(g, x, 'DF') AS df_oneconst_p,
       round(stats_t_test_indep(g, x, 'STATISTIC', 'B')::numeric, 6) AS t_oneconst_p,
       round(stats_t_test_indepu(g, x, 'DF')::numeric, 6) AS df_oneconst_u,
       round(stats_t_test_indepu(g, x, 'STATISTIC', 'B')::numeric, 6) AS t_oneconst_u
FROM (VALUES ('A', 10), ('A', 10), ('A', 10), ('B', 20), ('B', 22), ('B', 24)) t(g, x);

-- Both groups zero variance: INDEP returns DF (NULL for stat/sig); INDEPU returns NULL for all
SELECT stats_t_test_indep(g, x, 'DF') AS df_bothconst_p,
       stats_t_test_indep(g, x, 'STATISTIC', 'B') IS NULL AS t_bothconst_p,
       stats_t_test_indepu(g, x, 'DF') IS NULL AS df_bothconst_u,
       stats_t_test_indepu(g, x, 'STATISTIC', 'B') IS NULL AS t_bothconst_u
FROM (VALUES ('A', 10), ('A', 10), ('B', 20), ('B', 20)) t(g, x);

-- Scale invariance at 1e150 and 1e-150 for INDEP and INDEPU
SELECT round(stats_t_test_indep(grp, val, 'STATISTIC', 'B')::numeric, 6) =
       round(stats_t_test_indep(grp, val::binary_double * 1e150::binary_double, 'STATISTIC', 'B')::numeric, 6) AS p_hi_eq,
       round(stats_t_test_indep(grp, val, 'STATISTIC', 'B')::numeric, 6) =
       round(stats_t_test_indep(grp, val::binary_double * 1e-150::binary_double, 'STATISTIC', 'B')::numeric, 6) AS p_lo_eq,
       round(stats_t_test_indepu(grp, val, 'DF')::numeric, 6) =
       round(stats_t_test_indepu(grp, val::binary_double * 1e150::binary_double, 'DF')::numeric, 6) AS u_hi_df_eq,
       round(stats_t_test_indepu(grp, val, 'STATISTIC', 'B')::numeric, 6) =
       round(stats_t_test_indepu(grp, val::binary_double * 1e-150::binary_double, 'STATISTIC', 'B')::numeric, 6) AS u_lo_t_eq
FROM ora_ttest_samples;

-- Zero group vs subnormal nonzero group: A = {0, 0}, B = {0, 2^-1074}, high = 'B'
-- Nonzero mean must not be scaled down to the zero group's exponent; both return 1.
WITH sub AS (
    SELECT 'A'::varchar2(4) AS g, 0::binary_double AS x
    UNION ALL SELECT 'A', 0::binary_double
    UNION ALL SELECT 'B', 0::binary_double
    UNION ALL SELECT 'B', power(2.0::binary_double, -1074.0::binary_double)::binary_double
)
SELECT stats_t_test_indep(g, x, 'STATISTIC', 'B') AS sub_indep_t,
       stats_t_test_indepu(g, x, 'STATISTIC', 'B') AS sub_indepu_t
FROM sub;

WITH sub_rev AS (
    SELECT 'A'::varchar2(4) AS g, 0::binary_double AS x
    UNION ALL SELECT 'A', 0::binary_double
    UNION ALL SELECT 'B', power(2.0::binary_double, -1074.0::binary_double)::binary_double
    UNION ALL SELECT 'B', 0::binary_double
)
SELECT stats_t_test_indep(g, x, 'STATISTIC', 'B') AS sub_rev_indep_t,
       stats_t_test_indepu(g, x, 'STATISTIC', 'B') AS sub_rev_indepu_t
FROM sub_rev;

-- Large sample offset preservation for INDEP and INDEPU (both input orders)
SELECT stats_t_test_indep(g, x, 'STATISTIC', 'B') AS indep_off_asc_t,
       stats_t_test_indepu(g, x, 'STATISTIC', 'B') AS indepu_off_asc_t
FROM (VALUES
    ('A', 4503599627370496::binary_double), ('A', 4503599627370496::binary_double),
    ('B', 4503599627370496::binary_double), ('B', 4503599627370497::binary_double)
) t(g, x);

SELECT stats_t_test_indep(g, x, 'STATISTIC', 'B') AS indep_off_desc_t,
       stats_t_test_indepu(g, x, 'STATISTIC', 'B') AS indepu_off_desc_t
FROM (VALUES
    ('A', 4503599627370496::binary_double), ('A', 4503599627370496::binary_double),
    ('B', 4503599627370497::binary_double), ('B', 4503599627370496::binary_double)
) t(g, x);

-- Compensated independent group mean difference: high = [2^100, -2^100] vs other = [1, 1]
-- Both pooled (INDEP) and Welch (INDEPU) must preserve -2^-100 rather than cancelling to 0.
SELECT round(stats_t_test_indep(g, x, 'STATISTIC', 'H') * power(2::binary_double, 100)::number, 10) AS indep_cancel_scaled,
       round(stats_t_test_indepu(g, x, 'STATISTIC', 'H') * power(2::binary_double, 100)::number, 10) AS indepu_cancel_scaled
FROM (VALUES
    ('H', power(2::binary_double, 100)::binary_double),
    ('H', -power(2::binary_double, 100)::binary_double),
    ('L', 1::binary_double),
    ('L', 1::binary_double)
) t(g, x);

-- Exact NUMBER, pg_catalog.numeric, int8, and varchar2 precision above 2^53
-- (measurements must not fold to identical float8 values before differencing)
SELECT stats_t_test_one(x, 9007199254740992::number, 'STATISTIC') AS num53_one_t,
       stats_t_test_one(x, 9007199254740992::number, 'TWO_SIDED_SIG') AS num53_one_p2,
       stats_t_test_paired(x, 0::number, 'STATISTIC') AS num53_pair_t
FROM (VALUES (9007199254740992::number), (9007199254740993::number)) t(x);

SELECT round(stats_t_test_indep(g, x, 'STATISTIC', 'B'), 6) AS num53_indep_t,
       round(stats_t_test_indepu(g, x, 'STATISTIC', 'B'), 6) AS num53_indepu_t
FROM (VALUES
    ('A', 9007199254740992::number), ('A', 9007199254740993::number),
    ('B', 9007199254740996::number), ('B', 9007199254740997::number)
) t(g, x);

SELECT stats_t_test_one(x_i8, 9007199254740992::int8, 'STATISTIC') AS i8_one_t,
       stats_t_test_one(x_pn, 9007199254740992::pg_catalog.numeric, 'STATISTIC') AS pgnum_one_t,
       stats_t_test_one(x_vc, '9007199254740992'::varchar2(20), 'STATISTIC') AS vc53_one_t
FROM (VALUES
    (9007199254740992::int8, 9007199254740992::pg_catalog.numeric, '9007199254740992'::varchar2(20)),
    (9007199254740993::int8, 9007199254740993::pg_catalog.numeric, '9007199254740993'::varchar2(20))
) t(x_i8, x_pn, x_vc);

-- Extreme NUMBER magnitudes outside float8 range (1e500)
SELECT round(stats_t_test_one(x, 0::number, 'STATISTIC'), 6) AS num_1e500_t,
       round(stats_t_test_one(x, 0::number, 'TWO_SIDED_SIG'), 6) AS num_1e500_p2
FROM (VALUES (0::number), (('2' || repeat('0', 500))::number)) t(x);

-- Exact high-precision STATISTIC formatting (zero %.15g intermediate rounding)
SELECT stats_t_test_one(v, 0, 'STATISTIC') AS exact_dec_close
FROM (VALUES (1.2345678901234567::number), (1.2345678901234569::number)) t(v);

SELECT stats_t_test_one(v, 0, 'STATISTIC') AS exact_dec_wide
FROM (VALUES (1.2345678901234567::number), (4.2345678901234567::number)) t(v);

SELECT stats_t_test_one(v, 0, 'STATISTIC') AS exact_u64_div3
FROM (VALUES (9223372036854775808::number), (9223372036854775811::number)) t(v);

SELECT stats_t_test_one(v, 0, 'STATISTIC') AS exact_u64_int
FROM (VALUES (18446744073709551616::number), (18446744073709551618::number)) t(v);

SELECT stats_t_test_one(v, 0, 'STATISTIC') AS exact_bd_2p52
FROM (VALUES (4503599627370496::binary_double), (4503599627370501::binary_double)) t(v);

-- Paired sum and variance retain the same binary subtraction residual.
SELECT 'paired residual', stats_t_test_paired(x,y,'STATISTIC' ORDER BY ord)=2305843009213693951,
       stats_t_test_paired(x,y,'STATISTIC' ORDER BY ord DESC)=2305843009213693951,
       stats_t_test_paired(x,y,'TWO_SIDED_SIG') > 0
  FROM (VALUES (1,1::pg_catalog.float8,0::pg_catalog.float8),
               (2,1::pg_catalog.float8,0.000000000000000000867361737988403547205962240695953369140625::pg_catalog.float8)) v(ord,x,y);
-- Distinct pairs may still have exactly equal differences.
SELECT 'equal differences', stats_t_test_paired(x,y,'STATISTIC') IS NULL
  FROM (VALUES (1::pg_catalog.float8,0::pg_catalog.float8),(2::pg_catalog.float8,1::pg_catalog.float8)) v(x,y);
-- Large terms cancel across pairs, with the tiny component live in between.
SELECT 'cross-row tiny', abs(stats_t_test_paired(x,y,'STATISTIC' ORDER BY ord)*'1e598'::pg_catalog.numeric+0.5)<0.0000000001,
       abs(stats_t_test_paired(x,y,'STATISTIC' ORDER BY ord DESC)*'1e598'::pg_catalog.numeric+0.5)<0.0000000001
  FROM (VALUES (1,'1e308'::pg_catalog.float8,'1e-290'::pg_catalog.float8),(2,'-1e308'::pg_catalog.float8,0::pg_catalog.float8)) v(ord,x,y);
-- Preserve the reference mean across cancellation in the overflow fallback.
SELECT 'scaled fallback', abs(stats_t_test_one(x,'1e131050'::pg_catalog.numeric,'STATISTIC')*'9e21'::pg_catalog.numeric+1)<0.00000001, stats_t_test_one(x,0,'STATISTIC')=0
  FROM (VALUES ('9e131071'::pg_catalog.numeric),('-9e131071'::pg_catalog.numeric)) v(x);
SELECT 'tiny quotient', stats_t_test_one(x,1,'STATISTIC') * '1e1001'::pg_catalog.numeric = -1
  FROM (VALUES ('1e1001'::pg_catalog.numeric),('-1e1001'::pg_catalog.numeric)) v(x);
-- For these Welch samples df = .2525^2 / (.25^2 + .0025^2).
-- Reference tail constants follow from the leading Student tail density integral.
SELECT 'Welch tails '|| scale, abs(stats_t_test_indepu(g,x,'TWO_SIDED_SIG') *
         CASE WHEN scale=200 THEN '1e205'::pg_catalog.numeric ELSE '1e317'::pg_catalog.numeric END -
         CASE WHEN scale=200 THEN 3.17080775 ELSE 2.00165806 END) < 0.0001,
       stats_t_test_indepu(g,x,'ONE_SIDED_SIG','B') > 0
  FROM (VALUES (200,'1e200'::pg_catalog.numeric),(310,'1e310'::pg_catalog.numeric)) h(scale,off)
 CROSS JOIN LATERAL (VALUES ('A'::text,0::pg_catalog.numeric),('A'::text,1::pg_catalog.numeric),('B'::text,h.off),('B'::text,h.off+0.1)) v(g,x)
 GROUP BY scale ORDER BY scale;
-- A float8 reference cannot collapse two distinct bigint grouping keys.
SELECT 'native group', stats_t_test_indep(g,x,'STATISTIC','9007199254740992'::pg_catalog.float8)=stats_t_test_indep(g,x,'STATISTIC','9007199254740992'::pg_catalog.int8),
       stats_t_test_indepu(g,x,'STATISTIC','9007199254740992'::pg_catalog.float8)=stats_t_test_indepu(g,x,'STATISTIC','9007199254740992'::pg_catalog.int8)
  FROM (VALUES (9007199254740992::pg_catalog.int8,1::pg_catalog.numeric),(9007199254740992::pg_catalog.int8,2::pg_catalog.numeric),
               (9007199254740993::pg_catalog.int8,5::pg_catalog.numeric),(9007199254740993::pg_catalog.int8,6::pg_catalog.numeric)) v(g,x);
-- The final packed decimal place is still representable.
SELECT stats_t_test_one(x,1,'STATISTIC') * '1e16383'::pg_catalog.numeric = -1 AS min_scale
FROM (VALUES ('1e16383'::pg_catalog.numeric),('-1e16383'::pg_catalog.numeric)) v(x);

-- Mixed date/timestamp selection preserves the time of day. Untyped and
-- explicitly NULL references retain their existing behavior.
SELECT stats_t_test_indep(g,x,'STATISTIC', timestamp '2026-01-01 12:00:00') IS NULL AS no_midday,
       stats_t_test_indepu(g,x,'STATISTIC','2026-01-01') < 0 AS literal_selected,
       stats_t_test_indep(g,x,'STATISTIC', NULL::pg_catalog.text) IS NULL AS null_ref
  FROM (VALUES (date '2026-01-01',1),(date '2026-01-01',2),
               (date '2026-01-02',5),(date '2026-01-02',6)) v(g,x);

-- A parameter with no declared type inherits the type of its known peer.
PREPARE r3_high_text AS SELECT sys.stats_t_test_indep(g,x,'STATISTIC',$1)
  FROM (VALUES ('A'::pg_catalog.text,1::pg_catalog.int8),('A',2),('B',5),('B',6)) v(g,x);
PREPARE r3_high_int AS SELECT sys.stats_t_test_indepu(g,x,'STATISTIC',$1)
  FROM (VALUES (9007199254740992::pg_catalog.int8,1::pg_catalog.int8),
               (9007199254740992,2),(9007199254740993,5),(9007199254740993,6)) v(g,x);
PREPARE r3_known(pg_catalog.float8) AS SELECT sys.stats_t_test_indep(g,x,'STATISTIC',$1)
  FROM (VALUES (9007199254740992::pg_catalog.int8,1::pg_catalog.int8),
               (9007199254740992,2),(9007199254740993,5),(9007199254740993,6)) v(g,x);
PREPARE r3_key AS SELECT sys.stats_t_test_indep($1,1::pg_catalog.int8,'STATISTIC',3::pg_catalog.int8);
PREPARE r3_both AS SELECT sys.stats_t_test_indepu($1,1::pg_catalog.int8,'STATISTIC',$2);
SELECT name, parameter_types = CASE name
       WHEN 'r3_high_text' THEN ARRAY['pg_catalog.text'::regtype]
       WHEN 'r3_known' THEN ARRAY['pg_catalog.float8'::regtype]
       WHEN 'r3_both' THEN ARRAY['pg_catalog.text'::regtype,'pg_catalog.text'::regtype]
       ELSE ARRAY['pg_catalog.int8'::regtype] END AS inferred
  FROM pg_prepared_statements WHERE name LIKE 'r3_%' ORDER BY name;
-- Use an untyped extended-protocol bind whose last integer is not exact in float8.
SELECT sys.stats_t_test_indepu(g,x,'STATISTIC',$1) > 0 AS bound_high
  FROM (VALUES (9007199254740992::pg_catalog.int8,1::pg_catalog.int8),
               (9007199254740992,2),(9007199254740993,5),(9007199254740993,6)) v(g,x)
\bind 9007199254740993
\g
DEALLOCATE r3_high_text;
DEALLOCATE r3_high_int;
DEALLOCATE r3_known;
DEALLOCATE r3_key;
DEALLOCATE r3_both;

-- Matching by name alone would also change this user-defined aggregate.
CREATE AGGREGATE pg_temp.stats_t_test_indep(anycompatible, pg_catalog.int8,
    sys.ora_stats_ttest_selector, pg_catalog.any) (
    SFUNC = sys.ora_stats_ttest_indep_int8_transfn4, STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indep_finalfn);
PREPARE r3_shadow AS SELECT pg_temp.stats_t_test_indep('A'::pg_catalog.text,
    1::pg_catalog.int8,'STATISTIC',$1);
-- Other uses of "any" still require a type for an external parameter.
PREPARE r3_ordinary AS SELECT pg_catalog.pg_typeof($1);
DROP AGGREGATE pg_temp.stats_t_test_indep(anycompatible, pg_catalog.int8,
    sys.ora_stats_ttest_selector, pg_catalog.any);

-- Extreme NUMBER values near Numeric overflow ceiling (1e131072) fall back cleanly
SELECT stats_t_test_one(v, 0, 'STATISTIC') AS ext_one_opp_t,
       stats_t_test_one(v, 0, 'TWO_SIDED_SIG') AS ext_one_opp_p2
FROM (VALUES (9e131071::number), (-9e131071::number)) t(v);

SELECT round(stats_t_test_one(v, 0, 'STATISTIC')::numeric, 6) AS ext_one_sum_t,
       round(stats_t_test_one(v, 0, 'TWO_SIDED_SIG')::numeric, 6) AS ext_one_sum_p2
FROM (VALUES (0::number), (6e131071::number), (6e131071::number)) t(v);

SELECT round(stats_t_test_one(v, -9e131071::number, 'STATISTIC')::numeric, 6) AS ext_one_mu0_t,
       round(stats_t_test_one(v, -9e131071::number, 'TWO_SIDED_SIG')::numeric, 6) AS ext_one_mu0_p2
FROM (VALUES (9e131071::number), (9e131071::number - 1e131070::number)) t(v);

SELECT round(stats_t_test_paired(a, b, 'STATISTIC')::numeric, 6) AS ext_pair_t,
       round(stats_t_test_paired(a, b, 'TWO_SIDED_SIG')::numeric, 6) AS ext_pair_p2
FROM (VALUES
    (9e131071::number, -9e131071::number),
    (8e131071::number, -8e131071::number)
) t(a, b);

SELECT round(stats_t_test_indep(g, v, 'STATISTIC')::numeric, 6) AS ext_indep_t,
       round(stats_t_test_indepu(g, v, 'STATISTIC')::numeric, 6) AS ext_indepu_t
FROM (VALUES
    ('a', 9e131071::number), ('a', 8e131071::number),
    ('b', -9e131071::number), ('b', -8e131071::number)
) t(g, v);

-- =========================================================================
-- 5. Oracle datatype coercion, GROUP BY, FILTER, and window OVER()
-- =========================================================================
SELECT round(stats_t_test_one(v_i2, 10, 'STATISTIC')::numeric, 6) AS t_i2,
       round(stats_t_test_one(v_i4, 10, 'STATISTIC')::numeric, 6) AS t_i4,
       round(stats_t_test_one(v_i8, 10, 'STATISTIC')::numeric, 6) AS t_i8,
       round(stats_t_test_one(v_pn, 10, 'STATISTIC')::numeric, 6) AS t_pgnum,
       round(stats_t_test_one(v_num, 10, 'STATISTIC')::numeric, 6) AS t_num,
       round(stats_t_test_one(v_f4, 10, 'STATISTIC')::numeric, 6) AS t_f4,
       round(stats_t_test_one(v_f8, 10, 'STATISTIC')::numeric, 6) AS t_f8,
       round(stats_t_test_one(v_bf, 10, 'STATISTIC')::numeric, 6) AS t_bf,
       round(stats_t_test_one(v_bd, 10, 'STATISTIC')::numeric, 6) AS t_bd,
       round(stats_t_test_one(v_vc, 10, 'STATISTIC')::numeric, 6) AS t_vc,
       round(stats_t_test_one(v_vc)::numeric, 6) AS p2_vc_1arg,
       stats_t_test_one(NULL) IS NULL AS one_null_ok,
       stats_t_test_paired(NULL, NULL) IS NULL AS pair_null_ok
FROM (VALUES
    (10::int2, 10::int4, 10::int8, 10::pg_catalog.numeric, 10::number, 10::float4, 10::float8, 10::binary_float, 10::binary_double, '10'::varchar2(10)),
    (12::int2, 12::int4, 12::int8, 12::pg_catalog.numeric, 12::number, 12::float4, 12::float8, 12::binary_float, 12::binary_double, '12'::varchar2(10)),
    (14::int2, 14::int4, 14::int8, 14::pg_catalog.numeric, 14::number, 14::float4, 14::float8, 14::binary_float, 14::binary_double, '14'::varchar2(10)),
    (16::int2, 16::int4, 16::int8, 16::pg_catalog.numeric, 16::number, 16::float4, 16::float8, 16::binary_float, 16::binary_double, '16'::varchar2(10)),
    (18::int2, 18::int4, 18::int8, 18::pg_catalog.numeric, 18::number, 18::float4, 18::float8, 18::binary_float, 18::binary_double, '18'::varchar2(10))
) t(v_i2, v_i4, v_i8, v_pn, v_num, v_f4, v_f8, v_bf, v_bd, v_vc);

-- Mixed-type concrete overloads preserve full precision (no float4 downcast or %.15g text rounding)
SELECT stats_t_test_one(v, 0::float4, 'STATISTIC') AS mix_i4_f4_one,
       stats_t_test_paired(v, 0::float4, 'STATISTIC') AS mix_i4_f4_pair
FROM (VALUES (16777216::int4), (16777217::int4)) t(v);

SELECT stats_t_test_one(v, '0'::varchar2(10), 'STATISTIC') AS mix_bd_vc_one,
       stats_t_test_paired(v, '0'::varchar2(10), 'STATISTIC') AS mix_bd_vc_pair
FROM (VALUES (4503599627370496::binary_double), (4503599627370497::binary_double)) t(v);

-- Non-collatable return_value selector avoids collation conflicts with expr1
SELECT round(stats_t_test_indep(g COLLATE "POSIX", x, 'STATISTIC'::text COLLATE "C")::numeric, 6) AS sel_col_indep,
       round(stats_t_test_indepu(g COLLATE "POSIX", x, 'STATISTIC'::text COLLATE "C")::numeric, 6) AS sel_col_indepu,
       round(stats_t_test_indep(g COLLATE "POSIX", x, 'STATISTIC'::text COLLATE "C", 'a'::text COLLATE "POSIX")::numeric, 6) AS sel_col_indep4
FROM (VALUES ('a', 1::number), ('a', 2::number), ('b', 5::number), ('b', 6::number)) t(g, x);

-- Blank-padded CHAR(n) / bpchar return_value selectors strip trailing spaces
SELECT stats_t_test_one(x, 0, 'STATISTIC'::char(20)) AS one_sel_char,
       stats_t_test_one(x, 0, 'STATISTIC'::char(20 byte)) AS one_sel_char_byte,
       stats_t_test_one(x, 0, 'STATISTIC'::pg_catalog.bpchar(20)) AS one_sel_bpchar
FROM (VALUES (1::number), (2::number)) t(x);

SELECT round(stats_t_test_indep(g, x, 'STATISTIC'::char(20))::numeric, 6) AS indep_sel_char,
       round(stats_t_test_indep(g, x, 'STATISTIC'::char(20 byte))::numeric, 6) AS indep_sel_char_byte,
       round(stats_t_test_indep(g, x, 'STATISTIC'::pg_catalog.bpchar(20))::numeric, 6) AS indep_sel_bpchar
FROM (VALUES ('a', 1::number), ('a', 2::number), ('b', 5::number), ('b', 6::number)) t(g, x);

-- GROUP BY + FILTER + Window OVER (PARTITION BY ...)
SELECT dept,
       stats_t_test_one(sal, 1500, 'DF') AS df,
       round(stats_t_test_one(sal, 1500, 'STATISTIC')::numeric, 6) AS t_stat,
       round(stats_t_test_one(sal, 1500, 'TWO_SIDED_SIG') FILTER (WHERE sal > 1000)::numeric, 6) AS p2_filt
FROM (VALUES
    (10, 1000), (10, 1500), (10, 2000), (10, 2500),
    (20, 2000), (20, 2200), (20, 2400), (20, 2600)
) t(dept, sal)
GROUP BY dept
ORDER BY dept;

SELECT dept, sal,
       round(stats_t_test_one(sal, 1500, 'STATISTIC') OVER (PARTITION BY dept)::numeric, 6) AS win_t
FROM (VALUES
    (10, 1000), (10, 2000), (10, 3000),
    (20, 2000), (20, 2500), (20, 3000)
) t(dept, sal)
ORDER BY dept, sal;

-- =========================================================================
-- 6. Error handling & Oracle parameter validation
-- =========================================================================
-- Non-numeric argument types rejected at parse time (including zero-row queries)
SELECT stats_t_test_one(d, d) FROM (VALUES (DATE '2026-01-01'), (DATE '2026-01-02')) t(d);
SELECT stats_t_test_one(1, true) WHERE false;
SELECT stats_t_test_one('{}'::jsonb, 1, 'STATISTIC') WHERE false;
SELECT stats_t_test_paired(ARRAY[1], 1) WHERE false;
SELECT stats_t_test_paired(true, false) FILTER (WHERE false);

-- Invalid return_value
SELECT stats_t_test_one(x, 0, 'INVALID_OPT') FROM (VALUES (1), (2), (3)) t(x);
SELECT stats_t_test_paired(x, y, 'BOGUS') FROM (VALUES (1, 2), (3, 4)) t(x, y);
SELECT stats_t_test_indep(g, x, 'NO_SUCH') FROM (VALUES ('A', 1), ('B', 2)) t(g, x);
SELECT stats_t_test_indepu(g, x, NULL) FROM (VALUES ('A', 1), ('B', 2)) t(g, x);

-- Fourth argument rejected for TWO_SIDED_SIG and DF
SELECT stats_t_test_indep(grp, val, 'TWO_SIDED_SIG', 'A') FROM ora_ttest_samples;
SELECT stats_t_test_indepu(grp, val, 'DF', 'A') FROM ora_ttest_samples;

-- Non-constant expr2 / return_value / expr3 rejected
SELECT stats_t_test_one(x, x, 'STATISTIC') FROM (VALUES (1), (2), (3)) t(x);
SELECT stats_t_test_one(x, 0, opt) FROM (VALUES (1, 'STATISTIC'), (2, 'DF')) t(x, opt);
SELECT stats_t_test_indep(g, x, 'STATISTIC', g) FROM (VALUES ('A', 1), ('A', 2), ('B', 3), ('B', 4)) t(g, x);

-- More than two distinct non-NULL groups rejected (even when measurement is NULL)
SELECT stats_t_test_indep(g, x) FROM (VALUES ('A', 1), ('B', 2), ('C', 3)) t(g, x);
SELECT stats_t_test_indepu(g, x) FROM (VALUES ('A', 1), ('B', 2), ('C', 3)) t(g, x);
SELECT stats_t_test_indep(g, x, 'DF')
FROM (VALUES ('A', 10), ('A', 12), ('B', 20), ('B', 22), ('C', NULL)) t(g, x);
SELECT stats_t_test_indepu(g, x, 'DF')
FROM (VALUES ('A', 10), ('A', 12), ('B', 20), ('B', 22), ('C', NULL)) t(g, x);
SELECT stats_t_test_indep(g, x, 'STATISTIC', 'A')
FROM (VALUES ('C', NULL), ('A', 10), ('A', 12), ('B', 20), ('B', 22)) t(g, x);
-- Two distinct non-NULL groups with NULL measurements preserve exact sample counts
SELECT stats_t_test_indep(g, x, 'DF') AS two_grp_null_df_p,
       stats_t_test_indepu(g, x, 'DF') AS two_grp_null_df_u
FROM (VALUES ('A', NULL), ('A', 10), ('A', 12), ('B', NULL), ('B', 20), ('B', 22)) t(g, x);

-- =========================================================================
-- 7. Large DF (Stirling path) and PARALLEL SAFE sequential vs parallel parity
-- =========================================================================
CREATE TABLE ora_ttest_par (
    dept int,
    grp varchar2(8),
    grp_num number,
    x number,
    y number
);
INSERT INTO ora_ttest_par
SELECT g % 4,
       CASE WHEN (g / 4) % 2 = 0 THEN 'HIGH' ELSE 'LOW' END,
       CASE WHEN (g / 4) % 2 = 0 THEN 20::number ELSE 10::number END,
       (g % 97)::number + CASE WHEN (g / 4) % 2 = 0 THEN 5.5 ELSE 0.0 END,
       (g % 89)::number
FROM generate_series(1, 5000) g;
ANALYZE ora_ttest_par;

-- Sequential baseline
SET max_parallel_workers_per_gather = 0;

CREATE TEMP TABLE ora_ttest_seq_all AS
SELECT stats_t_test_one(x, 50, 'DF') AS one_df,
       round(stats_t_test_one(x, 50, 'STATISTIC')::numeric, 8) AS one_t,
       round(stats_t_test_one(x, 50, 'TWO_SIDED_SIG')::numeric, 8) AS one_p2,
       round(stats_t_test_one(x, 50, 'ONE_SIDED_SIG')::numeric, 8) AS one_p1,
       round(stats_t_test_paired(x, y, 'STATISTIC')::numeric, 8) AS pair_t,
       round(stats_t_test_paired(x, y, 'TWO_SIDED_SIG')::numeric, 8) AS pair_p2,
       round(stats_t_test_indep(grp, x, 'STATISTIC', 'HIGH')::numeric, 8) AS ind_t,
       round(stats_t_test_indep(grp, x, 'TWO_SIDED_SIG')::numeric, 8) AS ind_p2,
       round(stats_t_test_indepu(grp_num, x, 'DF')::numeric, 8) AS indu_df,
       round(stats_t_test_indepu(grp_num, x, 'STATISTIC', 20)::numeric, 8) AS indu_t,
       round(stats_t_test_indepu(grp_num, x, 'ONE_SIDED_SIG', 20)::numeric, 8) AS indu_p1
FROM ora_ttest_par;

CREATE TEMP TABLE ora_ttest_seq_grp AS
SELECT dept,
       round(stats_t_test_one(x, 50, 'STATISTIC')::numeric, 8) AS one_t,
       round(stats_t_test_paired(x, y, 'TWO_SIDED_SIG')::numeric, 8) AS pair_p2,
       round(stats_t_test_indep(grp, x, 'STATISTIC', 'HIGH')::numeric, 8) AS ind_t,
       round(stats_t_test_indepu(grp, x, 'TWO_SIDED_SIG')::numeric, 8) AS indu_p2
FROM ora_ttest_par
GROUP BY dept;

-- Force parallel aggregate plans (exercises COMBINEFUNC / SERIALFUNC / DESERIALFUNC)
-- Disabling leader participation ensures partial states are produced by workers.
SET max_parallel_workers_per_gather = 2;
SET parallel_setup_cost = 0;
SET parallel_tuple_cost = 0;
SET min_parallel_table_scan_size = 0;
SET parallel_leader_participation = off;

-- Verify the planner uses Partial + Finalize Aggregate over Gather
EXPLAIN (COSTS OFF)
SELECT stats_t_test_one(x, 50, 'DF') AS one_df,
       round(stats_t_test_one(x, 50, 'STATISTIC')::numeric, 8) AS one_t,
       round(stats_t_test_one(x, 50, 'TWO_SIDED_SIG')::numeric, 8) AS one_p2,
       round(stats_t_test_one(x, 50, 'ONE_SIDED_SIG')::numeric, 8) AS one_p1,
       round(stats_t_test_paired(x, y, 'STATISTIC')::numeric, 8) AS pair_t,
       round(stats_t_test_paired(x, y, 'TWO_SIDED_SIG')::numeric, 8) AS pair_p2,
       round(stats_t_test_indep(grp, x, 'STATISTIC', 'HIGH')::numeric, 8) AS ind_t,
       round(stats_t_test_indep(grp, x, 'TWO_SIDED_SIG')::numeric, 8) AS ind_p2,
       round(stats_t_test_indepu(grp_num, x, 'DF')::numeric, 8) AS indu_df,
       round(stats_t_test_indepu(grp_num, x, 'STATISTIC', 20)::numeric, 8) AS indu_t,
       round(stats_t_test_indepu(grp_num, x, 'ONE_SIDED_SIG', 20)::numeric, 8) AS indu_p1
FROM ora_ttest_par;

EXPLAIN (COSTS OFF)
SELECT dept,
       round(stats_t_test_one(x, 50, 'STATISTIC')::numeric, 8) AS one_t,
       round(stats_t_test_paired(x, y, 'TWO_SIDED_SIG')::numeric, 8) AS pair_p2,
       round(stats_t_test_indep(grp, x, 'STATISTIC', 'HIGH')::numeric, 8) AS ind_t,
       round(stats_t_test_indepu(grp, x, 'TWO_SIDED_SIG')::numeric, 8) AS indu_p2
FROM ora_ttest_par
GROUP BY dept;

SELECT pg_stat_force_next_flush();
SELECT parallel_workers_launched AS par_all_workers_before
FROM pg_stat_database
WHERE datname = current_database() \gset

CREATE TEMP TABLE ora_ttest_par_all AS
SELECT stats_t_test_one(x, 50, 'DF') AS one_df,
       round(stats_t_test_one(x, 50, 'STATISTIC')::numeric, 8) AS one_t,
       round(stats_t_test_one(x, 50, 'TWO_SIDED_SIG')::numeric, 8) AS one_p2,
       round(stats_t_test_one(x, 50, 'ONE_SIDED_SIG')::numeric, 8) AS one_p1,
       round(stats_t_test_paired(x, y, 'STATISTIC')::numeric, 8) AS pair_t,
       round(stats_t_test_paired(x, y, 'TWO_SIDED_SIG')::numeric, 8) AS pair_p2,
       round(stats_t_test_indep(grp, x, 'STATISTIC', 'HIGH')::numeric, 8) AS ind_t,
       round(stats_t_test_indep(grp, x, 'TWO_SIDED_SIG')::numeric, 8) AS ind_p2,
       round(stats_t_test_indepu(grp_num, x, 'DF')::numeric, 8) AS indu_df,
       round(stats_t_test_indepu(grp_num, x, 'STATISTIC', 20)::numeric, 8) AS indu_t,
       round(stats_t_test_indepu(grp_num, x, 'ONE_SIDED_SIG', 20)::numeric, 8) AS indu_p1
FROM ora_ttest_par;

-- Confirm the global parallel query independently launched workers
SELECT pg_stat_force_next_flush();
SELECT parallel_workers_launched > :par_all_workers_before AS par_all_workers_used
FROM pg_stat_database
WHERE datname = current_database();

SELECT pg_stat_force_next_flush();
SELECT parallel_workers_launched AS par_grp_workers_before
FROM pg_stat_database
WHERE datname = current_database() \gset

CREATE TEMP TABLE ora_ttest_par_grp AS
SELECT dept,
       round(stats_t_test_one(x, 50, 'STATISTIC')::numeric, 8) AS one_t,
       round(stats_t_test_paired(x, y, 'TWO_SIDED_SIG')::numeric, 8) AS pair_p2,
       round(stats_t_test_indep(grp, x, 'STATISTIC', 'HIGH')::numeric, 8) AS ind_t,
       round(stats_t_test_indepu(grp, x, 'TWO_SIDED_SIG')::numeric, 8) AS indu_p2
FROM ora_ttest_par
GROUP BY dept;

-- Confirm the grouped parallel query independently launched workers
SELECT pg_stat_force_next_flush();
SELECT parallel_workers_launched > :par_grp_workers_before AS par_grp_workers_used
FROM pg_stat_database
WHERE datname = current_database();

SELECT s.one_df = p.one_df AS one_df_eq,
       s.one_t = p.one_t AS one_t_eq,
       s.one_p2 = p.one_p2 AS one_p2_eq,
       s.one_p1 = p.one_p1 AS one_p1_eq,
       s.pair_t = p.pair_t AS pair_t_eq,
       s.pair_p2 = p.pair_p2 AS pair_p2_eq,
       s.ind_t = p.ind_t AS ind_t_eq,
       s.ind_p2 = p.ind_p2 AS ind_p2_eq,
       s.indu_df = p.indu_df AS indu_df_eq,
       s.indu_t = p.indu_t AS indu_t_eq,
       s.indu_p1 = p.indu_p1 AS indu_p1_eq
FROM ora_ttest_seq_all s, ora_ttest_par_all p;

SELECT s.dept,
       s.one_t = p.one_t AS one_t_eq,
       s.pair_p2 = p.pair_p2 AS pair_p2_eq,
       s.ind_t = p.ind_t AS ind_t_eq,
       s.indu_p2 = p.indu_p2 AS indu_p2_eq
FROM ora_ttest_seq_grp s
JOIN ora_ttest_par_grp p ON s.dept = p.dept
ORDER BY s.dept;

-- Forced parallel test: Oracle DATE grouping with distinct HH24:MI:SS on the
-- same calendar day while NLS_DATE_FORMAT omits time (verifies bit-exact
-- datumSerialize/datumRestore preserves time components across workers).
SET NLS_DATE_FORMAT = 'YYYY-MM-DD';

CREATE TABLE ora_ttest_par_date (
    grp_dt date,
    x number
);
INSERT INTO ora_ttest_par_date
SELECT CASE WHEN g % 2 = 0
            THEN to_date('2026-01-01 08:00:00', 'YYYY-MM-DD HH24:MI:SS')
            ELSE to_date('2026-01-01 16:00:00', 'YYYY-MM-DD HH24:MI:SS')
       END,
       (g % 50)::number + CASE WHEN g % 2 = 0 THEN 0.0 ELSE 10.0 END
FROM generate_series(1, 5000) g;

SET max_parallel_workers_per_gather = 0;
CREATE TEMP TABLE ora_ttest_dt_seq AS
SELECT stats_t_test_indep(grp_dt, x, 'DF') AS p_df,
       round(stats_t_test_indep(grp_dt, x, 'STATISTIC',
             to_date('2026-01-01 16:00:00', 'YYYY-MM-DD HH24:MI:SS'))::numeric, 8) AS p_t,
       round(stats_t_test_indepu(grp_dt, x, 'DF')::numeric, 8) AS u_df,
       round(stats_t_test_indepu(grp_dt, x, 'STATISTIC',
             to_date('2026-01-01 16:00:00', 'YYYY-MM-DD HH24:MI:SS'))::numeric, 8) AS u_t
FROM ora_ttest_par_date;

SET max_parallel_workers_per_gather = 2;
CREATE TEMP TABLE ora_ttest_dt_par AS
SELECT stats_t_test_indep(grp_dt, x, 'DF') AS p_df,
       round(stats_t_test_indep(grp_dt, x, 'STATISTIC',
             to_date('2026-01-01 16:00:00', 'YYYY-MM-DD HH24:MI:SS'))::numeric, 8) AS p_t,
       round(stats_t_test_indepu(grp_dt, x, 'DF')::numeric, 8) AS u_df,
       round(stats_t_test_indepu(grp_dt, x, 'STATISTIC',
             to_date('2026-01-01 16:00:00', 'YYYY-MM-DD HH24:MI:SS'))::numeric, 8) AS u_t
FROM ora_ttest_par_date;

SELECT s.p_df = 4998 AS df_ok,
       s.p_t IS NOT NULL AND s.p_t = p.p_t AS p_t_eq,
       s.u_df IS NOT NULL AND s.u_df = p.u_df AS u_df_eq,
       s.u_t IS NOT NULL AND s.u_t = p.u_t AS u_t_eq
FROM ora_ttest_dt_seq s, ora_ttest_dt_par p;

RESET NLS_DATE_FORMAT;
DROP TABLE ora_ttest_par_date;

-- Forced parallel test: NUMBER values above 2^53 across all four aggregates
-- (verifies exact Numeric origin/offset-sum serialization and parallel combine).
CREATE TABLE ora_ttest_par_num53 (
    grp varchar2(4),
    x number,
    y number
);
INSERT INTO ora_ttest_par_num53
SELECT CASE WHEN g % 2 = 0 THEN 'A' ELSE 'B' END,
       CASE WHEN g % 2 = 0
            THEN 9007199254740992::number + ((g / 2) % 2)
            ELSE 9007199254740996::number + ((g / 2) % 2)
       END,
       0::number
FROM generate_series(0, 3999) g;
ANALYZE ora_ttest_par_num53;

SET max_parallel_workers_per_gather = 0;
CREATE TEMP TABLE ora_ttest_num53_seq AS
SELECT round(stats_t_test_one(x, 9007199254740992::number, 'STATISTIC')::numeric, 8) AS one_t,
       stats_t_test_paired(x, y, 'STATISTIC') AS pair_t,
       round(stats_t_test_indep(grp, x, 'STATISTIC', 'B')::numeric, 8) AS ind_t,
       round(stats_t_test_indepu(grp, x, 'STATISTIC', 'B')::numeric, 8) AS indu_t
FROM ora_ttest_par_num53;

SET max_parallel_workers_per_gather = 2;

EXPLAIN (COSTS OFF)
SELECT round(stats_t_test_one(x, 9007199254740992::number, 'STATISTIC')::numeric, 8) AS one_t,
       stats_t_test_paired(x, y, 'STATISTIC') AS pair_t,
       round(stats_t_test_indep(grp, x, 'STATISTIC', 'B')::numeric, 8) AS ind_t,
       round(stats_t_test_indepu(grp, x, 'STATISTIC', 'B')::numeric, 8) AS indu_t
FROM ora_ttest_par_num53;

SELECT pg_stat_force_next_flush();
SELECT parallel_workers_launched AS num53_workers_before
FROM pg_stat_database
WHERE datname = current_database() \gset

CREATE TEMP TABLE ora_ttest_num53_par AS
SELECT round(stats_t_test_one(x, 9007199254740992::number, 'STATISTIC')::numeric, 8) AS one_t,
       stats_t_test_paired(x, y, 'STATISTIC') AS pair_t,
       round(stats_t_test_indep(grp, x, 'STATISTIC', 'B')::numeric, 8) AS ind_t,
       round(stats_t_test_indepu(grp, x, 'STATISTIC', 'B')::numeric, 8) AS indu_t
FROM ora_ttest_par_num53;

SELECT pg_stat_force_next_flush();
SELECT parallel_workers_launched > :num53_workers_before AS num53_workers_used
FROM pg_stat_database
WHERE datname = current_database();

SELECT s.one_t IS NOT NULL AND s.one_t = p.one_t AS one_num53_par_eq,
       s.pair_t IS NOT NULL AND abs(s.pair_t - p.pair_t) / abs(s.pair_t) < 1e-14 AS pair_num53_par_eq,
       s.ind_t IS NOT NULL AND s.ind_t = p.ind_t AS ind_num53_par_eq,
       s.indu_t IS NOT NULL AND s.indu_t = p.indu_t AS indu_num53_par_eq
FROM ora_ttest_num53_seq s, ora_ttest_num53_par p;

DROP TABLE ora_ttest_par_num53;

-- Parallel execution with mixed NaN/Infinity and finite rows must return NULL.
-- Because parallel scans assign blocks dynamically across workers, deterministic
-- zero-count flag-only combine coverage (both operand orders) is verified below
-- using partitionwise partial aggregation.
CREATE TABLE ora_ttest_par_nan (
    grp varchar2(4),
    x binary_double,
    y binary_double
);
INSERT INTO ora_ttest_par_nan
SELECT 'A', 'NaN'::binary_double, 1.0
FROM generate_series(1, 400) g;
INSERT INTO ora_ttest_par_nan
SELECT CASE WHEN g % 2 = 0 THEN 'A' ELSE 'B' END,
       (g % 50)::binary_double,
       (g % 40)::binary_double
FROM generate_series(1, 5000) g;

CREATE TABLE ora_ttest_par_inf (
    grp varchar2(4),
    x binary_double,
    y binary_double
);
INSERT INTO ora_ttest_par_inf
SELECT 'A', 'Infinity'::binary_double, 1.0
FROM generate_series(1, 400) g;
INSERT INTO ora_ttest_par_inf
SELECT CASE WHEN g % 2 = 0 THEN 'A' ELSE 'B' END,
       (g % 50)::binary_double,
       (g % 40)::binary_double
FROM generate_series(1, 5000) g;

SELECT stats_t_test_one(x, 0, 'STATISTIC') IS NULL AS par_nan_one,
       stats_t_test_paired(x, y, 'STATISTIC') IS NULL AS par_nan_pair,
       stats_t_test_indep(grp, x, 'STATISTIC', 'A') IS NULL AS par_nan_indep,
       stats_t_test_indepu(grp, x, 'STATISTIC', 'A') IS NULL AS par_nan_indepu
FROM ora_ttest_par_nan;

SELECT stats_t_test_one(x, 0, 'STATISTIC') IS NULL AS par_inf_one,
       stats_t_test_paired(x, y, 'STATISTIC') IS NULL AS par_inf_pair,
       stats_t_test_indep(grp, x, 'STATISTIC', 'A') IS NULL AS par_inf_indep,
       stats_t_test_indepu(grp, x, 'STATISTIC', 'A') IS NULL AS par_inf_indepu
FROM ora_ttest_par_inf;

DROP TABLE ora_ttest_par_nan;
DROP TABLE ora_ttest_par_inf;

RESET parallel_leader_participation;
RESET max_parallel_workers_per_gather;
RESET parallel_setup_cost;
RESET parallel_tuple_cost;
RESET min_parallel_table_scan_size;

-- Deterministic zero-count non-finite combine coverage (both operand orders):
-- Partitionwise partial aggregation runs Partial Aggregate independently on
-- p1 and p2 in strict partition order and feeds both partial states into
-- COMBINEFUNC (no worker-scheduling dependence):
--   p1 = nonfinite only (n = 0, flag = true), p2 = finite (n > 0) -> dst->n == 0
--   p1 = finite (n > 0), p2 = nonfinite only (n = 0, flag = true) -> src->n == 0
CREATE TABLE ora_ttest_pw_nonfin (
    part_id int,
    grp varchar2(4),
    x binary_double,
    y binary_double
) PARTITION BY RANGE (part_id);
CREATE TABLE ora_ttest_pw_nonfin_p1 PARTITION OF ora_ttest_pw_nonfin FOR VALUES FROM (1) TO (2);
CREATE TABLE ora_ttest_pw_nonfin_p2 PARTITION OF ora_ttest_pw_nonfin FOR VALUES FROM (2) TO (3);

SET enable_partitionwise_aggregate = on;
SET max_parallel_workers_per_gather = 0;

-- Control: both partitions finite -> all four aggregates return non-NULL
INSERT INTO ora_ttest_pw_nonfin
SELECT 1, CASE WHEN g % 2 = 0 THEN 'A' ELSE 'B' END,
       (g % 17)::binary_double + 1.0, (g % 13)::binary_double
FROM generate_series(1, 50) g;
INSERT INTO ora_ttest_pw_nonfin
SELECT 2, CASE WHEN g % 2 = 0 THEN 'A' ELSE 'B' END,
       (g % 19)::binary_double + 2.0, (g % 11)::binary_double
FROM generate_series(1, 50) g;
ANALYZE ora_ttest_pw_nonfin;

EXPLAIN (COSTS OFF)
SELECT stats_t_test_one(x, 0, 'STATISTIC') IS NULL AS pw_one,
       stats_t_test_paired(x, y, 'STATISTIC') IS NULL AS pw_pair,
       stats_t_test_indep(grp, x, 'STATISTIC', 'A') IS NULL AS pw_indep,
       stats_t_test_indepu(grp, x, 'STATISTIC', 'A') IS NULL AS pw_indepu
FROM ora_ttest_pw_nonfin;

SELECT stats_t_test_one(x, 0, 'STATISTIC') IS NOT NULL AS fin_one,
       stats_t_test_paired(x, y, 'STATISTIC') IS NOT NULL AS fin_pair,
       stats_t_test_indep(grp, x, 'STATISTIC', 'A') IS NOT NULL AS fin_indep,
       stats_t_test_indepu(grp, x, 'STATISTIC', 'A') IS NOT NULL AS fin_indepu
FROM ora_ttest_pw_nonfin;

-- Order 1 (NaN -> dst->n == 0): p1 has only NaN, p2 has only finite rows
TRUNCATE ora_ttest_pw_nonfin;
INSERT INTO ora_ttest_pw_nonfin
SELECT 1, 'A', 'NaN'::binary_double, 1.0 FROM generate_series(1, 50) g;
INSERT INTO ora_ttest_pw_nonfin
SELECT 2, CASE WHEN g % 2 = 0 THEN 'A' ELSE 'B' END,
       (g % 19)::binary_double + 2.0, (g % 11)::binary_double
FROM generate_series(1, 50) g;
ANALYZE ora_ttest_pw_nonfin;

SELECT stats_t_test_one(x, 0, 'STATISTIC') IS NULL AS nan_dst0_one,
       stats_t_test_paired(x, y, 'STATISTIC') IS NULL AS nan_dst0_pair,
       stats_t_test_indep(grp, x, 'STATISTIC', 'A') IS NULL AS nan_dst0_indep,
       stats_t_test_indepu(grp, x, 'STATISTIC', 'A') IS NULL AS nan_dst0_indepu
FROM ora_ttest_pw_nonfin;

-- Order 2 (NaN -> src->n == 0): p1 has only finite rows, p2 has only NaN
TRUNCATE ora_ttest_pw_nonfin;
INSERT INTO ora_ttest_pw_nonfin
SELECT 1, CASE WHEN g % 2 = 0 THEN 'A' ELSE 'B' END,
       (g % 19)::binary_double + 2.0, (g % 11)::binary_double
FROM generate_series(1, 50) g;
INSERT INTO ora_ttest_pw_nonfin
SELECT 2, 'A', 'NaN'::binary_double, 1.0 FROM generate_series(1, 50) g;
ANALYZE ora_ttest_pw_nonfin;

SELECT stats_t_test_one(x, 0, 'STATISTIC') IS NULL AS nan_src0_one,
       stats_t_test_paired(x, y, 'STATISTIC') IS NULL AS nan_src0_pair,
       stats_t_test_indep(grp, x, 'STATISTIC', 'A') IS NULL AS nan_src0_indep,
       stats_t_test_indepu(grp, x, 'STATISTIC', 'A') IS NULL AS nan_src0_indepu
FROM ora_ttest_pw_nonfin;

-- Order 1 (Infinity -> dst->n == 0): p1 has only Infinity, p2 has only finite rows
TRUNCATE ora_ttest_pw_nonfin;
INSERT INTO ora_ttest_pw_nonfin
SELECT 1, 'A', 'Infinity'::binary_double, 1.0 FROM generate_series(1, 50) g;
INSERT INTO ora_ttest_pw_nonfin
SELECT 2, CASE WHEN g % 2 = 0 THEN 'A' ELSE 'B' END,
       (g % 19)::binary_double + 2.0, (g % 11)::binary_double
FROM generate_series(1, 50) g;
ANALYZE ora_ttest_pw_nonfin;

SELECT stats_t_test_one(x, 0, 'STATISTIC') IS NULL AS inf_dst0_one,
       stats_t_test_paired(x, y, 'STATISTIC') IS NULL AS inf_dst0_pair,
       stats_t_test_indep(grp, x, 'STATISTIC', 'A') IS NULL AS inf_dst0_indep,
       stats_t_test_indepu(grp, x, 'STATISTIC', 'A') IS NULL AS inf_dst0_indepu
FROM ora_ttest_pw_nonfin;

-- Order 2 (Infinity -> src->n == 0): p1 has only finite rows, p2 has only Infinity
TRUNCATE ora_ttest_pw_nonfin;
INSERT INTO ora_ttest_pw_nonfin
SELECT 1, CASE WHEN g % 2 = 0 THEN 'A' ELSE 'B' END,
       (g % 19)::binary_double + 2.0, (g % 11)::binary_double
FROM generate_series(1, 50) g;
INSERT INTO ora_ttest_pw_nonfin
SELECT 2, 'A', 'Infinity'::binary_double, 1.0 FROM generate_series(1, 50) g;
ANALYZE ora_ttest_pw_nonfin;

SELECT stats_t_test_one(x, 0, 'STATISTIC') IS NULL AS inf_src0_one,
       stats_t_test_paired(x, y, 'STATISTIC') IS NULL AS inf_src0_pair,
       stats_t_test_indep(grp, x, 'STATISTIC', 'A') IS NULL AS inf_src0_indep,
       stats_t_test_indepu(grp, x, 'STATISTIC', 'A') IS NULL AS inf_src0_indepu
FROM ora_ttest_pw_nonfin;

RESET enable_partitionwise_aggregate;
RESET max_parallel_workers_per_gather;
DROP TABLE ora_ttest_pw_nonfin;

DROP TABLE ora_ttest_par;
DROP TABLE ora_ttest_samples;
