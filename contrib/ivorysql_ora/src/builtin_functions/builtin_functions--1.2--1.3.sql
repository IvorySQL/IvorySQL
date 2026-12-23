/*
 * 1.2 -> 1.3: sys.median aggregate, and the binary_float to NUMBER cast it
 * relies on.
 *
 * These objects are new in this version, so they are defined only in the
 * upgrade script and the 1.0 baseline stays untouched.  A fresh
 * CREATE EXTENSION runs the version chain 1.0 -> 1.1 -> 1.2 -> 1.3 through
 * this file, and ALTER EXTENSION ivorysql_ora UPDATE TO '1.3' runs it on an
 * existing 1.2 installation, so the script has to work when it is the only
 * place that defines them.  The functions use CREATE OR REPLACE; the
 * aggregate has no CREATE OR REPLACE form and is guarded by a catalog
 * lookup rather than a DROP, so an aggregate a user already defined with
 * the same name and argument type is left alone instead of being dropped.
 *
 * Oracle converts BINARY_FLOAT to NUMBER with nine significant decimal
 * digits (the FLT_DECIMAL_DIG count that round-trips a binary_float).
 * float4_numeric(), which the binary_float -> sys.number cast used before,
 * formats with FLT_DIG (six) digits, so median('1234567'::binary_float)
 * returned 1234570.  Replace the cast function with the nine-digit
 * conversion so the implicit cast is exact the way Oracle's is.
 */
CREATE OR REPLACE FUNCTION sys.binary_float_number(sys.binary_float)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_binary_float_number'
LANGUAGE C
IMMUTABLE
STRICT
LEAKPROOF
PARALLEL SAFE;

-- Even count: halve each middle value before adding them, so the
-- intermediate sum cannot exceed the numeric weight limit (a + b overflows
-- for values such as 6e131071 even though the midpoint itself is
-- representable).  Multiplying by 0.5 stays exact in decimal, unlike
-- dividing by 2, which keeps only NUMERIC_MIN_SIG_DIGITS digits.
CREATE OR REPLACE FUNCTION sys.median_finalfn(sys.number[])
RETURNS sys.number
LANGUAGE sql
IMMUTABLE
STRICT
PARALLEL SAFE
AS $$
    SELECT CASE WHEN n = 0 THEN NULL
                WHEN n % 2 = 1 THEN v[(n + 1) / 2]
                ELSE pg_catalog.trim_scale(
                       (((v[n / 2] OPERATOR(sys.*) 0.5::sys.number)
                         OPERATOR(sys.+) (v[n / 2 + 1] OPERATOR(sys.*) 0.5::sys.number))
                        ::pg_catalog.numeric)::sys.number) END
    FROM (SELECT array_agg(x ORDER BY x) AS v, count(*)::int AS n
          FROM unnest($1) AS t(x) WHERE x IS NOT NULL) s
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
    ) THEN
        CREATE AGGREGATE sys.median(sys.number) (
            SFUNC = pg_catalog.array_append,
            STYPE = sys.number[],
            FINALFUNC = sys.median_finalfn,
            COMBINEFUNC = pg_catalog.array_cat,
            INITCOND = '{}',
            PARALLEL = SAFE
        );
    END IF;
END
$$;
