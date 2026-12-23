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

-- CHAR to VARCHAR2 preserves padding across BYTE and CHAR length semantics.
SELECT length(cast(cast('A' AS char(5 byte)) AS varchar2(10 byte))) = 5 AS byte_to_byte,
       length(cast(cast('A' AS char(5 byte)) AS varchar2(10 char))) = 5 AS byte_to_char,
       length(cast(cast('A' AS char(5 char)) AS varchar2(10 byte))) = 5 AS char_to_byte,
       length(cast(cast('A' AS char(5 char)) AS varchar2(10 char))) = 5 AS char_to_char;
SELECT cast(cast('A' AS char(5 byte)) AS varchar2(10 byte)) || '!' = 'A    !' AS padding_content,
       length(cast(cast(' ' AS char(5 char)) AS varchar2(10 char))) = 5 AS all_blanks,
       cast(cast(NULL AS char(5 byte)) AS varchar2(10 char)) IS NULL AS null_preserved,
       length(cast(cast('abcde' AS char(5 char)) AS varchar2(10 byte))) = 5 AS no_padding;

-- BYTE padding counts bytes, while CHAR padding counts characters.
SELECT length(cast(cast('中' AS char(5 byte)) AS varchar2(10 char))) = 3 AS byte_characters,
       lengthb(cast(cast('中' AS char(5 byte)) AS varchar2(10 byte))) = 5 AS byte_bytes,
       length(cast(cast('中' AS char(5 char)) AS varchar2(10 byte))) = 5 AS char_characters,
       lengthb(cast(cast('中' AS char(5 char)) AS varchar2(10 char))) = 7 AS char_bytes;

CREATE TEMP TABLE char_padding_source (b char(5 byte), c char(5 char));
CREATE TEMP TABLE varchar_padding_target
    (bb varchar2(10 byte), bc varchar2(10 char),
     cb varchar2(10 byte), cc varchar2(10 char));
INSERT INTO char_padding_source VALUES ('A', 'A');
INSERT INTO varchar_padding_target SELECT b, b, c, c FROM char_padding_source;
SELECT length(bb) = 5 AS byte_to_byte, length(bc) = 5 AS byte_to_char,
       length(cb) = 5 AS char_to_byte, length(cc) = 5 AS char_to_char
FROM varchar_padding_target;

-- Assignment must check the padded value against the destination length.
CREATE TEMP TABLE varchar_padding_narrow (b varchar2(4 byte), c varchar2(4 char));
INSERT INTO varchar_padding_narrow (b) SELECT b FROM char_padding_source;
INSERT INTO varchar_padding_narrow (c) SELECT b FROM char_padding_source;
INSERT INTO varchar_padding_narrow (b) SELECT c FROM char_padding_source;
INSERT INTO varchar_padding_narrow (c) SELECT c FROM char_padding_source;
SELECT count(*) = 0 AS rejected_all FROM varchar_padding_narrow;

-- Explicit casts still apply the destination typmod, retaining complete characters.
SELECT length(cast(cast('A' AS char(5 byte)) AS varchar2(3 byte))) = 3 AS byte_typmod,
       length(cast(cast('中' AS char(5 char)) AS varchar2(3 char))) = 3 AS char_typmod,
       lengthb(cast(cast('中' AS char(5 char)) AS varchar2(4 byte))) = 4 AS multibyte_typmod;

-- Existing explicit trimming and PostgreSQL text conversion remain available.
SELECT length(rtrim(cast('A' AS char(5 byte)))) = 1 AS explicit_rtrim,
       length(cast(cast('A' AS char(5 char)) AS pg_catalog.text)) = 1 AS text_conversion;
DROP TABLE varchar_padding_narrow;
DROP TABLE varchar_padding_target;
DROP TABLE char_padding_source;
