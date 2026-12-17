-- dsinterval check

CREATE TABLE dsintervaltmp (a interval day(7) to second(6));

INSERT INTO dsintervaltmp VALUES
    (interval '-1000000 12:34:56.789012' day(7) to second(6)),
    (interval '-100 01:02:03.000001' day(7) to second(6)),
    (interval '-12 01:01:01.123456' day(7) to second(6)),
    (interval '-0 00:00:00.000001' day(7) to second(6)),
    (interval '0 00:00:00.000000' day(7) to second(6)),
    (interval '0 00:00:00.000001' day(7) to second(6)),
    (interval '1 02:03:04.500000' day(7) to second(6)),
    (interval '12 01:01:01.123456' day(7) to second(6)),
    (interval '12 01:01:01.123456' day(7) to second(6)),
    (interval '50 23:59:59.999999' day(7) to second(6)),
    (interval '100 01:02:03.000001' day(7) to second(6)),
    (interval '1000000 12:34:56.789012' day(7) to second(6)),
    (NULL);

SET enable_seqscan=on;

SELECT count(*) FROM dsintervaltmp WHERE a <  interval '12 01:01:01.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE a <= interval '12 01:01:01.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE a =  interval '12 01:01:01.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE a >= interval '12 01:01:01.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE a >  interval '12 01:01:01.123456' day to second;
SELECT * FROM dsintervaltmp WHERE a BETWEEN interval '-12 01:01:01.123456' day to second AND interval '50 23:59:59.999999' day to second ORDER BY a;

CREATE INDEX dsintervalidx ON dsintervaltmp USING gin (a);

SET enable_seqscan=off;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM dsintervaltmp WHERE a <  interval '12 01:01:01.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE a <  interval '12 01:01:01.123456' day to second;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM dsintervaltmp WHERE a <= interval '12 01:01:01.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE a <= interval '12 01:01:01.123456' day to second;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM dsintervaltmp WHERE a =  interval '12 01:01:01.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE a =  interval '12 01:01:01.123456' day to second;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM dsintervaltmp WHERE a >= interval '12 01:01:01.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE a >= interval '12 01:01:01.123456' day to second;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM dsintervaltmp WHERE a >  interval '12 01:01:01.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE a >  interval '12 01:01:01.123456' day to second;

EXPLAIN (COSTS OFF)
SELECT * FROM dsintervaltmp WHERE a BETWEEN interval '-12 01:01:01.123456' day to second AND interval '50 23:59:59.999999' day to second ORDER BY a;
SELECT * FROM dsintervaltmp WHERE a BETWEEN interval '-12 01:01:01.123456' day to second AND interval '50 23:59:59.999999' day to second ORDER BY a;

-- Boundary equality on minimum/maximum and fractional microsecond values
SELECT count(*) FROM dsintervaltmp WHERE a = interval '-1000000 12:34:56.789012' day(7) to second(6);
SELECT count(*) FROM dsintervaltmp WHERE a = interval '0 00:00:00.000000' day to second;
SELECT count(*) FROM dsintervaltmp WHERE a = interval '1000000 12:34:56.789012' day(7) to second(6);

-- Multi-column composite GIN index with NUMBER
CREATE TABLE dsinterval_multi (a interval day(4) to second(6), b number);
INSERT INTO dsinterval_multi VALUES
    (interval '-1 00:00:00' day to second, 1),
    (interval '0 00:00:00' day to second, 2),
    (interval '2 12:00:00' day to second, 3),
    (interval '2 12:00:00' day to second, 4);
CREATE INDEX dsinterval_multi_idx ON dsinterval_multi USING gin (a, b);
EXPLAIN (COSTS OFF)
SELECT a, b FROM dsinterval_multi WHERE a >= interval '0 00:00:00' day to second AND b = 3;
SELECT a, b FROM dsinterval_multi WHERE a >= interval '0 00:00:00' day to second AND b = 3;

-- Extreme full DAY(9) TO SECOND(6) boundary GIN scans (+-999999999 23:59:59.999999)
-- and values above the old int64 microsecond overflow boundary (+-200000000 days).
CREATE TABLE dsinterval_extreme (a interval day(9) to second(6));
INSERT INTO dsinterval_extreme VALUES
    (interval '-999999999 23:59:59.999999' day(9) to second(6)),
    (interval '-500000000 00:00:00.000000' day(9) to second(6)),
    (interval '-200000000 00:00:00.000000' day(9) to second(6)),
    (interval '0 00:00:00.000000' day(9) to second(6)),
    (interval '200000000 00:00:00.000000' day(9) to second(6)),
    (interval '500000000 00:00:00.000000' day(9) to second(6)),
    (interval '999999999 23:59:59.999999' day(9) to second(6));
CREATE INDEX dsinterval_extreme_idx ON dsinterval_extreme USING gin (a);

-- Verify sequential scan and GIN index scan return identical rows above overflow
SET enable_seqscan = on;
SET enable_bitmapscan = off;
CREATE TEMP TABLE ds_extreme_seq AS
SELECT 'lt0' AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_extreme WHERE a <  interval '0 00:00:00.000000' day(9) to second(6)
UNION ALL
SELECT 'le0' AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_extreme WHERE a <= interval '0 00:00:00.000000' day(9) to second(6)
UNION ALL
SELECT 'eq200m' AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_extreme WHERE a =  interval '200000000 00:00:00.000000' day(9) to second(6)
UNION ALL
SELECT 'ge0' AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_extreme WHERE a >= interval '0 00:00:00.000000' day(9) to second(6)
UNION ALL
SELECT 'gt0' AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_extreme WHERE a >  interval '0 00:00:00.000000' day(9) to second(6);

SET enable_seqscan = off;
SET enable_bitmapscan = on;
CREATE TEMP TABLE ds_extreme_gin AS
SELECT 'lt0' AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_extreme WHERE a <  interval '0 00:00:00.000000' day(9) to second(6)
UNION ALL
SELECT 'le0' AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_extreme WHERE a <= interval '0 00:00:00.000000' day(9) to second(6)
UNION ALL
SELECT 'eq200m' AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_extreme WHERE a =  interval '200000000 00:00:00.000000' day(9) to second(6)
UNION ALL
SELECT 'ge0' AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_extreme WHERE a >= interval '0 00:00:00.000000' day(9) to second(6)
UNION ALL
SELECT 'gt0' AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_extreme WHERE a >  interval '0 00:00:00.000000' day(9) to second(6);

SELECT s.op, s.rows = g.rows AS seq_gin_eq, array_length(g.rows, 1) AS nrows
FROM ds_extreme_seq s JOIN ds_extreme_gin g ON s.op = g.op
ORDER BY s.op;

SELECT count(*) FROM dsinterval_extreme WHERE a <  interval '-999999999 23:59:59.999999' day(9) to second(6);
SELECT count(*) FROM dsinterval_extreme WHERE a <= interval '-999999999 23:59:59.999999' day(9) to second(6);
SELECT count(*) FROM dsinterval_extreme WHERE a <  interval '0 00:00:00.000000' day(9) to second(6);
SELECT count(*) FROM dsinterval_extreme WHERE a <= interval '999999999 23:59:59.999999' day(9) to second(6);
SELECT count(*) FROM dsinterval_extreme WHERE a >  interval '500000000 00:00:00.000000' day(9) to second(6);

-- Overflow-free 128-bit GIN comparator check for extreme DAY(9) TO SECOND values
SELECT sys.gin_dsinterval_cmp(interval '999999999 23:59:59.999999' day(9) to second(6), interval '-999999999 23:59:59.999999' day(9) to second(6)) AS max_gt_min,
       sys.gin_dsinterval_cmp(interval '-999999999 23:59:59.999999' day(9) to second(6), interval '0 00:00:00' day(9) to second) AS min_lt_zero,
       sys.gin_dsinterval_cmp(interval '999999999 23:59:59.999999' day(9) to second(6), interval '999999999 23:59:59.999998' day(9) to second(6)) AS max_subsec_gt;

RESET enable_seqscan;
RESET enable_bitmapscan;
DROP TABLE dsinterval_extreme;
DROP TABLE dsinterval_multi;
DROP TABLE dsintervaltmp;

-- Verify overflow-free 128-bit RANGE boundary arithmetic (e.g. offset=200000000 days)
SELECT k,
       count(*) OVER (ORDER BY k RANGE BETWEEN interval '200000000 00:00:00' day(9) to second PRECEDING AND CURRENT ROW) AS cnt_200m,
       count(*) OVER (ORDER BY k RANGE BETWEEN interval '1 00:00:00' day(9) to second PRECEDING AND CURRENT ROW) AS cnt_1d
FROM (VALUES (interval '-300000000 00:00:00' day(9) to second),
             (interval '-200000001 00:00:00' day(9) to second),
             (interval '-200000000 00:00:00' day(9) to second),
             (interval '0 00:00:00' day(9) to second),
             (interval '1 00:00:00' day(9) to second)) t(k)
ORDER BY k;
