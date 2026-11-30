/*
 * Oracle-compatible NLSSORT(char [, 'nlsparam']) function.
 *
 * contrib/ivorysql_ora/src/builtin_functions/nlssort--1.0.sql
 */

CREATE FUNCTION sys.nlssort(text)
RETURNS bytea
AS 'MODULE_PATHNAME', 'ora_nlssort'
LANGUAGE C IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.nlssort(text, text)
RETURNS bytea
AS 'MODULE_PATHNAME', 'ora_nlssort_param'
LANGUAGE C IMMUTABLE PARALLEL SAFE;
