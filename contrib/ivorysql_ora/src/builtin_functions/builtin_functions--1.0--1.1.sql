/*
 * Match PostgreSQL's text signatures so the existing mode-specific search
 * path selects Oracle semantics for ordinary calls in Oracle mode.
 */
CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.float8, pg_catalog.float8)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.float8, pg_catalog.float8, pg_catalog.float8)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
STABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.numeric, pg_catalog.float8, pg_catalog.float8)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(sys.number, pg_catalog.float8, pg_catalog.float8)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.int2, pg_catalog.int2)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.int2, pg_catalog.int4)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.int2, pg_catalog.int8)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.int2, pg_catalog.numeric)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.int2, sys.number)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.int4, pg_catalog.int2)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.int4, pg_catalog.int8)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.int4, pg_catalog.numeric)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.int4, sys.number)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.int8, pg_catalog.int2)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.int8, pg_catalog.int4)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.int8, pg_catalog.int8)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.int8, pg_catalog.numeric)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.int8, sys.number)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.numeric, pg_catalog.int2)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.numeric, pg_catalog.int4)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.numeric, pg_catalog.int8)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.numeric, pg_catalog.numeric)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.numeric, sys.number)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, sys.number, pg_catalog.int2)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, sys.number, pg_catalog.int4)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, sys.number, pg_catalog.int8)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, sys.number, pg_catalog.numeric)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, sys.number, sys.number)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.int2)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num_no_length'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.int8)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num_no_length'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.numeric)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num_no_length'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, sys.number)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num_no_length'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.float8)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num_no_length'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.float8, pg_catalog.float8)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num_no_length'
LANGUAGE C
STRICT
STABLE
PARALLEL SAFE;

/*
 * Two-argument forms with a NUMERIC first argument.  These also serve NUMBER
 * first arguments through the binary-compatible implicit cast from NUMBER to
 * NUMERIC, so substr(numeric, ...) and substr(number, ...) keep the precision
 * of the first argument instead of resolving the call through float8.  A
 * NUMBER first-argument signature is deliberately omitted: VARCHAR2 has an
 * implicit cast to NUMBER, so it would tie with the TEXT signature for
 * substr(varchar2, number), while VARCHAR2 has no cast to NUMERIC.
 */
CREATE FUNCTION sys.substr(pg_catalog.numeric, pg_catalog.int2)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num_no_length'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.numeric, pg_catalog.int4)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num_no_length'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.numeric, pg_catalog.int8)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num_no_length'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.numeric, pg_catalog.numeric)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num_no_length'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.numeric, sys.number)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num_no_length'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.substr(pg_catalog.numeric, pg_catalog.float8)
RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','ora_substr_num_no_length'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

/* Keep integer arguments from widening to BINARY_DOUBLE before conversion. */

CREATE FUNCTION sys.regexp_like(text, text)
RETURNS bool
AS 'MODULE_PATHNAME', 'ora_regexp_like_no_flags'
LANGUAGE C
PARALLEL SAFE
STRICT
STABLE;

CREATE FUNCTION sys.regexp_like(text, text, text)
RETURNS bool
AS 'MODULE_PATHNAME', 'ora_regexp_like'
LANGUAGE C
PARALLEL SAFE
CALLED ON NULL INPUT
STABLE;

/*
 * The pre-existing VARCHAR2 signature depends on the length semantics used
 * when the extension was installed.  Preserve its identity while allowing a
 * NULL match_param to mean the default options.
 */
DO $$
DECLARE
    func regprocedure;
BEGIN
    FOR func IN
        SELECT p.oid::regprocedure
        FROM pg_catalog.pg_proc p
        WHERE p.pronamespace = 'sys'::regnamespace
          AND p.proname = 'regexp_like'
          AND p.pronargs = 3
          AND p.prosrc = 'ora_regexp_like'
          AND p.proisstrict
    LOOP
        EXECUTE pg_catalog.format('ALTER FUNCTION %s CALLED ON NULL INPUT', func);
    END LOOP;
END;
$$;

/* Resolve ordinary text calls to Oracle's NULL-aware replacement function. */
CREATE FUNCTION sys.replace(text, text, text DEFAULT NULL)
RETURNS text
AS 'MODULE_PATHNAME', 'ora_replace'
LANGUAGE C
CALLED ON NULL INPUT
IMMUTABLE;

/* HEXTORAW returns bytea, which is also the base type of RAW and BLOB. */
CREATE FUNCTION sys.to_blob(pg_catalog.bytea)
RETURNS sys.blob
AS $$ SELECT $1::sys.blob; $$
LANGUAGE SQL
PARALLEL SAFE
STRICT
IMMUTABLE;


CREATE FUNCTION sys.lengthc(pg_catalog.int2)
RETURNS pg_catalog.int4
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN sys.lengthc($1::pg_catalog.text);

CREATE FUNCTION sys.lengthc(pg_catalog.int8)
RETURNS pg_catalog.int4
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN sys.lengthc($1::pg_catalog.text);
