/*
 * 1.2 -> 1.3: the sys.median aggregate family.
 *
 * The aggregates are new in this version, so they are defined only in the
 * upgrade script and the 1.0 baseline stays untouched.  A fresh
 * CREATE EXTENSION runs the version chain 1.0 -> 1.1 -> 1.2 -> 1.3 through
 * this file, and ALTER EXTENSION ivorysql_ora UPDATE TO '1.3' runs it on an
 * existing 1.2 installation, so the script has to work when it is the only
 * place that defines them.
 *
 * MEDIAN keeps the element type, the way Oracle does: a sys.number input is
 * interpolated in exact decimal arithmetic and returns sys.number, while
 * binary_float/binary_double inputs keep their own element type and values
 * (no NUMBER cast happens per element, so nothing is rounded away the way
 * the float4_numeric/float8_numeric casts do).  Even-count midpoints halve
 * each middle value before adding them, so the intermediate sum cannot
 * exceed the numeric weight limit for sys.number; the float variants use
 * the IEEE sys.+/sys.* operators for the same computation.
 *
 * The transition function appends through the expanded-array in-place path
 * (no per-row state copy); it is STRICT, so NULL inputs are skipped the
 * standard aggregate way, and the final function filters NULL elements as
 * well.  The guards create each aggregate only when no aggregate with that
 * exact signature exists (prokind = 'a'): an unrelated scalar function that
 * shares the name must not block it, and nothing is ever dropped.
 */
/*
 * Refuse to overwrite a same-named helper that a superuser created in sys
 * before the upgrade: such a function may be the FINALFUNC of a
 * user-defined aggregate, and silently replacing it would change that
 * aggregate's behavior.  Extension-owned objects (fresh installs, or the
 * previous state of this very upgrade) pass the check and get replaced.
 */
DO $$
DECLARE
    obj record;
BEGIN
    FOR obj IN
        SELECT p.proname::text AS pname
        FROM pg_catalog.pg_proc p
        WHERE p.pronamespace = 'sys'::regnamespace
          AND p.proname IN ('median_transfn', 'median_finalfn',
                            'median_bfloat_finalfn', 'median_bdouble_finalfn')
          AND NOT EXISTS (
              SELECT 1
              FROM pg_catalog.pg_depend d
              WHERE d.classid = 'pg_proc'::regclass
                AND d.objid = p.oid
                AND d.refclassid = 'pg_extension'::regclass
                AND d.deptype = 'e')
    LOOP
        RAISE EXCEPTION 'sys.% already exists and is not owned by the extension',
                        obj.pname;
    END LOOP;
END
$$;

CREATE OR REPLACE FUNCTION sys.median_transfn(sys.number[], sys.number)
RETURNS sys.number[]
AS 'MODULE_PATHNAME', 'ora_median_transfn'
LANGUAGE C
IMMUTABLE
STRICT
PARALLEL SAFE;

CREATE OR REPLACE FUNCTION sys.median_transfn(sys.binary_float[], sys.binary_float)
RETURNS sys.binary_float[]
AS 'MODULE_PATHNAME', 'ora_median_transfn'
LANGUAGE C
IMMUTABLE
STRICT
PARALLEL SAFE;

CREATE OR REPLACE FUNCTION sys.median_transfn(sys.binary_double[], sys.binary_double)
RETURNS sys.binary_double[]
AS 'MODULE_PATHNAME', 'ora_median_transfn'
LANGUAGE C
IMMUTABLE
STRICT
PARALLEL SAFE;

-- Even-count midpoint for sys.number: (a + b) * 0.5 is exact in decimal
-- arithmetic, but a + b overflows the numeric weight limit for huge values
-- (6e131071); halving the addends first avoids that overflow, yet numeric
-- multiplication rounds each half at the scale limit, which shifts tiny
-- midpoints (two 1e-16383 inputs came out as 2e-16383).  So the plain
-- (a + b) * 0.5 form is the primary path and the halved addends are the
-- overflow fallback; together the two forms are exact at both extremes.
CREATE OR REPLACE FUNCTION sys.median_finalfn(sys.number[])
RETURNS sys.number
LANGUAGE plpgsql
IMMUTABLE
STRICT
PARALLEL SAFE
AS $$
DECLARE
    v   sys.number[];
    n   int;
BEGIN
    SELECT array_agg(x ORDER BY x), count(*)::int
      INTO v, n
      FROM pg_catalog.unnest($1) AS t(x)
     WHERE x IS NOT NULL;

    IF n IS NULL OR n = 0 THEN
        RETURN NULL;
    END IF;
    IF n % 2 = 1 THEN
        RETURN v[(n + 1) / 2];
    END IF;

    BEGIN
        RETURN pg_catalog.trim_scale(
            (((v[n / 2])::pg_catalog.numeric
              OPERATOR(pg_catalog.+) (v[n / 2 + 1])::pg_catalog.numeric)
             OPERATOR(pg_catalog.*) 0.5::pg_catalog.numeric)::sys.number);
    EXCEPTION WHEN numeric_value_out_of_range THEN
        RETURN (((v[n / 2])::pg_catalog.numeric
                 OPERATOR(pg_catalog.*) 0.5::pg_catalog.numeric)
                OPERATOR(pg_catalog.+)
                ((v[n / 2 + 1])::pg_catalog.numeric
                 OPERATOR(pg_catalog.*) 0.5::pg_catalog.numeric)
                )::sys.number;
    END;
END;
$$;

CREATE OR REPLACE FUNCTION sys.median_bfloat_finalfn(sys.binary_float[])
RETURNS sys.binary_float
LANGUAGE sql
IMMUTABLE
STRICT
PARALLEL SAFE
AS $$
    SELECT CASE WHEN n = 0 THEN NULL::sys.binary_float
                WHEN n % 2 = 1 THEN v[(n + 1) / 2]
                ELSE (v[n / 2] OPERATOR(sys.+) v[n / 2 + 1])
                        OPERATOR(sys.*) 0.5::sys.binary_float
                END
    FROM (SELECT array_agg(x ORDER BY x) AS v, count(*)::int AS n
          FROM pg_catalog.unnest($1) AS t(x) WHERE x IS NOT NULL) s
$$;

CREATE OR REPLACE FUNCTION sys.median_bdouble_finalfn(sys.binary_double[])
RETURNS sys.binary_double
LANGUAGE sql
IMMUTABLE
STRICT
PARALLEL SAFE
AS $$
    SELECT CASE WHEN n = 0 THEN NULL::sys.binary_double
                WHEN n % 2 = 1 THEN v[(n + 1) / 2]
                ELSE (v[n / 2] OPERATOR(sys.+) v[n / 2 + 1])
                        OPERATOR(sys.*) 0.5::sys.binary_double
                END
    FROM (SELECT array_agg(x ORDER BY x) AS v, count(*)::int AS n
          FROM pg_catalog.unnest($1) AS t(x) WHERE x IS NOT NULL) s
$$;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_proc p
        WHERE p.pronamespace = 'sys'::regnamespace
          AND p.proname = 'median'
          AND p.pronargs = 1
          AND p.proargtypes[0] = 'sys.number'::regtype
          AND p.prokind = 'a'
    ) THEN
        CREATE AGGREGATE sys.median(sys.number) (
            SFUNC = sys.median_transfn,
            STYPE = sys.number[],
            FINALFUNC = sys.median_finalfn,
            COMBINEFUNC = pg_catalog.array_cat,
            INITCOND = '{}',
            PARALLEL = SAFE
        );
    END IF;
END
$$;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_proc p
        WHERE p.pronamespace = 'sys'::regnamespace
          AND p.proname = 'median'
          AND p.pronargs = 1
          AND p.proargtypes[0] = 'sys.binary_float'::regtype
          AND p.prokind = 'a'
    ) THEN
        CREATE AGGREGATE sys.median(sys.binary_float) (
            SFUNC = sys.median_transfn,
            STYPE = sys.binary_float[],
            FINALFUNC = sys.median_bfloat_finalfn,
            COMBINEFUNC = pg_catalog.array_cat,
            INITCOND = '{}',
            PARALLEL = SAFE
        );
    END IF;
END
$$;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_proc p
        WHERE p.pronamespace = 'sys'::regnamespace
          AND p.proname = 'median'
          AND p.pronargs = 1
          AND p.proargtypes[0] = 'sys.binary_double'::regtype
          AND p.prokind = 'a'
    ) THEN
        CREATE AGGREGATE sys.median(sys.binary_double) (
            SFUNC = sys.median_transfn,
            STYPE = sys.binary_double[],
            FINALFUNC = sys.median_bdouble_finalfn,
            COMBINEFUNC = pg_catalog.array_cat,
            INITCOND = '{}',
            PARALLEL = SAFE
        );
    END IF;
END
$$;
