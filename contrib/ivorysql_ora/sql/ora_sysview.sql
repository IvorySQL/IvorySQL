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

-- The three *_CONS_COLUMNS views must report one row per constraint column:
-- no synthesized duplicate for a NOT NULL column that a primary key already
-- covers, and no system column reported as a NOT NULL constraint.
CREATE TABLE t_cons_consistency (
    a INT PRIMARY KEY,
    b INT NOT NULL,
    c INT,
    d INT CONSTRAINT nn_d NOT NULL,
    e INT CHECK (e > 0)
);

SELECT constraint_name, table_name, column_name, position
FROM sys.dba_cons_columns
WHERE table_name = 'T_CONS_CONSISTENCY'
ORDER BY constraint_name, position;

-- Compare by column name, not SELECT *: USER_CONS_COLUMNS keeps its 1.1
-- column order (owner, table_name, constraint_name, column_name, position),
-- so a positional comparison would report the column order as a row
-- difference.
SELECT 'dba_minus_all' AS diff, * FROM (
    SELECT constraint_name, table_name, column_name, position
    FROM sys.dba_cons_columns WHERE table_name = 'T_CONS_CONSISTENCY'
    EXCEPT ALL
    SELECT constraint_name, table_name, column_name, position
    FROM sys.all_cons_columns WHERE table_name = 'T_CONS_CONSISTENCY'
) s
UNION ALL
SELECT 'all_minus_dba' AS diff, * FROM (
    SELECT constraint_name, table_name, column_name, position
    FROM sys.all_cons_columns WHERE table_name = 'T_CONS_CONSISTENCY'
    EXCEPT ALL
    SELECT constraint_name, table_name, column_name, position
    FROM sys.dba_cons_columns WHERE table_name = 'T_CONS_CONSISTENCY'
) s
UNION ALL
SELECT 'dba_minus_user' AS diff, * FROM (
    SELECT constraint_name, table_name, column_name, position
    FROM sys.dba_cons_columns WHERE table_name = 'T_CONS_CONSISTENCY'
    EXCEPT ALL
    SELECT constraint_name, table_name, column_name, position
    FROM sys.user_cons_columns WHERE table_name = 'T_CONS_CONSISTENCY'
) s
UNION ALL
SELECT 'user_minus_dba' AS diff, * FROM (
    SELECT constraint_name, table_name, column_name, position
    FROM sys.user_cons_columns WHERE table_name = 'T_CONS_CONSISTENCY'
    EXCEPT ALL
    SELECT constraint_name, table_name, column_name, position
    FROM sys.dba_cons_columns WHERE table_name = 'T_CONS_CONSISTENCY'
) s
ORDER BY diff;

-- The 1.2 definitions keep the column names, order and types the 1.1 views
-- had.  That is what lets the 1.1 -> 1.2 upgrade use CREATE OR REPLACE VIEW
-- and keep ACLs, comments and dependent objects instead of dropping them.
SELECT c.relname AS view_name, a.attnum, a.attname,
       pg_catalog.format_type(a.atttypid, a.atttypmod) AS column_type
FROM pg_catalog.pg_attribute a
JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'sys'
  AND c.relname IN ('user_cons_columns', 'all_cons_columns',
                    'dba_cons_columns')
  AND a.attnum > 0 AND NOT a.attisdropped
ORDER BY c.relname, a.attnum;

-- Replay the 1.1 -> 1.2 upgrade script on the installed views.  The upgrade
-- replaces the same definitions with CREATE OR REPLACE VIEW, so a shape or
-- definition drift between sysview--1.0.sql and the upgrade fails here.
\getenv abs_srcdir PG_ABS_SRCDIR
\set upgrade_script :abs_srcdir '/src/sysview/sysview--1.1--1.2.sql'
\set ECHO none
\i :upgrade_script
\set ECHO all

SELECT c.relname AS view_name, a.attnum, a.attname,
       pg_catalog.format_type(a.atttypid, a.atttypmod) AS column_type
FROM pg_catalog.pg_attribute a
JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'sys'
  AND c.relname IN ('user_cons_columns', 'all_cons_columns',
                    'dba_cons_columns')
  AND a.attnum > 0 AND NOT a.attisdropped
ORDER BY c.relname, a.attnum;

-- Exclusion constraints ('x') have key columns in pg_constraint too.  The
-- 1.1 ALL_CONS_COLUMNS filter dropped them while DBA/USER listed them; all
-- three views report them now.
CREATE TABLE t_cons_excl (
    a INT,
    CONSTRAINT ex_cons_excl EXCLUDE USING btree (a WITH =)
);

SELECT view_name, table_name, constraint_name, column_name, position
FROM (
    SELECT 'dba' AS view_name, table_name, constraint_name, column_name, position
    FROM sys.dba_cons_columns
    WHERE table_name = 'T_CONS_EXCL'
    UNION ALL
    SELECT 'all', table_name, constraint_name, column_name, position
    FROM sys.all_cons_columns
    WHERE table_name = 'T_CONS_EXCL'
    UNION ALL
    SELECT 'user', table_name, constraint_name, column_name, position
    FROM sys.user_cons_columns
    WHERE table_name = 'T_CONS_EXCL'
) s
ORDER BY view_name, constraint_name, column_name, position;

-- CHECK constraints on foreign tables are ordinary table constraints.  The
-- 1.1 USER_CONS_COLUMNS listed owned ones; all three views do now so that
-- DBA/ALL stay supersets of USER.
CREATE FOREIGN DATA WRAPPER t_cons_fdw;
CREATE SERVER t_cons_srv FOREIGN DATA WRAPPER t_cons_fdw;
CREATE FOREIGN TABLE t_cons_ft (
    a INT CONSTRAINT ck_cons_ft CHECK (a > 0)
) SERVER t_cons_srv;

SELECT view_name, table_name, constraint_name, column_name, position
FROM (
    SELECT 'dba' AS view_name, table_name, constraint_name, column_name, position
    FROM sys.dba_cons_columns
    WHERE table_name = 'T_CONS_FT'
    UNION ALL
    SELECT 'all', table_name, constraint_name, column_name, position
    FROM sys.all_cons_columns
    WHERE table_name = 'T_CONS_FT'
    UNION ALL
    SELECT 'user', table_name, constraint_name, column_name, position
    FROM sys.user_cons_columns
    WHERE table_name = 'T_CONS_FT'
) s
ORDER BY view_name, constraint_name, column_name, position;

DROP FOREIGN TABLE t_cons_ft;
DROP SERVER t_cons_srv;
DROP FOREIGN DATA WRAPPER t_cons_fdw;
DROP TABLE t_cons_excl;

-- Composite keys keep one row per key column and dropped columns disappear.
CREATE TABLE t_cons_comp (
    k1 INT,
    k2 INT,
    v INT NOT NULL,
    dropme INT NOT NULL,
    CONSTRAINT pk_cons_comp PRIMARY KEY (k1, k2),
    CONSTRAINT uq_cons_comp UNIQUE (k2, v)
);
ALTER TABLE t_cons_comp DROP COLUMN dropme;

-- Partitioned tables expose the constraints of the parent and the NOT NULL
-- columns of the partition, without system or duplicate NOT NULL rows.
CREATE TABLE t_cons_part (
    id INT PRIMARY KEY,
    label VARCHAR2(20) NOT NULL
) PARTITION BY RANGE (id);
CREATE TABLE t_cons_part_1 PARTITION OF t_cons_part
    FOR VALUES FROM (1) TO (100);

SELECT table_name, constraint_name, column_name, position
FROM sys.dba_cons_columns
WHERE table_name IN ('T_CONS_COMP', 'T_CONS_PART', 'T_CONS_PART_1')
ORDER BY table_name, constraint_name, position;

SELECT 'dba_minus_all' AS diff, * FROM (
    SELECT constraint_name, table_name, column_name, position
    FROM sys.dba_cons_columns
    WHERE table_name IN ('T_CONS_COMP', 'T_CONS_PART', 'T_CONS_PART_1')
    EXCEPT ALL
    SELECT constraint_name, table_name, column_name, position
    FROM sys.all_cons_columns
    WHERE table_name IN ('T_CONS_COMP', 'T_CONS_PART', 'T_CONS_PART_1')
) s
UNION ALL
SELECT 'all_minus_dba' AS diff, * FROM (
    SELECT constraint_name, table_name, column_name, position
    FROM sys.all_cons_columns
    WHERE table_name IN ('T_CONS_COMP', 'T_CONS_PART', 'T_CONS_PART_1')
    EXCEPT ALL
    SELECT constraint_name, table_name, column_name, position
    FROM sys.dba_cons_columns
    WHERE table_name IN ('T_CONS_COMP', 'T_CONS_PART', 'T_CONS_PART_1')
) s
UNION ALL
SELECT 'dba_minus_user' AS diff, * FROM (
    SELECT constraint_name, table_name, column_name, position
    FROM sys.dba_cons_columns
    WHERE table_name IN ('T_CONS_COMP', 'T_CONS_PART', 'T_CONS_PART_1')
    EXCEPT ALL
    SELECT constraint_name, table_name, column_name, position
    FROM sys.user_cons_columns
    WHERE table_name IN ('T_CONS_COMP', 'T_CONS_PART', 'T_CONS_PART_1')
) s
UNION ALL
SELECT 'user_minus_dba' AS diff, * FROM (
    SELECT constraint_name, table_name, column_name, position
    FROM sys.user_cons_columns
    WHERE table_name IN ('T_CONS_COMP', 'T_CONS_PART', 'T_CONS_PART_1')
    EXCEPT ALL
    SELECT constraint_name, table_name, column_name, position
    FROM sys.dba_cons_columns
    WHERE table_name IN ('T_CONS_COMP', 'T_CONS_PART', 'T_CONS_PART_1')
) s
ORDER BY diff;

DROP TABLE t_cons_part;
DROP TABLE t_cons_comp;
DROP TABLE t_cons_consistency;

-- ALL_TAB_COLUMNS
DROP TABLE IF EXISTS TEST_ALL_TAB_COLUMNS;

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
