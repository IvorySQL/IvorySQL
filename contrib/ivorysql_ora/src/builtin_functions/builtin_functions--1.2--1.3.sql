/*
 * Oracle's directional TRIM syntax validates the trim set as a single
 * character, unlike plain LTRIM/RTRIM which accept a set of characters.
 */
CREATE FUNCTION sys.trim_leading(sys.oravarcharchar)
RETURNS oravarcharchar
AS 'MODULE_PATHNAME', 'trim_leading1'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE FUNCTION sys.trim_leading(sys.oravarcharchar, sys.oravarcharchar)
RETURNS oravarcharchar
AS 'MODULE_PATHNAME', 'trim_leading2'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE FUNCTION sys.trim_trailing(sys.oravarcharchar)
RETURNS oravarcharchar
AS 'MODULE_PATHNAME', 'trim_trailing1'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE FUNCTION sys.trim_trailing(sys.oravarcharchar, sys.oravarcharchar)
RETURNS oravarcharchar
AS 'MODULE_PATHNAME', 'trim_trailing2'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;
