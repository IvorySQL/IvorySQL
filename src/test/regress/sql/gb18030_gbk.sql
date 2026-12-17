--
-- GB18030 <-> GBK conversions (conversion_procs/gb18030_and_gbk)
--

-- directory paths are passed to us in environment variables
\getenv abs_builddir PG_ABS_BUILDDIR

SELECT current_database() AS datname \gset

CREATE DATABASE regression_gb18030 ENCODING 'GB18030'
  LOCALE_PROVIDER libc LOCALE 'C' TEMPLATE template0;
\c regression_gb18030

CREATE TABLE gbk_copy (t text);

-- GB18030 -> GBK on COPY TO, GBK -> GB18030 on COPY FROM
\set fname :abs_builddir '/results/gb18030_gbk.data'
COPY (SELECT 'A' || U&'\4E2D\6587' || 'B') TO :'fname' WITH (ENCODING 'GBK');
-- check only the data bytes; the line ending depends on the platform
SELECT substring(pg_read_binary_file(:'fname') FROM 1 FOR 6) AS gbk_bytes;
COPY gbk_copy FROM :'fname' WITH (ENCODING 'GBK');
SELECT t = 'A' || U&'\4E2D\6587' || 'B' AS ok FROM gbk_copy;
TRUNCATE gbk_copy;

-- A two-byte GBK character that straddles COPY's 64kB raw input buffer
-- must be carried over to the next chunk instead of raising an error.
\set fname :abs_builddir '/results/gb18030_gbk_boundary.data'
COPY (SELECT repeat('a', 65535) || U&'\4E2D') TO :'fname'
  WITH (ENCODING 'GBK');
COPY gbk_copy FROM :'fname' WITH (ENCODING 'GBK');
SELECT length(t), right(t, 1) = U&'\4E2D' AS ok FROM gbk_copy;
TRUNCATE gbk_copy;

-- U+1F600 is a four-byte GB18030 character with no GBK equivalent
COPY (SELECT U&'\+01F600') TO :'fname' WITH (ENCODING 'GBK');

-- and is not a valid GBK byte sequence
\set fname :abs_builddir '/results/gb18030_gbk_4byte.data'
COPY (SELECT U&'\+01F600') TO :'fname' WITH (ENCODING 'GB18030');
COPY gbk_copy FROM :'fname' WITH (ENCODING 'GBK');

-- Direct calls of the conversion procedures, in both directions and with
-- both noError settings.  With noError = true, the valid prefix is converted
-- and its length is returned; with noError = false, the same input raises an
-- error.
\getenv libdir PG_LIBDIR
\getenv dlsuffix PG_DLSUFFIX
\set regresslib :libdir '/regress' :dlsuffix
CREATE FUNCTION test_enc_conversion(bytea, name, name, bool, validlen OUT int, result OUT bytea)
    AS :'regresslib', 'test_enc_conversion'
    LANGUAGE C STRICT;

-- valid input converts completely
SELECT * FROM test_enc_conversion('\x41d6d0cec442', 'GBK', 'GB18030', true);
SELECT * FROM test_enc_conversion('\x41d6d0cec442', 'GB18030', 'GBK', true);
-- truncated two-byte character
SELECT * FROM test_enc_conversion('\x41d6', 'GBK', 'GB18030', true);
SELECT * FROM test_enc_conversion('\x41d6', 'GBK', 'GB18030', false);
SELECT * FROM test_enc_conversion('\x41d6', 'GB18030', 'GBK', true);
SELECT * FROM test_enc_conversion('\x41d6', 'GB18030', 'GBK', false);
-- four-byte GB18030 character after a valid prefix
SELECT * FROM test_enc_conversion('\x419439fc36', 'GBK', 'GB18030', true);
SELECT * FROM test_enc_conversion('\x419439fc36', 'GBK', 'GB18030', false);
SELECT * FROM test_enc_conversion('\x419439fc36', 'GB18030', 'GBK', true);
SELECT * FROM test_enc_conversion('\x419439fc36', 'GB18030', 'GBK', false);

\c :datname
DROP DATABASE regression_gb18030;
