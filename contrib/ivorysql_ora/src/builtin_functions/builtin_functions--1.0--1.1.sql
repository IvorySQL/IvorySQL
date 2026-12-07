/*
 * Match PostgreSQL's text signatures so the existing mode-specific search
 * path selects Oracle semantics for ordinary calls in Oracle mode.
 */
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

/* Keep string literals as text when the position and length are fractional. */
CREATE FUNCTION sys.substr(pg_catalog.text, pg_catalog.float8, pg_catalog.float8)
RETURNS pg_catalog.text
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN sys.substr($1, pg_catalog.trunc($2)::pg_catalog.int4,
                  pg_catalog.trunc($3)::pg_catalog.int4);

/* Float8-to-text conversion depends on extra_float_digits. */
CREATE FUNCTION sys.substr(pg_catalog.float8, pg_catalog.float8, pg_catalog.float8)
RETURNS pg_catalog.text
LANGUAGE SQL STABLE STRICT PARALLEL SAFE
RETURN sys.substr($1::pg_catalog.text, $2, $3);

CREATE FUNCTION sys.substr(pg_catalog.numeric, pg_catalog.float8, pg_catalog.float8)
RETURNS pg_catalog.text
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN sys.substr($1::pg_catalog.text, $2, $3);

/* Preserve Oracle NUMBER precision instead of resolving it through float8. */
CREATE FUNCTION sys.substr(sys.number, pg_catalog.float8, pg_catalog.float8)
RETURNS pg_catalog.text
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN sys.substr($1::pg_catalog.text, $2, $3);

/* Keep integer arguments from widening to BINARY_DOUBLE before conversion. */
CREATE FUNCTION sys.lengthc(pg_catalog.int2)
RETURNS pg_catalog.int4
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN sys.lengthc($1::pg_catalog.text);

CREATE FUNCTION sys.lengthc(pg_catalog.int8)
RETURNS pg_catalog.int4
LANGUAGE SQL IMMUTABLE STRICT PARALLEL SAFE
RETURN sys.lengthc($1::pg_catalog.text);

/*
 * LTRIM/RTRIM on VARCHAR2 (oravarcharbyte) values.  Without these, the
 * parser picks pg_catalog.ltrim(text)/rtrim(text, text) for VARCHAR2
 * columns, because text is the preferred string type (issue #3708).
 */
CREATE FUNCTION sys.ltrim(sys.oravarcharbyte)
RETURNS sys.oravarcharchar
AS 'MODULE_PATHNAME','ltrim1'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE FUNCTION sys.ltrim(sys.oravarcharbyte, pg_catalog.text)
RETURNS sys.oravarcharchar
AS 'MODULE_PATHNAME','ltrim2'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE FUNCTION sys.rtrim(sys.oravarcharbyte)
RETURNS sys.oravarcharchar
AS 'MODULE_PATHNAME','rtrim1'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE FUNCTION sys.rtrim(sys.oravarcharbyte, pg_catalog.text)
RETURNS sys.oravarcharchar
AS 'MODULE_PATHNAME','rtrim2'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

/*
 * With the oravarcharbyte versions in place, text-like arguments (text,
 * bpchar, CHAR, unknown literals) would match both VARCHAR2 versions
 * equally well.  A text version makes them resolve to it, the same way
 * sys.length(text) does.  It also means a one-argument LTRIM/RTRIM on
 * CHAR/TEXT columns now returns VARCHAR2, as in Oracle.
 */
CREATE FUNCTION sys.ltrim(pg_catalog.text)
RETURNS sys.oravarcharchar
AS 'MODULE_PATHNAME','ltrim1'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE FUNCTION sys.rtrim(pg_catalog.text)
RETURNS sys.oravarcharchar
AS 'MODULE_PATHNAME','rtrim1'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

/*
 * Types with implicit casts to both VARCHAR2 types would make a one-argument
 * LTRIM/RTRIM call ambiguous once the oravarcharbyte versions exist.  Keep
 * them on the oravarcharchar versions they resolved to before, as
 * sys.length() does.  The money, date/time and interval wrappers are
 * STABLE because their text conversion depends on session settings
 * (nls_date_format, lc_monetary, ...), like the casts they wrap.
 */
CREATE FUNCTION sys.ltrim(sys.binary_double)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.ltrim(sys.binary_float)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.ltrim(sys.oradate)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
STABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.ltrim(sys.dsinterval)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
STABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.ltrim(sys.yminterval)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
STABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.ltrim(pg_catalog.money)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
STABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.ltrim(sys.number)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.ltrim(pg_catalog.float4)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.ltrim(pg_catalog.float8)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.ltrim(pg_catalog.int2)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.ltrim(pg_catalog.int4)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.ltrim(pg_catalog.int8)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.ltrim(pg_catalog.numeric)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.ltrim(pg_catalog.time)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.ltrim(pg_catalog.timetz)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.ltrim(sys.oratimestamp)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
STABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.ltrim(sys.oratimestampltz)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
STABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.ltrim(sys.oratimestamptz)
RETURNS sys.oravarcharchar
AS 'select sys.ltrim($1::sys.oravarcharchar)'
LANGUAGE SQL
STABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(sys.binary_double)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(sys.binary_float)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(sys.oradate)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
STABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(sys.dsinterval)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
STABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(sys.yminterval)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
STABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(pg_catalog.money)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
STABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(sys.number)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(pg_catalog.float4)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(pg_catalog.float8)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(pg_catalog.int2)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(pg_catalog.int4)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(pg_catalog.int8)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(pg_catalog.numeric)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(pg_catalog.time)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(pg_catalog.timetz)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
IMMUTABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(sys.oratimestamp)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
STABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(sys.oratimestampltz)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
STABLE PARALLEL SAFE STRICT;

CREATE FUNCTION sys.rtrim(sys.oratimestamptz)
RETURNS sys.oravarcharchar
AS 'select sys.rtrim($1::sys.oravarcharchar)'
LANGUAGE SQL
STABLE PARALLEL SAFE STRICT;
