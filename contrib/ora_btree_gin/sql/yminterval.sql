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
CREATE TABLE yminterval_extreme (a interval year(9) to month);
INSERT INTO yminterval_extreme VALUES
    (interval '-178956970-08' year(9) to month),
    (interval '-100000000-0' year(9) to month),
    (interval '0-0' year(9) to month),
    (interval '100000000-0' year(9) to month),
    (interval '178956970-07' year(9) to month);
CREATE INDEX yminterval_extreme_idx ON yminterval_extreme USING gin (a);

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
DROP TABLE yminterval_extreme;
DROP TABLE yminterval_multi;
DROP TABLE ymintervaltmp;
