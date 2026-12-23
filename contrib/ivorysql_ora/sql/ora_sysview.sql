-- compatible_mode
SET IVORYSQL.COMPATIBLE_MODE TO ORACLE;
SHOW IVORYSQL.COMPATIBLE_MODE;

SET IVORYSQL.IDENTIFIER_CASE_SWITCH = INTERCHANGE;
SHOW IVORYSQL.IDENTIFIER_CASE_SWITCH;

-- Protect SYS.DUAL from writes by both superusers and ordinary users.
\pset format unaligned
INSERT INTO dual VALUES ('a');
UPDATE sys.dual SET dummy = 'a';
DELETE FROM sys.dual;
TRUNCATE TABLE sys.dual;
SET session_replication_role = replica;
INSERT INTO sys.dual VALUES ('a');
RESET session_replication_role;

CREATE USER regress_ora_dual;
SET SESSION AUTHORIZATION regress_ora_dual;
SELECT dummy FROM dual;
INSERT INTO dual VALUES ('a');
RESET SESSION AUTHORIZATION;
DROP USER regress_ora_dual;

CREATE TEMP TABLE dual (dummy char(1));
INSERT INTO pg_temp.dual VALUES ('a');
SELECT dummy FROM pg_temp.dual;
DROP TABLE pg_temp.dual;
SELECT dummy FROM sys.dual;
SELECT 1 AS one FROM dual;
\pset format aligned

-- Source views display stored ROWTYPE signatures, even outside the table's search path.
BEGIN;
SET LOCAL search_path TO public, sys, pg_catalog;
CREATE TABLE rowtype_source_table(id int, name varchar(20));
CREATE FUNCTION rowtype_source_fun(col rowtype_source_table%ROWTYPE)
  RETURN rowtype_source_table%ROWTYPE IS
BEGIN
  RETURN col;
END;
/
CREATE FUNCTION rowtype_source_qualified(col public.rowtype_source_table%ROWTYPE)
  RETURN public.rowtype_source_table%ROWTYPE IS
BEGIN
  RETURN col;
END;
/
SET LOCAL search_path TO sys, pg_catalog;
\pset format unaligned
SELECT rtrim(text) FROM all_source WHERE name = 'ROWTYPE_SOURCE_FUN';
SELECT line, rtrim(text) FROM dba_source WHERE name = 'ROWTYPE_SOURCE_FUN' ORDER BY line;
SELECT rtrim(text) FROM user_source WHERE name = 'ROWTYPE_SOURCE_FUN';
SELECT line, rtrim(text) FROM dba_source WHERE name = 'ROWTYPE_SOURCE_QUALIFIED'
  AND line IN (1, 2) ORDER BY line;
\pset format aligned
ROLLBACK;

-- create a procedure
CREATE TABLE TB_TODEL(ID INT);
CREATE OR REPLACE PROCEDURE PROC_DEL_TB(I INT) IS
BEGIN
	DROP TABLE TB_TODEL;
END;
/

-- create a function with security definer
CREATE OR REPLACE FUNCTION FUNC_AUTHID(P VARCHAR2)
RETURN INT DETERMINISTIC IS
BEGIN
	RETURN 123;
END;
/
-- select ... from all_procedures
SELECT OBJECT_NAME, OBJECT_TYPE, DETERMINISTIC, PARALLEL, AUTHID
FROM ALL_PROCEDURES
WHERE OBJECT_NAME = 'PROC_DEL_TB' OR OBJECT_NAME = 'FUNC_AUTHID';

-- create a function with all-lowercase name
CREATE OR REPLACE FUNCTION "func_quotes_lower"(ID INT)
RETURN VARCHAR2 IS
BEGIN
	RETURN 'func_quotes_lower'::VARCHAR2;
END;
/
-- select ... from all_source
SELECT NAME, LINE, TEXT FROM ALL_SOURCE WHERE NAME = 'func_quotes_lower';

-- data_type and pls_type in all_arguments
CREATE OR REPLACE FUNCTION FUNC_22_ARG_TYPES
(
	T1 CHAR, T2 NCHAR, T3 VARCHAR2, T4 INTEGER, T5 NUMBER, T6 NUMERIC,
	T7 BINARY_FLOAT, T8 BINARY_DOUBLE, T9 REAL, T10 FLOAT, T11 DOUBLE PRECISION,
	T12 DATE, T13 TIMESTAMP, T14 TIMESTAMP WITH TIME ZONE,
	T15 TIMESTAMP WITH LOCAL TIME ZONE,
	T16 CLOB, T17 BLOB, T18 NCLOB, T19 LONG, T20 LONG RAW, T21 BOOLEAN
)
RETURN RAW IS
BEGIN
	RETURN CAST('FUNC_22_ARG_TYPES' AS RAW);
END;
/

-- select ... from all_arguments
SELECT
	ARGUMENT_NAME || ',' || POSITION || ',' || SEQUENCE || ',' || 
	IN_OUT || ',' || DATA_TYPE || ',' || PLS_TYPE
FROM ALL_ARGUMENTS WHERE OBJECT_NAME = 'FUNC_22_ARG_TYPES'
ORDER BY OBJECT_ID, POSITION;

-- clean data
DROP TABLE IF EXISTS TB_TODEL;
DROP PROCEDURE IF EXISTS PROC_DEL_TB;
DROP FUNCTION IF EXISTS FUNC_AUTHID;
DROP FUNCTION IF EXISTS "func_quotes_lower";
DROP FUNCTION IF EXISTS FUNC_22_ARG_TYPES;
-- create a function with arguments defaulted
CREATE OR REPLACE FUNCTION FUNC_WITH_DEFAULT
(
	ARG1 IN INT DEFAULT 10,
	ARG2 OUT INT,
	ARG3 IN OUT INT,
	ARG4 IN VARCHAR2(10) DEFAULT NULL
)
RETURN void IS
BEGIN
	ARG2 := ARG1 + 10;
	ARG3 := ARG1 / 2;
END;
/
-- check arguments with default value
SELECT ARGUMENT_NAME, IN_OUT, POSITION, DEFAULTED FROM ALL_ARGUMENTS
WHERE OBJECT_NAME = 'FUNC_WITH_DEFAULT';
-- clean data
DROP FUNCTION IF EXISTS FUNC_WITH_DEFAULT;

-- Oracle dynamic views
\d SYS.V$SESSION
\d SYS.V$PROCESS
SELECT * 
FROM SYS.V$PARAMETER 
WHERE NAME IN ('listen_addresses','application_name','archive_command','archive_mode','block_size')
ORDER BY NAME;

CREATE TABLE t_pk_single (id NUMBER PRIMARY KEY, name VARCHAR2(50));
CREATE TABLE t_pk_composite (id1 NUMBER, id2 NUMBER, CONSTRAINT pk_composite PRIMARY KEY (id1, id2));

CREATE TABLE t_unique (col1 INT, col2 VARCHAR2(20), CONSTRAINT uk_col1 UNIQUE (col1));

CREATE TABLE t_parent (pid INT PRIMARY KEY, pname VARCHAR2(50));
CREATE TABLE t_child (cid INT, pid INT, CONSTRAINT fk_child_parent FOREIGN KEY (pid) REFERENCES t_parent(pid));

CREATE TABLE t_check (
    age INT,
    salary NUMERIC(10,2),
    CONSTRAINT chk_age CHECK (age >= 0),
    CONSTRAINT chk_salary_range CHECK (salary BETWEEN 1000 AND 100000)
);

-- t_partitioned removed as unnecessary

CREATE VIEW v_dummy AS SELECT 1 AS col FROM DUAL;

CREATE MATERIALIZED VIEW mv_dummy AS SELECT 2 AS col FROM DUAL;

CREATE TABLE t_data_types (
    c_varchar VARCHAR2(100),
    c_char CHAR(10),
    c_number NUMBER,
    c_int INT,
    c_numeric NUMERIC,
    c_float FLOAT,
    c_double DOUBLE PRECISION,
    c_date DATE,
    c_ts TIMESTAMP,
    c_tstz TIMESTAMP WITH TIME ZONE,
    c_text TEXT,
    CONSTRAINT pk_data_types PRIMARY KEY (c_varchar, c_char)
);

-- Convert CURRENT_USER to varchar2 then uppercase to match view's owner
SELECT table_name, constraint_name, column_name, position
FROM all_cons_columns
WHERE owner = SYS.ORA_CASE_TRANS(CURRENT_USER::VARCHAR2)
ORDER BY table_name, constraint_name, position;

SELECT constraint_name, COUNT(*) AS column_count
FROM all_cons_columns
WHERE owner = SYS.ORA_CASE_TRANS(CURRENT_USER::VARCHAR2)
GROUP BY constraint_name
ORDER BY constraint_name;

DROP VIEW IF EXISTS v_dummy;
DROP MATERIALIZED VIEW IF EXISTS mv_dummy;
DROP TABLE IF EXISTS t_child;
DROP TABLE IF EXISTS t_parent;
DROP TABLE IF EXISTS t_pk_single;
DROP TABLE IF EXISTS t_pk_composite;
DROP TABLE IF EXISTS t_unique;
DROP TABLE IF EXISTS t_check;
DROP TABLE IF EXISTS t_data_types;
-- USER_CONS_COLUMNS
CREATE TABLE TEST_USER_CONS_COLUMNS (
    ID INT NOT NULL,
    NAME VARCHAR2(30) NOT NULL,
    AGE INT NOT NULL,
    EMAIL VARCHAR2(50),
    CONSTRAINT PK_TEST PRIMARY KEY (ID, NAME),
    CONSTRAINT UQ_EMAIL UNIQUE (EMAIL)
);

SELECT TABLE_NAME, CONSTRAINT_NAME, COLUMN_NAME, POSITION
FROM SYS.USER_CONS_COLUMNS
WHERE TABLE_NAME = 'TEST_USER_CONS_COLUMNS'
AND CONSTRAINT_NAME LIKE '%NOT_NULL%'
ORDER BY CONSTRAINT_NAME, COLUMN_NAME;

SELECT TABLE_NAME, CONSTRAINT_NAME, COLUMN_NAME, POSITION
FROM SYS.USER_CONS_COLUMNS
WHERE TABLE_NAME = 'TEST_USER_CONS_COLUMNS'
AND CONSTRAINT_NAME = 'PK_TEST'
ORDER BY CONSTRAINT_NAME, POSITION;


SELECT TABLE_NAME, CONSTRAINT_NAME, COLUMN_NAME, POSITION
FROM SYS.USER_CONS_COLUMNS
WHERE TABLE_NAME = 'TEST_USER_CONS_COLUMNS'
AND CONSTRAINT_NAME = 'UQ_EMAIL'
ORDER BY CONSTRAINT_NAME, COLUMN_NAME;

-- Clean
DROP TABLE IF EXISTS TEST_USER_CONS_COLUMNS;

-- Test NOT NULL constraint in all_cons_columns
CREATE TABLE t_notnull_test (
    id INT,
    name VARCHAR2(50) NOT NULL,
    age INT
);

SELECT table_name, constraint_name, column_name, position
FROM all_cons_columns
WHERE table_name = 'T_NOTNULL_TEST'
ORDER BY constraint_name, column_name;

DROP TABLE IF EXISTS t_notnull_test;
-- Test DBA_CONS_COLUMNS view
SELECT count(*) > 0 AS view_exists
FROM information_schema.views
WHERE table_schema = 'sys' AND table_name = 'dba_cons_columns';

-- Restricted to tables this test owns: the unrestricted form reported
-- whichever rows happened to sort first in the whole cluster, so any new
-- catalog or test table anywhere rewrote the expected output.
CREATE TABLE t_dba_cons_cols (
    id INT,
    code VARCHAR2(10),
    CONSTRAINT pk_dba_cons_cols PRIMARY KEY (id),
    CONSTRAINT uq_dba_cons_cols UNIQUE (code)
);

SELECT constraint_name, table_name, column_name, position
FROM sys.dba_cons_columns
WHERE table_name = 'T_DBA_CONS_COLS'
AND constraint_name IN ('PK_DBA_CONS_COLS', 'UQ_DBA_CONS_COLS')
ORDER BY constraint_name, table_name, column_name;

DROP TABLE t_dba_cons_cols;

-- ALL_TAB_COLUMNS
DROP TABLE IF EXISTS TEST_ALL_TAB_COLUMNS;

-- Oracle-compatible partition dictionary views
DROP SCHEMA IF EXISTS partition_view_owner_schema CASCADE;
DROP ROLE IF EXISTS partition_view_reader;
DROP ROLE IF EXISTS partition_view_owner;
CREATE ROLE partition_view_owner;
CREATE ROLE partition_view_reader;
CREATE SCHEMA partition_view_owner_schema AUTHORIZATION partition_view_owner;

SET ROLE partition_view_owner;
SET search_path = partition_view_owner_schema;

CREATE TABLE pv_range (id INT) PARTITION BY RANGE (id);
CREATE TABLE pv_range_p2 PARTITION OF pv_range
	FOR VALUES FROM (10) TO (20);
CREATE TABLE pv_range_p1 PARTITION OF pv_range
	FOR VALUES FROM (0) TO (10);

CREATE TABLE pv_list (id INT) PARTITION BY LIST (id);
CREATE TABLE pv_list_p2 PARTITION OF pv_list FOR VALUES IN (2);
CREATE TABLE pv_list_p1 PARTITION OF pv_list FOR VALUES IN (1);

CREATE TABLE pv_hash (id INT) PARTITION BY HASH (id);
CREATE TABLE pv_hash_p1 PARTITION OF pv_hash
	FOR VALUES WITH (MODULUS 2, REMAINDER 1);
CREATE TABLE pv_hash_p0 PARTITION OF pv_hash
	FOR VALUES WITH (MODULUS 2, REMAINDER 0);

CREATE TABLE pv_list_str (code TEXT) PARTITION BY LIST (code);
CREATE TABLE pv_list_str_p2 PARTITION OF pv_list_str FOR VALUES IN ('B');
CREATE TABLE pv_list_str_p1 PARTITION OF pv_list_str FOR VALUES IN ('A');

CREATE TABLE pv_range_date (dt DATE) PARTITION BY RANGE (dt);
CREATE TABLE pv_range_date_p2 PARTITION OF pv_range_date
	FOR VALUES FROM ('2020-01-02') TO ('2020-01-03');
CREATE TABLE pv_range_date_p1 PARTITION OF pv_range_date
	FOR VALUES FROM ('2020-01-01') TO ('2020-01-02');

RESET ROLE;
RESET search_path;

GRANT USAGE ON SCHEMA partition_view_owner_schema TO partition_view_reader;
GRANT SELECT ON partition_view_owner_schema.pv_range,
	partition_view_owner_schema.pv_list,
	partition_view_owner_schema.pv_hash,
	partition_view_owner_schema.pv_list_str,
	partition_view_owner_schema.pv_range_date TO partition_view_reader;

SET ROLE partition_view_owner;
SELECT COUNT(*) = 5
	AND COUNT(*) FILTER (WHERE status = 'VALID') = 5
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_RANGE' AND partitioning_type = 'RANGE') = 1
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_LIST' AND partitioning_type = 'LIST') = 1
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_HASH' AND partitioning_type = 'HASH') = 1
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_LIST_STR' AND partitioning_type = 'LIST') = 1
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_RANGE_DATE' AND partitioning_type = 'RANGE') = 1
	AS user_part_tables_ok
FROM sys.user_part_tables
WHERE table_name IN ('PV_RANGE', 'PV_LIST', 'PV_HASH', 'PV_LIST_STR', 'PV_RANGE_DATE');

SELECT COUNT(*) = 10
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_RANGE' AND partition_name = 'PV_RANGE_P1'
			AND partition_position = 1 AND high_value::TEXT = '10') = 1
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_RANGE' AND partition_name = 'PV_RANGE_P2'
			AND partition_position = 2 AND high_value::TEXT = '20') = 1
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_LIST' AND partition_name = 'PV_LIST_P1'
			AND partition_position = 1 AND high_value::TEXT = '1') = 1
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_LIST' AND partition_name = 'PV_LIST_P2'
			AND partition_position = 2 AND high_value::TEXT = '2') = 1
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_LIST_STR' AND partition_name = 'PV_LIST_STR_P1'
			AND partition_position = 1 AND high_value::TEXT = '''A''') = 1
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_LIST_STR' AND partition_name = 'PV_LIST_STR_P2'
			AND partition_position = 2 AND high_value::TEXT = '''B''') = 1
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_RANGE_DATE' AND partition_name = 'PV_RANGE_DATE_P1'
			AND partition_position = 1 AND high_value::TEXT = '''2020-01-02''') = 1
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_RANGE_DATE' AND partition_name = 'PV_RANGE_DATE_P2'
			AND partition_position = 2 AND high_value::TEXT = '''2020-01-03''') = 1
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_HASH' AND partition_name = 'PV_HASH_P0'
			AND partition_position = 1 AND high_value IS NULL) = 1
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_HASH' AND partition_name = 'PV_HASH_P1'
			AND partition_position = 2 AND high_value IS NULL) = 1
	AS user_tab_partitions_ok
FROM sys.user_tab_partitions
WHERE table_name IN ('PV_RANGE', 'PV_LIST', 'PV_HASH', 'PV_LIST_STR', 'PV_RANGE_DATE');
RESET ROLE;

SET ROLE partition_view_reader;
SELECT COUNT(*) = 5
	AND COUNT(*) FILTER (WHERE owner = 'PARTITION_VIEW_OWNER') = 5
	AND COUNT(*) FILTER (WHERE partitioning_type = 'RANGE') = 2
	AND COUNT(*) FILTER (WHERE partitioning_type = 'LIST') = 2
	AND COUNT(*) FILTER (WHERE partitioning_type = 'HASH') = 1
	AS all_part_tables_ok
FROM sys.all_part_tables
WHERE table_name IN ('PV_RANGE', 'PV_LIST', 'PV_HASH', 'PV_LIST_STR', 'PV_RANGE_DATE');

SELECT COUNT(*) = 10
	AND COUNT(*) FILTER (WHERE table_owner = 'PARTITION_VIEW_OWNER') = 10
	AND MIN(partition_position) = 1
	AND MAX(partition_position) = 2
	AND COUNT(*) FILTER (WHERE high_value IS NULL) = 2
	AS all_tab_partitions_ok
FROM sys.all_tab_partitions
WHERE table_name IN ('PV_RANGE', 'PV_LIST', 'PV_HASH', 'PV_LIST_STR', 'PV_RANGE_DATE');

SELECT COUNT(*) = 0 AS reader_user_views_empty
FROM sys.user_part_tables
WHERE table_name IN ('PV_RANGE', 'PV_LIST', 'PV_HASH', 'PV_LIST_STR', 'PV_RANGE_DATE');
RESET ROLE;

SELECT COUNT(*) = 5
	AND COUNT(*) FILTER (WHERE status = 'VALID') = 5
	AND COUNT(*) FILTER (WHERE partitioning_type = 'RANGE') = 2
	AND COUNT(*) FILTER (WHERE partitioning_type = 'LIST') = 2
	AND COUNT(*) FILTER (WHERE partitioning_type = 'HASH') = 1
	AS dba_part_tables_ok
FROM sys.dba_part_tables
WHERE owner = 'PARTITION_VIEW_OWNER'
	AND table_name IN ('PV_RANGE', 'PV_LIST', 'PV_HASH', 'PV_LIST_STR', 'PV_RANGE_DATE');

SELECT COUNT(*) = 10
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_RANGE' AND partition_name = 'PV_RANGE_P1'
			AND partition_position = 1 AND high_value::TEXT = '10') = 1
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_LIST' AND partition_name = 'PV_LIST_P2'
			AND partition_position = 2 AND high_value::TEXT = '2') = 1
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_LIST_STR' AND partition_name = 'PV_LIST_STR_P1'
			AND partition_position = 1 AND high_value::TEXT = '''A''') = 1
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_RANGE_DATE' AND partition_name = 'PV_RANGE_DATE_P1'
			AND partition_position = 1 AND high_value::TEXT = '''2020-01-02''') = 1
	AND COUNT(*) FILTER (
		WHERE table_name = 'PV_HASH' AND high_value IS NULL) = 2
	AS dba_tab_partitions_ok
FROM sys.dba_tab_partitions
WHERE table_owner = 'PARTITION_VIEW_OWNER'
	AND table_name IN ('PV_RANGE', 'PV_LIST', 'PV_HASH', 'PV_LIST_STR', 'PV_RANGE_DATE');

DROP TABLE partition_view_owner_schema.pv_range;
DROP TABLE partition_view_owner_schema.pv_list;
DROP TABLE partition_view_owner_schema.pv_hash;
DROP TABLE partition_view_owner_schema.pv_list_str;
DROP TABLE partition_view_owner_schema.pv_range_date;
DROP SCHEMA partition_view_owner_schema;
DROP ROLE partition_view_reader;
DROP ROLE partition_view_owner;

CREATE TABLE TEST_ALL_TAB_COLUMNS (
    ID INT PRIMARY KEY,
    NAME VARCHAR2(50) NOT NULL,
    AGE NUMERIC(5,2),
    CREATE_TIME DATE
);

ANALYZE TEST_ALL_TAB_COLUMNS;

SELECT 
    TABLE_NAME,
    COLUMN_NAME,
    COLUMN_ID,
    DATA_TYPE,
    DATA_TYPE_MOD,
    DATA_LENGTH,
    DATA_PRECISION,
    DATA_SCALE,
    NULLABLE,
    DATA_DEFAULT,
    NUM_DISTINCT,
    LOW_VALUE,
    HIGH_VALUE,
    DENSITY,
    NUM_NULLS,
    NUM_BUCKETS,
    SAMPLE_SIZE,
    CHARACTER_SET_NAME,
    CHAR_COL_DECL_LENGTH,
    GLOBAL_STATS,
    USER_STATS,
    AVG_COL_LEN,
    CHAR_LENGTH,
    CHAR_USED,
    V80_FMT_IMAGE,
    DATA_UPGRADED,
    HISTOGRAM,
    DEFAULT_LENGTH,
    "COLLATION",
    IDENTITY_COLUMN,
    DEFAULT_ON_NULL
FROM SYS.ALL_TAB_COLUMNS
WHERE TABLE_NAME = 'TEST_ALL_TAB_COLUMNS'
AND OWNER = SYS.ORA_CASE_TRANS(CURRENT_SCHEMA::VARCHAR2)
ORDER BY COLUMN_ID;

\set ON_ERROR_STOP off
SELECT COLLATION_NAME FROM SYS.ALL_TAB_COLUMNS WHERE TABLE_NAME = 'TEST_ALL_TAB_COLUMNS';
\set ON_ERROR_STOP on

DROP TABLE IF EXISTS TEST_ALL_TAB_COLUMNS;

--
-- USER_* views and SYS_CONTEXT must work for roles whose names are not
-- plain lowercase identifiers.  They used to cast CURRENT_USER to regrole,
-- which parses the name as an identifier (or as an OID if it is all digits).
--
CREATE ROLE "1234567" NOLOGIN NOCREATEDB NOCREATEROLE;
CREATE ROLE "regress_Mixed-Case" LOGIN CREATEDB CREATEROLE;
GRANT CREATE ON SCHEMA public TO "1234567", "regress_Mixed-Case";
GRANT "regress_Mixed-Case" TO "1234567";
-- a table with a constraint, a function and a trigger owned by each role
SET ROLE "1234567";
CREATE TABLE test_numeric_role (id int PRIMARY KEY);
CREATE FUNCTION func_numeric_role(p int) RETURN int IS
BEGIN
	RETURN p;
END;
/
CREATE FUNCTION trgfunc_numeric_role() RETURNS trigger AS $$
BEGIN
	RETURN NEW;
END;
$$ LANGUAGE plpgsql;
/
CREATE TRIGGER trg_numeric_role BEFORE INSERT ON test_numeric_role
	FOR EACH ROW EXECUTE FUNCTION trgfunc_numeric_role();
RESET ROLE;
SET ROLE "regress_Mixed-Case";
CREATE TABLE test_mixed_role (id int PRIMARY KEY);
CREATE FUNCTION func_mixed_role(p int) RETURN int IS
BEGIN
	RETURN p;
END;
/
CREATE FUNCTION trgfunc_mixed_role() RETURNS trigger AS $$
BEGIN
	RETURN NEW;
END;
$$ LANGUAGE plpgsql;
/
CREATE TRIGGER trg_mixed_role BEFORE INSERT ON test_mixed_role
	FOR EACH ROW EXECUTE FUNCTION trgfunc_mixed_role();
RESET ROLE;
-- each role sees only its own objects
SET ROLE "1234567";
SELECT TABLE_NAME, CONSTRAINT_NAME, COLUMN_NAME, POSITION
FROM SYS.USER_CONS_COLUMNS ORDER BY 1, 2;
SELECT OBJECT_NAME, OBJECT_TYPE FROM SYS.USER_PROCEDURES ORDER BY 1;
SELECT NAME, TYPE, COUNT(*) > 0 AS has_text
FROM SYS.USER_SOURCE GROUP BY NAME, TYPE ORDER BY 1;
SELECT SYS_CONTEXT('USERENV', 'CURRENT_USERID') =
       (SELECT oid::text FROM pg_roles WHERE rolname = '1234567') AS userid_ok,
       SYS_CONTEXT('SYS_SESSION_ROLES', 'LOGIN') AS can_login,
       SYS_CONTEXT('SYS_SESSION_ROLES', 'CREATEROLE') AS can_createrole,
       SYS_CONTEXT('SYS_SESSION_ROLES', 'CREATEDB') AS can_createdb
FROM DUAL;
RESET ROLE;
SET ROLE "regress_Mixed-Case";
SELECT TABLE_NAME, CONSTRAINT_NAME, COLUMN_NAME, POSITION
FROM SYS.USER_CONS_COLUMNS ORDER BY 1, 2;
SELECT OBJECT_NAME, OBJECT_TYPE FROM SYS.USER_PROCEDURES ORDER BY 1;
SELECT NAME, TYPE, COUNT(*) > 0 AS has_text
FROM SYS.USER_SOURCE GROUP BY NAME, TYPE ORDER BY 1;
SELECT SYS_CONTEXT('USERENV', 'CURRENT_USERID') =
       (SELECT oid::text FROM pg_roles WHERE rolname = 'regress_Mixed-Case') AS userid_ok,
       SYS_CONTEXT('SYS_SESSION_ROLES', 'LOGIN') AS can_login,
       SYS_CONTEXT('SYS_SESSION_ROLES', 'CREATEROLE') AS can_createrole,
       SYS_CONTEXT('SYS_SESSION_ROLES', 'CREATEDB') AS can_createdb
FROM DUAL;
RESET ROLE;
-- session user and current user differ
SET SESSION AUTHORIZATION "1234567";
SET ROLE "regress_Mixed-Case";
SELECT SYS_CONTEXT('USERENV', 'SESSION_USERID') =
       (SELECT oid::text FROM pg_roles WHERE rolname = '1234567') AS session_userid_ok,
       SYS_CONTEXT('USERENV', 'PROXY_USERID') =
       (SELECT oid::text FROM pg_roles WHERE rolname = '1234567') AS proxy_userid_ok,
       SYS_CONTEXT('USERENV', 'CURRENT_USERID') =
       (SELECT oid::text FROM pg_roles WHERE rolname = 'regress_Mixed-Case') AS current_userid_ok
FROM DUAL;
RESET ROLE;
RESET SESSION AUTHORIZATION;
DROP OWNED BY "1234567", "regress_Mixed-Case";
DROP ROLE "1234567";
DROP ROLE "regress_Mixed-Case";
-- ALL_SEQUENCES must follow the current user's schema and sequence privileges.
\pset format unaligned
CREATE USER regress_ora_seq_1;
CREATE USER regress_ora_seq_2;
CREATE SCHEMA regress_ora_seq_1 AUTHORIZATION regress_ora_seq_1;
CREATE SCHEMA regress_ora_seq_2 AUTHORIZATION regress_ora_seq_2;

SET SESSION AUTHORIZATION regress_ora_seq_1;
CREATE SEQUENCE regress_ora_seq_1.visible_seq_1 START WITH 101 NOCACHE;
SELECT nextval('regress_ora_seq_1.visible_seq_1');
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_ora_seq_2;
CREATE SEQUENCE regress_ora_seq_2.visible_seq_2 START WITH 201 NOCACHE;
SELECT nextval('regress_ora_seq_2.visible_seq_2');
SELECT sequence_owner, sequence_name, last_number FROM all_sequences
WHERE sequence_name IN ('visible_seq_1', 'visible_seq_2') ORDER BY sequence_name;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_ora_seq_1;
SELECT sequence_owner, sequence_name, last_number FROM all_sequences
WHERE sequence_name IN ('visible_seq_1', 'visible_seq_2') ORDER BY sequence_name;
GRANT SELECT ON SEQUENCE regress_ora_seq_1.visible_seq_1 TO regress_ora_seq_2;
RESET SESSION AUTHORIZATION;

SET SESSION AUTHORIZATION regress_ora_seq_2;
SELECT sequence_name FROM all_sequences
WHERE sequence_name = 'visible_seq_1';
RESET SESSION AUTHORIZATION;

GRANT USAGE ON SCHEMA regress_ora_seq_1 TO regress_ora_seq_2;
SET SESSION AUTHORIZATION regress_ora_seq_2;
SELECT sequence_owner, sequence_name, last_number FROM all_sequences
WHERE sequence_name IN ('visible_seq_1', 'visible_seq_2') ORDER BY sequence_name;
RESET SESSION AUTHORIZATION;

REVOKE SELECT ON SEQUENCE regress_ora_seq_1.visible_seq_1 FROM regress_ora_seq_2;
SET SESSION AUTHORIZATION regress_ora_seq_2;
SELECT sequence_name FROM all_sequences
WHERE sequence_name IN ('visible_seq_1', 'visible_seq_2') ORDER BY sequence_name;
RESET SESSION AUTHORIZATION;

DROP SEQUENCE regress_ora_seq_1.visible_seq_1;
DROP SEQUENCE regress_ora_seq_2.visible_seq_2;
DROP SCHEMA regress_ora_seq_1;
DROP SCHEMA regress_ora_seq_2;
DROP USER regress_ora_seq_1;
DROP USER regress_ora_seq_2;

-- Package source is available line by line, subject to schema and package access.
CREATE USER regress_ora_source_owner;
CREATE USER regress_ora_source_reader;
CREATE SCHEMA regress_ora_source AUTHORIZATION regress_ora_source_owner;
SET SESSION AUTHORIZATION regress_ora_source_owner;
CREATE TABLE regress_ora_source.source_row(id int, label varchar(10));
CREATE PACKAGE regress_ora_source.source_pkg IS
  item regress_ora_source.source_row%ROWTYPE;
  FUNCTION get_row(item regress_ora_source.source_row%ROWTYPE)
    RETURN regress_ora_source.source_row%ROWTYPE;
  PROCEDURE add_row(item regress_ora_source.source_row%ROWTYPE);
END;
/
CREATE PACKAGE BODY regress_ora_source.source_pkg IS
  FUNCTION get_row(item regress_ora_source.source_row%ROWTYPE)
    RETURN regress_ora_source.source_row%ROWTYPE IS
  BEGIN
    RETURN item;
  END;
  PROCEDURE add_row(item regress_ora_source.source_row%ROWTYPE) IS
  BEGIN
    INSERT INTO regress_ora_source.source_row VALUES item;
  END;
END;
/
SELECT line, text FROM all_source WHERE name = 'source_pkg' AND type = 'package' ORDER BY line;
SELECT line, text FROM all_source WHERE name = 'source_pkg' AND type = 'package body' ORDER BY line;
SELECT 'ALL_SOURCE' AS source_view, count(*) AS lines FROM all_source WHERE name = 'SOURCE_PKG'
UNION ALL
SELECT 'DBA_SOURCE', count(*) FROM dba_source WHERE name = 'SOURCE_PKG'
UNION ALL
SELECT 'USER_SOURCE', count(*) FROM user_source WHERE 'SOURCE_PKG' = name
ORDER BY source_view;
SELECT type, line, text FROM user_source WHERE name = 'SOURCE_PKG' AND line = 1 ORDER BY type;
GRANT EXECUTE ON PACKAGE regress_ora_source.source_pkg TO regress_ora_source_reader;
RESET SESSION AUTHORIZATION;
SELECT type, line, text FROM dba_source WHERE name = 'SOURCE_PKG' AND line = 1 ORDER BY type;

SET SESSION AUTHORIZATION regress_ora_source_reader;
SELECT DISTINCT type FROM all_source WHERE name = 'SOURCE_PKG' ORDER BY type;
SELECT DISTINCT type FROM dba_source WHERE name = 'SOURCE_PKG' ORDER BY type;
SELECT DISTINCT type FROM user_source WHERE name = 'SOURCE_PKG' ORDER BY type;
RESET SESSION AUTHORIZATION;

GRANT USAGE ON SCHEMA regress_ora_source TO regress_ora_source_reader;
SET SESSION AUTHORIZATION regress_ora_source_reader;
SELECT DISTINCT type FROM all_source WHERE name = 'source_pkg' ORDER BY type;
RESET SESSION AUTHORIZATION;

REVOKE EXECUTE ON PACKAGE regress_ora_source.source_pkg FROM regress_ora_source_reader;
SET SESSION AUTHORIZATION regress_ora_source_reader;
SELECT DISTINCT type FROM all_source WHERE name = 'source_pkg' ORDER BY type;
RESET SESSION AUTHORIZATION;

DROP PACKAGE regress_ora_source.source_pkg;
DROP TABLE regress_ora_source.source_row;
DROP SCHEMA regress_ora_source;
DROP USER regress_ora_source_reader;
DROP USER regress_ora_source_owner;
\pset format aligned
