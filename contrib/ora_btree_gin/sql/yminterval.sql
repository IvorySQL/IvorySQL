-- yminterval check

CREATE TABLE ymintervaltmp (a interval year(6) to month);

INSERT INTO ymintervaltmp VALUES
    (interval '-100000-11' year(6) to month),
    (interval '-120-5' year(6) to month),
    (interval '-12-3' year(6) to month),
    (interval '-0-1' year(6) to month),
    (interval '0-0' year(6) to month),
    (interval '0-1' year(6) to month),
    (interval '1-6' year(6) to month),
    (interval '12-3' year(6) to month),
    (interval '12-3' year(6) to month),
    (interval '50-11' year(6) to month),
    (interval '120-5' year(6) to month),
    (interval '100000-11' year(6) to month),
    (NULL);

SET enable_seqscan=on;

SELECT count(*) FROM ymintervaltmp WHERE a <  interval '12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE a <= interval '12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE a =  interval '12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE a >= interval '12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE a >  interval '12-3' year to month;
SELECT * FROM ymintervaltmp WHERE a BETWEEN interval '-12-3' year to month AND interval '50-11' year to month ORDER BY a;

CREATE INDEX ymintervalidx ON ymintervaltmp USING gin (a);

SET enable_seqscan=off;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM ymintervaltmp WHERE a <  interval '12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE a <  interval '12-3' year to month;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM ymintervaltmp WHERE a <= interval '12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE a <= interval '12-3' year to month;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM ymintervaltmp WHERE a =  interval '12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE a =  interval '12-3' year to month;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM ymintervaltmp WHERE a >= interval '12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE a >= interval '12-3' year to month;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM ymintervaltmp WHERE a >  interval '12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE a >  interval '12-3' year to month;

EXPLAIN (COSTS OFF)
SELECT * FROM ymintervaltmp WHERE a BETWEEN interval '-12-3' year to month AND interval '50-11' year to month ORDER BY a;
SELECT * FROM ymintervaltmp WHERE a BETWEEN interval '-12-3' year to month AND interval '50-11' year to month ORDER BY a;

-- Boundary equality on minimum/maximum and zero values
SELECT count(*) FROM ymintervaltmp WHERE a = interval '-100000-11' year(6) to month;
SELECT count(*) FROM ymintervaltmp WHERE a = interval '0-0' year to month;
SELECT count(*) FROM ymintervaltmp WHERE a = interval '100000-11' year(6) to month;

-- Multi-column composite GIN index with NUMBER
CREATE TABLE yminterval_multi (a interval year(5) to month, b number);
INSERT INTO yminterval_multi VALUES
    (interval '-5-0' year to month, 1),
    (interval '0-0' year to month, 2),
    (interval '5-6' year to month, 3),
    (interval '5-6' year to month, 4);
CREATE INDEX yminterval_multi_idx ON yminterval_multi USING gin (a, b);
EXPLAIN (COSTS OFF)
SELECT a, b FROM yminterval_multi WHERE a >= interval '0-0' year to month AND b = 3;
SELECT a, b FROM yminterval_multi WHERE a >= interval '0-0' year to month AND b = 3;

-- Extreme YEAR(9) TO MONTH boundary scans including PG_INT32_MIN (-178956970-08)
-- and values above the old int64 microsecond overflow boundary (400000-0).
CREATE TABLE yminterval_extreme (a interval year(9) to month);
INSERT INTO yminterval_extreme VALUES
    (interval '-178956970-08' year(9) to month),
    (interval '-100000000-0' year(9) to month),
    (interval '-400000-0' year(9) to month),
    (interval '0-0' year(9) to month),
    (interval '400000-0' year(9) to month),
    (interval '100000000-0' year(9) to month),
    (interval '178956970-07' year(9) to month);
CREATE INDEX yminterval_extreme_idx ON yminterval_extreme USING gin (a);

-- Verify sequential scan and GIN index scan return identical rows above overflow
SET enable_seqscan = on;
SET enable_bitmapscan = off;
CREATE TEMP TABLE ym_extreme_seq AS
SELECT 'lt0' AS op, array_agg(a ORDER BY a) AS rows FROM yminterval_extreme WHERE a <  interval '0-0' year(9) to month
UNION ALL
SELECT 'le0' AS op, array_agg(a ORDER BY a) AS rows FROM yminterval_extreme WHERE a <= interval '0-0' year(9) to month
UNION ALL
SELECT 'eq400k' AS op, array_agg(a ORDER BY a) AS rows FROM yminterval_extreme WHERE a =  interval '400000-0' year(9) to month
UNION ALL
SELECT 'ge0' AS op, array_agg(a ORDER BY a) AS rows FROM yminterval_extreme WHERE a >= interval '0-0' year(9) to month
UNION ALL
SELECT 'gt0' AS op, array_agg(a ORDER BY a) AS rows FROM yminterval_extreme WHERE a >  interval '0-0' year(9) to month;

SET enable_seqscan = off;
SET enable_bitmapscan = on;
CREATE TEMP TABLE ym_extreme_gin AS
SELECT 'lt0' AS op, array_agg(a ORDER BY a) AS rows FROM yminterval_extreme WHERE a <  interval '0-0' year(9) to month
UNION ALL
SELECT 'le0' AS op, array_agg(a ORDER BY a) AS rows FROM yminterval_extreme WHERE a <= interval '0-0' year(9) to month
UNION ALL
SELECT 'eq400k' AS op, array_agg(a ORDER BY a) AS rows FROM yminterval_extreme WHERE a =  interval '400000-0' year(9) to month
UNION ALL
SELECT 'ge0' AS op, array_agg(a ORDER BY a) AS rows FROM yminterval_extreme WHERE a >= interval '0-0' year(9) to month
UNION ALL
SELECT 'gt0' AS op, array_agg(a ORDER BY a) AS rows FROM yminterval_extreme WHERE a >  interval '0-0' year(9) to month;

SELECT s.op, s.rows = g.rows AS seq_gin_eq, array_length(g.rows, 1) AS nrows
FROM ym_extreme_seq s JOIN ym_extreme_gin g ON s.op = g.op
ORDER BY s.op;

SELECT count(*) FROM yminterval_extreme WHERE a <  interval '-178956970-08' year(9) to month;
SELECT count(*) FROM yminterval_extreme WHERE a <= interval '-178956970-08' year(9) to month;
SELECT count(*) FROM yminterval_extreme WHERE a <  interval '0-0' year(9) to month;
SELECT count(*) FROM yminterval_extreme WHERE a <= interval '178956970-07' year(9) to month;
SELECT count(*) FROM yminterval_extreme WHERE a >  interval '100000000-0' year(9) to month;

-- Overflow-free GIN comparator check for extreme YEAR(9) TO MONTH values
SELECT sys.gin_yminterval_cmp(interval '178956970-07' year(9) to month, interval '-178956970-08' year(9) to month) AS max_gt_min,
       sys.gin_yminterval_cmp(interval '-178956970-08' year(9) to month, interval '0-0' year(9) to month) AS min_lt_zero,
       sys.gin_yminterval_cmp(interval '100000000-0' year(9) to month, interval '100000000-0' year(9) to month) AS large_eq;

RESET enable_seqscan;
RESET enable_bitmapscan;
DROP TABLE yminterval_extreme;
DROP TABLE yminterval_multi;
DROP TABLE ymintervaltmp;
