--
-- Composite type input and output in a GB18030 database
--
-- The second byte of a two-byte GB18030 character can be '\' (0x5C).
-- record_in() and record_out() must not take it for an escape character.
--

SELECT current_database() AS datname \gset

CREATE DATABASE regression_rowtypes_gb18030 ENCODING 'GB18030'
  LOCALE_PROVIDER libc LOCALE 'C' TEMPLATE template0;
\c regression_rowtypes_gb18030
SET client_encoding = 'UTF8';

-- U+4E57 is 0x81 0x5C
SELECT convert_to(U&'\4E57', 'GB18030') AS gb18030_bytes;

CREATE TYPE gb_pair AS (a text, b text);
CREATE TABLE gb_rec (id int, r gb_pair);

-- input: unquoted, quoted, and backslash-escaped columns
INSERT INTO gb_rec VALUES
  (1, ('(' || U&'\4E57' || ',x)')::gb_pair),
  (2, ('("' || U&'\4E57' || '","x")')::gb_pair),
  (3, ('(\' || U&'\4E57' || 'x,y)')::gb_pair),
  (4, ('(' || U&'\4E57' || ',' || U&'\4E57' || ')')::gb_pair);
SELECT id, r, convert_to((r).a, 'GB18030') AS a_bytes,
       convert_to((r).b, 'GB18030') AS b_bytes
  FROM gb_rec ORDER BY id;

-- output: only real special characters are escaped or quoted
SELECT ROW(U&'\4E57', U&'\4E57\005C')::gb_pair::text AS r1,
       ROW(U&'\4E57"', U&'\4E57 x')::gb_pair::text AS r2,
       ROW(U&'\+01F600', NULL)::gb_pair::text AS r3;

-- and the output reads back
INSERT INTO gb_rec VALUES
  (5, ROW(U&'\4E57', U&'\4E57\005C')),
  (6, ROW(U&'\4E57"', U&'\4E57 x')),
  (7, ROW(U&'\+01F600', NULL)),
  (8, ROW('', U&'\4E57,'));
SELECT id, r::text::gb_pair IS NOT DISTINCT FROM r AS round_trip
  FROM gb_rec ORDER BY id;

\c :datname
DROP DATABASE regression_rowtypes_gb18030;
