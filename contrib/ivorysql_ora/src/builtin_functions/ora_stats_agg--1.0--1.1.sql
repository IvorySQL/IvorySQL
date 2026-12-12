/*-------------------------------------------------------------------------
 *
 * ora_stats_agg--1.0--1.1.sql
 *
 * Oracle-compatible statistical distribution shape aggregates:
 * SKEWNESS_POP, SKEWNESS_SAMP, KURTOSIS_POP, and KURTOSIS_SAMP.
 *
 * contrib/ivorysql_ora/src/builtin_functions/ora_stats_agg--1.0--1.1.sql
 *
 *-------------------------------------------------------------------------
 */

CREATE FUNCTION sys.ora_stats_agg_transfn(internal, float8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_agg_transfn'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_agg_combine(internal, internal)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_agg_combine'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_agg_serialize(internal)
RETURNS bytea
AS 'MODULE_PATHNAME', 'ora_stats_agg_serialize'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_agg_deserialize(bytea, internal)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_agg_deserialize'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_skewness_pop_finalfn(internal)
RETURNS float8
AS 'MODULE_PATHNAME', 'ora_skewness_pop_finalfn'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_skewness_samp_finalfn(internal)
RETURNS float8
AS 'MODULE_PATHNAME', 'ora_skewness_samp_finalfn'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_kurtosis_pop_finalfn(internal)
RETURNS float8
AS 'MODULE_PATHNAME', 'ora_kurtosis_pop_finalfn'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_kurtosis_samp_finalfn(internal)
RETURNS float8
AS 'MODULE_PATHNAME', 'ora_kurtosis_samp_finalfn'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE AGGREGATE sys.skewness_pop(float8) (
    SFUNC = sys.ora_stats_agg_transfn,
    STYPE = internal,
    FINALFUNC = sys.ora_skewness_pop_finalfn,
    COMBINEFUNC = sys.ora_stats_agg_combine,
    SERIALFUNC = sys.ora_stats_agg_serialize,
    DESERIALFUNC = sys.ora_stats_agg_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.skewness_samp(float8) (
    SFUNC = sys.ora_stats_agg_transfn,
    STYPE = internal,
    FINALFUNC = sys.ora_skewness_samp_finalfn,
    COMBINEFUNC = sys.ora_stats_agg_combine,
    SERIALFUNC = sys.ora_stats_agg_serialize,
    DESERIALFUNC = sys.ora_stats_agg_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.kurtosis_pop(float8) (
    SFUNC = sys.ora_stats_agg_transfn,
    STYPE = internal,
    FINALFUNC = sys.ora_kurtosis_pop_finalfn,
    COMBINEFUNC = sys.ora_stats_agg_combine,
    SERIALFUNC = sys.ora_stats_agg_serialize,
    DESERIALFUNC = sys.ora_stats_agg_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.kurtosis_samp(float8) (
    SFUNC = sys.ora_stats_agg_transfn,
    STYPE = internal,
    FINALFUNC = sys.ora_kurtosis_samp_finalfn,
    COMBINEFUNC = sys.ora_stats_agg_combine,
    SERIALFUNC = sys.ora_stats_agg_serialize,
    DESERIALFUNC = sys.ora_stats_agg_deserialize,
    PARALLEL = SAFE
);
