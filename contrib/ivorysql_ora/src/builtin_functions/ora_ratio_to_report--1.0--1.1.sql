/*-------------------------------------------------------------------------
 *
 * ora_ratio_to_report--1.0--1.1.sql
 *
 * Oracle-compatible RATIO_TO_REPORT analytic window function.
 *
 * contrib/ivorysql_ora/src/builtin_functions/ora_ratio_to_report--1.0--1.1.sql
 *
 *-------------------------------------------------------------------------
 */

CREATE FUNCTION sys.ora_ratio_to_report_support(internal)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_ratio_to_report_support'
LANGUAGE C
IMMUTABLE
STRICT
PARALLEL SAFE;

CREATE FUNCTION sys.ratio_to_report(sys.number)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_ratio_to_report'
LANGUAGE C
WINDOW
IMMUTABLE
PARALLEL SAFE
SUPPORT sys.ora_ratio_to_report_support;
