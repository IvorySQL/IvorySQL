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

-- Explicit CHAR(n BYTE) casts clip at character boundaries, then byte-pad
SELECT bool_and(encode(sys.oracharbytesend(
                   sys.oracharbyte('中文'::sys.oracharbyte, n + 4, true)), 'hex') = expected)
FROM (VALUES (1, '20'), (2, '2020'), (3, 'e4b8ad'),
             (4, 'e4b8ad20'), (5, 'e4b8ad2020'),
             (6, 'e4b8ade69687'), (7, 'e4b8ade6968720')) AS v(n, expected);
SELECT bool_and(encode(sys.oracharbytesend(
                   sys.oracharbyte('é😀'::sys.oracharbyte, n + 4, true)), 'hex') = expected)
FROM (VALUES (1, '20'), (2, 'c3a9'), (3, 'c3a920'),
             (4, 'c3a92020'), (5, 'c3a9202020'),
             (6, 'c3a9f09f9880')) AS v(n, expected);
SELECT cast('中文' AS char(5 byte)) = cast('中' AS char(5 byte))
       AND lengthb(cast('中文' AS char(5 byte))) = 5;
SELECT sys.oracharbytehash(cast('中文' AS char(5 byte)))
       = sys.oracharbytehash(cast('中' AS char(3 byte)));
SELECT sys.oracharbytecmp(cast('中文' AS char(5 byte)),
                         cast('中' AS char(3 byte))) = 0;
SELECT lengthb(cast(cast('中' AS char(5 byte)) AS char(3 byte))) = 3;
SELECT encode(sys.oracharbytesend(cast('abcdef' AS char(4 byte))), 'hex')
       = '61626364';
SELECT encode(sys.oracharbytesend(cast('abc' AS char(4 byte))), 'hex')
       = '61626320';
-- Assignment and input must still reject overlength strings (including trailing spaces)
SELECT sys.oracharbyte(cast('中' AS char(5 byte)), 7, false);
SELECT sys.oracharbyte('中文'::sys.oracharbyte, 9, false);
SELECT sys.oravarcharbyte('中文'::sys.oravarcharbyte, 9, false);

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
