\set ON_ERROR_STOP on

BEGIN;
DO $$
BEGIN
    IF current_setting('ivorysql.compatible_mode', true) IS DISTINCT FROM 'pg' THEN
        RAISE EXCEPTION 'Connect to the PostgreSQL-compatible listener of IvorySQL';
    END IF;
END
$$ LANGUAGE plpgsql;

CREATE EXTENSION plpgsql_check VERSION '2.12';
CREATE TEMP TABLE check_input (id integer);

CREATE FUNCTION pg_temp.valid_lookup() RETURNS integer LANGUAGE plpgsql AS $$
BEGIN
    RETURN (SELECT id FROM pg_temp.check_input);
END
$$;

CREATE FUNCTION pg_temp.invalid_lookup() RETURNS integer LANGUAGE plpgsql AS $$
BEGIN
    RETURN (SELECT missing_column FROM pg_temp.check_input);
END
$$;

DO $$
BEGIN
    IF EXISTS (SELECT FROM plpgsql_check_function_tb('pg_temp.valid_lookup()'::regprocedure) AS diag
               WHERE diag.level = 'error') THEN
        RAISE EXCEPTION 'Unexpected error diagnostic for valid_lookup';
    END IF;
    IF NOT EXISTS (SELECT FROM plpgsql_check_function_tb('pg_temp.invalid_lookup()'::regprocedure) AS diag
                   WHERE diag.level = 'error' AND diag.sqlstate = '42703') THEN
        RAISE EXCEPTION 'Expected undefined_column (42703) for invalid_lookup';
    END IF;
END
$$ LANGUAGE plpgsql;
ROLLBACK;
