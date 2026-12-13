-- yminterval check

CREATE TABLE ymintervaltmp(a interval year(5) to month);

\copy ymintervaltmp from 'data/yminterval.data'

SET enable_seqscan=on;

SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <  interval'12-3' year to month;

SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <= interval'12-3' year to month;

SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a  = interval'12-3' year to month;

SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a >= interval'12-3' year to month;

SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a >  interval'12-3' year to month;

SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <> interval'12-3' year to month;

SELECT a, a <-> interval'12-3' year to month FROM ymintervaltmp ORDER BY a <-> interval'12-3' year to month LIMIT 3;

CREATE INDEX ymintervalidx on ymintervaltmp USING gist(a);

SET enable_seqscan=off;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <  interval'12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <  interval'12-3' year to month;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <= interval'12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <= interval'12-3' year to month;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a  = interval'12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a  = interval'12-3' year to month;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a >= interval'12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a >= interval'12-3' year to month;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a >  interval'12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a >  interval'12-3' year to month;

EXPLAIN (COSTS OFF)
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <> interval'12-3' year to month;
SELECT count(*) FROM ymintervaltmp WHERE ymintervaltmp.a <> interval'12-3' year to month;

EXPLAIN (COSTS OFF)
SELECT a, a <-> interval'12-3' year to month FROM ymintervaltmp ORDER BY a <-> interval'12-3' year to month LIMIT 3;
SELECT a, a <-> interval'12-3' year to month FROM ymintervaltmp ORDER BY a <-> interval'12-3' year to month LIMIT 3;

-- Large year-to-month intervals exceed int64 microseconds beyond 3558399 months.
SELECT INTERVAL '-500000-0' YEAR(9) TO MONTH <-> INTERVAL '0-0' YEAR TO MONTH;
SELECT INTERVAL '-178956970-8' YEAR(9) TO MONTH <-> INTERVAL '-0-1' YEAR TO MONTH;
SELECT INTERVAL '-178956970-8' YEAR(9) TO MONTH <-> INTERVAL '0-0' YEAR TO MONTH;
SELECT INTERVAL '178956970-7' YEAR(9) TO MONTH <-> INTERVAL '-178956970-8' YEAR(9) TO MONTH;

CREATE TABLE ym_large(a INTERVAL YEAR(9) TO MONTH);
INSERT INTO ym_large VALUES
    ('-500000-0'), ('0-0'), ('296533-3'), ('296533-4'), ('500000-0');
CREATE INDEX ym_large_idx ON ym_large USING gist (a);

SET enable_seqscan = off;
SET enable_bitmapscan = off;
EXPLAIN (COSTS OFF)
SELECT a, a <-> INTERVAL '0-1' YEAR TO MONTH AS d
FROM ym_large ORDER BY a <-> INTERVAL '0-1' YEAR TO MONTH LIMIT 5;
SELECT a, a <-> INTERVAL '0-1' YEAR TO MONTH AS d
FROM ym_large ORDER BY a <-> INTERVAL '0-1' YEAR TO MONTH LIMIT 5;

-- Exercise multi-page GiST splits and internal keys across the int32 month range.
TRUNCATE ym_large;
INSERT INTO ym_large
SELECT INTERVAL '0-1' YEAR TO MONTH * (g * 1000000)::numeric
FROM generate_series(-2047, 2047) AS s(g);

SELECT pg_relation_size('ym_large_idx') > current_setting('block_size')::int AS multi_page;
EXPLAIN (COSTS OFF)
SELECT a FROM ym_large ORDER BY a <-> INTERVAL '0-1' YEAR TO MONTH LIMIT 9;
SELECT a FROM ym_large ORDER BY a <-> INTERVAL '0-1' YEAR TO MONTH LIMIT 9;

RESET enable_bitmapscan;
RESET enable_seqscan;
DROP TABLE ym_large;
