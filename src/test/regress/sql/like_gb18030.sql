--
-- LIKE and ILIKE in a GB18030 database
--
-- The second byte of a two-byte GB18030 character can be an ASCII
-- backslash (0x5C) or underscore (0x5F).
--

SELECT current_database() AS datname \gset
CREATE DATABASE regression_like_gb18030 ENCODING 'GB18030'
  LOCALE_PROVIDER libc LOCALE 'C' TEMPLATE template0;
\c regression_like_gb18030
SET client_encoding = 'UTF8';

-- U+4E57 is 0x81 0x5C; U+255B is 0xA8 0x5F
SELECT convert_to(U&'\4E57', 'GB18030') AS backslash_trail,
       convert_to(U&'\255B', 'GB18030') AS underscore_trail;

-- LIKE compares and advances one character at a time
SELECT U&'\4E57' LIKE U&'\4E57' AS backslash_literal,
       U&'\255B' LIKE U&'\255B' AS underscore_literal,
       (U&'\4E57' || 'abc') LIKE (U&'\4E57' || '%') AS backslash_prefix,
       (U&'\255B' || 'abc') LIKE (U&'\255B' || '%') AS underscore_prefix,
       U&'\4E57' LIKE '_' AS backslash_wildcard,
       U&'\255B' LIKE '_' AS underscore_wildcard;

-- escaped literal characters
SELECT U&'\4E57' LIKE U&'\005C\4E57' AS escaped_backslash,
       U&'\255B' LIKE U&'\005C\255B' AS escaped_underscore;

-- characters with the same first byte must still compare whole
SELECT U&'\4E5A' LIKE U&'\4E57' AS different_literal,
       U&'\4E5A' LIKE U&'\005C\4E57' AS different_escaped;

-- ILIKE in the C locale must not split multibyte characters
SELECT U&'\4E57' ILIKE U&'\4E57' AS literal_ic,
       U&'\4E57' ILIKE '_' AS wildcard_ic,
       U&'\4E57X' ILIKE (U&'\4E57' || 'x') AS ascii_fold_ic,
       U&'\4E57' ILIKE (U&'\4E57' || '%') AS prefix_ic;

-- index prefix extraction must keep the full character
CREATE TABLE gb_like_t (a text);
INSERT INTO gb_like_t VALUES (U&'\4E57' || 'x'), (U&'\255B' || 'y'), ('x');
CREATE INDEX gb_like_t_a_idx ON gb_like_t (a);
SET enable_seqscan = off;
SELECT a FROM gb_like_t WHERE a LIKE (U&'\4E57' || '%');
SELECT a FROM gb_like_t WHERE a LIKE (U&'\255B' || '%');

\c :datname
DROP DATABASE regression_like_gb18030;
