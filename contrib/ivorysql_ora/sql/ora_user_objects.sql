SET ivorysql.compatible_mode = oracle;

-- Issue #2407: Oracle-compatible SYS.USER_OBJECTS view
CREATE TABLE ora_uobj_tbl (id int);
CREATE TEMP TABLE ora_uobj_tmp (id int);
CREATE INDEX ora_uobj_idx ON ora_uobj_tbl (id);
CREATE VIEW ora_uobj_vw AS SELECT id FROM ora_uobj_tbl;
CREATE SEQUENCE ora_uobj_seq;
CREATE FUNCTION ora_uobj_fn(x int) RETURN int IS
BEGIN
    RETURN x + 1;
END;
/
CREATE PROCEDURE ora_uobj_proc IS
BEGIN
    NULL;
END;
/

SELECT object_name, object_type, status, temporary
FROM user_objects
WHERE object_name LIKE 'ORA_UOBJ_%'
ORDER BY object_name;

-- Verify PUBLIC access and owner isolation for another user
CREATE USER regress_ora_uobj_other;
SET SESSION AUTHORIZATION regress_ora_uobj_other;
SELECT object_name, object_type
FROM user_objects
WHERE object_name LIKE 'ORA_UOBJ_%'
ORDER BY object_name;
RESET SESSION AUTHORIZATION;
DROP USER regress_ora_uobj_other;

DROP PROCEDURE ora_uobj_proc;
DROP FUNCTION ora_uobj_fn(int);
DROP SEQUENCE ora_uobj_seq;
DROP VIEW ora_uobj_vw;
DROP TABLE ora_uobj_tmp;
DROP TABLE ora_uobj_tbl;
