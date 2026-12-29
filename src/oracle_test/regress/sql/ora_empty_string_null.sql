--
-- ORA_EMPTY_STRING_NULL
-- Regression test for Oracle's "'' is NULL" semantics.
--
-- Oracle has no empty string: '' and NULL are the same value.  A literal ''
-- therefore becomes NULL, so '' IS NULL is true while LENGTH('') and
-- '' = '' are NULL, a column that receives '' stores NULL, '' never equals
-- anything in a WHERE clause, and a string built-in whose result is empty
-- has to return NULL.  IvorySQL implements this for Oracle compatibility
-- mode with ivorysql.enable_emptystring_to_NULL (on by default, see
-- ivorysql.conf); the test runs the same statements with the switch off to
-- show that plain PostgreSQL behaviour comes back.
--
-- The comments after each statement give the answer a real Oracle instance
-- produces; the expected output below comes from running this script.
--

-- ---------------------------------------------------------------------
-- 1. Constants: '' is NULL, not a zero-length string
-- ---------------------------------------------------------------------

SELECT '' IS NULL AS is_null, '' IS NOT NULL AS is_not_null,
       LENGTH('') AS len;
-- Oracle: t | f | NULL

SELECT '' = '' AS eq_eq, '' = NULL AS eq_null,
       '' IS DISTINCT FROM NULL AS distinct_null;
-- Oracle: NULL | NULL | f

SELECT COALESCE('', 'x') AS coalesce_v, NVL('', 'x') AS nvl_v,
       DECODE('', '', 'empty', 'other') AS decode_v;
-- Oracle: x | x | empty

SELECT 'a' || '' AS concat_v, LENGTH('a' || '') AS concat_len,
       'a' || '' IS NULL AS concat_null;
-- Oracle: a | 1 | f

SELECT TO_CHAR('') IS NULL AS to_char_null,
       CAST('' AS NUMBER) IS NULL AS cast_null;
-- Oracle: t | t

-- ---------------------------------------------------------------------
-- 2. Columns of every character type store '' as NULL
-- ---------------------------------------------------------------------

CREATE TABLE t_es (id INT, v VARCHAR2(10), c CHAR(5), x TEXT);
INSERT INTO t_es VALUES (1, '', '', '');
INSERT INTO t_es VALUES (2, NULL, NULL, NULL);
INSERT INTO t_es VALUES (3, 'abc', 'abc', 'abc');

SELECT id, v IS NULL AS v_null, LENGTH(v) AS v_len,
       c IS NULL AS c_null, LENGTH(c) AS c_len,
       x IS NULL AS x_null, LENGTH(x) AS x_len
  FROM t_es ORDER BY id;
-- Oracle: row 1 is (t,NULL,t,NULL,t,NULL), row 2 is the same, and row 3
--         is (f,3,f,5,f,3): CHAR(5) is blank padded, as in Oracle

SELECT id, COALESCE(v, '<NULL>') AS v_coalesce, NVL(v, '<NULL>') AS v_nvl,
       DECODE(v, 'abc', 'ABC', NULL, 'ISNULL', 'OTHER') AS v_decode
  FROM t_es ORDER BY id;
-- Oracle: rows 1 and 2 give <NULL>, <NULL>, ISNULL; row 3 gives abc, abc, ABC

-- ---------------------------------------------------------------------
-- 3. '' in WHERE, ORDER BY, DISTINCT and GROUP BY
-- ---------------------------------------------------------------------

-- '' is NULL, so "v = ''" can never be true
SELECT id FROM t_es WHERE v = '' ORDER BY id;
-- Oracle: no rows

SELECT id FROM t_es WHERE v IS NULL ORDER BY id;
-- Oracle: 1, 2

SELECT id FROM t_es WHERE v IS NOT NULL ORDER BY id;
-- Oracle: 3

-- NULLs sort last in ascending order, which is the Oracle default
SELECT id FROM t_es ORDER BY v NULLS LAST, id;
-- Oracle: 3, 1, 2

-- DISTINCT and GROUP BY collapse every empty string into one NULL group
SELECT COUNT(DISTINCT v) AS cnt FROM t_es;
-- Oracle: 1

SELECT v, COUNT(*) AS cnt FROM t_es GROUP BY v ORDER BY v NULLS LAST;
-- Oracle: abc/1, then NULL/2

-- ---------------------------------------------------------------------
-- 4. Uniqueness: NULLs never collide, so '' does not break a unique key
-- ---------------------------------------------------------------------

CREATE TABLE t_es_u (v VARCHAR2(10));
CREATE UNIQUE INDEX t_es_u_idx ON t_es_u (v);
INSERT INTO t_es_u VALUES ('');
INSERT INTO t_es_u VALUES ('');
SELECT COUNT(*) AS rows, COUNT(v) AS non_null FROM t_es_u;
-- Oracle: both rows are NULL, so both inserts succeed: 2 | 0

-- A primary key rejects '' because it rejects NULL (ORA-01400)
CREATE TABLE t_es_p (id INT PRIMARY KEY, v VARCHAR2(10));
INSERT INTO t_es_p VALUES (1, 'a');
INSERT INTO t_es_p VALUES ('', 'b');
SELECT COUNT(*) AS rows FROM t_es_p;
-- Oracle: ERROR: null value in column "id" violates not-null constraint,
--         so only the first row remains

-- ---------------------------------------------------------------------
-- 5. The conversion follows ivorysql.enable_emptystring_to_NULL
-- ---------------------------------------------------------------------

SHOW ivorysql.enable_emptystring_to_NULL;

SET ivorysql.enable_emptystring_to_NULL = off;
SHOW ivorysql.enable_emptystring_to_NULL;

SELECT '' IS NULL AS is_null, LENGTH('') AS len, '' = '' AS eq_eq;
-- conversion disabled: f | 0 | t, i.e. plain PostgreSQL

-- With conversion disabled, the empty string is an ordinary non-NULL value
SELECT COALESCE('', 'x') AS coalesce_v, NVL('', 'x') AS nvl_v,
       DECODE('', '', 'empty', 'other') AS decode_v;
SELECT 'a' || '' AS concat_v, LENGTH('a' || '') AS concat_len,
       '' = NULL AS eq_null, '' IS DISTINCT FROM NULL AS distinct_null;
SELECT TO_CHAR('') AS to_char_v, TO_CHAR('') IS NULL AS to_char_null;
SELECT CAST('' AS NUMBER);

-- VARCHAR2, CHAR and TEXT keep the empty string and CHAR is blank-padded
CREATE TABLE t_es_off (id INT, v VARCHAR2(10), c CHAR(5), x TEXT);
INSERT INTO t_es_off VALUES (1, '', '', '');
INSERT INTO t_es_off VALUES (2, 'abc', 'abc', 'abc');
SELECT id, v IS NULL AS v_null, LENGTH(v) AS v_len,
       c IS NULL AS c_null, LENGTH(c) AS c_len,
       x IS NULL AS x_null, LENGTH(x) AS x_len
  FROM t_es_off ORDER BY id;
SELECT id, c = '     ' AS c_eq_spaces, c = '' AS c_eq_empty,
       v = '' AS v_eq_empty
  FROM t_es_off ORDER BY id;
SELECT id FROM t_es_off WHERE v = '' ORDER BY id;
SELECT COUNT(DISTINCT v) AS cnt FROM t_es_off;
SELECT v, COUNT(*) AS cnt FROM t_es_off GROUP BY v ORDER BY v;

-- Constraints treat '' as a normal non-NULL value in this mode
CREATE TABLE t_es_off_pk (v VARCHAR2(10) PRIMARY KEY);
INSERT INTO t_es_off_pk VALUES ('');
INSERT INTO t_es_off_pk VALUES ('');
SELECT COUNT(*) AS rows, COUNT(v) AS non_null FROM t_es_off_pk;

CREATE TABLE t_es_off_u (v VARCHAR2(10));
CREATE UNIQUE INDEX t_es_off_u_idx ON t_es_off_u (v);
INSERT INTO t_es_off_u VALUES ('');
INSERT INTO t_es_off_u VALUES ('');
SELECT COUNT(*) AS rows FROM t_es_off_u;

CREATE TABLE t_es_off_nn (v VARCHAR2(10) NOT NULL);
INSERT INTO t_es_off_nn VALUES ('');
SELECT COUNT(*) AS rows, COUNT(v) AS non_null FROM t_es_off_nn;

-- Character functions still return NULL when the result is empty
SELECT SUBSTR('abc', 1, 0) AS sub0, SUBSTR('abc', 1, 0) IS NULL AS sub0_null,
       SUBSTR('abc', 4) IS NULL AS past_end_null;
SELECT COALESCE(SUBSTR('abc', 1, 0), '<NULL>') AS coalesce_sub;

DROP TABLE t_es_off, t_es_off_pk, t_es_off_u, t_es_off_nn;

SET ivorysql.enable_emptystring_to_NULL = on;
SELECT '' IS NULL AS is_null;
-- conversion enabled again: t

-- ---------------------------------------------------------------------
-- 6. A character function whose result is empty returns NULL
-- ---------------------------------------------------------------------

-- SUBSTR returns NULL when the requested length is zero or the start
-- position is past the end of the string
SELECT SUBSTR('abc', 1, 0) IS NULL AS substr_zero_len,
       SUBSTR('abc', 4) IS NULL AS substr_past_end,
       LENGTH(SUBSTR('abc', 1, 0)) AS len_substr;
-- Oracle: t | t | NULL

-- The VARCHAR2 overload follows the same rule
SELECT sys.substr(CAST('abc' AS VARCHAR2(10)), 1, 0) IS NULL AS vc_substr;
-- Oracle: t

-- Non-empty results are untouched
SELECT SUBSTR('abcdef', 2, 3) AS s, TRIM('  ab  ') AS t,
       sys.ltrim(CAST('  ab  ' AS VARCHAR2(10))) AS l,
       sys.rtrim(CAST('  ab  ' AS VARCHAR2(10))) AS r;
-- Oracle: bcd | ab | ab | ab

-- The empty result behaves like NULL in surrounding expressions
SELECT SUBSTR('abc', 1, 0) || 'x' AS concat_v,
       COALESCE(SUBSTR('abc', 1, 0), '<NULL>') AS coalesce_v,
       DECODE(SUBSTR('abc', 1, 0), NULL, 'ISNULL', 'OTHER') AS decode_v;
-- Oracle: x | <NULL> | ISNULL

-- ---------------------------------------------------------------------
-- cleanup
-- ---------------------------------------------------------------------

DROP TABLE t_es;
DROP TABLE t_es_u;
DROP TABLE t_es_p;
