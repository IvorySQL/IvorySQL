CREATE TABLE RW_TEXT(a raw(32768));
CREATE TABLE RW_TEXT(II INT, a raw(32767));
INSERT INTO RW_TEXT VALUES(1,'\xFFFF');
INSERT INTO RW_TEXT VALUES(2,'\xFFFFFF');
INSERT INTO RW_TEXT VALUES(3,'\xFF');
INSERT INTO RW_TEXT VALUES(4,'\xFFFF');
INSERT INTO RW_TEXT VALUES(5,'\xFFFF');
INSERT INTO RW_TEXT VALUES(6,'\xFFFE');

-- TO_BLOB accepts binary input and keeps the VARCHAR2 overload.
\pset format unaligned
SELECT TO_BLOB(HEXTORAW('ff')) FROM dual;
SELECT pg_typeof(TO_BLOB(HEXTORAW('00ff80'))) AS result_type,
       pg_catalog.encode(TO_BLOB(HEXTORAW('00ff80'))::bytea, 'hex') AS binary_value;
SELECT pg_catalog.encode(TO_BLOB(a)::bytea, 'hex') AS raw_column FROM RW_TEXT WHERE ii = 1;
SELECT TO_BLOB(NULL::bytea) IS NULL AS null_result,
       pg_catalog.encode(TO_BLOB('ff')::bytea, 'hex') AS literal_value,
       pg_catalog.encode(TO_BLOB('ff'::varchar2)::bytea, 'hex') AS varchar2_value;
\pset format aligned

SELECT * FROM RW_TEXT WHERE a = '\xFFFF';
SELECT * FROM RW_TEXT WHERE a <> '\xFFFF';
SELECT * FROM RW_TEXT WHERE a > '\xFFFF';
SELECT * FROM RW_TEXT WHERE a >= '\xFFFF';
SELECT * FROM RW_TEXT WHERE a < '\xFFFF';
SELECT * FROM RW_TEXT WHERE a <= '\xFFFF';
SELECT *FROM RW_TEXT;
-- Arithmetic operator
SELECT '123'::raw(3) + '123'::raw(3);
SELECT '123'::bytea + '123'::bytea;
SELECT '123'::raw(3) - '123'::raw(3);
SELECT '123'::bytea - '123'::bytea;
SELECT '123'::raw(3) * '123'::raw(3);
SELECT '123'::bytea * '123'::bytea;
SELECT '123'::raw(3) / '123'::raw(3);
SELECT '123'::bytea / '123'::bytea;
select '123'::raw = '123'::bytea;
select '123'::raw(2) = '123'::bytea;
select '\xff'::bytea = '\xff'::raw(2);
select 'ff'::text = 'ff'::long(2);
DELETE FROM RW_TEXT;
CREATE INDEX test_orachar_btree ON RW_TEXT(a);
INSERT INTO RW_TEXT VALUES(3,'\xFF');
INSERT INTO RW_TEXT SELECT generate_series(1,10000), md5( generate_series(1,10000)::text)::bytea;
SELECT * FROM RW_TEXT WHERE a='\xFF';
VACUUM ANALYZE RW_TEXT;
set enable_seqscan = false;
explain (costs off) SELECT * FROM RW_TEXT WHERE a='\xFF';
-- drop table
DROP TABLE RW_TEXT;
CREATE TABLE LONG_TEXT(II INT, INAME LONG);
INSERT INTO LONG_TEXT VALUES(1,'ABCDEFGH');
INSERT INTO LONG_TEXT VALUES(2,'ABCDE');
INSERT INTO LONG_TEXT VALUES(3,repeat('ABCDEFGH',10));
SELECT * FROM LONG_TEXT ORDER BY II DESC;

DROP TABLE LONG_TEXT;

-- rawtohex
SELECT sys.rawtohex('\xDEADBEEF'::bytea);
SELECT sys.rawtohex('\xFF'::raw);
SELECT sys.rawtohex('hello'::text);
SELECT sys.rawtohex('hello'::varchar2);
SELECT sys.rawtohex(sys.hextoraw('DEADBEEF'));
SELECT sys.rawtohex(NULL) IS NULL;
SELECT sys.rawtohex('') IS NULL;
SELECT sys.rawtohex('\x'::bytea) IS NULL;

-- Run on the exact baseline first, then patched, in an Oracle-compatible DB.
-- Expected errors are intentional; retain psql's default ON_ERROR_STOP=off.
-- This candidate preserves bytes/values and errors, not physical header sizes.
CREATE TEMP TABLE raw_coerce_inputs(id integer, b bytea, t text);
INSERT INTO raw_coerce_inputs VALUES
 (1, '\x00ff10'::bytea, 'abc'),
 (2, '\x00'::bytea, 'a'),
 (3, NULL, NULL),
 (4, '\x'::bytea, '中文');
SELECT id,
 sys.orabytea_to_raw_with_typmod(b, 7, false) IS NOT DISTINCT FROM b AS raw_exact_or_fit,
 sys.orabytea_to_raw_with_typmod(b, 14, true) IS NOT DISTINCT FROM b AS raw_fit,
 sys.orabytea_to_raw_with_typmod(b, -1, false) IS NOT DISTINCT FROM b AS raw_no_typmod,
 sys.orachar_to_long_with_typmod(t, 10, false) IS NOT DISTINCT FROM t AS long_exact_or_fit,
 sys.orachar_to_long_with_typmod(t, 24, true) IS NOT DISTINCT FROM t AS long_fit,
 sys.orachar_to_long_with_typmod(t, -1, false) IS NOT DISTINCT FROM t AS long_no_typmod
FROM raw_coerce_inputs ORDER BY id;
SELECT id, CAST(b AS raw(10)) IS NOT DISTINCT FROM b AS raw_cast,
 CAST(t AS long(20)) IS NOT DISTINCT FROM t AS long_cast
FROM raw_coerce_inputs ORDER BY id;
SELECT sys.orabytea_to_raw_with_typmod(b, 6, true) = '\x00ff'::bytea AS raw_truncated,
 sys.orachar_to_long_with_typmod(t, 6, true) = 'ab'::text AS long_truncated,
 CAST(b AS raw(2)) = '\x00ff'::bytea AS raw_cast_truncated,
 CAST(t AS long(2)) = 'ab'::text AS long_cast_truncated
FROM raw_coerce_inputs WHERE id = 1;
SELECT sys.orabytea_to_raw_with_typmod(b, 6, false) FROM raw_coerce_inputs WHERE id = 1;
SELECT sys.orachar_to_long_with_typmod(t, 6, false) FROM raw_coerce_inputs WHERE id = 1;
CREATE TEMP TABLE raw_coerce_assigned(b raw(3), t long(6));
INSERT INTO raw_coerce_assigned SELECT b, t FROM raw_coerce_inputs;
SELECT count(*) AS assigned_rows FROM raw_coerce_assigned;
INSERT INTO raw_coerce_assigned(b) VALUES ('\x00ff1020'::bytea);
INSERT INTO raw_coerce_assigned(t) VALUES ('abcdefg'::text);
-- Separate tables ensure explicit external storage and compressible storage.
CREATE TEMP TABLE raw_coerce_compressed(b bytea, t text);
ALTER TABLE raw_coerce_compressed ALTER COLUMN b SET STORAGE EXTENDED;
ALTER TABLE raw_coerce_compressed ALTER COLUMN t SET STORAGE EXTENDED;
INSERT INTO raw_coerce_compressed VALUES (decode(repeat('00ff', 5000), 'hex'), repeat('abcd', 2500));
CREATE TEMP TABLE raw_coerce_external(b bytea, t text);
ALTER TABLE raw_coerce_external ALTER COLUMN b SET STORAGE EXTERNAL;
ALTER TABLE raw_coerce_external ALTER COLUMN t SET STORAGE EXTERNAL;
INSERT INTO raw_coerce_external VALUES (decode(repeat('00ff', 5000), 'hex'), repeat('abcd', 2500));
SELECT 'compressed' AS storage, pg_column_size(b) < octet_length(b) AS raw_compressed,
 pg_column_size(t) < octet_length(t) AS long_compressed FROM raw_coerce_compressed;
SELECT 'external' AS storage, pg_column_size(b) = octet_length(b) AS raw_uncompressed,
 pg_column_size(t) = octet_length(t) AS long_uncompressed FROM raw_coerce_external;
SELECT 'compressed' AS storage,
 sys.orabytea_to_raw_with_typmod(b, 10004, false) = b AS raw_exact,
 sys.orabytea_to_raw_with_typmod(b, 20004, false) = b AS raw_fit,
 sys.orachar_to_long_with_typmod(t, 10004, false) = t AS long_exact,
 sys.orachar_to_long_with_typmod(t, 20004, false) = t AS long_fit,
 CAST(b AS raw(20000)) = b AS raw_cast,
 CAST(t AS long(20000)) = t AS long_cast,
 sys.orabytea_to_raw_with_typmod(b, 8, true) = '\x00ff00ff'::bytea AS raw_truncated,
 sys.orachar_to_long_with_typmod(t, 8, true) = 'abcd'::text AS long_truncated
FROM raw_coerce_compressed
UNION ALL SELECT 'external',
 sys.orabytea_to_raw_with_typmod(b, 10004, false) = b,
 sys.orabytea_to_raw_with_typmod(b, 20004, false) = b,
 sys.orachar_to_long_with_typmod(t, 10004, false) = t,
 sys.orachar_to_long_with_typmod(t, 20004, false) = t,
 CAST(b AS raw(20000)) = b, CAST(t AS long(20000)) = t,
 sys.orabytea_to_raw_with_typmod(b, 8, true) = '\x00ff00ff'::bytea,
 sys.orachar_to_long_with_typmod(t, 8, true) = 'abcd'::text
FROM raw_coerce_external;
CREATE TEMP TABLE raw_coerce_large_assigned(b raw(20000), t long(20000));
INSERT INTO raw_coerce_large_assigned SELECT * FROM raw_coerce_compressed;
INSERT INTO raw_coerce_large_assigned SELECT * FROM raw_coerce_external;
SELECT count(*), min(octet_length(b)), min(octet_length(t)) FROM raw_coerce_large_assigned;
DROP TABLE raw_coerce_large_assigned, raw_coerce_external, raw_coerce_compressed,
 raw_coerce_assigned, raw_coerce_inputs;
