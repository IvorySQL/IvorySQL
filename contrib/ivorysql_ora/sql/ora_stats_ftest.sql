--
-- Oracle-compatible STATS_F_TEST(expr1, expr2 [, return_value [, expr3]])
--

-- =========================================================================
-- 1. Exact closed-form accuracy & reciprocal symmetry
-- =========================================================================
-- Group A: {-1, 0, 1} -> n=3, df=2, s^2 = 1.0
-- Group B: {-sqrt(3), 0, sqrt(3)} -> n=3, df=2, s^2 = 3.0
-- Exact F_{2,2} CDF: P(F >= f) = 1 / (1 + f), so for f = 3:
--   ONE_SIDED_SIG = 0.25, TWO_SIDED_SIG = 0.50;
--   for f = 1/3: ONE_SIDED_SIG = 0.75, TWO_SIDED_SIG = 0.50.
CREATE TABLE ora_ftest_exact (
    grp varchar2(8) COLLATE "C",
    val binary_double
);
INSERT INTO ora_ftest_exact VALUES
    ('A', -1.0), ('A', 0.0), ('A', 1.0),
    ('B', -sqrt(3.0)), ('B', 0.0), ('B', sqrt(3.0)),
    (NULL, 999.0), ('A', NULL);

SELECT stats_f_test(grp, val, 'DF_NUM') AS df_num_def,
       stats_f_test(grp, val, 'DF_DEN') AS df_den_def,
       round(stats_f_test(grp, val, 'STATISTIC')::numeric, 6) AS f_def,
       round(stats_f_test(grp, val, 'ONE_SIDED_SIG')::numeric, 6) AS p1_def,
       round(stats_f_test(grp, val, 'TWO_SIDED_SIG')::numeric, 6) AS p2_def,
       round(stats_f_test(grp, val)::numeric, 6) AS p2_omit
FROM ora_ftest_exact;

SELECT stats_f_test(grp, val, 'DF_NUM', 'B') AS df_num_b,
       stats_f_test(grp, val, 'DF_DEN', 'B') AS df_den_b,
       round(stats_f_test(grp, val, 'STATISTIC', 'B')::numeric, 6) AS f_b,
       round(stats_f_test(grp, val, 'ONE_SIDED_SIG', 'B')::numeric, 6) AS p1_b,
       round(stats_f_test(grp, val, 'STATISTIC', 'A')::numeric, 6) AS f_a,
       round(stats_f_test(grp, val, 'ONE_SIDED_SIG', 'A')::numeric, 6) AS p1_a,
       round((stats_f_test(grp, val, 'ONE_SIDED_SIG', 'B') +
              stats_f_test(grp, val, 'ONE_SIDED_SIG', 'A'))::numeric, 6) AS p1_sum
FROM ora_ftest_exact;

-- Asymmetric degrees of freedom: df_num = 2 (n=3, s^2 = 5), df_den = 4 (n=5, s^2 = 2)
-- F = 2.5; exact P(F_{2,4} >= 2.5) = (4 / (4 + 2*2.5))^2 = (4/9)^2 = 16/81 = 0.197531
-- TWO_SIDED_SIG = 2 * 16/81 = 32/81 = 0.395062
CREATE TABLE ora_ftest_asym (
    grp varchar2(8) COLLATE "C",
    val binary_double
);
INSERT INTO ora_ftest_asym VALUES
    ('HIGH', -sqrt(5.0)), ('HIGH', 0.0), ('HIGH', sqrt(5.0)),
    ('LOW', -2.0), ('LOW', 0.0), ('LOW', 0.0), ('LOW', 0.0), ('LOW', 2.0);

SELECT stats_f_test(grp, val, 'DF_NUM') AS df_num,
       stats_f_test(grp, val, 'DF_DEN') AS df_den,
       round(stats_f_test(grp, val, 'STATISTIC')::numeric, 6) AS f_hi,
       round(stats_f_test(grp, val, 'ONE_SIDED_SIG')::numeric, 6) AS p1_hi,
       round(stats_f_test(grp, val, 'TWO_SIDED_SIG')::numeric, 6) AS p2,
       stats_f_test(grp, val, 'DF_NUM', 'LOW') AS df_num_lo,
       stats_f_test(grp, val, 'DF_DEN', 'LOW') AS df_den_lo,
       round(stats_f_test(grp, val, 'STATISTIC', 'LOW')::numeric, 6) AS f_lo,
       round(stats_f_test(grp, val, 'ONE_SIDED_SIG', 'LOW')::numeric, 6) AS p1_lo
FROM ora_ftest_asym;

-- Equal-variance deterministic tie-breaker (both bit-exact s^2 = 1.0 -> F = 1.0;
-- higher sort-order key 'B' with df = 4 is selected as numerator)
SELECT stats_f_test(g, x, 'DF_NUM') AS tie_df_num,
       stats_f_test(g, x, 'DF_DEN') AS tie_df_den,
       round(stats_f_test(g, x, 'STATISTIC')::numeric, 6) AS tie_f,
       round(stats_f_test(g, x, 'TWO_SIDED_SIG')::numeric, 6) AS tie_p2
FROM (VALUES
    ('A'::varchar2(4) COLLATE "C", -1.0::binary_double),
    ('A'::varchar2(4) COLLATE "C", 0.0::binary_double),
    ('A'::varchar2(4) COLLATE "C", 1.0::binary_double),
    ('B'::varchar2(4) COLLATE "C", -1.0::binary_double),
    ('B'::varchar2(4) COLLATE "C", -1.0::binary_double),
    ('B'::varchar2(4) COLLATE "C", 0.0::binary_double),
    ('B'::varchar2(4) COLLATE "C", 1.0::binary_double),
    ('B'::varchar2(4) COLLATE "C", 1.0::binary_double)
) t(g, x);

-- =========================================================================
-- 2. Numerical stability: large offset, extreme scale invariance & separation
-- =========================================================================
-- Large offset 1e9 + x must match unshifted dataset (zero cancellation)
SELECT round(stats_f_test(grp, val, 'STATISTIC')::numeric, 6) =
       round(stats_f_test(grp, val + 1.0e9::binary_double, 'STATISTIC')::numeric, 6) AS offset_f_eq,
       round(stats_f_test(grp, val, 'TWO_SIDED_SIG')::numeric, 6) =
       round(stats_f_test(grp, val + 1.0e9::binary_double, 'TWO_SIDED_SIG')::numeric, 6) AS offset_p2_eq
FROM ora_ftest_asym;

-- Adjacent float8 values (2^52 and 2^52 + 1): local-origin shifted moments
-- preserve exact unit differences in both ascending and descending order
SELECT stats_f_test(g, x, 'STATISTIC', 'A') AS adj_asc_f,
       round(stats_f_test(g, x, 'ONE_SIDED_SIG', 'A')::numeric, 6) AS adj_asc_p1,
       round(stats_f_test(g, x, 'TWO_SIDED_SIG')::numeric, 6) AS adj_asc_p2
FROM (VALUES
    ('A', 4503599627370496::binary_double),
    ('A', 4503599627370497::binary_double),
    ('B', 0::binary_double),
    ('B', 1::binary_double)
) t(g, x);

SELECT stats_f_test(g, x, 'STATISTIC', 'A') AS adj_desc_f,
       round(stats_f_test(g, x, 'ONE_SIDED_SIG', 'A')::numeric, 6) AS adj_desc_p1,
       round(stats_f_test(g, x, 'TWO_SIDED_SIG')::numeric, 6) AS adj_desc_p2
FROM (VALUES
    ('A', 4503599627370497::binary_double),
    ('A', 4503599627370496::binary_double),
    ('B', 0::binary_double),
    ('B', 1::binary_double)
) t(g, x);

-- Opposite-sign values near DBL_MAX (-2^1023, +2^1023) vs non-overflowing
-- reference group (0, +2^1023): only A's difference overflows float8, so exact
-- STATISTIC = 4 (omitting the +1 exponent shift would yield 1)
SELECT stats_f_test(g, x, 'STATISTIC', 'A') AS dblmax_f
FROM (VALUES
    ('A', -power(2.0::binary_double, 1023)),
    ('A',  power(2.0::binary_double, 1023)),
    ('B',  0::binary_double),
    ('B',  power(2.0::binary_double, 1023))
) t(g, x);

-- Scale invariance at 1e150 and 1e-150
SELECT round(stats_f_test(grp, val, 'STATISTIC')::numeric, 6) =
       round(stats_f_test(grp, val * 1.0e150::binary_double, 'STATISTIC')::numeric, 6) AS scale_hi_eq,
       round(stats_f_test(grp, val, 'STATISTIC')::numeric, 6) =
       round(stats_f_test(grp, val * 1.0e-150::binary_double, 'STATISTIC')::numeric, 6) AS scale_lo_eq
FROM ora_ftest_asym;

-- Extreme cross-group magnitude separation (group A ~ 1e120, group B ~ 1e-120):
-- separate per-group scale_exp prevents underflowing B's variance to 0;
-- F_B/A = 1e-480 underflows to 0, p2 = 0, DF_NUM/DF_DEN exact.
SELECT stats_f_test(g, x, 'DF_NUM') AS sep_df_num,
       stats_f_test(g, x, 'DF_DEN') AS sep_df_den,
       stats_f_test(g, x, 'TWO_SIDED_SIG') AS sep_p2,
       stats_f_test(g, x, 'ONE_SIDED_SIG', 'A') AS sep_p1_a,
       stats_f_test(g, x, 'ONE_SIDED_SIG', 'B') AS sep_p1_b
FROM (VALUES
    ('A', -1.0e120::binary_double), ('A', 0.0::binary_double), ('A', 1.0e120::binary_double),
    ('B', -1.0e-120::binary_double), ('B', 0.0::binary_double), ('B', 1.0e-120::binary_double)
) t(g, x);

-- Exact zero-variance handling (including non-binary-exact decimal 0.1)
SELECT stats_f_test(g, x, 'DF_NUM', 'ZERO') AS z_df_num,
       stats_f_test(g, x, 'DF_DEN', 'ZERO') AS z_df_den,
       stats_f_test(g, x, 'STATISTIC', 'ZERO') AS z_f_num,
       stats_f_test(g, x, 'ONE_SIDED_SIG', 'ZERO') AS z_p1_num,
       stats_f_test(g, x, 'TWO_SIDED_SIG') AS z_p2,
       stats_f_test(g, x, 'STATISTIC', 'POS') IS NULL AS z_f_den_null,
       stats_f_test(g, x, 'ONE_SIDED_SIG', 'POS') IS NULL AS z_p1_den_null
FROM (VALUES
    ('ZERO', 0.1::binary_double), ('ZERO', 0.1::binary_double), ('ZERO', 0.1::binary_double),
    ('POS', 1.0::binary_double), ('POS', 2.0::binary_double), ('POS', 3.0::binary_double)
) t(g, x);

-- Both groups constant -> 0/0 undefined -> NULL for STATISTIC/SIG, DF exact
SELECT stats_f_test(g, x, 'DF_NUM') AS zz_df_num,
       stats_f_test(g, x, 'DF_DEN') AS zz_df_den,
       stats_f_test(g, x, 'STATISTIC') IS NULL AS zz_f_null,
       stats_f_test(g, x, 'ONE_SIDED_SIG') IS NULL AS zz_p1_null,
       stats_f_test(g, x, 'TWO_SIDED_SIG') IS NULL AS zz_p2_null
FROM (VALUES
    ('A', 0.1::binary_double), ('A', 0.1::binary_double), ('A', 0.1::binary_double),
    ('B', 0.3::binary_double), ('B', 0.3::binary_double)
) t(g, x);

-- =========================================================================
-- 3. Polymorphic grouping types, Oracle datatypes, GROUP BY, FILTER, OVER()
-- =========================================================================
-- Blank-padded CHAR(5) grouping
SELECT stats_f_test(g, x, 'DF_NUM', 'B') AS char_df_num,
       round(stats_f_test(g, x, 'STATISTIC', 'B')::numeric, 6) AS char_f
FROM (VALUES
    ('A'::char(5) COLLATE "C", 10), ('A   '::char(5) COLLATE "C", 12), ('A '::char(5) COLLATE "C", 14),
    ('B'::char(5) COLLATE "C", 20), ('B  '::char(5) COLLATE "C", 24), ('B    '::char(5) COLLATE "C", 28)
) t(g, x);

-- NUMBER grouping with int4 expr3 literal
SELECT stats_f_test(g, x, 'DF_NUM', 20) AS num_df_num,
       round(stats_f_test(g, x, 'STATISTIC', 20)::numeric, 6) AS num_f
FROM (VALUES
    (10::number, 10), (10.00::number, 12), (10.0::number, 14),
    (20::number, 20), (20.00::number, 24), (20.0::number, 28)
) t(g, x);

-- DATE grouping
SELECT stats_f_test(g, x, 'DF_NUM', DATE '2026-01-02') AS dt_df_num,
       round(stats_f_test(g, x, 'STATISTIC', DATE '2026-01-02')::numeric, 6) AS dt_f
FROM (VALUES
    (DATE '2026-01-01', 10), (DATE '2026-01-01', 12), (DATE '2026-01-01', 14),
    (DATE '2026-01-02', 20), (DATE '2026-01-02', 24), (DATE '2026-01-02', 28)
) t(g, x);

-- Oracle value datatypes (NUMBER, BINARY_FLOAT, BINARY_DOUBLE, VARCHAR2)
SELECT round(stats_f_test(g, v_num, 'STATISTIC', 'B')::numeric, 6) AS f_num,
       round(stats_f_test(g, v_bf, 'STATISTIC', 'B')::numeric, 6) AS f_bf,
       round(stats_f_test(g, v_bd, 'STATISTIC', 'B')::numeric, 6) AS f_bd,
       round(stats_f_test(g, v_vc, 'STATISTIC', 'B')::numeric, 6) AS f_vc
FROM (VALUES
    ('A', 10::number, 10::binary_float, 10::binary_double, '10'::varchar2(10)),
    ('A', 12::number, 12::binary_float, 12::binary_double, '12'::varchar2(10)),
    ('A', 14::number, 14::binary_float, 14::binary_double, '14'::varchar2(10)),
    ('B', 20::number, 20::binary_float, 20::binary_double, '20'::varchar2(10)),
    ('B', 24::number, 24::binary_float, 24::binary_double, '24'::varchar2(10)),
    ('B', 28::number, 28::binary_float, 28::binary_double, '28'::varchar2(10))
) t(g, v_num, v_bf, v_bd, v_vc);

-- Edge cases: empty, single group, n=1 group, missing/NULL expr3, NaN/Inf
SELECT stats_f_test(grp, val) IS NULL AS empty_null
FROM ora_ftest_exact WHERE false;

SELECT stats_f_test(g, x) IS NULL AS one_grp_null
FROM (VALUES ('A', 1), ('A', 2), ('A', 3)) t(g, x);

SELECT stats_f_test(g, x) IS NULL AS n1_null,
       stats_f_test(g, x, 'DF_NUM') IS NULL AS n1_df_null
FROM (VALUES ('A', 1), ('B', 2), ('B', 4), ('B', 6)) t(g, x);

SELECT stats_f_test(grp, val, 'STATISTIC', 'NO_SUCH') IS NULL AS missing_high_null,
       stats_f_test(grp, val, 'STATISTIC', NULL::varchar2(8)) IS NULL AS null_high_null
FROM ora_ftest_exact;

SELECT stats_f_test(g, x) IS NULL AS nan_null
FROM (VALUES ('A', 1.0::binary_double), ('A', 'NaN'::binary_double), ('A', 3.0::binary_double),
             ('B', 2.0::binary_double), ('B', 4.0::binary_double)) t(g, x);

SELECT stats_f_test(g, x) IS NULL AS inf_null
FROM (VALUES ('A', 1.0::binary_double), ('A', 'Infinity'::binary_double), ('A', 3.0::binary_double),
             ('B', 2.0::binary_double), ('B', 4.0::binary_double)) t(g, x);

-- GROUP BY, FILTER, and Window OVER (PARTITION BY ...)
SELECT dept,
       round(stats_f_test(g, x, 'STATISTIC', 'B')::numeric, 6) AS f_grp,
       round(stats_f_test(g, x, 'TWO_SIDED_SIG') FILTER (WHERE x > 0)::numeric, 6) AS p2_filt
FROM (VALUES
    (10, 'A', 1), (10, 'A', 2), (10, 'A', 3),
    (10, 'B', 10), (10, 'B', 12), (10, 'B', 14),
    (20, 'A', 5), (20, 'A', 10), (20, 'A', 15),
    (20, 'B', 1), (20, 'B', 2), (20, 'B', 3)
) t(dept, g, x)
GROUP BY dept
ORDER BY dept;

SELECT dept, g, x,
       round(stats_f_test(g, x, 'STATISTIC', 'B') OVER (PARTITION BY dept)::numeric, 6) AS win_f
FROM (VALUES
    (10, 'A', 1), (10, 'A', 2), (10, 'A', 3),
    (10, 'B', 10), (10, 'B', 12), (10, 'B', 14)
) t(dept, g, x)
ORDER BY dept, g, x;

-- =========================================================================
-- 4. Error handling & Oracle parameter validation
-- =========================================================================
SELECT stats_f_test(g, x, 'INVALID') FROM (VALUES ('A', 1), ('A', 2), ('B', 3), ('B', 4)) t(g, x);
SELECT stats_f_test(g, x, NULL) FROM (VALUES ('A', 1), ('A', 2), ('B', 3), ('B', 4)) t(g, x);
-- 4th argument rejected for TWO_SIDED_SIG
SELECT stats_f_test(grp, val, 'TWO_SIDED_SIG', 'B') FROM ora_ftest_exact;
-- Non-constant return_value and expr3 rejected
SELECT stats_f_test(g, x, opt) FROM (VALUES ('A', 1, 'STATISTIC'), ('B', 2, 'DF_NUM')) t(g, x, opt);
SELECT stats_f_test(g, x, 'STATISTIC', g) FROM (VALUES ('A', 1), ('A', 2), ('B', 3), ('B', 4)) t(g, x);
-- More than 2 distinct non-NULL groups rejected
SELECT stats_f_test(g, x) FROM (VALUES ('A', 1), ('A', 2), ('B', 3), ('B', 4), ('C', 5), ('C', 6)) t(g, x);

-- =========================================================================
-- 5. PARALLEL SAFE: sequential vs parallel parity, DATE keys, NaN/Inf combine
-- =========================================================================
CREATE TABLE ora_ftest_par (
    dept int,
    grp varchar2(8) COLLATE "C",
    grp_num number,
    x number
);
INSERT INTO ora_ftest_par
SELECT g % 4,
       CASE WHEN (g / 4) % 2 = 0 THEN 'HIGH' ELSE 'LOW' END,
       CASE WHEN (g / 4) % 2 = 0 THEN 20::number ELSE 10::number END,
       CASE WHEN (g / 4) % 2 = 0 THEN ((g % 97) * 2.5)::number ELSE (g % 53)::number END
FROM generate_series(1, 5000) g;

SET max_parallel_workers_per_gather = 0;
CREATE TEMP TABLE ora_ftest_seq_all AS
SELECT stats_f_test(grp, x, 'DF_NUM') AS df_num,
       stats_f_test(grp, x, 'DF_DEN') AS df_den,
       round(stats_f_test(grp, x, 'STATISTIC', 'HIGH')::numeric, 8) AS f_hi,
       round(stats_f_test(grp, x, 'ONE_SIDED_SIG', 'HIGH')::numeric, 8) AS p1_hi,
       round(stats_f_test(grp, x, 'TWO_SIDED_SIG')::numeric, 8) AS p2,
       round(stats_f_test(grp_num, x, 'STATISTIC', 20)::numeric, 8) AS f_num
FROM ora_ftest_par;

CREATE TEMP TABLE ora_ftest_seq_grp AS
SELECT dept,
       round(stats_f_test(grp, x, 'STATISTIC', 'HIGH')::numeric, 8) AS f_hi,
       round(stats_f_test(grp, x, 'TWO_SIDED_SIG')::numeric, 8) AS p2
FROM ora_ftest_par
GROUP BY dept;

SET max_parallel_workers_per_gather = 2;
SET parallel_setup_cost = 0;
SET parallel_tuple_cost = 0;
SET min_parallel_table_scan_size = 0;

EXPLAIN (COSTS OFF)
SELECT stats_f_test(grp, x, 'STATISTIC', 'HIGH') FROM ora_ftest_par;

CREATE TEMP TABLE ora_ftest_par_all AS
SELECT stats_f_test(grp, x, 'DF_NUM') AS df_num,
       stats_f_test(grp, x, 'DF_DEN') AS df_den,
       round(stats_f_test(grp, x, 'STATISTIC', 'HIGH')::numeric, 8) AS f_hi,
       round(stats_f_test(grp, x, 'ONE_SIDED_SIG', 'HIGH')::numeric, 8) AS p1_hi,
       round(stats_f_test(grp, x, 'TWO_SIDED_SIG')::numeric, 8) AS p2,
       round(stats_f_test(grp_num, x, 'STATISTIC', 20)::numeric, 8) AS f_num
FROM ora_ftest_par;

CREATE TEMP TABLE ora_ftest_par_grp AS
SELECT dept,
       round(stats_f_test(grp, x, 'STATISTIC', 'HIGH')::numeric, 8) AS f_hi,
       round(stats_f_test(grp, x, 'TWO_SIDED_SIG')::numeric, 8) AS p2
FROM ora_ftest_par
GROUP BY dept;

SELECT s.df_num = p.df_num AS df_num_eq,
       s.df_den = p.df_den AS df_den_eq,
       s.f_hi = p.f_hi AS f_hi_eq,
       s.p1_hi = p.p1_hi AS p1_hi_eq,
       s.p2 = p.p2 AS p2_eq,
       s.f_num = p.f_num AS f_num_eq
FROM ora_ftest_seq_all s, ora_ftest_par_all p;

SELECT s.dept,
       s.f_hi = p.f_hi AS f_hi_eq,
       s.p2 = p.p2 AS p2_eq
FROM ora_ftest_seq_grp s
JOIN ora_ftest_par_grp p ON s.dept = p.dept
ORDER BY s.dept;

-- Forced parallel DATE test with NLS_DATE_FORMAT omitting HH24:MI:SS
SET NLS_DATE_FORMAT = 'YYYY-MM-DD';
CREATE TABLE ora_ftest_par_date (
    grp_dt date,
    x number
);
INSERT INTO ora_ftest_par_date
SELECT CASE WHEN g % 2 = 0
            THEN to_date('2026-01-01 08:00:00', 'YYYY-MM-DD HH24:MI:SS')
            ELSE to_date('2026-01-01 16:00:00', 'YYYY-MM-DD HH24:MI:SS')
       END,
       CASE WHEN g % 2 = 0 THEN ((g % 70) * 3.0)::number ELSE (g % 30)::number END
FROM generate_series(1, 5000) g;

SET max_parallel_workers_per_gather = 0;
CREATE TEMP TABLE ora_ftest_dt_seq AS
SELECT stats_f_test(grp_dt, x, 'DF_NUM',
                    to_date('2026-01-01 08:00:00', 'YYYY-MM-DD HH24:MI:SS')) AS df_num,
       round(stats_f_test(grp_dt, x, 'STATISTIC',
                          to_date('2026-01-01 08:00:00', 'YYYY-MM-DD HH24:MI:SS'))::numeric, 8) AS f_val
FROM ora_ftest_par_date;

SET max_parallel_workers_per_gather = 2;
CREATE TEMP TABLE ora_ftest_dt_par AS
SELECT stats_f_test(grp_dt, x, 'DF_NUM',
                    to_date('2026-01-01 08:00:00', 'YYYY-MM-DD HH24:MI:SS')) AS df_num,
       round(stats_f_test(grp_dt, x, 'STATISTIC',
                          to_date('2026-01-01 08:00:00', 'YYYY-MM-DD HH24:MI:SS'))::numeric, 8) AS f_val
FROM ora_ftest_par_date;

SELECT s.df_num = 2499 AS dt_df_ok,
       s.f_val IS NOT NULL AND s.f_val = p.f_val AS dt_f_eq
FROM ora_ftest_dt_seq s, ora_ftest_dt_par p;

RESET NLS_DATE_FORMAT;
DROP TABLE ora_ftest_par_date;

-- Forced parallel NaN & Infinity propagation through serialize/deserialize/combine
CREATE TABLE ora_ftest_par_nan (
    grp varchar2(4) COLLATE "C",
    x binary_double
);
INSERT INTO ora_ftest_par_nan
SELECT 'A', 'NaN'::binary_double FROM generate_series(1, 400) g;
INSERT INTO ora_ftest_par_nan
SELECT CASE WHEN g % 2 = 0 THEN 'A' ELSE 'B' END,
       (g % 50)::binary_double
FROM generate_series(1, 5000) g;

CREATE TABLE ora_ftest_par_inf (
    grp varchar2(4) COLLATE "C",
    x binary_double
);
INSERT INTO ora_ftest_par_inf
SELECT 'A', 'Infinity'::binary_double FROM generate_series(1, 400) g;
INSERT INTO ora_ftest_par_inf
SELECT CASE WHEN g % 2 = 0 THEN 'A' ELSE 'B' END,
       (g % 50)::binary_double
FROM generate_series(1, 5000) g;

SELECT stats_f_test(grp, x) IS NULL AS par_nan_p2,
       stats_f_test(grp, x, 'STATISTIC', 'A') IS NULL AS par_nan_f
FROM ora_ftest_par_nan;

SELECT stats_f_test(grp, x) IS NULL AS par_inf_p2,
       stats_f_test(grp, x, 'STATISTIC', 'A') IS NULL AS par_inf_f
FROM ora_ftest_par_inf;

DROP TABLE ora_ftest_par_nan;
DROP TABLE ora_ftest_par_inf;

-- Deterministic per-partition partial-aggregate combine tests (single-process
-- partitionwise aggregate guarantees exact partial-state boundaries per partition):
--   bucket 1: adjacent float8 split asc across p1/p2 (A={2^52} + A={2^52+1})
--   bucket 2: adjacent float8 split desc across p1/p2 (A={2^52+1} + A={2^52})
--   bucket 3: dst->n = 0 with has_nan = true (p1) combined with finite rows (p2)
--   bucket 4: finite rows (p1) combined with src->n = 0, has_nan = true (p2)
--   bucket 5: dst->n = 0 with has_inf = true (p1) combined with finite rows (p2)
--   bucket 6: finite rows (p1) combined with src->n = 0, has_inf = true (p2)
--   bucket 7: overflowing A (-2^1023 | +2^1023) vs non-overflowing B (0 | +2^1023) -> F = 4
--   bucket 8: multi-row adjacent float8 split across p1/p2 with distinct origins
CREATE TABLE ora_ftest_pw (
    part_id integer,
    bucket integer,
    grp varchar2(4) COLLATE "C",
    x binary_double
) PARTITION BY LIST (part_id);
CREATE TABLE ora_ftest_pw_p1 PARTITION OF ora_ftest_pw FOR VALUES IN (1);
CREATE TABLE ora_ftest_pw_p2 PARTITION OF ora_ftest_pw FOR VALUES IN (2);

INSERT INTO ora_ftest_pw VALUES
    (1, 1, 'A', 4503599627370496::binary_double),
    (1, 1, 'B', 0::binary_double),
    (2, 1, 'A', 4503599627370497::binary_double),
    (2, 1, 'B', 1::binary_double),

    (1, 2, 'A', 4503599627370497::binary_double),
    (1, 2, 'B', 0::binary_double),
    (2, 2, 'A', 4503599627370496::binary_double),
    (2, 2, 'B', 1::binary_double),

    (1, 3, 'A', 'NaN'::binary_double),
    (2, 3, 'A', 1::binary_double),
    (2, 3, 'A', 2::binary_double),
    (2, 3, 'B', 3::binary_double),
    (2, 3, 'B', 5::binary_double),

    (1, 4, 'A', 1::binary_double),
    (1, 4, 'A', 2::binary_double),
    (1, 4, 'B', 3::binary_double),
    (1, 4, 'B', 5::binary_double),
    (2, 4, 'A', 'NaN'::binary_double),

    (1, 5, 'A', 'Infinity'::binary_double),
    (2, 5, 'A', 1::binary_double),
    (2, 5, 'A', 2::binary_double),
    (2, 5, 'B', 3::binary_double),
    (2, 5, 'B', 5::binary_double),

    (1, 6, 'A', 1::binary_double),
    (1, 6, 'A', 2::binary_double),
    (1, 6, 'B', 3::binary_double),
    (1, 6, 'B', 5::binary_double),
    (2, 6, 'A', 'Infinity'::binary_double),

    (1, 7, 'A', -power(2.0::binary_double, 1023)),
    (1, 7, 'B',  0::binary_double),
    (2, 7, 'A',  power(2.0::binary_double, 1023)),
    (2, 7, 'B',  power(2.0::binary_double, 1023)),

    (1, 8, 'A', 4503599627370496::binary_double),
    (1, 8, 'A', 4503599627370497::binary_double),
    (1, 8, 'B', 0::binary_double),
    (1, 8, 'B', 1::binary_double),
    (2, 8, 'A', 4503599627370498::binary_double),
    (2, 8, 'A', 4503599627370499::binary_double),
    (2, 8, 'B', 2::binary_double),
    (2, 8, 'B', 3::binary_double);

SET enable_partitionwise_aggregate = on;
SET max_parallel_workers_per_gather = 0;

EXPLAIN (COSTS OFF)
SELECT bucket, stats_f_test(grp, x, 'STATISTIC', 'A')
FROM ora_ftest_pw
GROUP BY bucket
ORDER BY bucket;

SELECT bucket,
       stats_f_test(grp, x, 'STATISTIC', 'A') AS stat_a,
       stats_f_test(grp, x) IS NULL AS p2_is_null
FROM ora_ftest_pw
GROUP BY bucket
ORDER BY bucket;

-- Plan-invariant exact variance-tie numerator selection across sequential and
-- partitioned partial-aggregate plans (all with unequal group sizes):
--   case 1: A=[2,2]|[3] vs B=[0 x 11, 2] (exact s^2 = 1/3 -> B wins, DF_NUM=11)
--   case 2: A=[1,1]|[3,1] vs B=[0,1,2] (exact s^2 = 1 -> B wins, DF_NUM=2)
--   case 3: a=[2,2,3,4]|[7] vs b=[0,0,0]|[1,3,5] (exact s^2 = 4.3 -> b wins, DF_NUM=5)
--   case 4: genuine 1-ULP difference A=[-(1+2^-52),0,1+2^-52] vs B=[-1,-1,0,1,1]
--           (s_A^2 > s_B^2 by 2^-51 -> A wins, DF_NUM=2, not conflated as tie)
CREATE TABLE ora_ftest_tie_pw (
    part_id integer,
    case_id integer,
    grp varchar2(4) COLLATE "C",
    x binary_double
) PARTITION BY LIST (part_id);
CREATE TABLE ora_ftest_tie_pw_p1 PARTITION OF ora_ftest_tie_pw FOR VALUES IN (1);
CREATE TABLE ora_ftest_tie_pw_p2 PARTITION OF ora_ftest_tie_pw FOR VALUES IN (2);

INSERT INTO ora_ftest_tie_pw VALUES
    (1, 1, 'A', 2::binary_double), (1, 1, 'A', 2::binary_double),
    (2, 1, 'A', 3::binary_double),
    (1, 1, 'B', 0::binary_double), (1, 1, 'B', 0::binary_double),
    (1, 1, 'B', 0::binary_double), (1, 1, 'B', 0::binary_double),
    (1, 1, 'B', 0::binary_double), (1, 1, 'B', 0::binary_double),
    (1, 1, 'B', 0::binary_double), (1, 1, 'B', 0::binary_double),
    (1, 1, 'B', 0::binary_double), (1, 1, 'B', 0::binary_double),
    (1, 1, 'B', 0::binary_double), (1, 1, 'B', 2::binary_double),

    (1, 2, 'A', 1::binary_double), (1, 2, 'A', 1::binary_double),
    (2, 2, 'A', 3::binary_double), (2, 2, 'A', 1::binary_double),
    (1, 2, 'B', 0::binary_double), (1, 2, 'B', 1::binary_double),
    (1, 2, 'B', 2::binary_double),

    (1, 3, 'a', 2::binary_double), (1, 3, 'a', 2::binary_double),
    (1, 3, 'a', 3::binary_double), (1, 3, 'a', 4::binary_double),
    (2, 3, 'a', 7::binary_double),
    (1, 3, 'b', 0::binary_double), (1, 3, 'b', 0::binary_double),
    (1, 3, 'b', 0::binary_double),
    (2, 3, 'b', 1::binary_double), (2, 3, 'b', 3::binary_double),
    (2, 3, 'b', 5::binary_double),

    (1, 4, 'A', -(1.0::binary_double + power(2.0::binary_double, -52))),
    (1, 4, 'A', 0::binary_double),
    (2, 4, 'A',  (1.0::binary_double + power(2.0::binary_double, -52))),
    (1, 4, 'B', -1::binary_double), (1, 4, 'B', -1::binary_double),
    (1, 4, 'B',  0::binary_double),
    (2, 4, 'B',  1::binary_double), (2, 4, 'B',  1::binary_double),

    (1, 5, 'a', -1::binary_double), (1, 5, 'a', -1::binary_double),
    (1, 5, 'a',  1::binary_double), (2, 5, 'a',  1::binary_double),
    (2, 5, 'a', power(2.0::binary_double, -40)),
    (1, 5, 'b', -1::binary_double), (1, 5, 'b',  0::binary_double),
    (2, 5, 'b',  1::binary_double),

    (1, 6, 'a', -1::binary_double), (1, 6, 'a', -1::binary_double),
    (1, 6, 'a',  1::binary_double), (2, 6, 'a',  1::binary_double),
    (2, 6, 'a', power(2.0::binary_double, -200)),
    (1, 6, 'b', -1::binary_double), (1, 6, 'b',  0::binary_double),
    (2, 6, 'b',  1::binary_double);

SET enable_partitionwise_aggregate = off;
SELECT case_id,
       stats_f_test(grp, x, 'DF_NUM') AS seq_df_num,
       stats_f_test(grp, x, 'DF_DEN') AS seq_df_den,
       round(stats_f_test(grp, x, 'STATISTIC')::numeric, 6) AS seq_f,
       round(stats_f_test(grp, x, 'ONE_SIDED_SIG')::numeric, 6) AS seq_one_sig
FROM ora_ftest_tie_pw
GROUP BY case_id
ORDER BY case_id;

SET enable_partitionwise_aggregate = on;
EXPLAIN (COSTS OFF)
SELECT case_id, stats_f_test(grp, x, 'DF_NUM')
FROM ora_ftest_tie_pw
GROUP BY case_id
ORDER BY case_id;

SELECT case_id,
       stats_f_test(grp, x, 'DF_NUM') AS pw_df_num,
       stats_f_test(grp, x, 'DF_DEN') AS pw_df_den,
       round(stats_f_test(grp, x, 'STATISTIC')::numeric, 6) AS pw_f,
       round(stats_f_test(grp, x, 'ONE_SIDED_SIG')::numeric, 6) AS pw_one_sig
FROM ora_ftest_tie_pw
GROUP BY case_id
ORDER BY case_id;

DROP TABLE ora_ftest_tie_pw;
RESET enable_partitionwise_aggregate;
DROP TABLE ora_ftest_pw;

-- Exact subnormal STATISTIC rounding (ties-to-even from full Kulisch M2):
--   1. Exact 2^-1075 (halfway between 0 and 2^-1074) -> rounds to 0 (even)
--   2. 2^-1075 + 3*2^-1404 (perturbation far below top 5 limbs) -> rounds to 2^-1074
--   3. Exact 3*2^-1075 (halfway between 1*2^-1074 and 2*2^-1074) -> rounds to 2^-1073 (even)
SELECT stats_f_test(g, x, 'STATISTIC', 'A') = 0::binary_double AS sub_half_to_zero
FROM (VALUES
    ('A', -power(2.0::binary_double, -537)),
    ('A',  0::binary_double),
    ('A',  power(2.0::binary_double, -537)),
    ('A',  0::binary_double),
    ('B', -1::binary_double), ('B', -1::binary_double),
    ('B',  1::binary_double), ('B',  1::binary_double)
) t(g, x);

SELECT stats_f_test(g, x, 'STATISTIC', 'A') = power(2.0::binary_double, -1074) AS sub_above_half_to_min
FROM (VALUES
    ('A', -power(2.0::binary_double, -537)),
    ('A',  0::binary_double),
    ('A',  power(2.0::binary_double, -537)),
    ('A',  power(2.0::binary_double, -700)),
    ('B', -1::binary_double), ('B', -1::binary_double),
    ('B',  1::binary_double), ('B',  1::binary_double)
) t(g, x);

SELECT stats_f_test(g, x, 'STATISTIC', 'A') = power(2.0::binary_double, -1073) AS sub_three_halves_to_even
FROM (VALUES
    ('A', -power(2.0::binary_double, -537)),
    ('A',  power(2.0::binary_double, -537)),
    ('B', -1::binary_double), ('B', -1::binary_double),
    ('B',  1::binary_double), ('B',  1::binary_double)
) t(g, x);

-- With one degree of freedom per group, the smaller tail is
-- 2*atan(1/sqrt(F))/pi.  Its beta argument can underflow before the tail.
WITH samples AS (
    SELECT k, g, x, 2 * atan(power(2.0::binary_double, -k)) / pi() AS tail
    FROM (VALUES (511), (600)) AS exponents(k)
    CROSS JOIN LATERAL (VALUES
        ('A', -power(2.0::binary_double, k)), ('A', power(2.0::binary_double, k)),
        ('B', -1::binary_double), ('B', 1::binary_double)
    ) AS t(g, x)
)
SELECT k,
       abs(stats_f_test(g, x, 'ONE_SIDED_SIG', 'A') / tail - 1) < 1e-12 AS upper_ok,
       abs(stats_f_test(g, x, 'TWO_SIDED_SIG') / (2 * tail) - 1) < 1e-12 AS two_sided_ok,
       stats_f_test(g, x, 'ONE_SIDED_SIG', 'B') = 1 AS reciprocal_ok
FROM samples GROUP BY k, tail ORDER BY k;

-- Straddle the midpoint between the largest subnormal and DBL_MIN.
WITH constants AS (
    SELECT power(2.0::binary_double, -511) AS a, power(2.0::binary_double, -53) AS d
)
SELECT perturb,
       stats_f_test(g, x, 'STATISTIC', 'A') =
           power(2.0::binary_double, -1022) - perturb * power(2.0::binary_double, -1074) AS midpoint_ok
FROM constants CROSS JOIN (VALUES (0), (1)) AS v(perturb)
CROSS JOIN LATERAL (VALUES
    ('A', -a), ('A', 0::binary_double), ('A', a * (1 - d)), ('A', 0::binary_double),
    ('B', -1::binary_double), ('B', 0::binary_double), ('B', 1::binary_double), ('B', perturb * 2 * d)
) AS t(g, x)
GROUP BY perturb ORDER BY perturb;

RESET max_parallel_workers_per_gather;
RESET parallel_setup_cost;
RESET parallel_tuple_cost;
RESET min_parallel_table_scan_size;

DROP TABLE ora_ftest_par;
DROP TABLE ora_ftest_asym;
DROP TABLE ora_ftest_exact;
