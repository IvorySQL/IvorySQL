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

-- EXCLUDE USING gist with special values
RESET enable_seqscan;
CREATE TABLE number_excl (
    a number,
    EXCLUDE USING gist (a WITH =)
);
INSERT INTO number_excl VALUES ('-Infinity'), (0), ('Infinity'), ('NaN');
INSERT INTO number_excl VALUES ('Infinity');
INSERT INTO number_excl VALUES ('NaN');

DROP TABLE number_excl;
DROP TABLE number_pair;
DROP TABLE number_special;
