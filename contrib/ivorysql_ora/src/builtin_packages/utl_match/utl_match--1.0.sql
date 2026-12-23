/***************************************************************
 *
 * UTL_MATCH Package
 *
 * Oracle-compatible string matching functions
 * (Oracle PL/SQL Packages and Types Reference, UTL_MATCH).
 *
 * NULL behaviour is intentionally NOT strict: it replicates the
 * behaviour of a real Oracle database, which differs per function
 * (verified on Oracle Database 19c):
 *
 *   EDIT_DISTANCE              : any NULL -> -1
 *   EDIT_DISTANCE_SIMILARITY   : one NULL -> 0,  both NULL -> 100
 *   JARO_WINKLER               : any NULL -> 0
 *   JARO_WINKLER_SIMILARITY    : any NULL -> 0
 *
 * contrib/ivorysql_ora/src/builtin_packages/utl_match/utl_match--1.0.sql
 *
 ***************************************************************/

-- C function wrappers
CREATE FUNCTION sys.ora_utl_match_edit_distance(s1 text, s2 text)
RETURNS integer
AS 'MODULE_PATHNAME', 'ora_utl_match_edit_distance'
LANGUAGE C IMMUTABLE;

CREATE FUNCTION sys.ora_utl_match_edit_distance_similarity(s1 text, s2 text)
RETURNS integer
AS 'MODULE_PATHNAME', 'ora_utl_match_edit_distance_similarity'
LANGUAGE C IMMUTABLE;

CREATE FUNCTION sys.ora_utl_match_jaro_winkler(s1 text, s2 text)
RETURNS float8
AS 'MODULE_PATHNAME', 'ora_utl_match_jaro_winkler'
LANGUAGE C IMMUTABLE;

CREATE FUNCTION sys.ora_utl_match_jaro_winkler_similarity(s1 text, s2 text)
RETURNS integer
AS 'MODULE_PATHNAME', 'ora_utl_match_jaro_winkler_similarity'
LANGUAGE C IMMUTABLE;

-- UTL_MATCH Package Definition
-- EDIT_DISTANCE           : minimum number of edits to transform s1 into s2
-- EDIT_DISTANCE_SIMILARITY: 0..100, based on edit distance
-- JARO_WINKLER            : 0..1, Jaro-Winkler similarity (case-sensitive)
-- JARO_WINKLER_SIMILARITY : 0..100, ROUND(JARO_WINKLER * 100)
CREATE OR REPLACE PACKAGE UTL_MATCH IS
    FUNCTION EDIT_DISTANCE(s1 IN VARCHAR2, s2 IN VARCHAR2) RETURN INTEGER;
    FUNCTION EDIT_DISTANCE_SIMILARITY(s1 IN VARCHAR2, s2 IN VARCHAR2) RETURN INTEGER;
    FUNCTION JARO_WINKLER(s1 IN VARCHAR2, s2 IN VARCHAR2) RETURN BINARY_DOUBLE;
    FUNCTION JARO_WINKLER_SIMILARITY(s1 IN VARCHAR2, s2 IN VARCHAR2) RETURN INTEGER;
END UTL_MATCH;

CREATE OR REPLACE PACKAGE BODY UTL_MATCH IS
    FUNCTION EDIT_DISTANCE(s1 IN VARCHAR2, s2 IN VARCHAR2) RETURN INTEGER IS
    BEGIN
        -- Keep session-dependent empty-string handling out of the immutable C helpers.
        IF (pg_catalog.octet_length(s1::text) = 0 OR pg_catalog.octet_length(s2::text) = 0)
           AND pg_catalog.current_setting('ivorysql.enable_emptystring_to_NULL') = 'on' THEN
            RETURN -1;
        END IF;
        RETURN sys.ora_utl_match_edit_distance(s1, s2);
    END;

    FUNCTION EDIT_DISTANCE_SIMILARITY(s1 IN VARCHAR2, s2 IN VARCHAR2) RETURN INTEGER IS
    BEGIN
        -- Only a NULL paired with a runtime empty string changes the score.
        IF ((s1 IS NULL AND pg_catalog.octet_length(s2::text) = 0) OR
            (s2 IS NULL AND pg_catalog.octet_length(s1::text) = 0))
           AND pg_catalog.current_setting('ivorysql.enable_emptystring_to_NULL') = 'on' THEN
            RETURN 100;
        END IF;
        RETURN sys.ora_utl_match_edit_distance_similarity(s1, s2);
    END;

    FUNCTION JARO_WINKLER(s1 IN VARCHAR2, s2 IN VARCHAR2) RETURN BINARY_DOUBLE IS
    BEGIN
        RETURN sys.ora_utl_match_jaro_winkler(s1, s2);
    END;

    FUNCTION JARO_WINKLER_SIMILARITY(s1 IN VARCHAR2, s2 IN VARCHAR2) RETURN INTEGER IS
    BEGIN
        RETURN sys.ora_utl_match_jaro_winkler_similarity(s1, s2);
    END;
END UTL_MATCH;
