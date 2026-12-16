--
-- REGEXP_SUBSTR must return NULL, not a zero-length string, when the
-- selected match (or subexpression) is empty: Oracle treats a character
-- value of length zero as NULL.
--
-- Empty items of a delimited list, the usual way to split a list in SQL
SELECT regexp_substr('a,,b', '[^,]*', 1, 2) IS NULL AS empty_item;
SELECT nvl(regexp_substr('a,,b', '[^,]*', 1, 2), 'default') AS nvl_empty_item;
SELECT decode(regexp_substr('a,,b', '[^,]*', 1, 2), NULL, 'null', 'not null') AS decode_empty_item;
SELECT regexp_substr('a,b,', '[^,]*', 1, 4) IS NULL AS trailing_empty_item;
-- A pattern that can only match the empty string
SELECT regexp_substr('abc', 'z*', 1) IS NULL AS star_no_chars;
SELECT regexp_substr('abc', 'z*', 2) IS NULL AS with_position;
SELECT regexp_substr('abc', 'z*', 1, 1, 'i') IS NULL AS with_match_param;
-- An empty subexpression
SELECT regexp_substr('ab', '(a)(x?)', 1, 1, '', 2) IS NULL AS empty_subexpr;
SELECT regexp_substr('ab', '(a)(x?)', 1, 1, '', 1) AS nonempty_subexpr;
-- text overload
SELECT regexp_substr('a,,b'::pg_catalog.text, '[^,]*'::pg_catalog.text, 1, 2) IS NULL AS text_overload;
-- Unchanged: non-empty matches, no match, NULL arguments
SELECT regexp_substr('a,,b', '[^,]*', 1, 1) AS first_item;
SELECT regexp_substr('abc', 'b+') AS one_or_more;
SELECT regexp_substr('abc', 'z') IS NULL AS no_match;
SELECT regexp_substr(NULL, 'a') IS NULL AS null_source;
-- Stored results: IS NULL, COUNT, NOT NULL and UNIQUE behave as for NULL
CREATE TABLE regexp_substr_null_t (id int, item varchar2(10));
INSERT INTO regexp_substr_null_t
  SELECT 1, regexp_substr('a,,b', '[^,]*', 1, 1) FROM dual UNION ALL
  SELECT 2, regexp_substr('a,,b', '[^,]*', 1, 2) FROM dual;
SELECT id, item IS NULL AS item_is_null FROM regexp_substr_null_t ORDER BY id;
SELECT count(*) AS null_items FROM regexp_substr_null_t WHERE item IS NULL;
SELECT count(item) AS counted_items FROM regexp_substr_null_t;
CREATE TABLE regexp_substr_null_nn (item varchar2(10) NOT NULL);
INSERT INTO regexp_substr_null_nn SELECT regexp_substr('abc', 'z*', 1) FROM dual;
CREATE TABLE regexp_substr_null_uq (item varchar2(10) UNIQUE);
INSERT INTO regexp_substr_null_uq SELECT regexp_substr('abc', 'z*', 1) FROM dual;
INSERT INTO regexp_substr_null_uq SELECT regexp_substr('abd', 'y*', 1) FROM dual;
SELECT count(*) AS rows_with_null_item FROM regexp_substr_null_uq;
-- The NULL-safe list split idiom: subexpression 1 of '(.*?)(,|$)'
CREATE TABLE regexp_substr_null_csv (id int, line varchar2(50));
INSERT INTO regexp_substr_null_csv VALUES (1, 'a,,c'), (2, ',b,'), (3, 'x');
SELECT id, n, nvl(regexp_substr(line, '(.*?)(,|$)', 1, n, NULL, 1), '-') AS item
  FROM regexp_substr_null_csv,
       (SELECT 1 n FROM dual UNION ALL SELECT 2 FROM dual UNION ALL SELECT 3 FROM dual) k
 WHERE n <= regexp_count(line, ',') + 1
 ORDER BY id, n;
-- Two-argument form with VARCHAR2 arguments
SELECT line, regexp_substr(line, 'z*') IS NULL AS two_args FROM regexp_substr_null_csv WHERE id = 3;
-- Two-argument form with literal or text arguments
SELECT regexp_substr('abc', 'x*') IS NULL AS two_args_literal;
SELECT length(regexp_substr('abc', 'x*')) IS NULL AS two_args_literal_length;
SELECT regexp_substr('abc'::pg_catalog.text, 'x*'::pg_catalog.text) IS NULL AS two_args_text;
SELECT regexp_substr('a,,b', '[^,]*') AS two_args_first_item;
DROP TABLE regexp_substr_null_t, regexp_substr_null_nn, regexp_substr_null_uq,
  regexp_substr_null_csv;
