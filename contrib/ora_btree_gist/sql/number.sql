-- number check

CREATE TABLE numbertmp (a number);

\copy numbertmp from 'data/int8.data'
\copy numbertmp from 'data/number.data'
\copy numbertmp from 'data/binary_float.data'

SET enable_seqscan=on;

SELECT count(*) FROM numbertmp WHERE a <  -1890.0;

SELECT count(*) FROM numbertmp WHERE a <= -1890.0;

SELECT count(*) FROM numbertmp WHERE a  = -1890.0;

SELECT count(*) FROM numbertmp WHERE a >= -1890.0;

SELECT count(*) FROM numbertmp WHERE a >  -1890.0;


SELECT count(*) FROM numbertmp WHERE a <  'NaN' ;

SELECT count(*) FROM numbertmp WHERE a <= 'NaN' ;

SELECT count(*) FROM numbertmp WHERE a  = 'NaN' ;

SELECT count(*) FROM numbertmp WHERE a >= 'NaN' ;

SELECT count(*) FROM numbertmp WHERE a >  'NaN' ;

SELECT count(*) FROM numbertmp WHERE a <  0 ;

SELECT count(*) FROM numbertmp WHERE a <= 0 ;

SELECT count(*) FROM numbertmp WHERE a  = 0 ;

SELECT count(*) FROM numbertmp WHERE a >= 0 ;

SELECT count(*) FROM numbertmp WHERE a >  0 ;


CREATE INDEX numberidx ON numbertmp USING gist ( a );

SET enable_seqscan=off;

SELECT count(*) FROM numbertmp WHERE a <  -1890.0;

SELECT count(*) FROM numbertmp WHERE a <= -1890.0;

SELECT count(*) FROM numbertmp WHERE a  = -1890.0;

SELECT count(*) FROM numbertmp WHERE a >= -1890.0;

SELECT count(*) FROM numbertmp WHERE a >  -1890.0;


SELECT count(*) FROM numbertmp WHERE a <  'NaN' ;

SELECT count(*) FROM numbertmp WHERE a <= 'NaN' ;

SELECT count(*) FROM numbertmp WHERE a  = 'NaN' ;

SELECT count(*) FROM numbertmp WHERE a >= 'NaN' ;

SELECT count(*) FROM numbertmp WHERE a >  'NaN' ;


SELECT count(*) FROM numbertmp WHERE a <  0 ;

SELECT count(*) FROM numbertmp WHERE a <= 0 ;

SELECT count(*) FROM numbertmp WHERE a  = 0 ;

SELECT count(*) FROM numbertmp WHERE a >= 0 ;

SELECT count(*) FROM numbertmp WHERE a >  0 ;

-- Test index-only scans
SET enable_bitmapscan=off;
EXPLAIN (COSTS OFF)
SELECT * FROM numbertmp WHERE a BETWEEN 1 AND 300 ORDER BY a;
SELECT * FROM numbertmp WHERE a BETWEEN 1 AND 300 ORDER BY a;

--
-- Special values (-Infinity, +Infinity, NaN) and extreme finite magnitudes:
-- verify gbt_number_penalty avoids NaN/false-zero penalties that degrade GiST
-- tree routing and preserves exact seqscan vs GiST parity across all operators.
--
RESET enable_seqscan;
RESET enable_bitmapscan;

CREATE TABLE number_special (a number);
CREATE INDEX number_special_idx ON number_special USING gist (a);

INSERT INTO number_special VALUES
    ('-Infinity'::number),
    ('Infinity'::number),
    ('NaN'::number),
    ('-1e1000'::number),
    ('1e1000'::number);
INSERT INTO number_special SELECT g::number FROM generate_series(1, 3000) g;
INSERT INTO number_special SELECT ('Infinity'::number) FROM generate_series(1, 500);
INSERT INTO number_special SELECT ('-Infinity'::number) FROM generate_series(1, 500);
INSERT INTO number_special SELECT ('NaN'::number) FROM generate_series(1, 100);
INSERT INTO number_special SELECT (g + 10000)::number FROM generate_series(1, 3000) g;
INSERT INTO number_special SELECT (g - 5000)::number FROM generate_series(1, 200) g;

-- Seqscan baseline vs GiST index scan parity across all comparison operators
SET enable_indexscan = off;
SET enable_indexonlyscan = off;
SET enable_bitmapscan = off;

CREATE TEMP TABLE number_special_seq AS
SELECT probe,
       (SELECT count(*) FROM number_special WHERE a <  probe) AS c_lt,
       (SELECT count(*) FROM number_special WHERE a <= probe) AS c_le,
       (SELECT count(*) FROM number_special WHERE a  = probe) AS c_eq,
       (SELECT count(*) FROM number_special WHERE a >= probe) AS c_ge,
       (SELECT count(*) FROM number_special WHERE a >  probe) AS c_gt,
       (SELECT count(*) FROM number_special WHERE a <> probe) AS c_ne
FROM (VALUES
    (1, '-Infinity'::number),
    (2, '-1e1000'::number),
    (3, 0::number),
    (4, 1500::number),
    (5, 11500::number),
    (6, '1e1000'::number),
    (7, 'Infinity'::number),
    (8, 'NaN'::number)
) AS v(ord, probe);

RESET enable_indexscan;
RESET enable_indexonlyscan;
SET enable_seqscan = off;
SET enable_bitmapscan = off;

SELECT v.ord,
       s.c_lt = (SELECT count(*) FROM number_special WHERE a <  v.probe) AS lt_ok,
       s.c_le = (SELECT count(*) FROM number_special WHERE a <= v.probe) AS le_ok,
       s.c_eq = (SELECT count(*) FROM number_special WHERE a  = v.probe) AS eq_ok,
       s.c_ge = (SELECT count(*) FROM number_special WHERE a >= v.probe) AS ge_ok,
       s.c_gt = (SELECT count(*) FROM number_special WHERE a >  v.probe) AS gt_ok,
       s.c_ne = (SELECT count(*) FROM number_special WHERE a <> v.probe) AS ne_ok
FROM (VALUES
    (1, '-Infinity'::number),
    (2, '-1e1000'::number),
    (3, 0::number),
    (4, 1500::number),
    (5, 11500::number),
    (6, '1e1000'::number),
    (7, 'Infinity'::number),
    (8, 'NaN'::number)
) AS v(ord, probe)
JOIN number_special_seq s ON s.probe = v.probe
ORDER BY v.ord;

-- Verify GiST tree stays well-balanced (point lookup visits bounded buffers;
-- pre-fix NaN penalties caused 20+ buffer hits on this dataset).
CREATE FUNCTION pg_temp.gist_lookup_buffers_bounded(target number, max_bufs int)
RETURNS boolean
LANGUAGE plpgsql AS $$
DECLARE
    j json;
    plan_node json;
    hits int;
    reads int;
BEGIN
    EXECUTE format(
        'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) SELECT count(*) FROM number_special WHERE a = %L::number',
        target::text
    ) INTO j;
    plan_node := j->0->'Plan';
    hits := COALESCE((plan_node->>'Shared Hit Blocks')::int, 0) +
            COALESCE((plan_node->>'Local Hit Blocks')::int, 0);
    reads := COALESCE((plan_node->>'Shared Read Blocks')::int, 0) +
             COALESCE((plan_node->>'Local Read Blocks')::int, 0);
    RETURN (hits + reads) <= max_bufs;
END;
$$;
/

SELECT pg_temp.gist_lookup_buffers_bounded(1500, 10) AS hit_1500_ok,
       pg_temp.gist_lookup_buffers_bounded(11500, 10) AS hit_11500_ok;

-- Multi-column GiST index (natts > 1) with Infinity/NaN keys
RESET enable_seqscan;
RESET enable_bitmapscan;

CREATE TABLE number_pair (a number, b number);
CREATE INDEX number_pair_idx ON number_pair USING gist (a, b);
INSERT INTO number_pair VALUES
    ('-Infinity', '-Infinity'),
    ('-Infinity', 1),
    (1, '-Infinity'),
    (1, 2),
    (1, 'Infinity'),
    ('Infinity', 1),
    ('Infinity', 'Infinity'),
    ('Infinity', 'NaN'),
    ('NaN', 'NaN');
INSERT INTO number_pair SELECT g::number, (g * 2)::number FROM generate_series(10, 400) g;

SET enable_seqscan = off;
SELECT count(*) FROM number_pair WHERE a = 'Infinity'::number AND b >= 1;
SELECT count(*) FROM number_pair WHERE a = '-Infinity'::number AND b <= 1;
SELECT count(*) FROM number_pair WHERE a = 'NaN'::number AND b = 'NaN'::number;
SELECT count(*) FROM number_pair WHERE a = 100 AND b = 200;

-- Verify large half-bounded expansions ([-Infinity, 0] -> 1e8 / 1e30 / 1e500)
-- stay strictly below the cross-class penalty (1.0f), preserve monotonic
-- ordering across huge deltas (2e7 < 1e8 and 1e500 < 2e1000), and keep finite
-- point expansions ([0, 0] -> 1) strictly below 1.0f.  Fixture row counts
-- scale with block_size so every GiST index forces a leaf split even on
-- 32 kB builds.
RESET enable_seqscan;
RESET enable_bitmapscan;

CREATE FUNCTION pg_temp.gist_probe_buffers(relname text, target number)
RETURNS int
LANGUAGE plpgsql AS $$
DECLARE
    j json;
    plan_node json;
    hits int;
    reads int;
BEGIN
    EXECUTE format(
        'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) SELECT count(*) FROM %I WHERE a = %L::number',
        relname,
        target::text
    ) INTO j;
    plan_node := j->0->'Plan';
    hits := COALESCE((plan_node->>'Shared Hit Blocks')::int, 0) +
            COALESCE((plan_node->>'Local Hit Blocks')::int, 0);
    reads := COALESCE((plan_node->>'Shared Read Blocks')::int, 0) +
             COALESCE((plan_node->>'Local Read Blocks')::int, 0);
    RETURN hits + reads;
END;
$$;
/

CREATE TABLE number_halfbound (a number, b number);
INSERT INTO number_halfbound
SELECT CASE WHEN g % 2 = 0 THEN '-Infinity'::number ELSE 'Infinity'::number END,
       CASE WHEN g % 2 = 0 THEN 0::number ELSE 1000::number END
FROM generate_series(1, 2 * GREATEST(16, current_setting('block_size')::int / 40)) g;
CREATE INDEX number_halfbound_idx ON number_halfbound USING gist (a, b);
SELECT pg_relation_size('number_halfbound_idx') / current_setting('block_size')::int >= 3 AS split_ok;

INSERT INTO number_halfbound VALUES (0::number, 0::number);
INSERT INTO number_halfbound VALUES (1e8::number, 1000::number);

SET enable_seqscan = off;
SET enable_bitmapscan = off;

SELECT pg_temp.gist_probe_buffers('number_halfbound', 5e7::number) >= 2 AS in_1e8_ok,
       pg_temp.gist_probe_buffers('number_halfbound', 5e8::number) = 1 AS posinf_clean_1e8_ok;

INSERT INTO number_halfbound VALUES (1e30::number, 1000::number);

SELECT pg_temp.gist_probe_buffers('number_halfbound', 5e29::number) >= 2 AS in_1e30_ok,
       pg_temp.gist_probe_buffers('number_halfbound', 5e30::number) = 1 AS posinf_clean_1e30_ok;

INSERT INTO number_halfbound VALUES ('1e500'::number, 1000::number);

SELECT pg_temp.gist_probe_buffers('number_halfbound', '5e499'::number) >= 2 AS in_1e500_ok,
       pg_temp.gist_probe_buffers('number_halfbound', '5e500'::number) = 1 AS posinf_clean_1e500_ok;

-- Verify logarithmic half-bounded penalty preserves ordering across large
-- deltas rather than tying at nextafterf(1.0f, 0.0f):
--   [-Infinity, 0] (b=0) vs [1.2e8, Infinity] (b=1000) inserting (2e7, 1000)
--   must choose delta = 2e7 over delta = 1e8 on column 1.
RESET enable_seqscan;
RESET enable_bitmapscan;

CREATE TABLE number_halfbound_order (a number, b number);
INSERT INTO number_halfbound_order VALUES (0::number, 0::number), (1.2e8::number, 1000::number);
INSERT INTO number_halfbound_order
SELECT CASE WHEN g % 2 = 0 THEN '-Infinity'::number ELSE 'Infinity'::number END,
       CASE WHEN g % 2 = 0 THEN 0::number ELSE 1000::number END
FROM generate_series(1, 2 * GREATEST(16, current_setting('block_size')::int / 40)) g;
CREATE INDEX number_halfbound_order_idx ON number_halfbound_order USING gist (a, b);
SELECT pg_relation_size('number_halfbound_order_idx') / current_setting('block_size')::int >= 3 AS order_split_ok;

SET enable_seqscan = off;
SET enable_bitmapscan = off;

SELECT pg_temp.gist_probe_buffers('number_halfbound_order', 1e7::number) = 1 AS pre_left_clean,
       pg_temp.gist_probe_buffers('number_halfbound_order', 5e7::number) = 1 AS pre_right_clean;

INSERT INTO number_halfbound_order VALUES (2e7::number, 1000::number);

SELECT pg_temp.gist_probe_buffers('number_halfbound_order', 1e7::number) >= 2 AS prefer_2e7_ok,
       pg_temp.gist_probe_buffers('number_halfbound_order', 5e7::number) = 1 AS right_clean_2e7_ok;

-- Same ordering check above float8 range (delta = 1e500 vs ~2e1000 via numeric_ln)
RESET enable_seqscan;
RESET enable_bitmapscan;

CREATE TABLE number_halfbound_huge (a number, b number);
INSERT INTO number_halfbound_huge VALUES (0::number, 0::number), ('2e1000'::number, 1000::number);
INSERT INTO number_halfbound_huge
SELECT CASE WHEN g % 2 = 0 THEN '-Infinity'::number ELSE 'Infinity'::number END,
       CASE WHEN g % 2 = 0 THEN 0::number ELSE 1000::number END
FROM generate_series(1, 2 * GREATEST(16, current_setting('block_size')::int / 40)) g;
CREATE INDEX number_halfbound_huge_idx ON number_halfbound_huge USING gist (a, b);
SELECT pg_relation_size('number_halfbound_huge_idx') / current_setting('block_size')::int >= 3 AS huge_split_ok;

INSERT INTO number_halfbound_huge VALUES ('1e500'::number, 1000::number);

SET enable_seqscan = off;
SET enable_bitmapscan = off;

SELECT pg_temp.gist_probe_buffers('number_halfbound_huge', '5e499'::number) >= 2 AS prefer_1e500_ok,
       pg_temp.gist_probe_buffers('number_halfbound_huge', '5e500'::number) = 1 AS right_clean_1e500_ok;

-- Verify finite point expansion ([0, 0] -> 1, ds/us == 1.0) stays strictly
-- below the cross-category penalty (1.0f) so GiST routes (1, 1000) into
-- [0, 0] (b=0) instead of polluting [Infinity, Infinity] (b=1000).
RESET enable_seqscan;
RESET enable_bitmapscan;

CREATE TABLE number_point (a number, b number);
INSERT INTO number_point
SELECT CASE WHEN g % 2 = 0 THEN 0::number ELSE 'Infinity'::number END,
       CASE WHEN g % 2 = 0 THEN 0::number ELSE 1000::number END
FROM generate_series(1, 2 * GREATEST(16, current_setting('block_size')::int / 40)) g;
CREATE INDEX number_point_idx ON number_point USING gist (a, b);
SELECT pg_relation_size('number_point_idx') / current_setting('block_size')::int >= 3 AS point_split_ok;

INSERT INTO number_point VALUES (1::number, 1000::number);

SET enable_seqscan = off;
SET enable_bitmapscan = off;

SELECT pg_temp.gist_probe_buffers('number_point', 0.5::number) >= 2 AS finite_point_ok,
       pg_temp.gist_probe_buffers('number_point', 2::number) = 1 AS posinf_clean_point_ok;

-- Verify opposing extreme finite values (-9e131071 and 9e131071, whose
-- difference 1.8e131072 overflows numeric) do not raise an overflow error in
-- gbt_number_penalty() on either the all-finite or half-bounded branch, keep
-- routing strictly below cross-category 1.0f, and preserve seqscan vs GiST
-- parity.
RESET enable_seqscan;
RESET enable_bitmapscan;

CREATE TABLE number_extreme_fin (a number, b number);
INSERT INTO number_extreme_fin
SELECT CASE WHEN g % 2 = 0 THEN '-9e131071'::number ELSE 'Infinity'::number END,
       CASE WHEN g % 2 = 0 THEN 0::number ELSE 1000::number END
FROM generate_series(1, 2 * GREATEST(16, current_setting('block_size')::int / 40)) g;
CREATE INDEX number_extreme_fin_idx ON number_extreme_fin USING gist (a, b);
SELECT pg_relation_size('number_extreme_fin_idx') / current_setting('block_size')::int >= 3 AS ext_fin_split_ok;

INSERT INTO number_extreme_fin VALUES ('9e131071'::number, 1000::number);
INSERT INTO number_extreme_fin VALUES ('9.5e131071'::number, 1000::number);
INSERT INTO number_extreme_fin VALUES (0::number, 0::number);

CREATE TABLE number_extreme_hb (a number, b number);
INSERT INTO number_extreme_hb
SELECT CASE WHEN g % 2 = 0 THEN '-Infinity'::number ELSE 'Infinity'::number END,
       CASE WHEN g % 2 = 0 THEN 0::number ELSE 1000::number END
FROM generate_series(1, 2 * GREATEST(16, current_setting('block_size')::int / 40)) g;
CREATE INDEX number_extreme_hb_idx ON number_extreme_hb USING gist (a, b);
SELECT pg_relation_size('number_extreme_hb_idx') / current_setting('block_size')::int >= 3 AS ext_hb_split_ok;

INSERT INTO number_extreme_hb VALUES ('-9e131071'::number, 0::number);
INSERT INTO number_extreme_hb VALUES ('9e131071'::number, 1000::number);

SET enable_indexscan = off;
SET enable_indexonlyscan = off;
SET enable_bitmapscan = off;

CREATE TEMP TABLE number_extreme_seq AS
SELECT probe,
       (SELECT count(*) FROM number_extreme_fin WHERE a = probe) AS fin_c,
       (SELECT count(*) FROM number_extreme_hb WHERE a = probe) AS hb_c
FROM (VALUES
    (1, '-Infinity'::number),
    (2, '-9e131071'::number),
    (3, 0::number),
    (4, '9e131071'::number),
    (5, '9.5e131071'::number),
    (6, 'Infinity'::number)
) AS v(ord, probe);

RESET enable_indexscan;
RESET enable_indexonlyscan;
SET enable_seqscan = off;
SET enable_bitmapscan = off;

SELECT pg_temp.gist_probe_buffers('number_extreme_fin', 1::number) >= 2 AS ext_fin_route_ok,
       pg_temp.gist_probe_buffers('number_extreme_fin', '9.6e131071'::number) = 1 AS ext_fin_posinf_clean_ok,
       pg_temp.gist_probe_buffers('number_extreme_hb', 1::number) >= 2 AS ext_hb_route_ok,
       pg_temp.gist_probe_buffers('number_extreme_hb', '9.5e131071'::number) = 1 AS ext_hb_posinf_clean_ok;

SELECT bool_and(s.fin_c = (SELECT count(*) FROM number_extreme_fin WHERE a = s.probe)) AS ext_fin_parity_ok,
       bool_and(s.hb_c = (SELECT count(*) FROM number_extreme_hb WHERE a = s.probe)) AS ext_hb_parity_ok
FROM number_extreme_seq s;

-- Verify scale-invariant all-finite overflow fallback preserves small relative
-- expansions instead of saturating at nextafterf(1.0f, 0.0f):
--   [-9e131071, 9e131071] (b=0) expanded upward by 1e131061 (ratio ~5.56e-12)
--   must beat [9.1e131071, 9.2e131071] (b=1000) expanded downward (ratio ~0.5).
RESET enable_seqscan;
RESET enable_bitmapscan;

CREATE TABLE number_extreme_scale (a number, b number);
INSERT INTO number_extreme_scale VALUES ('9e131071'::number, 0::number), ('9.1e131071'::number, 1000::number);
INSERT INTO number_extreme_scale
SELECT CASE WHEN g % 2 = 0 THEN '-9e131071'::number ELSE '9.2e131071'::number END,
       CASE WHEN g % 2 = 0 THEN 0::number ELSE 1000::number END
FROM generate_series(1, 2 * GREATEST(16, current_setting('block_size')::int / 40)) g;
CREATE INDEX number_extreme_scale_idx ON number_extreme_scale USING gist (a, b);
SELECT pg_relation_size('number_extreme_scale_idx') / current_setting('block_size')::int >= 3 AS ext_scale_split_ok;

SET enable_seqscan = off;
SET enable_bitmapscan = off;

SELECT pg_temp.gist_probe_buffers('number_extreme_scale', '9.00000000005e131071'::number) = 1 AS ext_scale_pre_left_clean,
       pg_temp.gist_probe_buffers('number_extreme_scale', '9.05e131071'::number) = 1 AS ext_scale_pre_right_clean;

INSERT INTO number_extreme_scale VALUES ('9.0000000001e131071'::number, 1000::number);

SELECT pg_temp.gist_probe_buffers('number_extreme_scale', '9.00000000005e131071'::number) >= 2 AS ext_scale_prefer_small_ok,
       pg_temp.gist_probe_buffers('number_extreme_scale', '9.05e131071'::number) = 1 AS ext_scale_right_clean_ok;

-- Verify monotonic ordering across the exp10 = 300..301 transition between
-- log1p() and log(significand) + exp10 * ln(10):
--   [-Infinity, -1e300] (b=0) must beat [1e301, Infinity] (b=1000) when
--   inserting (0, 1000).
RESET enable_seqscan;
RESET enable_bitmapscan;

CREATE TABLE number_halfbound_transition (a number, b number);
INSERT INTO number_halfbound_transition VALUES ('-1e300'::number, 0::number), ('1e301'::number, 1000::number);
INSERT INTO number_halfbound_transition
SELECT CASE WHEN g % 2 = 0 THEN '-Infinity'::number ELSE 'Infinity'::number END,
       CASE WHEN g % 2 = 0 THEN 0::number ELSE 1000::number END
FROM generate_series(1, 2 * GREATEST(16, current_setting('block_size')::int / 40)) g;
CREATE INDEX number_halfbound_transition_idx ON number_halfbound_transition USING gist (a, b);
SELECT pg_relation_size('number_halfbound_transition_idx') / current_setting('block_size')::int >= 3 AS hb_trans_split_ok;

SET enable_seqscan = off;
SET enable_bitmapscan = off;

SELECT pg_temp.gist_probe_buffers('number_halfbound_transition', '-5e299'::number) = 1 AS hb_trans_pre_left_clean,
       pg_temp.gist_probe_buffers('number_halfbound_transition', '5e300'::number) = 1 AS hb_trans_pre_right_clean;

INSERT INTO number_halfbound_transition VALUES (0::number, 1000::number);

SELECT pg_temp.gist_probe_buffers('number_halfbound_transition', '-5e299'::number) >= 2 AS hb_trans_prefer_1e300_ok,
       pg_temp.gist_probe_buffers('number_halfbound_transition', '5e300'::number) = 1 AS hb_trans_right_clean_ok;

-- Verify extreme half-bounded expansions (-1e100000 vs 1e100100) do not tie
-- in float4 when inserting (0, 1000):
--   [-Infinity, -1e100000] (b=0) must beat [1e100100, Infinity] (b=1000).
RESET enable_seqscan;
RESET enable_bitmapscan;

CREATE TABLE number_halfbound_extreme_order (a number, b number);
INSERT INTO number_halfbound_extreme_order VALUES ('-1e100000'::number, 0::number), ('1e100100'::number, 1000::number);
INSERT INTO number_halfbound_extreme_order
SELECT CASE WHEN g % 2 = 0 THEN '-Infinity'::number ELSE 'Infinity'::number END,
       CASE WHEN g % 2 = 0 THEN 0::number ELSE 1000::number END
FROM generate_series(1, 2 * GREATEST(16, current_setting('block_size')::int / 40)) g;
CREATE INDEX number_halfbound_extreme_order_idx ON number_halfbound_extreme_order USING gist (a, b);
SELECT pg_relation_size('number_halfbound_extreme_order_idx') / current_setting('block_size')::int >= 3 AS hb_ext_order_split_ok;

SET enable_seqscan = off;
SET enable_bitmapscan = off;

SELECT pg_temp.gist_probe_buffers('number_halfbound_extreme_order', '-5e99999'::number) = 1 AS hb_ext_order_pre_left_clean,
       pg_temp.gist_probe_buffers('number_halfbound_extreme_order', '5e100099'::number) = 1 AS hb_ext_order_pre_right_clean;

INSERT INTO number_halfbound_extreme_order VALUES (0::number, 1000::number);

SELECT pg_temp.gist_probe_buffers('number_halfbound_extreme_order', '-5e99999'::number) >= 2 AS hb_ext_order_prefer_1e100000_ok,
       pg_temp.gist_probe_buffers('number_halfbound_extreme_order', '5e100099'::number) = 1 AS hb_ext_order_right_clean_ok;

-- EXCLUDE USING gist with special values
RESET enable_seqscan;
RESET enable_bitmapscan;
CREATE TABLE number_excl (
    a number,
    EXCLUDE USING gist (a WITH =)
);
INSERT INTO number_excl VALUES ('-Infinity'), (0), ('Infinity'), ('NaN');
INSERT INTO number_excl VALUES ('Infinity');
INSERT INTO number_excl VALUES ('NaN');

DROP TABLE number_excl;
DROP TABLE number_halfbound_extreme_order;
DROP TABLE number_halfbound_transition;
DROP TABLE number_extreme_scale;
DROP TABLE number_extreme_hb;
DROP TABLE number_extreme_fin;
DROP TABLE number_point;
DROP TABLE number_halfbound_huge;
DROP TABLE number_halfbound_order;
DROP TABLE number_halfbound;
DROP TABLE number_pair;
DROP TABLE number_special;
