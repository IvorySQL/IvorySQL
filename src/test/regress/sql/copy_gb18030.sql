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

-- CSV with a backslash escape character, in and out of quoted fields
COPY gb_src TO :'fname' WITH (FORMAT csv, ESCAPE '\', FORCE_QUOTE (t));
COPY gb_dst FROM :'fname' WITH (FORMAT csv, ESCAPE '\');
SELECT count(*) FROM gb_dst;
(TABLE gb_src EXCEPT TABLE gb_dst) UNION ALL (TABLE gb_dst EXCEPT TABLE gb_src);
TRUNCATE gb_dst;

COPY gb_src TO :'fname' WITH (FORMAT csv, ESCAPE '\');
COPY gb_dst FROM :'fname' WITH (FORMAT csv, ESCAPE '\');
SELECT count(*) FROM gb_dst;
(TABLE gb_src EXCEPT TABLE gb_dst) UNION ALL (TABLE gb_dst EXCEPT TABLE gb_src);

\c :datname
DROP DATABASE regression_copy_gb18030;
