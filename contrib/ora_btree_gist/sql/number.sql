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

-- Verify large half-bounded expansion ([-Infinity, 0] -> 1e8 / 1e30, delta >= 2^25 - 1)
-- stays strictly below the cross-class penalty (1.0f).  Interleaved (-Infinity, 0)
-- and (Infinity, 1000) rows split cleanly into pure [-Infinity, -Infinity] (b=0)
-- and [Infinity, Infinity] (b=1000) leaves.  Inserting (0, 0) turns one left leaf
-- into [-Infinity, 0] (b=0); inserting (1e8, 1000) must strictly prefer that leaf
-- on column 1 rather than tying at 1.0f and letting column 2 (b=1000) pollute
-- [Infinity, Infinity] to [1e8, Infinity].
RESET enable_seqscan;
RESET enable_bitmapscan;

CREATE TABLE number_halfbound (a number, b number);
INSERT INTO number_halfbound
SELECT CASE WHEN g % 2 = 0 THEN '-Infinity'::number ELSE 'Infinity'::number END,
       CASE WHEN g % 2 = 0 THEN 0::number ELSE 1000::number END
FROM generate_series(1, 300) g;
CREATE INDEX number_halfbound_idx ON number_halfbound USING gist (a, b);
INSERT INTO number_halfbound VALUES (0::number, 0::number);
INSERT INTO number_halfbound VALUES (1e8::number, 1000::number);

SET enable_seqscan = off;
SET enable_bitmapscan = off;

CREATE FUNCTION pg_temp.gist_halfbound_buffers(target number)
RETURNS int
LANGUAGE plpgsql AS $$
DECLARE
    j json;
    plan_node json;
    hits int;
    reads int;
BEGIN
    EXECUTE format(
        'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) SELECT count(*) FROM number_halfbound WHERE a = %L::number',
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

SELECT pg_temp.gist_halfbound_buffers(5e7::number) >= 2 AS in_1e8_ok,
       pg_temp.gist_halfbound_buffers(5e8::number) = 1 AS posinf_clean_1e8_ok;

INSERT INTO number_halfbound VALUES (1e30::number, 1000::number);

SELECT pg_temp.gist_halfbound_buffers(5e29::number) >= 2 AS in_1e30_ok,
       pg_temp.gist_halfbound_buffers(5e30::number) = 1 AS posinf_clean_1e30_ok;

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
DROP TABLE number_halfbound;
DROP TABLE number_pair;
DROP TABLE number_special;
