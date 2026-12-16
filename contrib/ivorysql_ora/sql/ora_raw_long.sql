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
select '\xff'::bytea = sys.hextoraw('FF')::raw(2);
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
SELECT sys.rawtohex(sys.hextoraw('FF'));
SELECT sys.rawtohex('hello'::text);
SELECT sys.rawtohex('hello'::varchar2);
SELECT sys.rawtohex(sys.hextoraw('DEADBEEF'));
SELECT sys.rawtohex(NULL) IS NULL;
SELECT sys.rawtohex('') IS NULL;
SELECT sys.rawtohex('\x'::bytea) IS NULL;

-- Oracle casts between character data and RAW use hexadecimal text.
SELECT sys.rawtohex(CAST('414243' AS RAW(10))) AS basic_from_text;
SELECT sys.rawtohex(CAST('4' AS RAW(10))) AS odd_from_text;
SELECT sys.rawtohex(CAST('abc' AS RAW(10))) AS lowercase_from_text;
SELECT CAST('' AS RAW(10)) IS NULL AS empty_text_is_null;
SELECT CAST(NULL AS RAW(10)) IS NULL AS null_text_is_null;
SELECT CAST('ZZ' AS RAW(10)) AS invalid_hex;
SELECT CAST(' 414243' AS RAW(10)) AS leading_space;
SELECT CAST('41 4243' AS RAW(10)) AS embedded_space;
SELECT CAST('414243' AS RAW(2)) AS raw_too_short;
SELECT CAST(CAST('414243' AS RAW(10)) AS RAW(2)) AS nested_raw_too_short;
WITH t(s) AS (SELECT CAST('414243' AS VARCHAR2(10)) FROM dual)
SELECT sys.rawtohex(CAST(s AS RAW(10))) AS varchar2_to_raw FROM t;
WITH t(s) AS (SELECT CAST('414243' AS CHAR(10)) FROM dual)
SELECT sys.rawtohex(CAST(s AS RAW(10))) AS padded_char_to_raw FROM t;
SELECT CAST(HEXTORAW('414243') AS VARCHAR2(10)) AS raw_to_varchar2;
SELECT CAST(CAST('414243' AS RAW(10)) AS VARCHAR2(10)) AS raw_domain_to_text;
SELECT CAST(HEXTORAW('414243') AS VARCHAR2(6)) AS exact_text_length;
SELECT CAST(HEXTORAW('414243') AS VARCHAR2(2)) AS text_too_short;
SELECT CAST(HEXTORAW('00FF80') AS VARCHAR2(10)) AS binary_to_text;
SELECT CAST(HEXTORAW('') AS VARCHAR2(10)) IS NULL AS empty_raw_is_null;
SELECT CASE WHEN HEXTORAW('414243') = CAST('414243' AS RAW(10))
            THEN 'same' ELSE 'diff' END AS raw_equality;

-- The base typmod of a character domain applies during RAW-to-text conversion.
CREATE DOMAIN raw_text_domain AS sys.oravarcharbyte(2);
SELECT CAST(HEXTORAW('41') AS raw_text_domain) AS domain_fits;
SELECT CAST(HEXTORAW('414243') AS raw_text_domain) AS domain_too_short;
DROP DOMAIN raw_text_domain;

-- A stored RAW-to-text cast must keep its conversion when deparsed and reparsed.
CREATE TABLE raw_cast_view_source(r raw(10));
INSERT INTO raw_cast_view_source VALUES (HEXTORAW('414243'));
CREATE VIEW raw_cast_view AS SELECT CAST(r AS text) AS x FROM raw_cast_view_source;
SELECT x FROM raw_cast_view;
SELECT 'CREATE OR REPLACE VIEW raw_cast_view AS ' ||
       pg_get_viewdef('raw_cast_view'::regclass) \gexec
SELECT x FROM raw_cast_view;
DROP VIEW raw_cast_view;
DROP TABLE raw_cast_view_source;

