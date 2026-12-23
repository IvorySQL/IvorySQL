CREATE FUNCTION pg_catalog.extract(text, sys.yminterval)
RETURNS numeric
AS 'MODULE_PATHNAME','extract_yminterval'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;
