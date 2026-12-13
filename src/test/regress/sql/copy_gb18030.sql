--
-- COPY FROM in a GB18030 database
--
-- The second byte of a two-byte GB18030 character can be an ASCII byte,
-- including the backslash (0x5C).  COPY FROM must not take such a byte for
-- an escape character when it splits the input into lines.
--

-- directory paths are passed to us in environment variables
\getenv abs_builddir PG_ABS_BUILDDIR

SELECT current_database() AS datname \gset

CREATE DATABASE regression_copy_gb18030 ENCODING 'GB18030'
  LOCALE_PROVIDER libc LOCALE 'C' TEMPLATE template0;
\c regression_copy_gb18030

-- U+4E57 is 0x81 0x5C in GB18030
SELECT convert_to(U&'\4E57', 'GB18030') AS gb18030_bytes;

-- rows ending in U+4E57 at many offsets from the start of the line, so that
-- the 16-byte blocks of the vectorized line scan split it in every way
CREATE TABLE gb_src (id int, t text);
INSERT INTO gb_src
  SELECT i, repeat('x', i) || U&'\4E57' FROM generate_series(0, 40) i;
INSERT INTO gb_src VALUES (41, U&'\4E57\4E57'), (42, U&'\4E57\005C\4E57');
CREATE TABLE gb_dst (LIKE gb_src);

-- text format, no conversion
\set fname :abs_builddir '/results/copy_gb18030.data'
COPY gb_src TO :'fname' WITH (ENCODING 'GB18030');
COPY gb_dst FROM :'fname' WITH (ENCODING 'GB18030');
SELECT count(*) FROM gb_dst;
(TABLE gb_src EXCEPT TABLE gb_dst) UNION ALL (TABLE gb_dst EXCEPT TABLE gb_src);
TRUNCATE gb_dst;

-- text format, converted from UTF8
COPY gb_src TO :'fname' WITH (ENCODING 'UTF8');
COPY gb_dst FROM :'fname' WITH (ENCODING 'UTF8');
SELECT count(*) FROM gb_dst;
(TABLE gb_src EXCEPT TABLE gb_dst) UNION ALL (TABLE gb_dst EXCEPT TABLE gb_src);
TRUNCATE gb_dst;

-- CSV with a backslash escape character, in and out of quoted fields.
-- Pin the file encoding so the result does not depend on the client
-- encoding selected for the regression run (e.g. LATIN1).
COPY gb_src TO :'fname' WITH (FORMAT csv, ESCAPE '\', FORCE_QUOTE (t), ENCODING 'GB18030');
COPY gb_dst FROM :'fname' WITH (FORMAT csv, ESCAPE '\', ENCODING 'GB18030');
SELECT count(*) FROM gb_dst;
(TABLE gb_src EXCEPT TABLE gb_dst) UNION ALL (TABLE gb_dst EXCEPT TABLE gb_src);
TRUNCATE gb_dst;

COPY gb_src TO :'fname' WITH (FORMAT csv, ESCAPE '\', ENCODING 'GB18030');
COPY gb_dst FROM :'fname' WITH (FORMAT csv, ESCAPE '\', ENCODING 'GB18030');
SELECT count(*) FROM gb_dst;
(TABLE gb_src EXCEPT TABLE gb_dst) UNION ALL (TABLE gb_dst EXCEPT TABLE gb_src);

-- A backslash directly followed by a GB18030 character in text format:
-- the scanner must consume the whole escaped character, not read its trail
-- byte as a new lead byte and skip the newline after it.  The bytes
-- 5c 81 81 0a 78 0a must load two rows (81 81 and 78), not one.
\set fname :abs_builddir '/results/copy_gb18030_backslash.data'
SELECT lo_from_bytea(0, '\x5c81810a780a') AS loid \gset
SELECT lo_export(:'loid', :'fname');
CREATE TABLE gb_bl (t text);
COPY gb_bl FROM :'fname' WITH (ENCODING 'GB18030');
SELECT count(*) FROM gb_bl;
SELECT encode(convert_to(t, 'GB18030'), 'hex') FROM gb_bl ORDER BY 1;

\c :datname
DROP DATABASE regression_copy_gb18030;
