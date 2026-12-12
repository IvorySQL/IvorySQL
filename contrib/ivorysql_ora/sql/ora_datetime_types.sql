--
-- DATE, TIMESTAMP and TIMESTAMP WITH TIME ZONE: cross-type comparison,
-- casts, index and hash support, binary I/O and typmods.
-- (TIMESTAMP WITH LOCAL TIME ZONE is covered in ora_datetime.)
--
SET TIME ZONE 'Asia/Shanghai';
CREATE TABLE TEST_DT (id int, d DATE, t TIMESTAMP, t3 TIMESTAMP(3), z TIMESTAMP WITH TIME ZONE, z2 TIMESTAMP(2) WITH TIME ZONE);
SELECT attname, format_type(atttypid, atttypmod) FROM pg_attribute WHERE attrelid='TEST_DT'::regclass AND attnum>1 ORDER BY attnum;
INSERT INTO TEST_DT VALUES
 (1, DATE '2024-03-10', TIMESTAMP '2024-03-10 00:00:00', TIMESTAMP '2024-03-10 00:00:00.1234', TIMESTAMP '2024-03-10 00:00:00 +08:00', TIMESTAMP '2024-03-10 00:00:00.555 +08:00'),
 (2, TO_DATE('2024-03-10 12:30:45','YYYY-MM-DD HH24:MI:SS'), TIMESTAMP '2024-03-10 12:30:45.5', TIMESTAMP '2024-03-10 12:30:45.9999', TIMESTAMP '2024-03-10 12:30:45 +00:00', TIMESTAMP '2024-03-10 12:30:45 -05:00'),
 (3, NULL, NULL, NULL, NULL, NULL);
SELECT * FROM TEST_DT ORDER BY id;
--
-- Cross-type comparison operators
--
-- DATE vs TIMESTAMP
SELECT id, d = t eq, d < t lt, d <= t le, d > t gt, d >= t ge, d <> t ne FROM TEST_DT ORDER BY id;
SELECT id, t = d eq, t < d lt, t <= d le, t > d gt, t >= d ge, t <> d ne FROM TEST_DT ORDER BY id;
-- DATE vs TSTZ
SELECT id, d = z eq, d < z lt, d <= z le, d > z gt, d >= z ge, d <> z ne FROM TEST_DT ORDER BY id;
SELECT id, z = d eq, z < d lt, z <= d le, z > d gt, z >= d ge, z <> d ne FROM TEST_DT ORDER BY id;
-- TIMESTAMP vs TSTZ
SELECT id, t = z eq, t < z lt, t <= z le, t > z gt, t >= z ge, t <> z ne FROM TEST_DT ORDER BY id;
SELECT id, z = t eq, z < t lt, z <= t le, z > t gt, z >= t ge, z <> t ne FROM TEST_DT ORDER BY id;
SELECT id, z = z2, z < z2, t3 = t, t3 > t FROM TEST_DT ORDER BY id;
--
-- Casts between DATE, TIMESTAMP and TIMESTAMP WITH TIME ZONE under two session time zones
--
SELECT id, CAST(d AS TIMESTAMP WITH TIME ZONE) dz, CAST(z AS DATE) zd, CAST(d AS TIMESTAMP(0)) dt, CAST(t AS DATE) td, CAST(z AS TIMESTAMP) zt, CAST(t3 AS TIMESTAMP(1) WITH TIME ZONE) tz FROM TEST_DT ORDER BY id;
SET TIME ZONE 'America/New_York';
SELECT id, CAST(d AS TIMESTAMP WITH TIME ZONE) dz, CAST(z AS DATE) zd, d = z eq, d < z lt FROM TEST_DT ORDER BY id;
SET TIME ZONE 'Asia/Shanghai';
--
-- Cross-type btree index scans
--
CREATE INDEX TEST_DT_D ON TEST_DT (d);
CREATE INDEX TEST_DT_Z ON TEST_DT (z);
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT id FROM TEST_DT WHERE d >= TIMESTAMP '2024-03-10 00:00:00' AND d < TIMESTAMP '2024-03-10 12:30:46';
SELECT id FROM TEST_DT WHERE d >= TIMESTAMP '2024-03-10 00:00:00' AND d < TIMESTAMP '2024-03-10 12:30:46' ORDER BY id;
EXPLAIN (COSTS OFF) SELECT id FROM TEST_DT WHERE z = DATE '2024-03-10';
SELECT id FROM TEST_DT WHERE z = DATE '2024-03-10' ORDER BY id;
SELECT id FROM TEST_DT WHERE z > TIMESTAMP '2024-03-10 12:00:00' ORDER BY id;
RESET enable_seqscan;
--
-- Hashing: hash aggregation, hash join, hash partitioning on DATE and TIMESTAMP
--
SET enable_sort = off;
SET enable_mergejoin = off;
SET enable_nestloop = off;
SELECT count(DISTINCT d), count(DISTINCT t), count(DISTINCT z) FROM TEST_DT;
EXPLAIN (COSTS OFF) SELECT a.id, b.id FROM TEST_DT a JOIN TEST_DT b ON a.z = b.z;
SELECT a.id, b.id FROM TEST_DT a JOIN TEST_DT b ON a.z = b.z ORDER BY 1,2;
SELECT a.id, b.id FROM TEST_DT a JOIN TEST_DT b ON a.d = b.d ORDER BY 1,2;
RESET enable_sort;
RESET enable_mergejoin;
RESET enable_nestloop;
CREATE TABLE TEST_DT_HASH (d DATE, t TIMESTAMP, z TIMESTAMP WITH TIME ZONE) PARTITION BY HASH (d, t);
CREATE TABLE TEST_DT_HASH_0 PARTITION OF TEST_DT_HASH FOR VALUES WITH (MODULUS 2, REMAINDER 0);
CREATE TABLE TEST_DT_HASH_1 PARTITION OF TEST_DT_HASH FOR VALUES WITH (MODULUS 2, REMAINDER 1);
INSERT INTO TEST_DT_HASH SELECT DATE '2024-01-01' + i, TIMESTAMP '2024-01-01 00:00:00' + i, TIMESTAMP '2024-01-01 00:00:00 +00:00' + i FROM generate_series(1,20) i;
SELECT (SELECT count(*) FROM TEST_DT_HASH_0) + (SELECT count(*) FROM TEST_DT_HASH_1) AS total,
	(SELECT count(*) FROM TEST_DT_HASH_0) > 0 AND (SELECT count(*) FROM TEST_DT_HASH_1) > 0 AS both_used
	FROM dual;
SELECT count(*) FROM TEST_DT_HASH WHERE d = DATE '2024-01-08' AND t = TIMESTAMP '2024-01-08 00:00:00' AND z = TIMESTAMP '2024-01-08 08:00:00 +08:00';
--
-- Binary COPY round trip into columns with a smaller precision
--
\getenv abs_builddir PG_ABS_BUILDDIR
\set dt_bin_file :abs_builddir '/results/ora_datetime_types.data'
COPY TEST_DT TO :'dt_bin_file' WITH (FORMAT binary);
CREATE TABLE TEST_DT2 (id int, d DATE, t TIMESTAMP(1), t3 TIMESTAMP(3), z TIMESTAMP(1) WITH TIME ZONE, z2 TIMESTAMP(0) WITH TIME ZONE);
COPY TEST_DT2 FROM :'dt_bin_file' WITH (FORMAT binary);
SELECT * FROM TEST_DT2 ORDER BY id;
--
-- typmod output and precision limits
--
SELECT sys.oratimestamptztypmodout(3), sys.oratimestamptztypmodout(-1), sys.oratimestamptypmodout(4);
SELECT CAST(TIMESTAMP '2024-03-10 12:30:45.987654 +08:00' AS TIMESTAMP(9) WITH TIME ZONE) FROM dual;
CREATE TABLE TEST_DT_BAD (z TIMESTAMP(10) WITH TIME ZONE);
SELECT GREATEST(DATE '2024-03-10', DATE '2024-03-11'), LEAST(TIMESTAMP '2024-03-10 00:00:00 +08:00', TIMESTAMP '2024-03-10 00:00:00 +00:00') FROM dual;
DROP TABLE TEST_DT;
DROP TABLE TEST_DT2;
DROP TABLE TEST_DT_HASH;
RESET TIME ZONE;
