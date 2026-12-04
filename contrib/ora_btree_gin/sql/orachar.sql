-- Oracle CHAR (oracharchar and oracharbyte) GIN check

CREATE TABLE orachargintmp (
    c char(10 char) COLLATE "C",
    b char(10 byte) COLLATE "C"
);

INSERT INTO orachargintmp VALUES
    ('     ', '     '),
    ('a', 'a'),
    ('a   ', 'a   '),
    (E'a\t', E'a\t'),
    ('a!', 'a!'),
    ('abc', 'abc'),
    ('abc   ', 'abc   '),
    ('abd', 'abd'),
    ('b', 'b'),
    ('zzz', 'zzz'),
    ('~', '~'),
    (NULL, NULL);

-- Seqscan baseline for oracharchar
SET enable_seqscan = on;
SET enable_indexscan = off;
SET enable_bitmapscan = off;

SELECT count(*) FROM orachargintmp WHERE c <  'abc'::char(10 char);
SELECT count(*) FROM orachargintmp WHERE c <= 'abc'::char(10 char);
SELECT count(*) FROM orachargintmp WHERE c =  'abc'::char(10 char);
SELECT count(*) FROM orachargintmp WHERE c >= 'abc'::char(10 char);
SELECT count(*) FROM orachargintmp WHERE c >  'abc'::char(10 char);
SELECT count(*) FROM orachargintmp WHERE c =  'a'::char(1 char);
SELECT count(*) FROM orachargintmp WHERE c =  ' '::char(1 char);
SELECT count(*) FROM orachargintmp WHERE c <  ' '::char(1 char);
SELECT count(*) FROM orachargintmp WHERE c <= ' '::char(1 char);
SELECT count(*) FROM orachargintmp WHERE c <  E'a\t'::char(10 char);
SELECT count(*) FROM orachargintmp WHERE c >  'a'::char(10 char);
SELECT count(*) FROM orachargintmp WHERE c =  '~'::char(10 char);

-- Seqscan baseline for oracharbyte
SELECT count(*) FROM orachargintmp WHERE b <  'abc'::char(10 byte);
SELECT count(*) FROM orachargintmp WHERE b <= 'abc'::char(10 byte);
SELECT count(*) FROM orachargintmp WHERE b =  'abc'::char(10 byte);
SELECT count(*) FROM orachargintmp WHERE b >= 'abc'::char(10 byte);
SELECT count(*) FROM orachargintmp WHERE b >  'abc'::char(10 byte);
SELECT count(*) FROM orachargintmp WHERE b <  ' '::char(1 byte);
SELECT count(*) FROM orachargintmp WHERE b <= ' '::char(1 byte);

-- Create GIN indexes on both oracharchar and oracharbyte
CREATE INDEX oracharchar_gin_idx ON orachargintmp USING gin (c);
CREATE INDEX oracharbyte_gin_idx ON orachargintmp USING gin (b);

SET enable_seqscan = off;
SET enable_indexscan = on;
SET enable_bitmapscan = on;

-- Verify GIN Bitmap Index Scan plans and exact counts for oracharchar
EXPLAIN (COSTS OFF)
SELECT count(*) FROM orachargintmp WHERE c <  'abc'::char(10 char);
SELECT count(*) FROM orachargintmp WHERE c <  'abc'::char(10 char);

EXPLAIN (COSTS OFF)
SELECT count(*) FROM orachargintmp WHERE c <= 'abc'::char(10 char);
SELECT count(*) FROM orachargintmp WHERE c <= 'abc'::char(10 char);

EXPLAIN (COSTS OFF)
SELECT count(*) FROM orachargintmp WHERE c =  'abc'::char(10 char);
SELECT count(*) FROM orachargintmp WHERE c =  'abc'::char(10 char);

EXPLAIN (COSTS OFF)
SELECT count(*) FROM orachargintmp WHERE c >= 'abc'::char(10 char);
SELECT count(*) FROM orachargintmp WHERE c >= 'abc'::char(10 char);

EXPLAIN (COSTS OFF)
SELECT count(*) FROM orachargintmp WHERE c >  'abc'::char(10 char);
SELECT count(*) FROM orachargintmp WHERE c >  'abc'::char(10 char);

-- Trailing spaces, all-spaces min boundary (< / <=), and control char E'a\t'
SELECT count(*) FROM orachargintmp WHERE c =  'a'::char(1 char);
SELECT count(*) FROM orachargintmp WHERE c =  ' '::char(1 char);
SELECT count(*) FROM orachargintmp WHERE c <  ' '::char(1 char);
SELECT count(*) FROM orachargintmp WHERE c <= ' '::char(1 char);
SELECT count(*) FROM orachargintmp WHERE c <  E'a\t'::char(10 char);
SELECT count(*) FROM orachargintmp WHERE c >  'a'::char(10 char);
SELECT count(*) FROM orachargintmp WHERE c =  '~'::char(10 char);

-- Verify GIN index plans and exact counts for oracharbyte
EXPLAIN (COSTS OFF)
SELECT count(*) FROM orachargintmp WHERE b <= 'abc'::char(10 byte);
SELECT count(*) FROM orachargintmp WHERE b <  'abc'::char(10 byte);
SELECT count(*) FROM orachargintmp WHERE b <= 'abc'::char(10 byte);
SELECT count(*) FROM orachargintmp WHERE b =  'abc'::char(10 byte);
SELECT count(*) FROM orachargintmp WHERE b >= 'abc'::char(10 byte);
SELECT count(*) FROM orachargintmp WHERE b >  'abc'::char(10 byte);
SELECT count(*) FROM orachargintmp WHERE b <  ' '::char(1 byte);
SELECT count(*) FROM orachargintmp WHERE b <= ' '::char(1 byte);

-- Cross-semantics GIN index scans (oracharchar <-> oracharbyte)
EXPLAIN (COSTS OFF)
SELECT count(*) FROM orachargintmp WHERE c = 'abc'::char(10 byte);
SELECT count(*) FROM orachargintmp WHERE c = 'abc'::char(10 byte);

EXPLAIN (COSTS OFF)
SELECT count(*) FROM orachargintmp WHERE b >= 'abc'::char(10 char);
SELECT count(*) FROM orachargintmp WHERE b >= 'abc'::char(10 char);
SELECT count(*) FROM orachargintmp WHERE c < 'abc'::char(10 byte);
SELECT count(*) FROM orachargintmp WHERE b <= 'abc'::char(10 char);

-- BETWEEN range scan and visible result ordering
EXPLAIN (COSTS OFF)
SELECT c FROM orachargintmp WHERE c BETWEEN 'a'::char(10 char) AND 'abd'::char(10 char) ORDER BY c;
SELECT replace(c::text, E'\t', '<TAB>') AS c_vis
FROM orachargintmp
WHERE c BETWEEN 'a'::char(10 char) AND 'abd'::char(10 char)
ORDER BY c;

-- Multi-column GIN index combining oracharchar and oracharbyte
CREATE TABLE orachar_gin_multi (
    c char(16 char) COLLATE "C",
    b char(16 byte) COLLATE "POSIX"
);

INSERT INTO orachar_gin_multi
SELECT ('k' || lpad(i::text, 5, '0'))::char(16 char),
       (CASE WHEN i % 2 = 0 THEN 'Key' ELSE 'key' END || lpad(i::text, 5, '0'))::char(16 byte)
FROM generate_series(1, 600) i;

INSERT INTO orachar_gin_multi VALUES (E'k00100\t', 'Key00100');

-- SeqScan baselines before creating multi-column GIN index
SET enable_seqscan = on;
SET enable_indexscan = off;
SET enable_bitmapscan = off;
SELECT count(*) AS seq_c_eq FROM orachar_gin_multi WHERE c = 'k00100'::char(16 char);
SELECT count(*) AS seq_c_tab FROM orachar_gin_multi WHERE c > 'k00100'::char(16 char) AND c < 'k00101'::char(16 char);
SELECT count(*) AS seq_c_ge FROM orachar_gin_multi WHERE c >= 'k00500'::char(16 char);
SELECT count(*) AS seq_b_ge FROM orachar_gin_multi WHERE b >= 'Key00500'::char(16 byte) COLLATE "POSIX";
SELECT count(*) AS seq_both FROM orachar_gin_multi WHERE c >= 'k00500'::char(16 char) AND b >= 'key00500'::char(16 byte) COLLATE "POSIX";

CREATE INDEX orachar_gin_multi_idx ON orachar_gin_multi USING gin (c, b);

SET enable_seqscan = off;
SET enable_indexscan = on;
SET enable_bitmapscan = on;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM orachar_gin_multi WHERE c >= 'k00500'::char(16 char) AND b >= 'key00500'::char(16 byte) COLLATE "POSIX";
SELECT count(*) AS gin_c_eq FROM orachar_gin_multi WHERE c = 'k00100'::char(16 char);
SELECT count(*) AS gin_c_tab FROM orachar_gin_multi WHERE c > 'k00100'::char(16 char) AND c < 'k00101'::char(16 char);
SELECT count(*) AS gin_c_ge FROM orachar_gin_multi WHERE c >= 'k00500'::char(16 char);
SELECT count(*) AS gin_b_ge FROM orachar_gin_multi WHERE b >= 'Key00500'::char(16 byte) COLLATE "POSIX";
SELECT count(*) AS gin_both FROM orachar_gin_multi WHERE c >= 'k00500'::char(16 char) AND b >= 'key00500'::char(16 byte) COLLATE "POSIX";

RESET enable_seqscan;
RESET enable_indexscan;
RESET enable_bitmapscan;

-- Nondeterministic ICU collation parity check:
-- oracharchareq/oracharbyteeq use trimmed memcmp(), while bpcharcmp() uses
-- collation order.  gin_orachar_consistent forces heap recheck on '=' under
-- nondeterministic collations so GIN matches seqscan identically.
DO LANGUAGE plpgsql $$
DECLARE
    seq_cc_eq int;
    gin_cc_eq int;
    seq_cb_eq int;
    gin_cb_eq int;
    seq_cc_le int;
    gin_cc_le int;
    seq_cc_gt int;
    gin_cc_gt int;
BEGIN
    IF EXISTS (SELECT 1 FROM pg_collation WHERE collprovider = 'i') THEN
        CREATE COLLATION orachar_gin_ci (
            provider = icu,
            locale = 'und-u-ks-level2',
            deterministic = false
        );

        CREATE TEMP TABLE orachar_gin_nd (
            c char(6 char) COLLATE orachar_gin_ci,
            b char(6 byte) COLLATE orachar_gin_ci
        );
        INSERT INTO orachar_gin_nd VALUES
            ('a', 'a'), ('A', 'A'), ('a  ', 'a  '), ('b', 'b'), ('B', 'B');

        SET LOCAL enable_seqscan = on;
        SET LOCAL enable_bitmapscan = off;
        SELECT count(*) INTO seq_cc_eq FROM orachar_gin_nd WHERE c = 'a'::char(6 char);
        SELECT count(*) INTO seq_cb_eq FROM orachar_gin_nd WHERE b = 'a'::char(6 byte);
        SELECT count(*) INTO seq_cc_le FROM orachar_gin_nd WHERE c <= 'a'::char(6 char);
        SELECT count(*) INTO seq_cc_gt FROM orachar_gin_nd WHERE c > 'a'::char(6 char);

        CREATE INDEX ON orachar_gin_nd USING gin (c);
        CREATE INDEX ON orachar_gin_nd USING gin (b);

        SET LOCAL enable_seqscan = off;
        SET LOCAL enable_bitmapscan = on;
        SELECT count(*) INTO gin_cc_eq FROM orachar_gin_nd WHERE c = 'a'::char(6 char);
        SELECT count(*) INTO gin_cb_eq FROM orachar_gin_nd WHERE b = 'a'::char(6 byte);
        SELECT count(*) INTO gin_cc_le FROM orachar_gin_nd WHERE c <= 'a'::char(6 char);
        SELECT count(*) INTO gin_cc_gt FROM orachar_gin_nd WHERE c > 'a'::char(6 char);

        IF seq_cc_eq <> 2 OR gin_cc_eq <> seq_cc_eq THEN
            RAISE EXCEPTION 'oracharchar CI = mismatch: seq=%, gin=%', seq_cc_eq, gin_cc_eq;
        END IF;
        IF seq_cb_eq <> 2 OR gin_cb_eq <> seq_cb_eq THEN
            RAISE EXCEPTION 'oracharbyte CI = mismatch: seq=%, gin=%', seq_cb_eq, gin_cb_eq;
        END IF;
        IF seq_cc_le <> 3 OR gin_cc_le <> seq_cc_le THEN
            RAISE EXCEPTION 'oracharchar CI <= mismatch: seq=%, gin=%', seq_cc_le, gin_cc_le;
        END IF;
        IF seq_cc_gt <> 2 OR gin_cc_gt <> seq_cc_gt THEN
            RAISE EXCEPTION 'oracharchar CI > mismatch: seq=%, gin=%', seq_cc_gt, gin_cc_gt;
        END IF;

        DROP TABLE orachar_gin_nd;
        DROP COLLATION orachar_gin_ci;
    END IF;
END;
$$;

DROP TABLE orachar_gin_multi;
DROP TABLE orachargintmp;
