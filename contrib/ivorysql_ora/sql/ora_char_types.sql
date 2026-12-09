--
-- CHAR(n CHAR/BYTE) and VARCHAR2(n CHAR/BYTE): comparison semantics,
-- pattern operator classes, hashing and binary I/O.
--
-- Oracle uses blank-padded comparison when both sides are CHAR (or text
-- literals) and nonpadded comparison when one side is VARCHAR2.
--
CREATE TABLE TEST_CHR (id int, c CHAR(6 CHAR), cb CHAR(6 BYTE),
	v VARCHAR2(10 CHAR), vb VARCHAR2(10 BYTE));
SELECT attname, format_type(atttypid, atttypmod)
	FROM pg_attribute WHERE attrelid = 'TEST_CHR'::regclass AND attnum > 1 ORDER BY attnum;
INSERT INTO TEST_CHR VALUES
	(1, 'abc', 'abc', 'abc', 'abc'),
	(2, 'abd', 'abd', 'abd', 'abd'),
	(3, 'ab', 'ab', 'ab', 'ab'),
	(4, 'b', 'b', 'b', 'b'),
	(5, 'abc  ', 'abc  ', 'abc  ', 'abc  '),
	(6, NULL, NULL, NULL, NULL);

--
-- Blank-padded (CHAR) versus nonpadded (VARCHAR2) comparison
--
SELECT id, c = 'abc' c_eq, cb = 'abc' cb_eq, v = 'abc' v_eq, vb = 'abc' vb_eq,
	c = CAST('abc ' AS CHAR(4 CHAR)) c_char_eq,
	v = CAST('abc ' AS VARCHAR2(4 CHAR)) v_vc_eq
	FROM TEST_CHR ORDER BY id;
SELECT id FROM TEST_CHR WHERE c < 'abc' ORDER BY id;
SELECT id FROM TEST_CHR WHERE c <= 'abc' ORDER BY id;
SELECT id FROM TEST_CHR WHERE c > 'abc' ORDER BY id;
SELECT id FROM TEST_CHR WHERE c >= 'abc' ORDER BY id;
SELECT id FROM TEST_CHR WHERE c <> 'abc' ORDER BY id;
SELECT id FROM TEST_CHR WHERE v < 'abc' ORDER BY id;
SELECT id FROM TEST_CHR WHERE v <= 'abc' ORDER BY id;
SELECT id FROM TEST_CHR WHERE v > 'abc' ORDER BY id;
SELECT id FROM TEST_CHR WHERE v >= 'abc' ORDER BY id;
SELECT id FROM TEST_CHR WHERE v <> 'abc' ORDER BY id;
SELECT a.id, b.id FROM TEST_CHR a, TEST_CHR b WHERE a.c < b.c ORDER BY 1, 2;
SELECT a.id, b.id FROM TEST_CHR a, TEST_CHR b WHERE a.v >= b.v AND a.id <> b.id ORDER BY 1, 2;
SELECT max(c), min(c), max(cb), min(cb), max(v), min(v), max(vb), min(vb) FROM TEST_CHR;

--
-- Pattern (byte-wise) comparison operators and operator classes
--
SELECT id, c ~<~ 'abc' lt, c ~<=~ 'abc' le, c ~>=~ 'abc' ge, c ~>~ 'abc' gt FROM TEST_CHR ORDER BY id;
SELECT id, cb ~<~ 'abc' lt, cb ~<=~ 'abc' le, cb ~>=~ 'abc' ge, cb ~>~ 'abc' gt FROM TEST_CHR ORDER BY id;
SELECT id, v ~<~ 'abc' lt, v ~<=~ 'abc' le, v ~>=~ 'abc' ge, v ~>~ 'abc' gt FROM TEST_CHR ORDER BY id;
SELECT id, vb ~<~ 'abc' lt, vb ~<=~ 'abc' le, vb ~>=~ 'abc' ge, vb ~>~ 'abc' gt FROM TEST_CHR ORDER BY id;
CREATE INDEX TEST_CHR_C_PAT ON TEST_CHR (c sys.oracharchar_pattern_ops);
CREATE INDEX TEST_CHR_CB_PAT ON TEST_CHR (cb sys.oracharbyte_pattern_ops);
CREATE INDEX TEST_CHR_V_PAT ON TEST_CHR (v sys.oravarcharchar_pattern_ops);
CREATE INDEX TEST_CHR_VB_PAT ON TEST_CHR (vb sys.oravarcharbyte_pattern_ops);
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT id FROM TEST_CHR WHERE c ~>=~ 'ab' AND c ~<~ 'ac';
SELECT id FROM TEST_CHR WHERE c ~>=~ 'ab' AND c ~<~ 'ac' ORDER BY id;
SELECT id FROM TEST_CHR WHERE cb ~>~ 'ab' AND cb ~<=~ 'abd' ORDER BY id;
EXPLAIN (COSTS OFF) SELECT id FROM TEST_CHR WHERE v ~>=~ 'ab' AND v ~<~ 'ac';
SELECT id FROM TEST_CHR WHERE v ~>=~ 'ab' AND v ~<~ 'ac' ORDER BY id;
SELECT id FROM TEST_CHR WHERE vb ~>~ 'ab' AND vb ~<=~ 'abd' ORDER BY id;
EXPLAIN (COSTS OFF) SELECT c FROM TEST_CHR WHERE c IS NOT NULL ORDER BY c USING ~<~;
SELECT id FROM TEST_CHR WHERE c IS NOT NULL ORDER BY c USING ~<~, id;
SELECT id FROM TEST_CHR WHERE v IS NOT NULL ORDER BY v USING ~>~;
RESET enable_seqscan;
-- sorting by the pattern operators without an index
SELECT id FROM TEST_CHR ORDER BY cb USING ~>~ NULLS LAST, id;
SELECT id FROM TEST_CHR ORDER BY vb USING ~<~ NULLS FIRST;

--
-- Hashing: hash index, hash join, hash aggregation, hash partitioning
--
CREATE INDEX TEST_CHR_C_HASH ON TEST_CHR USING hash (c);
CREATE INDEX TEST_CHR_V_HASH ON TEST_CHR USING hash (v);
SET enable_seqscan = off;
SET enable_bitmapscan = off;
EXPLAIN (COSTS OFF) SELECT id FROM TEST_CHR WHERE c = 'abc';
SELECT id FROM TEST_CHR WHERE c = 'abc' ORDER BY id;
EXPLAIN (COSTS OFF) SELECT id FROM TEST_CHR WHERE v = 'abc';
SELECT id FROM TEST_CHR WHERE v = 'abc' ORDER BY id;
RESET enable_seqscan;
RESET enable_bitmapscan;
SET enable_mergejoin = off;
SET enable_nestloop = off;
EXPLAIN (COSTS OFF) SELECT a.id, b.id FROM TEST_CHR a JOIN TEST_CHR b ON a.c = b.c;
SELECT a.id, b.id FROM TEST_CHR a JOIN TEST_CHR b ON a.c = b.c ORDER BY 1, 2;
SELECT a.id, b.id FROM TEST_CHR a JOIN TEST_CHR b ON a.v = b.v ORDER BY 1, 2;
RESET enable_mergejoin;
RESET enable_nestloop;
SET enable_sort = off;
SELECT count(*), count(DISTINCT c), count(DISTINCT v) FROM TEST_CHR;
SELECT c, count(*) FROM TEST_CHR GROUP BY c ORDER BY 1;
SELECT v, count(*) FROM TEST_CHR GROUP BY v ORDER BY 1;
RESET enable_sort;
CREATE TABLE TEST_CHR_HASH (c CHAR(6 CHAR), v VARCHAR2(10 CHAR)) PARTITION BY HASH (c, v);
CREATE TABLE TEST_CHR_HASH_0 PARTITION OF TEST_CHR_HASH FOR VALUES WITH (MODULUS 2, REMAINDER 0);
CREATE TABLE TEST_CHR_HASH_1 PARTITION OF TEST_CHR_HASH FOR VALUES WITH (MODULUS 2, REMAINDER 1);
INSERT INTO TEST_CHR_HASH SELECT 'k' || i, 'v' || i FROM generate_series(1, 20) i;
SELECT (SELECT count(*) FROM TEST_CHR_HASH_0) + (SELECT count(*) FROM TEST_CHR_HASH_1) AS total,
	(SELECT count(*) FROM TEST_CHR_HASH_0) > 0 AND (SELECT count(*) FROM TEST_CHR_HASH_1) > 0 AS both_used
	FROM dual;
-- trailing blanks do not change the partition of a CHAR key
SELECT count(*) FROM TEST_CHR_HASH WHERE c = 'k7' AND v = 'v7';
SELECT count(*) FROM TEST_CHR_HASH WHERE c = CAST('k7    ' AS CHAR(6 CHAR)) AND v = 'v7';

--
-- Casts to and from other character types
--
SELECT CAST(CAST('pg_class' AS VARCHAR2(20 CHAR)) AS regclass) FROM dual;
SELECT CAST(CAST('abc' AS CHAR(5 CHAR)) AS VARCHAR2(5 CHAR)) = 'abc' FROM dual;

--
-- Binary COPY round trip
--
\getenv abs_builddir PG_ABS_BUILDDIR
\set chr_bin_file :abs_builddir '/results/ora_char_types.data'
COPY TEST_CHR TO :'chr_bin_file' WITH (FORMAT binary);
CREATE TABLE TEST_CHR2 (LIKE TEST_CHR);
COPY TEST_CHR2 FROM :'chr_bin_file' WITH (FORMAT binary);
SELECT * FROM TEST_CHR2 ORDER BY id;
SELECT count(*) FROM TEST_CHR a JOIN TEST_CHR2 b
	ON a.id = b.id AND a.c = b.c AND a.cb = b.cb AND a.v = b.v AND a.vb = b.vb;

DROP TABLE TEST_CHR;
DROP TABLE TEST_CHR2;
DROP TABLE TEST_CHR_HASH;
