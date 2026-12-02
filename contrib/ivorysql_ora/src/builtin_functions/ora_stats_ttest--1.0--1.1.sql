/*-------------------------------------------------------------------------
 *
 * ora_stats_ttest--1.0--1.1.sql
 *
 * Oracle-compatible Student's t-test statistical aggregates:
 * STATS_T_TEST_ONE, STATS_T_TEST_PAIRED, STATS_T_TEST_INDEP,
 * and STATS_T_TEST_INDEPU.
 *
 * contrib/ivorysql_ora/src/builtin_functions/ora_stats_ttest--1.0--1.1.sql
 *
 *-------------------------------------------------------------------------
 */

/* One-sample & paired t-test support functions */
CREATE FUNCTION sys.ora_stats_ttest_one_transfn1(internal, float8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_transfn1'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_transfn2(internal, float8, float8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_transfn3(internal, float8, float8, text)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_transfn2(internal, float8, float8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_transfn3(internal, float8, float8, text)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_combine(internal, internal)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_combine'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_serialize(internal)
RETURNS bytea
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_serialize'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_deserialize(bytea, internal)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_deserialize'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_finalfn(internal)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_finalfn'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

/* Independent two-sample (pooled & unpooled) t-test support functions */
CREATE FUNCTION sys.ora_stats_ttest_indep_transfn2(internal, anycompatible, float8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_transfn3(internal, anycompatible, float8, text)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_transfn4(internal, anycompatible, float8, text, anycompatible)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_transfn4'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_combine(internal, internal)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_combine'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_serialize(internal)
RETURNS bytea
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_serialize'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_deserialize(bytea, internal)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_deserialize'
LANGUAGE C
STRICT
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_finalfn(internal)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_finalfn'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indepu_finalfn(internal)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indepu_finalfn'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

/* STATS_T_TEST_ONE(expr1 [, expr2 [, return_value]]) */
CREATE AGGREGATE sys.stats_t_test_one(float8) (
    SFUNC = sys.ora_stats_ttest_one_transfn1,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(float8, float8) (
    SFUNC = sys.ora_stats_ttest_one_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(float8, float8, text) (
    SFUNC = sys.ora_stats_ttest_one_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

/* STATS_T_TEST_PAIRED(expr1, expr2 [, return_value]) */
CREATE AGGREGATE sys.stats_t_test_paired(float8, float8) (
    SFUNC = sys.ora_stats_ttest_paired_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(float8, float8, text) (
    SFUNC = sys.ora_stats_ttest_paired_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

/* STATS_T_TEST_INDEP(expr1, expr2 [, return_value [, expr3]]) */
CREATE AGGREGATE sys.stats_t_test_indep(anycompatible, float8) (
    SFUNC = sys.ora_stats_ttest_indep_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indep_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indep(anycompatible, float8, text) (
    SFUNC = sys.ora_stats_ttest_indep_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indep_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indep(anycompatible, float8, text, anycompatible) (
    SFUNC = sys.ora_stats_ttest_indep_transfn4,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indep_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

/* STATS_T_TEST_INDEPU(expr1, expr2 [, return_value [, expr3]]) */
CREATE AGGREGATE sys.stats_t_test_indepu(anycompatible, float8) (
    SFUNC = sys.ora_stats_ttest_indep_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indepu_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indepu(anycompatible, float8, text) (
    SFUNC = sys.ora_stats_ttest_indep_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indepu_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indepu(anycompatible, float8, text, anycompatible) (
    SFUNC = sys.ora_stats_ttest_indep_transfn4,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indepu_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);
