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

-- Verify GiST vs sequential-scan parity for fractional-time borrowing within core int64 range
CREATE TEMP TABLE dsinterval_borrow(a interval day(9) to second(6));
INSERT INTO dsinterval_borrow VALUES
    ('-60000000 00:00:00.250000'),
    ('-59999999 23:59:59.750000'),
    ('-1 00:00:00.250000'),
    ('-0 23:59:59.750000'),
    ('0 00:00:00.000000'),
    ('0 23:59:59.750000'),
    ('1 00:00:00.250000'),
    ('59999999 23:59:59.750000'),
    ('60000000 00:00:00.250000');
CREATE INDEX dsinterval_borrow_idx ON dsinterval_borrow USING gist(a);
SET enable_seqscan = on;
SET enable_indexscan = off;
SET enable_bitmapscan = off;
CREATE TEMP TABLE dsinterval_borrow_seq AS
SELECT (SELECT count(*) FROM dsinterval_borrow WHERE a <  interval'0 23:59:59.750000' day(9) to second(6)) AS c_lt,
       (SELECT count(*) FROM dsinterval_borrow WHERE a <= interval'0 23:59:59.750000' day(9) to second(6)) AS c_le,
       (SELECT count(*) FROM dsinterval_borrow WHERE a =  interval'0 23:59:59.750000' day(9) to second(6)) AS c_eq,
       (SELECT count(*) FROM dsinterval_borrow WHERE a >= interval'0 23:59:59.750000' day(9) to second(6)) AS c_ge,
       (SELECT count(*) FROM dsinterval_borrow WHERE a >  interval'0 23:59:59.750000' day(9) to second(6)) AS c_gt,
       (SELECT count(*) FROM dsinterval_borrow WHERE a <> interval'0 23:59:59.750000' day(9) to second(6)) AS c_ne;
RESET enable_indexscan;
SET enable_seqscan = off;
SELECT (SELECT count(*) FROM dsinterval_borrow WHERE a <  interval'0 23:59:59.750000' day(9) to second(6)) = s.c_lt AS lt_ok,
       (SELECT count(*) FROM dsinterval_borrow WHERE a <= interval'0 23:59:59.750000' day(9) to second(6)) = s.c_le AS le_ok,
       (SELECT count(*) FROM dsinterval_borrow WHERE a =  interval'0 23:59:59.750000' day(9) to second(6)) = s.c_eq AS eq_ok,
       (SELECT count(*) FROM dsinterval_borrow WHERE a >= interval'0 23:59:59.750000' day(9) to second(6)) = s.c_ge AS ge_ok,
       (SELECT count(*) FROM dsinterval_borrow WHERE a >  interval'0 23:59:59.750000' day(9) to second(6)) = s.c_gt AS gt_ok,
       (SELECT count(*) FROM dsinterval_borrow WHERE a <> interval'0 23:59:59.750000' day(9) to second(6)) = s.c_ne AS ne_ok
FROM dsinterval_borrow_seq s;
RESET enable_seqscan;
RESET enable_bitmapscan;
DROP TABLE dsinterval_borrow_seq;
DROP TABLE dsinterval_borrow;
DROP TABLE dsinterval_large;
