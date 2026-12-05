-- dsinterval check

CREATE TABLE dsintervaltmp(a interval day(4) to second(6));

\copy dsintervaltmp from 'data/dsinterval.data'

SET enable_seqscan=on;

SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <  interval'12 1:1:1.123456' day to second;

SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <= interval'12 1:1:1.123456' day to second;

SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a  = interval'12 1:1:1.123456' day to second;

SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a >= interval'12 1:1:1.123456' day to second;

SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a >  interval'12 1:1:1.123456' day to second;

SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <> interval'12 1:1:1.123456' day to second;

SELECT a, a <-> interval'12 1:1:1.123456' day to second FROM dsintervaltmp ORDER BY a <-> interval'12 1:1:1.123456' day to second LIMIT 3;

CREATE INDEX dsintervalidx on dsintervaltmp USING gist(a);

SET enable_seqscan=off;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <  interval'12 1:1:1.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <  interval'12 1:1:1.123456' day to second;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <= interval'12 1:1:1.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <= interval'12 1:1:1.123456' day to second;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a  = interval'12 1:1:1.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a  = interval'12 1:1:1.123456' day to second;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a >= interval'12 1:1:1.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a >= interval'12 1:1:1.123456' day to second;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a >  interval'12 1:1:1.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a >  interval'12 1:1:1.123456' day to second;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <> interval'12 1:1:1.123456' day to second;
SELECT count(*) FROM dsintervaltmp WHERE dsintervaltmp.a <> interval'12 1:1:1.123456' day to second;

EXPLAIN (COSTS OFF)
SELECT a, a <-> interval'12 1:1:1.123456' day to second FROM dsintervaltmp ORDER BY a <-> interval'12 1:1:1.123456' day to second LIMIT 3;
SELECT a, a <-> interval'12 1:1:1.123456' day to second FROM dsintervaltmp ORDER BY a <-> interval'12 1:1:1.123456' day to second LIMIT 3;

-- Large DAY(9) TO SECOND intervals (> 106,751,991 days) must not overflow int64
SELECT ('60000000 00:00:00'::interval day(9) to second) <-> ('-60000000 00:00:00'::interval day(9) to second);
SELECT ('-60000000 00:00:00'::interval day(9) to second) <-> ('60000000 00:00:00'::interval day(9) to second);

-- Individual values exceeding the old int64 microsecond limit (~106,751,991 days)
-- and fractional-time operands exercising day/time borrowing in both orders
SELECT ('120000000 00:00:00.250000'::interval day(9) to second(6)) <-> ('119999999 23:59:59.750000'::interval day(9) to second(6));
SELECT ('119999999 23:59:59.750000'::interval day(9) to second(6)) <-> ('120000000 00:00:00.250000'::interval day(9) to second(6));
SELECT ('-120000000 00:00:00.250000'::interval day(9) to second(6)) <-> ('-119999999 23:59:59.750000'::interval day(9) to second(6));
SELECT ('-119999999 23:59:59.750000'::interval day(9) to second(6)) <-> ('-120000000 00:00:00.250000'::interval day(9) to second(6));
SELECT ('120000000 00:00:00.250000'::interval day(9) to second(6)) <-> ('-120000000 00:00:00.250000'::interval day(9) to second(6));
SELECT ('-120000000 00:00:00.250000'::interval day(9) to second(6)) <-> ('120000000 00:00:00.250000'::interval day(9) to second(6));

CREATE TEMP TABLE dsinterval_large(a interval day(9) to second(6));
INSERT INTO dsinterval_large VALUES
    ('-120000000 00:00:00.250000'),
    ('-119999999 23:59:59.750000'),
    ('-60000000 00:00:00.250000'),
    ('-59999999 23:59:59.750000'),
    ('0 00:00:00.000000'),
    ('59999999 23:59:59.750000'),
    ('60000000 00:00:00.250000'),
    ('119999999 23:59:59.750000'),
    ('120000000 00:00:00.250000');
CREATE INDEX dsinterval_large_idx ON dsinterval_large USING gist(a);

-- GiST predicate results on extreme >106,751,991-day values and fractional borrowing
SET enable_seqscan = off;
SET enable_bitmapscan = off;
EXPLAIN (COSTS OFF)
SELECT a FROM dsinterval_large WHERE a > interval'0 00:00:00' day(9) to second(6);
SELECT a FROM dsinterval_large WHERE a > interval'0 00:00:00' day(9) to second(6)
    ORDER BY a <-> interval'0 00:00:00' day(9) to second(6);
SELECT a FROM dsinterval_large WHERE a < interval'0 00:00:00' day(9) to second(6)
    ORDER BY a <-> interval'0 00:00:00' day(9) to second(6);
SELECT a FROM dsinterval_large WHERE a = interval'120000000 00:00:00.250000' day(9) to second(6);
SELECT a FROM dsinterval_large WHERE a >= interval'119999999 23:59:59.750000' day(9) to second(6)
    ORDER BY a <-> interval'120000000 00:00:00.250000' day(9) to second(6);
SELECT a FROM dsinterval_large WHERE a <= interval'-119999999 23:59:59.750000' day(9) to second(6)
    ORDER BY a <-> interval'-120000000 00:00:00.250000' day(9) to second(6);
SELECT a, a <-> interval'60000000 00:00:00.250000' day(9) to second(6) FROM dsinterval_large
    ORDER BY a <-> interval'60000000 00:00:00.250000' day(9) to second(6);

-- Verify GiST vs sequential-scan exact-row parity across both fractional-time
-- borrowing and extreme >106,751,991-day values (including 120000000 00:00:00.250000 > 0)
CREATE TEMP TABLE dsinterval_borrow(a interval day(9) to second(6));
INSERT INTO dsinterval_borrow VALUES
    ('-120000000 00:00:00.250000'),
    ('-119999999 23:59:59.750000'),
    ('-60000000 00:00:00.250000'),
    ('-59999999 23:59:59.750000'),
    ('-1 00:00:00.250000'),
    ('-0 23:59:59.750000'),
    ('0 00:00:00.000000'),
    ('0 23:59:59.750000'),
    ('1 00:00:00.250000'),
    ('59999999 23:59:59.750000'),
    ('60000000 00:00:00.250000'),
    ('119999999 23:59:59.750000'),
    ('120000000 00:00:00.250000');
CREATE INDEX dsinterval_borrow_idx ON dsinterval_borrow USING gist(a);
SET enable_seqscan = on;
SET enable_indexscan = off;
SET enable_bitmapscan = off;
CREATE TEMP TABLE dsinterval_borrow_seq AS
SELECT 'gt0' AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_borrow WHERE a >  interval'0 00:00:00' day(9) to second(6)
UNION ALL
SELECT 'lt0' AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_borrow WHERE a <  interval'0 00:00:00' day(9) to second(6)
UNION ALL
SELECT 'lt'  AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_borrow WHERE a <  interval'0 23:59:59.750000' day(9) to second(6)
UNION ALL
SELECT 'le'  AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_borrow WHERE a <= interval'0 23:59:59.750000' day(9) to second(6)
UNION ALL
SELECT 'eq'  AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_borrow WHERE a =  interval'120000000 00:00:00.250000' day(9) to second(6)
UNION ALL
SELECT 'ge'  AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_borrow WHERE a >= interval'0 23:59:59.750000' day(9) to second(6)
UNION ALL
SELECT 'gt'  AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_borrow WHERE a >  interval'0 23:59:59.750000' day(9) to second(6)
UNION ALL
SELECT 'ne'  AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_borrow WHERE a <> interval'0 23:59:59.750000' day(9) to second(6);
RESET enable_indexscan;
SET enable_seqscan = off;
CREATE TEMP TABLE dsinterval_borrow_gist AS
SELECT 'gt0' AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_borrow WHERE a >  interval'0 00:00:00' day(9) to second(6)
UNION ALL
SELECT 'lt0' AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_borrow WHERE a <  interval'0 00:00:00' day(9) to second(6)
UNION ALL
SELECT 'lt'  AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_borrow WHERE a <  interval'0 23:59:59.750000' day(9) to second(6)
UNION ALL
SELECT 'le'  AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_borrow WHERE a <= interval'0 23:59:59.750000' day(9) to second(6)
UNION ALL
SELECT 'eq'  AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_borrow WHERE a =  interval'120000000 00:00:00.250000' day(9) to second(6)
UNION ALL
SELECT 'ge'  AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_borrow WHERE a >= interval'0 23:59:59.750000' day(9) to second(6)
UNION ALL
SELECT 'gt'  AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_borrow WHERE a >  interval'0 23:59:59.750000' day(9) to second(6)
UNION ALL
SELECT 'ne'  AS op, array_agg(a ORDER BY a) AS rows FROM dsinterval_borrow WHERE a <> interval'0 23:59:59.750000' day(9) to second(6);
SELECT s.op, s.rows = g.rows AS seq_gist_eq, array_length(g.rows, 1) AS nrows
FROM dsinterval_borrow_seq s JOIN dsinterval_borrow_gist g ON s.op = g.op
ORDER BY s.op;
RESET enable_seqscan;
RESET enable_bitmapscan;
DROP TABLE dsinterval_borrow_gist;
DROP TABLE dsinterval_borrow_seq;
DROP TABLE dsinterval_borrow;
DROP TABLE dsinterval_large;

-- Verify dsinterval_mi and RANGE window frame boundaries above 106,751,991 days
SELECT interval'0 00:00:00' day(9) to second - interval'120000000 00:00:00' day(9) to second AS mi_120m,
       interval'1 00:00:00' day(9) to second - interval'0 01:00:00' day(9) to second AS mi_borrow;
SELECT (interval'999999999 00:00:00' day(9) to second + interval'999999999 00:00:00' day(9) to second)
       - interval'-999999999 00:00:00' day(9) to second AS mi_overflow;

SELECT k,
       count(*) OVER (ORDER BY k RANGE BETWEEN interval'120000000 00:00:00' day(9) to second PRECEDING AND CURRENT ROW) AS cnt_120m,
       count(*) OVER (ORDER BY k RANGE BETWEEN interval'1 00:00:00' day(9) to second PRECEDING AND CURRENT ROW) AS cnt_1d
FROM (VALUES (interval'-200000000 00:00:00' day(9) to second),
             (interval'-120000001 00:00:00' day(9) to second),
             (interval'-10 00:00:00' day(9) to second),
             (interval'0 00:00:00' day(9) to second),
             (interval'1 00:00:00' day(9) to second)) t(k)
ORDER BY k;
