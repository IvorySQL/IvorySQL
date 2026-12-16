--
-- NUMBER (and other non-integer numeric) arguments for integer parameters
-- of built-in functions.  Oracle has a single numeric type, NUMBER, and
-- converts it implicitly when it is passed to a parameter that takes an
-- integer, such as the argument of CHR, the position/occurrence of
-- REGEXP_SUBSTR or the offset of LAG.
--
CREATE TABLE numint_t (id number, s varchar2(20), pos number(3), occ number,
                       bd binary_double);
INSERT INTO numint_t VALUES (1, 'abcabc', 1, 2, 2);
INSERT INTO numint_t VALUES (2, 'xbxbxb', 2, 3, 1);
INSERT INTO numint_t VALUES (3, 'bbb', 1, 1, 3);

-- CHR
SELECT chr(65::number), chr(66.0), chr(id + 64) FROM numint_t ORDER BY id;

-- REGEXP_SUBSTR / REGEXP_INSTR / REGEXP_REPLACE position, occurrence,
-- return option and subexpression
SELECT id, regexp_substr(s, 'b', pos, occ) FROM numint_t ORDER BY id;
SELECT id, regexp_instr(s, 'b', pos, occ) FROM numint_t ORDER BY id;
SELECT id, regexp_instr(s, 'b', pos, occ, 1::number) FROM numint_t ORDER BY id;
SELECT id, regexp_replace(s, 'b', 'X', pos, occ) FROM numint_t ORDER BY id;
SELECT regexp_substr('abcabc', '(b)(c)', 1, 2.0, 'i', 2::number) FROM dual;
SELECT regexp_substr('abcabc', 'b', bd) FROM numint_t WHERE id = 1;
SELECT regexp_instr(to_char('abcabc'), 'c', 1::number) FROM dual;

-- LAG / LEAD / NTILE / NTH_VALUE
SELECT id, lag(id, occ::number - 1) OVER (ORDER BY id),
       lead(id, 1::number, 0) OVER (ORDER BY id),
       ntile(2::number) OVER (ORDER BY id),
       nth_value(id, 2.0) OVER (ORDER BY id)
FROM numint_t ORDER BY id;

-- WIDTH_BUCKET bucket count
SELECT width_bucket(5, 0, 10, 5::number) FROM dual;
SELECT id, width_bucket(id, 0, 4, occ) FROM numint_t ORDER BY id;

-- PL/iSQL NUMBER variables
DECLARE
  v_pos number := 2;
  v_occ number := 2;
  v_code number := 72;
BEGIN
  raise notice '%', regexp_substr('abcabcabc', 'b', v_pos, v_occ);
  raise notice '%', regexp_instr('abcabcabc', 'b', v_pos, v_occ);
  raise notice '%', chr(v_code) || chr(v_code + 33);
END;
/

-- views keep working; the stored definition spells out the conversion
CREATE VIEW numint_v AS
  SELECT id, regexp_substr(s, 'b', pos, occ) AS m, chr(id + 64) AS c
  FROM numint_t;
SELECT * FROM numint_v ORDER BY id;
SELECT pg_get_viewdef('numint_v'::regclass);

-- a non-integer value is truncated, as Oracle does (ROUND(15.193, 2.7)
-- gives 15.19), not rounded
SELECT chr(65.6::number), chr(66.9), chr(67.5::binary_double) FROM dual;
SELECT regexp_substr('abcdef', '.', 2.6), regexp_instr('abcabc', 'b', 1, 2.9) FROM dual;
SELECT x, lag(x, 1.9) OVER (ORDER BY x)
FROM (SELECT 1 x FROM dual UNION ALL SELECT 2 FROM dual) s ORDER BY x;
SELECT pg_catalog.left('abcdef', 2.9::number), pg_catalog.right('abcdef', 2.9::number),
       pg_catalog.repeat('ab', 2.9::number) FROM dual;
SELECT pg_catalog.left('abcdef', -2.9::number), pg_catalog.right('abcdef', -2.9::number) FROM dual;

-- out of range for the integer parameter
SELECT chr(1e20::number) FROM dual;

-- calls that already resolve keep resolving to the same function
SELECT chr(65), regexp_substr('abcabc', 'b', 1, 2), regexp_instr('abcabc', 'b', 1, 2) FROM dual;
SELECT lpad('a', 3::number, 'x'), substr('abcdef', 2::number, 3::number) FROM dual;

-- still an error: no function takes these arguments at all
SELECT chr(65::number, 66::number) FROM dual;
SELECT regexp_substr('abc', 'b', 'x'::varchar2, 1::number) FROM dual;
-- the conversion is for scalar arguments only, not for array elements (they
-- would be rounded, not truncated)
SELECT pg_catalog.array_fill(1::number, ARRAY[2.9]::pg_catalog.numeric[]) FROM dual;
SELECT pg_catalog.array_fill(1::number, ARRAY[2], ARRAY[1.6]::pg_catalog.numeric[]) FROM dual;

-- only built-in functions get the conversion; user-defined ones keep the
-- usual resolution rules
CREATE FUNCTION numint_f(a integer) RETURN integer IS
BEGIN
  RETURN a + 1;
END;
/
SELECT numint_f(1::number) FROM dual;
DROP FUNCTION numint_f;

-- PostgreSQL mode is unchanged
SET ivorysql.compatible_mode TO pg;
SELECT chr(65::numeric);
RESET ivorysql.compatible_mode;

DROP VIEW numint_v;
DROP TABLE numint_t;
