--
-- hstore input and output in a GB18030 database
--
-- The second byte of a two-byte GB18030 character can be an ASCII byte
-- such as '\' (0x5C).  hstore's parser and output routine must treat such
-- a character as a whole, not read its trail byte as an escape character.
--

SELECT current_database() AS datname \gset

CREATE DATABASE regression_hstore_gb18030 ENCODING 'GB18030'
  LOCALE_PROVIDER libc LOCALE 'C' TEMPLATE template0;
\c regression_hstore_gb18030
SET client_encoding = 'UTF8';
CREATE EXTENSION hstore;

-- U+4E57 is 0x81 0x5C in GB18030
SELECT convert_to(U&'\4E57', 'GB18030') AS gb18030_bytes;

-- input: the trail byte 0x5C must not be taken for an escape character,
-- in unquoted, quoted and "=>"-adjacent positions, and after a backslash
SELECT ('a=>' || U&'\4E57' || ', b=>x')::hstore AS h;
SELECT ('"' || U&'\4E57' || '"=>"' || U&'\4E57' || 'x"')::hstore AS h;
SELECT ('a=>\' || U&'\4E57' || 'x')::hstore AS h;

-- output: only genuine backslashes and quotes are escaped
SELECT hstore('k', U&'\4E57')::text AS t,
       encode(convert_to(hstore('k', U&'\4E57')::text, 'GB18030'), 'hex') AS bytes;
SELECT hstore(U&'\4E57', U&'\4E57\005C')::text AS t;

-- and the output reads back
SELECT h::text::hstore = h FROM (
  SELECT hstore(ARRAY[U&'\4E57', U&'\4E57\005C', 'k'],
                ARRAY[U&'\4E57\005C', U&'\4E57', U&'\4E57']) AS h
) s;

\c :datname
DROP DATABASE regression_hstore_gb18030;
