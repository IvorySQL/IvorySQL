-- Test UTL_RAW package

-- Basic CAST_TO_RAW: verify bytes are preserved
SELECT UTL_RAW.CAST_TO_RAW('hello');
SELECT UTL_RAW.CAST_TO_RAW('ABC');

-- NULL input returns NULL
SELECT UTL_RAW.CAST_TO_RAW(NULL) IS NULL;

-- Empty string
SELECT UTL_RAW.CAST_TO_RAW('');

-- Multi-byte characters (Chinese)
SELECT UTL_RAW.CAST_TO_RAW('你好');

-- Mixed Chinese and ASCII characters
SELECT UTL_RAW.CAST_TO_RAW('你好ABC世界');

-- Package constants
SELECT UTL_RAW.big_endian;

-- Special characters
SELECT UTL_RAW.CAST_TO_RAW('a b c');
SELECT UTL_RAW.CAST_TO_RAW('\n');

-- CAST_TO_RAW preserves bytes in a non-UTF8 database
\set original_db :DBNAME
CREATE DATABASE utl_raw_latin1
    TEMPLATE template0 ENCODING 'LATIN1' LC_COLLATE 'C' LC_CTYPE 'C';
\c utl_raw_latin1
SELECT pg_catalog.encode(
    UTL_RAW.CAST_TO_RAW(pg_catalog.convert_from(pg_catalog.decode('e9', 'hex'), 'LATIN1')),
    'hex');
\c :original_db
DROP DATABASE utl_raw_latin1;

-- LENGTH(RAW) uses the hexadecimal VARCHAR2 representation (two characters
-- per RAW byte), while NULL and empty RAW return NULL.
SELECT LENGTH(UTL_RAW.CAST_TO_RAW('abc')) AS ascii_len,
       LENGTH(UTL_RAW.CAST_TO_RAW('中文测试')) AS utf8_len,
       LENGTH(HEXTORAW('616263')::sys.raw) AS hex_len,
       LENGTH(HEXTORAW('00')::sys.raw) AS zero_byte_len,
       sys.length(HEXTORAW('616263')::sys.raw) AS qualified_len
FROM dual;
SELECT LENGTH(CAST('abc' AS sys.raw)) AS cast_len,
       LENGTH(CAST(NULL AS RAW(10))) IS NULL AS null_len,
       LENGTH(CAST(pg_catalog.decode('', 'hex') AS sys.raw)) IS NULL AS empty_len
FROM dual;
-- Ordinary BYTEA values keep the PostgreSQL byte length.
SELECT LENGTH('abc'::pg_catalog.bytea) AS bytea_len,
       sys.length(HEXTORAW('616263')) AS bytea_qualified_len;
