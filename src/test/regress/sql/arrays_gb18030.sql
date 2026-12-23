--
-- Array input and output in a GB18030 database
--
-- The second byte of a two-byte GB18030 character can be an ASCII byte
-- such as '\' (0x5C), '{' (0x7B) or '}' (0x7D).  array_in() and array_out()
-- must treat such a character as a whole.
--

SELECT current_database() AS datname \gset

CREATE DATABASE regression_arrays_gb18030 ENCODING 'GB18030'
  LOCALE_PROVIDER libc LOCALE 'C' TEMPLATE template0;
\c regression_arrays_gb18030
SET client_encoding = 'UTF8';

-- U+4E57 is 0x81 0x5C, U+4E84 is 0x81 0x7B, U+4E87 is 0x81 0x7D
SELECT convert_to(U&'\4E57\4E84\4E87', 'GB18030') AS gb18030_bytes;

CREATE TABLE gb_arr (id int, a text[]);

-- input: unquoted, quoted, and backslash-escaped elements
INSERT INTO gb_arr VALUES
  (1, ('{' || U&'\4E57' || ',x}')::text[]),
  (2, ('{"' || U&'\4E57' || '","x"}')::text[]),
  (3, ('{\' || U&'\4E57' || 'x,y}')::text[]),
  (4, ('{' || U&'\4E84\4E87' || ' , ' || U&'\4E57' || ' }')::text[]),
  (5, ('{{' || U&'\4E57' || '},{"' || U&'\4E57' || '"}}')::text[]),
  (7, ('{"\' || U&'\4E57' || 'x","y"}')::text[]);
SELECT id, a, array_dims(a),
       (SELECT array_agg(convert_to(e, 'GB18030')) FROM unnest(a) e) AS bytes
  FROM gb_arr ORDER BY id;

-- output: only real special characters are escaped or quoted
SELECT ARRAY[U&'\4E57', U&'\4E57\005C', U&'\4E57"', U&'\4E57 x',
             U&'\4E84\4E87', U&'\+01F600']::text AS a;

-- and the output reads back
INSERT INTO gb_arr VALUES
  (6, ARRAY[U&'\4E57', U&'\4E57\005C', U&'\4E57"', U&'\4E57 x',
            U&'\4E84\4E87', U&'\+01F600', NULL, 'NULL', '']);
SELECT id, a::text::text[] = a AS round_trip FROM gb_arr ORDER BY id;

\c :datname
DROP DATABASE regression_arrays_gb18030;
