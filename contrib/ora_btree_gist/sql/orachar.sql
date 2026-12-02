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

-- Post-sorted-build multi-page insertions exercising gbt_orachar_penalty and
-- ordinary GiST descent (values outside initial bounds + tab/trailing-space variants)
INSERT INTO orachar_big
SELECT ('a' || lpad(i::text, 5, '0'))::char(16 char),
       ('Aaa' || lpad(i::text, 5, '0'))::char(16 byte)
FROM generate_series(1, 200) i;

INSERT INTO orachar_big
SELECT ('z' || lpad(i::text, 5, '0'))::char(16 char),
       ('zzz' || lpad(i::text, 5, '0'))::char(16 byte)
FROM generate_series(1, 200) i;

INSERT INTO orachar_big VALUES
    ('k00250   ', 'Key00250   '),
    (E'k00250\t', E'Key00250\t'),
    ('a00001   ', 'Aaa00001   '),
    (E'a00001\t', E'Aaa00001\t'),
    ('z00200   ', 'zzz00200   '),
    (E'z00200\t', E'zzz00200\t');

SET enable_seqscan = on;
SET enable_indexscan = off;
SET enable_indexonlyscan = off;
SET enable_bitmapscan = off;
CREATE TEMP TABLE orachar_big_seq AS
SELECT (SELECT count(*) FROM orachar_big WHERE c <  'a00100'::char(16 char)) AS c_lt_lo,
       (SELECT count(*) FROM orachar_big WHERE c >  'z00100'::char(16 char)) AS c_gt_hi,
       (SELECT count(*) FROM orachar_big WHERE c =  'k00250'::char(16 char)) AS c_eq_sp,
       (SELECT count(*) FROM orachar_big WHERE c >  'k00250'::char(16 char) AND c < 'k00251'::char(16 char)) AS c_tab,
       (SELECT count(*) FROM orachar_big WHERE c <> 'k00250'::char(16 char)) AS c_ne_sp,
       (SELECT count(*) FROM orachar_big WHERE b <  'Aaa00100'::char(16 byte) COLLATE "POSIX") AS b_lt_lo,
       (SELECT count(*) FROM orachar_big WHERE b >  'zzz00100'::char(16 byte) COLLATE "POSIX") AS b_gt_hi,
       (SELECT count(*) FROM orachar_big WHERE b =  'Key00250'::char(16 byte) COLLATE "POSIX") AS b_eq_sp,
       (SELECT count(*) FROM orachar_big WHERE b >  'Key00250'::char(16 byte) COLLATE "POSIX" AND b < 'Key00251'::char(16 byte) COLLATE "POSIX") AS b_tab,
       (SELECT count(*) FROM orachar_big WHERE b <> 'Key00250'::char(16 byte) COLLATE "POSIX") AS b_ne_sp;

SET enable_seqscan = off;
SET enable_indexscan = on;
SET enable_indexonlyscan = on;
SET enable_bitmapscan = off;
SELECT s.c_lt_lo = (SELECT count(*) FROM orachar_big WHERE c <  'a00100'::char(16 char)) AS c_lt_lo_eq,
       s.c_gt_hi = (SELECT count(*) FROM orachar_big WHERE c >  'z00100'::char(16 char)) AS c_gt_hi_eq,
       s.c_eq_sp = (SELECT count(*) FROM orachar_big WHERE c =  'k00250'::char(16 char)) AS c_eq_sp_eq,
       s.c_tab   = (SELECT count(*) FROM orachar_big WHERE c >  'k00250'::char(16 char) AND c < 'k00251'::char(16 char)) AS c_tab_eq,
       s.c_ne_sp = (SELECT count(*) FROM orachar_big WHERE c <> 'k00250'::char(16 char)) AS c_ne_sp_eq,
       s.b_lt_lo = (SELECT count(*) FROM orachar_big WHERE b <  'Aaa00100'::char(16 byte) COLLATE "POSIX") AS b_lt_lo_eq,
       s.b_gt_hi = (SELECT count(*) FROM orachar_big WHERE b >  'zzz00100'::char(16 byte) COLLATE "POSIX") AS b_gt_hi_eq,
       s.b_eq_sp = (SELECT count(*) FROM orachar_big WHERE b =  'Key00250'::char(16 byte) COLLATE "POSIX") AS b_eq_sp_eq,
       s.b_tab   = (SELECT count(*) FROM orachar_big WHERE b >  'Key00250'::char(16 byte) COLLATE "POSIX" AND b < 'Key00251'::char(16 byte) COLLATE "POSIX") AS b_tab_eq,
       s.b_ne_sp = (SELECT count(*) FROM orachar_big WHERE b <> 'Key00250'::char(16 byte) COLLATE "POSIX") AS b_ne_sp_eq
FROM orachar_big_seq s;
DROP TABLE orachar_big_seq;

-- Nondeterministic ICU collation parity: verify Oracle trimmed-byte equality (=)
-- and inequality (<>) match sequential scans on both oracharchar and oracharbyte
-- across multi-page internal nodes, and verify EXCLUDE USING gist allows
-- collation-equal byte-distinct values ('a' vs 'A') while rejecting trailing-space
-- duplicates ('a' vs 'a   '). Runs automatically when ICU is built in.
DO LANGUAGE plpgsql $$
DECLARE
    seq_cnt int;
    idx_cnt int;
    op text;
    probe text;
    col text;
    typ text;
    excl_ok boolean := false;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_collation WHERE collprovider = 'i') THEN
        RETURN;
    END IF;

    CREATE COLLATION orachar_ci_test (provider = icu, locale = 'und-u-ks-level2', deterministic = false);
    CREATE TEMP TABLE orachar_nd (
        c char(10 char) COLLATE orachar_ci_test,
        b char(10 byte) COLLATE orachar_ci_test
    );

    -- Populate enough collation-equal 'a'/'A' rows to span multiple GiST pages
    -- so internal bounding ranges like ['a', 'a'] contain byte-distinct 'A' leaves.
    INSERT INTO orachar_nd
    SELECT CASE WHEN g % 2 = 0 THEN 'a' ELSE 'A' END,
           CASE WHEN g % 2 = 0 THEN 'a' ELSE 'A' END
    FROM generate_series(1, 240) g;

    INSERT INTO orachar_nd VALUES
        ('a   ', 'a   '),
        ('A   ', 'A   '),
        ('b', 'b'),
        ('B', 'B'),
        ('0', '0');

    CREATE INDEX orachar_nd_c_idx ON orachar_nd USING gist (c);
    CREATE INDEX orachar_nd_b_idx ON orachar_nd USING gist (b);

    -- Also insert post-build rows to exercise insertion descent under nondeterministic collation
    INSERT INTO orachar_nd VALUES ('a', 'a'), ('A', 'A'), ('z', 'z'), ('Z', 'Z');

    FOREACH col IN ARRAY ARRAY['c', 'b'] LOOP
        typ := CASE WHEN col = 'c' THEN 'char(10 char)' ELSE 'char(10 byte)' END;
        FOREACH op IN ARRAY ARRAY['<', '<=', '=', '>=', '>', '<>'] LOOP
            FOREACH probe IN ARRAY ARRAY['a', 'A', 'a   ', 'A   ', 'b', 'B'] LOOP
                PERFORM set_config('enable_seqscan', 'on', true);
                PERFORM set_config('enable_indexscan', 'off', true);
                PERFORM set_config('enable_indexonlyscan', 'off', true);
                PERFORM set_config('enable_bitmapscan', 'off', true);
                EXECUTE format(
                    'SELECT count(*) FROM orachar_nd WHERE %I %s %L::%s COLLATE orachar_ci_test',
                    col, op, probe, typ
                ) INTO seq_cnt;

                PERFORM set_config('enable_seqscan', 'off', true);
                PERFORM set_config('enable_indexscan', 'on', true);
                PERFORM set_config('enable_indexonlyscan', 'on', true);
                PERFORM set_config('enable_bitmapscan', 'off', true);
                EXECUTE format(
                    'SELECT count(*) FROM orachar_nd WHERE %I %s %L::%s COLLATE orachar_ci_test',
                    col, op, probe, typ
                ) INTO idx_cnt;

                IF seq_cnt <> idx_cnt THEN
                    RAISE EXCEPTION 'nondeterministic GiST mismatch on % % %: seq=% idx=%',
                        col, op, probe, seq_cnt, idx_cnt;
                END IF;
            END LOOP;
        END LOOP;
    END LOOP;

    -- EXCLUDE USING gist under nondeterministic collation: 'A' must not conflict
    -- with 'a', while 'a   ' must conflict with 'a'.
    CREATE TEMP TABLE orachar_nd_excl (
        k char(6 char) COLLATE orachar_ci_test,
        EXCLUDE USING gist (k WITH =)
    );
    INSERT INTO orachar_nd_excl VALUES ('a');
    INSERT INTO orachar_nd_excl VALUES ('A');
    BEGIN
        INSERT INTO orachar_nd_excl VALUES ('a   ');
    EXCEPTION WHEN exclusion_violation THEN
        excl_ok := true;
    END;
    IF NOT excl_ok THEN
        RAISE EXCEPTION 'expected exclusion_violation for trailing-space duplicate under nondeterministic collation';
    END IF;

    DROP TABLE orachar_nd_excl;
    DROP TABLE orachar_nd;
    DROP COLLATION orachar_ci_test;
END;
$$;
/

RESET enable_seqscan;
RESET enable_indexscan;
RESET enable_indexonlyscan;
RESET enable_bitmapscan;

DROP TABLE orachar_big;
DROP TABLE orachartmp;
