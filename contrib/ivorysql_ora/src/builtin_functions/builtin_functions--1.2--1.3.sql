/*
 * NLS_NUMERIC_CHARACTERS makes text-to-number conversion depend on a session
 * setting.  Update the volatility of the affected functions and the NUMBER
 * wrapper body for existing installations.
 */

DO $upgrade$
DECLARE
    dependent_indexes text;
BEGIN
    SELECT pg_catalog.string_agg(index_name, ', ' ORDER BY index_name)
    INTO dependent_indexes
    FROM (
        SELECT DISTINCT pg_catalog.format('%I.%I', n.nspname, c.relname) AS index_name
        FROM pg_catalog.pg_depend d
        JOIN pg_catalog.pg_class c ON c.oid = d.objid
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE d.classid = 'pg_catalog.pg_class'::pg_catalog.regclass
          AND d.refclassid = 'pg_catalog.pg_proc'::pg_catalog.regclass
          AND d.deptype = 'n'
          AND c.relkind = 'i'
          AND d.refobjid IN (
              'sys.to_number(text,text)'::pg_catalog.regprocedure,
              'sys.to_number(text)'::pg_catalog.regprocedure,
              'sys.to_binary_float(text,text)'::pg_catalog.regprocedure,
              'sys.to_binary_float(text)'::pg_catalog.regprocedure,
              'sys.to_binary_double(text,text)'::pg_catalog.regprocedure,
              'sys.to_binary_double(text)'::pg_catalog.regprocedure
          )
    ) AS dependent;
    IF dependent_indexes IS NOT NULL THEN
        RAISE EXCEPTION
            'cannot update ivorysql_ora while indexes depend on functions whose volatility changes; drop and recreate these indexes: %',
            dependent_indexes
            USING ERRCODE = 'object_not_in_prerequisite_state';
    END IF;
END
$upgrade$;

ALTER FUNCTION sys.to_number(text, text) STABLE;
ALTER FUNCTION sys.to_number(text) STABLE;
ALTER FUNCTION sys.to_binary_float(text, text) STABLE;
ALTER FUNCTION sys.to_binary_float(text) STABLE;
ALTER FUNCTION sys.to_binary_double(text, text) STABLE;
ALTER FUNCTION sys.to_binary_double(text) STABLE;

CREATE OR REPLACE FUNCTION sys.to_number(sys.number)
RETURNS sys.number
AS 'select $1'
LANGUAGE SQL IMMUTABLE PARALLEL SAFE STRICT;
