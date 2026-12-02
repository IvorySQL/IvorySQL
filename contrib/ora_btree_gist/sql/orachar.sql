-- Oracle CHAR (oracharchar and oracharbyte) GiST check

CREATE TABLE orachartmp (
    c char(10 char) COLLATE "C",
    b char(10 byte) COLLATE "C"
);

INSERT INTO orachartmp VALUES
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

SELECT count(*) FROM orachartmp WHERE c <  'abc'::char(10 char);
SELECT count(*) FROM orachartmp WHERE c <= 'abc'::char(10 char);
SELECT count(*) FROM orachartmp WHERE c =  'abc'::char(10 char);
SELECT count(*) FROM orachartmp WHERE c >= 'abc'::char(10 char);
SELECT count(*) FROM orachartmp WHERE c >  'abc'::char(10 char);
SELECT count(*) FROM orachartmp WHERE c <> 'abc'::char(10 char);
SELECT count(*) FROM orachartmp WHERE c =  'a'::char(1 char);
SELECT count(*) FROM orachartmp WHERE c =  ' '::char(1 char);
SELECT count(*) FROM orachartmp WHERE c <  E'a\t'::char(10 char);
SELECT count(*) FROM orachartmp WHERE c >  'a'::char(10 char);

-- Seqscan baseline for oracharbyte
SELECT count(*) FROM orachartmp WHERE b <  'abc'::char(10 byte);
SELECT count(*) FROM orachartmp WHERE b <= 'abc'::char(10 byte);
SELECT count(*) FROM orachartmp WHERE b =  'abc'::char(10 byte);
SELECT count(*) FROM orachartmp WHERE b >= 'abc'::char(10 byte);
SELECT count(*) FROM orachartmp WHERE b >  'abc'::char(10 byte);
SELECT count(*) FROM orachartmp WHERE b <> 'abc'::char(10 byte);

-- Create GiST indexes on both oracharchar and oracharbyte
CREATE INDEX oracharchar_gist_idx ON orachartmp USING gist (c);
CREATE INDEX oracharbyte_gist_idx ON orachartmp USING gist (b);

SET enable_seqscan = off;
SET enable_indexscan = on;
SET enable_bitmapscan = on;

-- Verify GiST index plans and exact counts for oracharchar
EXPLAIN (COSTS OFF)
SELECT count(*) FROM orachartmp WHERE c <  'abc'::char(10 char);
SELECT count(*) FROM orachartmp WHERE c <  'abc'::char(10 char);

EXPLAIN (COSTS OFF)
SELECT count(*) FROM orachartmp WHERE c <= 'abc'::char(10 char);
SELECT count(*) FROM orachartmp WHERE c <= 'abc'::char(10 char);

EXPLAIN (COSTS OFF)
SELECT count(*) FROM orachartmp WHERE c =  'abc'::char(10 char);
SELECT count(*) FROM orachartmp WHERE c =  'abc'::char(10 char);

EXPLAIN (COSTS OFF)
SELECT count(*) FROM orachartmp WHERE c >= 'abc'::char(10 char);
SELECT count(*) FROM orachartmp WHERE c >= 'abc'::char(10 char);

EXPLAIN (COSTS OFF)
SELECT count(*) FROM orachartmp WHERE c >  'abc'::char(10 char);
SELECT count(*) FROM orachartmp WHERE c >  'abc'::char(10 char);

EXPLAIN (COSTS OFF)
SELECT count(*) FROM orachartmp WHERE c <> 'abc'::char(10 char);
SELECT count(*) FROM orachartmp WHERE c <> 'abc'::char(10 char);

-- Trailing space equivalence and control char below ASCII space (E'a\t' > 'a')
SELECT count(*) FROM orachartmp WHERE c =  'a'::char(1 char);
SELECT count(*) FROM orachartmp WHERE c =  ' '::char(1 char);
SELECT count(*) FROM orachartmp WHERE c <  E'a\t'::char(10 char);
SELECT count(*) FROM orachartmp WHERE c >  'a'::char(10 char);
SELECT count(*) FROM orachartmp WHERE c =  '~'::char(10 char);

-- Verify GiST index plans and exact counts for oracharbyte
SELECT count(*) FROM orachartmp WHERE b <  'abc'::char(10 byte);
SELECT count(*) FROM orachartmp WHERE b <= 'abc'::char(10 byte);
SELECT count(*) FROM orachartmp WHERE b =  'abc'::char(10 byte);
SELECT count(*) FROM orachartmp WHERE b >= 'abc'::char(10 byte);
SELECT count(*) FROM orachartmp WHERE b >  'abc'::char(10 byte);
SELECT count(*) FROM orachartmp WHERE b <> 'abc'::char(10 byte);

-- Cross-semantics GiST index scans (oracharchar <-> oracharbyte)
EXPLAIN (COSTS OFF)
SELECT count(*) FROM orachartmp WHERE c = 'abc'::char(10 byte);
SELECT count(*) FROM orachartmp WHERE c = 'abc'::char(10 byte);

EXPLAIN (COSTS OFF)
SELECT count(*) FROM orachartmp WHERE b >= 'abc'::char(10 char);
SELECT count(*) FROM orachartmp WHERE b >= 'abc'::char(10 char);

-- Index-Only Scan verification (gbt_var_fetch)
SET enable_bitmapscan = off;
VACUUM orachartmp;
EXPLAIN (COSTS OFF)
SELECT c FROM orachartmp WHERE c BETWEEN 'a'::char(10 char) AND 'abd'::char(10 char) ORDER BY c;
SELECT replace(c::text, E'\t', '<TAB>') AS c_vis FROM orachartmp WHERE c BETWEEN 'a'::char(10 char) AND 'abd'::char(10 char) ORDER BY c;

-- EXCLUDE USING gist constraint with blank-padded CHAR equality
CREATE TABLE orachar_excl (
    k char(6 char),
    EXCLUDE USING gist (k WITH =)
);
INSERT INTO orachar_excl VALUES ('abc');
INSERT INTO orachar_excl VALUES ('abc   ');
INSERT INTO orachar_excl VALUES ('abd');
DROP TABLE orachar_excl;

-- Large table GiST build exercising sortsupport, picksplit, and penalty on both char/byte types
CREATE TABLE orachar_big (
    c char(16 char) COLLATE "C",
    b char(16 byte) COLLATE "POSIX"
);

INSERT INTO orachar_big
SELECT ('k' || lpad(i::text, 5, '0'))::char(16 char),
       (CASE WHEN i % 2 = 0 THEN 'Key' ELSE 'key' END || lpad(i::text, 5, '0'))::char(16 byte)
FROM generate_series(1, 600) i;

INSERT INTO orachar_big VALUES (E'k00100\t', 'Key00100');

-- Capture SeqScan baselines on large table before creating GiST indexes
SET enable_seqscan = on;
SET enable_indexscan = off;
SET enable_bitmapscan = off;
SELECT count(*) AS seq_c_eq FROM orachar_big WHERE c = 'k00100'::char(16 char);
SELECT count(*) AS seq_c_tab FROM orachar_big WHERE c > 'k00100'::char(16 char) AND c < 'k00101'::char(16 char);
SELECT count(*) AS seq_c_ge FROM orachar_big WHERE c >= 'k00500'::char(16 char);
SELECT count(*) AS seq_b_ge FROM orachar_big WHERE b >= 'Key00500'::char(16 byte) COLLATE "POSIX";

CREATE INDEX orachar_big_c_idx ON orachar_big USING gist (c);
CREATE INDEX orachar_big_b_idx ON orachar_big USING gist (b);

SET enable_seqscan = off;
SET enable_indexscan = on;
SET enable_bitmapscan = on;
SELECT count(*) AS gist_c_eq FROM orachar_big WHERE c = 'k00100'::char(16 char);
SELECT count(*) AS gist_c_tab FROM orachar_big WHERE c > 'k00100'::char(16 char) AND c < 'k00101'::char(16 char);
SELECT count(*) AS gist_c_ge FROM orachar_big WHERE c >= 'k00500'::char(16 char);
SELECT count(*) AS gist_b_ge FROM orachar_big WHERE b >= 'Key00500'::char(16 byte) COLLATE "POSIX";

RESET enable_seqscan;
RESET enable_indexscan;
RESET enable_bitmapscan;

DROP TABLE orachar_big;
DROP TABLE orachartmp;
