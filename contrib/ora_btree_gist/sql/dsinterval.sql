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

CREATE TEMP TABLE dsinterval_large(a interval day(9) to second);
INSERT INTO dsinterval_large VALUES
    ('-60000000 00:00:00'),
    ('0 00:00:00'),
    ('60000000 00:00:00');
CREATE INDEX dsinterval_large_idx ON dsinterval_large USING gist(a);
SET enable_seqscan = off;
SELECT a, a <-> interval'60000000 00:00:00' day(9) to second FROM dsinterval_large ORDER BY a <-> interval'60000000 00:00:00' day(9) to second;
RESET enable_seqscan;
DROP TABLE dsinterval_large;
