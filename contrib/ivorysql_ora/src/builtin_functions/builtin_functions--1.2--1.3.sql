-- Internal helpers for interval conversions with DEFAULT ON CONVERSION ERROR.
CREATE FUNCTION sys.ora_validate_yminterval_input(pg_catalog.text)
RETURNS pg_catalog.text[]
AS 'MODULE_PATHNAME', 'ora_validate_yminterval_input'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_validate_dsinterval_input(pg_catalog.text)
RETURNS pg_catalog.text[]
AS 'MODULE_PATHNAME', 'ora_validate_dsinterval_input'
LANGUAGE C IMMUTABLE PARALLEL SAFE;
