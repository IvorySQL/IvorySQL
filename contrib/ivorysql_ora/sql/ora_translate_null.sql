--
-- TRANSLATE must return NULL, not a zero-length string, when every
-- character of the source is removed: Oracle treats a character value of
-- length zero as NULL.  The Oracle documentation recommends
-- TRANSLATE(expr, 'x0123456789', 'x') to remove all digits from expr.
--
-- Classic "is the value all digits?" checks
SELECT translate('12345', 'x0123456789', 'x') IS NULL AS all_digits;
SELECT translate('12a45', 'x0123456789', 'x') IS NULL AS not_all_digits;
SELECT nvl(translate('12345', 'x0123456789', 'x'), 'numeric') AS nvl_all_digits;
SELECT decode(translate('12345', 'x0123456789', 'x'), NULL, 'numeric', 'not numeric') AS decode_all_digits;
SELECT length(translate('12345', 'x0123456789', 'x')) IS NULL AS length_is_null;
SELECT translate('abc', 'xabc', 'x') IS NULL AS remove_all;
-- Table data
CREATE TABLE translate_null_t (id int, s varchar2(20), c char(5));
INSERT INTO translate_null_t VALUES (1, '12345', '123'), (2, '12a45', '1a'), (3, NULL, NULL), (4, '0', '0');
SELECT id, translate(s, 'x0123456789', 'x') IS NULL AS s_numeric,
       translate(c, 'x0123456789 ', 'x') IS NULL AS c_numeric
  FROM translate_null_t ORDER BY id;
SELECT count(*) AS numeric_rows
  FROM translate_null_t
 WHERE s IS NOT NULL AND translate(s, 'x0123456789', 'x') IS NULL;
SELECT count(translate(s, 'x0123456789', 'x')) AS nonnumeric_count FROM translate_null_t;
-- An empty result is NULL for constraints too
CREATE TABLE translate_null_nn (v varchar2(10) NOT NULL);
INSERT INTO translate_null_nn SELECT translate('123', 'x0123456789', 'x') FROM dual;
CREATE TABLE translate_null_uq (v varchar2(10) UNIQUE);
INSERT INTO translate_null_uq SELECT translate('123', 'x0123456789', 'x') FROM dual;
INSERT INTO translate_null_uq SELECT translate('456', 'x0123456789', 'x') FROM dual;
SELECT count(*) AS rows_stored, count(v) AS nonnull_values FROM translate_null_uq;
-- Unchanged: ordinary mapping, removal of some characters, NULL arguments
SELECT translate('SQL*Plus User''s Guide', ' */''', '___') AS doc_example;
SELECT translate('12a45', 'x0123456789', 'x') AS keep_letters;
SELECT translate('a-b-c', '-', '_') AS mapped;
SELECT translate('中文abc', '中abc', '甲') AS multibyte;
SELECT translate(NULL, 'a', 'b') IS NULL AS null_source;
SELECT translate('abc', NULL, 'b') IS NULL AS null_from;
SELECT translate('abc', 'abc', '') IS NULL AS empty_to;
-- PostgreSQL mode keeps PostgreSQL's TRANSLATE
SET ivorysql.compatible_mode = pg;
SELECT translate('12345', 'x0123456789', 'x') IS NULL AS pg_mode_is_null,
       length(translate('12345', 'x0123456789', 'x')) AS pg_mode_length;
RESET ivorysql.compatible_mode;
DROP TABLE translate_null_t, translate_null_nn, translate_null_uq;
