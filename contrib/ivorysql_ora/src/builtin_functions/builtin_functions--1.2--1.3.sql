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

/*
 * Keep PostgreSQL's bytea TRIM(LEADING/TRAILING ...) behaviour: the bytea
 * arguments are converted to varchar2 (as LTRIM/RTRIM do in Oracle mode) and
 * the trim set is a set of characters, not restricted to one character.
 */
CREATE FUNCTION sys.trim_leading(pg_catalog.bytea, pg_catalog.bytea)
RETURNS sys.oravarcharchar
AS $$ SELECT sys.ltrim($1::sys.oravarcharchar, $2::sys.oravarcharchar) $$
LANGUAGE SQL
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE FUNCTION sys.trim_trailing(pg_catalog.bytea, pg_catalog.bytea)
RETURNS sys.oravarcharchar
AS $$ SELECT sys.rtrim($1::sys.oravarcharchar, $2::sys.oravarcharchar) $$
LANGUAGE SQL
PARALLEL SAFE
STRICT
IMMUTABLE;
