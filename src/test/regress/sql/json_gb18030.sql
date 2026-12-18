--
-- json and jsonb in a GB18030 database
--
-- The second byte of a two-byte GB18030 character can be '\' (0x5C).
-- The JSON lexer must not take it for an escape character, and JSON output
-- must not escape it.
--

SELECT current_database() AS datname \gset

CREATE DATABASE regression_json_gb18030 ENCODING 'GB18030'
  LOCALE_PROVIDER libc LOCALE 'C' TEMPLATE template0;
\c regression_json_gb18030
SET client_encoding = 'UTF8';

-- U+4E57 is 0x81 0x5C; U+20000 is a four-byte character
SELECT convert_to(U&'\4E57', 'GB18030') AS gb18030_bytes;

-- input
SELECT ('"' || U&'\4E57' || '"')::json AS j, ('"' || U&'\4E57' || '"')::jsonb AS jb;
SELECT ('{"' || U&'\4E57' || '": "' || U&'\4E57' || 'x"}')::jsonb ->> U&'\4E57' AS val;
SELECT ('["' || U&'\4E57' || '\"' || U&'\4E57' || '\\"]')::jsonb ->> 0 AS escaped;
SELECT convert_to(('"' || U&'\4E57' || '"')::jsonb #>> '{}', 'GB18030') AS bytes;

-- long strings go through the multi-byte-at-a-time paths; vary the offset
SELECT n, (('"' || repeat('a', n) || repeat(U&'\4E57', 20) || '"')::jsonb #>> '{}')
          = repeat('a', n) || repeat(U&'\4E57', 20) AS ok
  FROM generate_series(0, 16) AS n
  WHERE (('"' || repeat('a', n) || repeat(U&'\4E57', 20) || '"')::jsonb #>> '{}')
        IS DISTINCT FROM repeat('a', n) || repeat(U&'\4E57', 20);

-- output: the second byte is not escaped, a real '\' and '"' still are
SELECT to_json(U&'\4E57'::text) AS j, to_jsonb(U&'\4E57'::text) AS jb;
SELECT json_build_object('k', U&'\4E57' || '\"' || U&'\+020000') AS obj;
SELECT array_to_json(ARRAY[U&'\4E57', 'a\b']) AS arr;
SELECT length(to_jsonb(repeat(U&'\4E57', 40))::text) AS long_len;

-- round trip
SELECT s, to_jsonb(s)::text::jsonb #>> '{}' IS NOT DISTINCT FROM s AS jsonb_ok,
       to_json(s)::text::json #>> '{}' IS NOT DISTINCT FROM s AS json_ok
  FROM (VALUES (U&'\4E57'), (U&'\4E57' || '\'), ('"' || U&'\4E57' || '"'),
               (repeat(U&'\4E57', 30)), (U&'\+020000' || U&'\4E57'), (''))
       AS t(s);

-- jsonpath is written with the same helper but read back by a byte scanner,
-- so a character whose second byte is '\' must still survive a round trip
SELECT ('$."\u4e57"'::jsonpath)::text::jsonpath AS key_rt;
SELECT ('$ ? (@ == "\u4e57")'::jsonpath)::text::jsonpath AS str_rt;
SELECT jsonb_path_query('{"\u4e57": 1}'::jsonb, ('$."\u4e57"'::jsonpath)::text::jsonpath) AS found;

\c :datname
DROP DATABASE regression_json_gb18030;
