-- 'nls_length_semantics' parameter
SET nls_length_semantics to char;
SET nls_length_semantics to byte;

-- Only values of 'char' and 'byte' is valid
SET nls_length_semantics to other;

-- invalid range
CREATE TABLE TEST_ORACHAR(a char(32768 byte));

CREATE TABLE TEST_ORACHAR(a char(32768 char));

CREATE TABLE TEST_ORACHAR(a varchar2(32768 byte));

CREATE TABLE TEST_ORACHAR(a varchar2(32768 char));

-- valid range
CREATE TABLE TEST_ORACHAR(a char(5 byte), b char(5 char));

CREATE TABLE TEST_ORAVARCHAR(a varchar2(5 char), b varchar2(5 byte));

-- Explicit VARCHAR2(n BYTE) casts retain only complete characters
SELECT cast('中文' AS varchar2(6 byte)) = '中文'
       AND lengthb(cast('中文' AS varchar2(6 byte))) = 6;
SELECT cast('中文' AS varchar2(5 byte)) = '中'
       AND lengthb(cast('中文' AS varchar2(5 byte))) = 3;
SELECT coalesce(lengthb(cast('中文' AS varchar2(2 byte))), 0) = 0;
SELECT cast('abcdef' AS varchar2(4 byte)) = 'abcd';
SELECT cast('abc' AS varchar2(4 byte)) = 'abc';

-- Explicit CHAR(n BYTE) casts retain only complete characters and blank-pad
SELECT cast('中文' AS char(6 byte)) = '中文'
       AND lengthb(cast('中文' AS char(6 byte))) = 6
       AND length(cast('中文' AS char(6 byte))) = 2;
SELECT cast('中文' AS char(5 byte)) = '中'
       AND cast('中文' AS char(5 byte))::text = '中'
       AND lengthb(cast('中文' AS char(5 byte))) = 5
       AND length(cast('中文' AS char(5 byte))) = 3
       AND encode(cast('中文' AS char(5 byte))::bytea, 'hex') = 'e4b8ad2020'
       AND encode(convert_to(cast('中文' AS char(5 byte))::text, 'UTF8'), 'hex') = 'e4b8ad';
SELECT lengthb(cast('中文' AS char(2 byte))) = 2
       AND length(cast('中文' AS char(2 byte))) = 2
       AND encode(cast('中文' AS char(2 byte))::bytea, 'hex') = '2020'
       AND coalesce(lengthb(cast('中文' AS char(2 byte))::text), 0) = 0;
SELECT cast('abcdef' AS char(4 byte)) = 'abcd'
       AND lengthb(cast('abcdef' AS char(4 byte))) = 4;
SELECT cast('abc' AS char(4 byte)) = 'abc'
       AND lengthb(cast('abc' AS char(4 byte))) = 4;
-- Implicit CHAR(n BYTE) overflow still raises an error
INSERT INTO TEST_ORACHAR(a) VALUES ('中文');

-- Explicit LONG(n) casts retain only complete characters
SELECT cast('中文'::text AS sys.long(6)) = '中文'
       AND lengthb(cast('中文'::text AS sys.long(6))) = 6;
SELECT cast('中文'::text AS sys.long(5)) = '中'
       AND lengthb(cast('中文'::text AS sys.long(5))) = 3
       AND length(cast('中文'::text AS sys.long(5))) = 1
       AND encode(convert_to(cast('中文'::text AS sys.long(5))::text, 'UTF8'), 'hex') = 'e4b8ad';
SELECT coalesce(lengthb(cast('中文'::text AS sys.long(2))), 0) = 0;
SELECT cast('abcdef'::text AS sys.long(4)) = 'abcd';
-- Implicit LONG(n) assignment overflow still raises an error
CREATE TEMP TABLE test_oralong_trunc(a sys.long(5));
INSERT INTO test_oralong_trunc VALUES ('中'::text);
SELECT a = '中' AND lengthb(a) = 3 FROM test_oralong_trunc;
INSERT INTO test_oralong_trunc VALUES ('中文'::text);
DROP TABLE test_oralong_trunc;

INSERT INTO TEST_ORACHAR SELECT generate_series(1,10), generate_series(1,10);

INSERT INTO TEST_ORAVARCHAR SELECT generate_series(1,10), generate_series(1,10);


-- Comparison operator
--char
SELECT * FROM TEST_ORACHAR WHERE a = '5';

SELECT * FROM TEST_ORACHAR WHERE a <> '5';

SELECT * FROM TEST_ORACHAR WHERE a > '5';

SELECT * FROM TEST_ORACHAR WHERE a >= '5';

SELECT * FROM TEST_ORACHAR WHERE a < '5';

SELECT * FROM TEST_ORACHAR WHERE a <= '5';


--varchar2
SELECT * FROM TEST_ORAVARCHAR WHERE a = '5';

SELECT * FROM TEST_ORAVARCHAR WHERE a <> '5';

SELECT * FROM TEST_ORAVARCHAR WHERE a > '5';

SELECT * FROM TEST_ORAVARCHAR WHERE a >= '5';

SELECT * FROM TEST_ORAVARCHAR WHERE a < '5';

SELECT * FROM TEST_ORAVARCHAR WHERE a <= '5';


-- Arithmetic operator
-- char/char
SELECT '123'::char(3) + '123'::char(3);

SELECT '123'::char(3) - '123'::char(3);

SELECT '123'::char(3) * '123'::char(3);

SELECT '123'::char(3) / '123'::char(3);


-- char/varchar2
SELECT '123'::char(3) + '123'::varchar2(3);

SELECT '123'::char(3) - '123'::varchar2(3);

SELECT '123'::char(3) * '123'::varchar2(3);

SELECT '123'::char(3) / '123'::varchar2(3);


-- char/unknown
SELECT '123'::char(3) + '123';

SELECT '123'::char(3) - '123';

SELECT '123'::char(3) * '123';

SELECT '123'::char(3) / '123';


-- varchar2/varchar2
SELECT '123'::varchar2(3) + '123'::varchar2(3);

SELECT '123'::varchar2(3) - '123'::varchar2(3);

SELECT '123'::varchar2(3) * '123'::varchar2(3);

SELECT '123'::varchar2(3) / '123'::varchar2(3);


-- varchar2/char
SELECT '123'::varchar2(3) + '123'::char(3);

SELECT '123'::varchar2(3) - '123'::char(3);

SELECT '123'::varchar2(3) * '123'::char(3);

SELECT '123'::varchar2(3) / '123'::char(3);


-- varchar2/unknown
SELECT '123'::varchar2(3) + '123';

SELECT '123'::varchar2(3) - '123';

SELECT '123'::varchar2(3) * '123';

SELECT '123'::varchar2(3) / '123';


-- unknown/unknown	 
SELECT '123' + '123';

SELECT '123' - '123';

SELECT '123' * '123';

SELECT '123' / '123';


-- Spaces are ignored when CHAR compared with CHAR
SELECT * FROM TEST_ORACHAR WHERE a = '5   ';

-- Spaces are not ignored when VARCHAR2 compared with VARCHAR2
SELECT * FROM TEST_ORAVARCHAR WHERE a = '5   ';

-- AGGREGATE
--CHAR
SELECT max(a), min(b) FROM TEST_ORACHAR;

SELECT min(a), max(b) FROM TEST_ORACHAR;

--VARCHAR2
SELECT max(a), min(b) from TEST_ORAVARCHAR;

SELECT min(a), max(b) from TEST_ORAVARCHAR;

-- index 
-- CHAR
DELETE FROM TEST_ORACHAR;

CREATE INDEX test_orachar_btree ON TEST_ORACHAR(a);

CREATE INDEX test_orachar_hash ON TEST_ORACHAR USING HASH (a);

CREATE INDEX test_orachar_brin ON TEST_ORACHAR USING BRIN (a);

INSERT INTO TEST_ORACHAR SELECT generate_series(1,10000), generate_series(1,10000);

SELECT * FROM TEST_ORACHAR WHERE a='111';
VACUUM ANALYZE TEST_ORACHAR;
explain (costs off) SELECT * FROM TEST_ORACHAR WHERE a='111';

--VARCHAR2
--DELETE FROM TEST_ORAVARCHAR;
TRUNCATE TEST_ORAVARCHAR;

CREATE INDEX test_oravarchar_a ON TEST_ORAVARCHAR (a);

CREATE INDEX test_oravarchar_b ON TEST_ORAVARCHAR USING HASH (a);

INSERT INTO TEST_ORAVARCHAR SELECT generate_series(1,10000), generate_series(1,10000);

SELECT * FROM TEST_ORAVARCHAR WHERE a='111';

VACUUM ANALYZE TEST_ORAVARCHAR;
--SET enable_bitmapscan = off;

explain (costs off) SELECT * FROM TEST_ORAVARCHAR WHERE a='111';

-- drop table
DROP TABLE TEST_ORACHAR;
DROP TABLE TEST_ORAVARCHAR;
