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

/*
 * Non-collatable selector type for return_value so an explicit collation on
 * the selector literal/expression never conflicts with or overrides expr1's
 * grouping collation in STATS_T_TEST_INDEP / STATS_T_TEST_INDEPU.
 */
CREATE TYPE sys.ora_stats_ttest_selector;

CREATE FUNCTION sys.ora_stats_ttest_selector_in(cstring)
RETURNS sys.ora_stats_ttest_selector
AS 'textin'
LANGUAGE internal
IMMUTABLE
STRICT
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_selector_out(sys.ora_stats_ttest_selector)
RETURNS cstring
AS 'textout'
LANGUAGE internal
IMMUTABLE
STRICT
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_selector_recv(internal)
RETURNS sys.ora_stats_ttest_selector
AS 'textrecv'
LANGUAGE internal
STABLE
STRICT
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_selector_send(sys.ora_stats_ttest_selector)
RETURNS bytea
AS 'textsend'
LANGUAGE internal
STABLE
STRICT
PARALLEL SAFE;

CREATE TYPE sys.ora_stats_ttest_selector (
    INPUT = sys.ora_stats_ttest_selector_in,
    OUTPUT = sys.ora_stats_ttest_selector_out,
    RECEIVE = sys.ora_stats_ttest_selector_recv,
    SEND = sys.ora_stats_ttest_selector_send,
    INTERNALLENGTH = VARIABLE,
    ALIGNMENT = int4,
    STORAGE = extended,
    CATEGORY = 'S',
    COLLATABLE = false
);

CREATE FUNCTION sys.ora_stats_ttest_selector_from_bpchar(pg_catalog.bpchar)
RETURNS sys.ora_stats_ttest_selector
AS 'rtrim1'
LANGUAGE internal
IMMUTABLE
STRICT
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_selector_from_oracharchar(sys.oracharchar)
RETURNS sys.ora_stats_ttest_selector
AS 'MODULE_PATHNAME', 'rtrim'
LANGUAGE C
IMMUTABLE
STRICT
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_selector_from_oracharbyte(sys.oracharbyte)
RETURNS sys.ora_stats_ttest_selector
AS 'MODULE_PATHNAME', 'rtrim'
LANGUAGE C
IMMUTABLE
STRICT
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_selector_from_name(pg_catalog.name)
RETURNS sys.ora_stats_ttest_selector
AS 'name_text'
LANGUAGE internal
IMMUTABLE
STRICT
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_selector_from_char(pg_catalog.char)
RETURNS sys.ora_stats_ttest_selector
AS 'char_text'
LANGUAGE internal
IMMUTABLE
STRICT
PARALLEL SAFE;

CREATE CAST (pg_catalog.text AS sys.ora_stats_ttest_selector)
    WITHOUT FUNCTION AS IMPLICIT;
CREATE CAST (pg_catalog.varchar AS sys.ora_stats_ttest_selector)
    WITHOUT FUNCTION AS IMPLICIT;
CREATE CAST (sys.oravarcharchar AS sys.ora_stats_ttest_selector)
    WITHOUT FUNCTION AS IMPLICIT;
CREATE CAST (sys.oravarcharbyte AS sys.ora_stats_ttest_selector)
    WITHOUT FUNCTION AS IMPLICIT;
CREATE CAST (pg_catalog.bpchar AS sys.ora_stats_ttest_selector)
    WITH FUNCTION sys.ora_stats_ttest_selector_from_bpchar(pg_catalog.bpchar)
    AS IMPLICIT;
CREATE CAST (sys.oracharchar AS sys.ora_stats_ttest_selector)
    WITH FUNCTION sys.ora_stats_ttest_selector_from_oracharchar(sys.oracharchar)
    AS IMPLICIT;
CREATE CAST (sys.oracharbyte AS sys.ora_stats_ttest_selector)
    WITH FUNCTION sys.ora_stats_ttest_selector_from_oracharbyte(sys.oracharbyte)
    AS IMPLICIT;
CREATE CAST (pg_catalog.name AS sys.ora_stats_ttest_selector)
    WITH FUNCTION sys.ora_stats_ttest_selector_from_name(pg_catalog.name)
    AS IMPLICIT;
CREATE CAST (pg_catalog.char AS sys.ora_stats_ttest_selector)
    WITH FUNCTION sys.ora_stats_ttest_selector_from_char(pg_catalog.char)
    AS IMPLICIT;

/* One-sample & paired t-test support functions */
CREATE FUNCTION sys.ora_stats_ttest_one_transfn1(internal, float8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_transfn1'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn1(internal, sys.number)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn1'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_pgnum_transfn1(internal, pg_catalog.numeric)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn1'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_int8_transfn1(internal, int8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_int8_transfn1'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_text_transfn1(internal, text)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_text_transfn1'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_transfn2(internal, float8, float8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_transfn3(internal, float8, float8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, float8, sys.number)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, float8, sys.number, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, float8, pg_catalog.numeric)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, float8, pg_catalog.numeric, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, float8, int8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, float8, int8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, float8, text)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, float8, text, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, sys.number, float8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, sys.number, float8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, sys.number, sys.number)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, sys.number, sys.number, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, sys.number, pg_catalog.numeric)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, sys.number, pg_catalog.numeric, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, sys.number, int8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, sys.number, int8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, sys.number, text)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, sys.number, text, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, pg_catalog.numeric, float8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, pg_catalog.numeric, float8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, pg_catalog.numeric, sys.number)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, pg_catalog.numeric, sys.number, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, pg_catalog.numeric, pg_catalog.numeric)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, pg_catalog.numeric, pg_catalog.numeric, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, pg_catalog.numeric, int8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, pg_catalog.numeric, int8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, pg_catalog.numeric, text)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, pg_catalog.numeric, text, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, int8, float8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, int8, float8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, int8, sys.number)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, int8, sys.number, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, int8, pg_catalog.numeric)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, int8, pg_catalog.numeric, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, int8, int8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, int8, int8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, int8, text)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, int8, text, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, text, float8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, text, float8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, text, sys.number)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, text, sys.number, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, text, pg_catalog.numeric)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, text, pg_catalog.numeric, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, text, int8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, text, int8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn2(internal, text, text)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_one_num_transfn3(internal, text, text, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_one_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_transfn2(internal, float8, float8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_transfn3(internal, float8, float8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, float8, sys.number)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, float8, sys.number, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, float8, pg_catalog.numeric)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, float8, pg_catalog.numeric, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, float8, int8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, float8, int8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, float8, text)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, float8, text, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, sys.number, float8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, sys.number, float8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, sys.number, sys.number)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, sys.number, sys.number, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, sys.number, pg_catalog.numeric)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, sys.number, pg_catalog.numeric, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, sys.number, int8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, sys.number, int8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, sys.number, text)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, sys.number, text, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, pg_catalog.numeric, float8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, pg_catalog.numeric, float8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, pg_catalog.numeric, sys.number)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, pg_catalog.numeric, sys.number, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, pg_catalog.numeric, pg_catalog.numeric)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, pg_catalog.numeric, pg_catalog.numeric, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, pg_catalog.numeric, int8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, pg_catalog.numeric, int8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, pg_catalog.numeric, text)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, pg_catalog.numeric, text, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, int8, float8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, int8, float8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, int8, sys.number)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, int8, sys.number, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, int8, pg_catalog.numeric)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, int8, pg_catalog.numeric, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, int8, int8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, int8, int8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, int8, text)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, int8, text, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, text, float8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, text, float8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, text, sys.number)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, text, sys.number, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, text, pg_catalog.numeric)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, text, pg_catalog.numeric, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, text, int8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, text, int8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn2(internal, text, text)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_paired_num_transfn3(internal, text, text, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_paired_num_transfn3'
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

CREATE FUNCTION sys.ora_stats_ttest_indep_transfn3(internal, anycompatible, float8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_transfn4(internal, anycompatible, float8, sys.ora_stats_ttest_selector, pg_catalog.any)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_transfn4'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_num_transfn2(internal, anycompatible, sys.number)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_num_transfn3(internal, anycompatible, sys.number, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_num_transfn4(internal, anycompatible, sys.number, sys.ora_stats_ttest_selector, pg_catalog.any)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_num_transfn4'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_pgnum_transfn2(internal, anycompatible, pg_catalog.numeric)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_num_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_pgnum_transfn3(internal, anycompatible, pg_catalog.numeric, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_num_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_pgnum_transfn4(internal, anycompatible, pg_catalog.numeric, sys.ora_stats_ttest_selector, pg_catalog.any)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_num_transfn4'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_int8_transfn2(internal, anycompatible, int8)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_int8_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_int8_transfn3(internal, anycompatible, int8, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_int8_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_int8_transfn4(internal, anycompatible, int8, sys.ora_stats_ttest_selector, pg_catalog.any)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_int8_transfn4'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_text_transfn2(internal, anycompatible, text)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_text_transfn2'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_text_transfn3(internal, anycompatible, text, sys.ora_stats_ttest_selector)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_text_transfn3'
LANGUAGE C
IMMUTABLE
PARALLEL SAFE;

CREATE FUNCTION sys.ora_stats_ttest_indep_text_transfn4(internal, anycompatible, text, sys.ora_stats_ttest_selector, pg_catalog.any)
RETURNS internal
AS 'MODULE_PATHNAME', 'ora_stats_ttest_indep_text_transfn4'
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

CREATE AGGREGATE sys.stats_t_test_one(sys.number) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn1,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(pg_catalog.numeric) (
    SFUNC = sys.ora_stats_ttest_one_pgnum_transfn1,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(int8) (
    SFUNC = sys.ora_stats_ttest_one_int8_transfn1,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(text) (
    SFUNC = sys.ora_stats_ttest_one_text_transfn1,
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

CREATE AGGREGATE sys.stats_t_test_one(float8, float8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(float8, sys.number) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(float8, sys.number, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(float8, pg_catalog.numeric) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(float8, pg_catalog.numeric, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(float8, int8) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(float8, int8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(float8, text) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(float8, text, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(sys.number, float8) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(sys.number, float8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(sys.number, sys.number) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(sys.number, sys.number, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(sys.number, pg_catalog.numeric) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(sys.number, pg_catalog.numeric, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(sys.number, int8) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(sys.number, int8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(sys.number, text) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(sys.number, text, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(pg_catalog.numeric, float8) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(pg_catalog.numeric, float8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(pg_catalog.numeric, sys.number) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(pg_catalog.numeric, sys.number, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(pg_catalog.numeric, pg_catalog.numeric) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(pg_catalog.numeric, pg_catalog.numeric, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(pg_catalog.numeric, int8) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(pg_catalog.numeric, int8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(pg_catalog.numeric, text) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(pg_catalog.numeric, text, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(int8, float8) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(int8, float8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(int8, sys.number) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(int8, sys.number, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(int8, pg_catalog.numeric) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(int8, pg_catalog.numeric, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(int8, int8) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(int8, int8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(int8, text) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(int8, text, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(text, float8) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(text, float8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(text, sys.number) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(text, sys.number, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(text, pg_catalog.numeric) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(text, pg_catalog.numeric, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(text, int8) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(text, int8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(text, text) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_one(text, text, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_one_num_transfn3,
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

CREATE AGGREGATE sys.stats_t_test_paired(float8, float8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(float8, sys.number) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(float8, sys.number, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(float8, pg_catalog.numeric) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(float8, pg_catalog.numeric, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(float8, int8) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(float8, int8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(float8, text) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(float8, text, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(sys.number, float8) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(sys.number, float8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(sys.number, sys.number) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(sys.number, sys.number, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(sys.number, pg_catalog.numeric) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(sys.number, pg_catalog.numeric, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(sys.number, int8) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(sys.number, int8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(sys.number, text) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(sys.number, text, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(pg_catalog.numeric, float8) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(pg_catalog.numeric, float8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(pg_catalog.numeric, sys.number) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(pg_catalog.numeric, sys.number, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(pg_catalog.numeric, pg_catalog.numeric) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(pg_catalog.numeric, pg_catalog.numeric, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(pg_catalog.numeric, int8) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(pg_catalog.numeric, int8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(pg_catalog.numeric, text) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(pg_catalog.numeric, text, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(int8, float8) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(int8, float8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(int8, sys.number) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(int8, sys.number, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(int8, pg_catalog.numeric) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(int8, pg_catalog.numeric, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(int8, int8) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(int8, int8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(int8, text) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(int8, text, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(text, float8) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(text, float8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(text, sys.number) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(text, sys.number, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(text, pg_catalog.numeric) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(text, pg_catalog.numeric, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(text, int8) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(text, int8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(text, text) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_one_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_one_combine,
    SERIALFUNC = sys.ora_stats_ttest_one_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_one_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_paired(text, text, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_paired_num_transfn3,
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

CREATE AGGREGATE sys.stats_t_test_indep(anycompatible, float8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_indep_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indep_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indep(anycompatible, float8, sys.ora_stats_ttest_selector, pg_catalog.any) (
    SFUNC = sys.ora_stats_ttest_indep_transfn4,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indep_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indep(anycompatible, sys.number) (
    SFUNC = sys.ora_stats_ttest_indep_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indep_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indep(anycompatible, sys.number, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_indep_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indep_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indep(anycompatible, sys.number, sys.ora_stats_ttest_selector, pg_catalog.any) (
    SFUNC = sys.ora_stats_ttest_indep_num_transfn4,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indep_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indep(anycompatible, pg_catalog.numeric) (
    SFUNC = sys.ora_stats_ttest_indep_pgnum_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indep_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indep(anycompatible, pg_catalog.numeric, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_indep_pgnum_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indep_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indep(anycompatible, pg_catalog.numeric, sys.ora_stats_ttest_selector, pg_catalog.any) (
    SFUNC = sys.ora_stats_ttest_indep_pgnum_transfn4,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indep_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indep(anycompatible, int8) (
    SFUNC = sys.ora_stats_ttest_indep_int8_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indep_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indep(anycompatible, int8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_indep_int8_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indep_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indep(anycompatible, int8, sys.ora_stats_ttest_selector, pg_catalog.any) (
    SFUNC = sys.ora_stats_ttest_indep_int8_transfn4,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indep_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indep(anycompatible, text) (
    SFUNC = sys.ora_stats_ttest_indep_text_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indep_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indep(anycompatible, text, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_indep_text_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indep_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indep(anycompatible, text, sys.ora_stats_ttest_selector, pg_catalog.any) (
    SFUNC = sys.ora_stats_ttest_indep_text_transfn4,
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

CREATE AGGREGATE sys.stats_t_test_indepu(anycompatible, float8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_indep_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indepu_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indepu(anycompatible, float8, sys.ora_stats_ttest_selector, pg_catalog.any) (
    SFUNC = sys.ora_stats_ttest_indep_transfn4,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indepu_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indepu(anycompatible, sys.number) (
    SFUNC = sys.ora_stats_ttest_indep_num_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indepu_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indepu(anycompatible, sys.number, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_indep_num_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indepu_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indepu(anycompatible, sys.number, sys.ora_stats_ttest_selector, pg_catalog.any) (
    SFUNC = sys.ora_stats_ttest_indep_num_transfn4,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indepu_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indepu(anycompatible, pg_catalog.numeric) (
    SFUNC = sys.ora_stats_ttest_indep_pgnum_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indepu_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indepu(anycompatible, pg_catalog.numeric, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_indep_pgnum_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indepu_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indepu(anycompatible, pg_catalog.numeric, sys.ora_stats_ttest_selector, pg_catalog.any) (
    SFUNC = sys.ora_stats_ttest_indep_pgnum_transfn4,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indepu_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indepu(anycompatible, int8) (
    SFUNC = sys.ora_stats_ttest_indep_int8_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indepu_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indepu(anycompatible, int8, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_indep_int8_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indepu_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indepu(anycompatible, int8, sys.ora_stats_ttest_selector, pg_catalog.any) (
    SFUNC = sys.ora_stats_ttest_indep_int8_transfn4,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indepu_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indepu(anycompatible, text) (
    SFUNC = sys.ora_stats_ttest_indep_text_transfn2,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indepu_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indepu(anycompatible, text, sys.ora_stats_ttest_selector) (
    SFUNC = sys.ora_stats_ttest_indep_text_transfn3,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indepu_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);

CREATE AGGREGATE sys.stats_t_test_indepu(anycompatible, text, sys.ora_stats_ttest_selector, pg_catalog.any) (
    SFUNC = sys.ora_stats_ttest_indep_text_transfn4,
    STYPE = internal,
    FINALFUNC = sys.ora_stats_ttest_indepu_finalfn,
    COMBINEFUNC = sys.ora_stats_ttest_indep_combine,
    SERIALFUNC = sys.ora_stats_ttest_indep_serialize,
    DESERIALFUNC = sys.ora_stats_ttest_indep_deserialize,
    PARALLEL = SAFE
);
