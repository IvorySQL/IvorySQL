SET ivorysql.compatible_mode = oracle;

-- Issue #2407: Oracle-compatible SYS.USER_OBJECTS view
CREATE TABLE ora_uobj_tbl (id int);
CREATE INDEX ora_uobj_idx ON ora_uobj_tbl (id);
CREATE VIEW ora_uobj_vw AS SELECT id FROM ora_uobj_tbl;
CREATE SEQUENCE ora_uobj_seq;
CREATE FUNCTION ora_uobj_fn(x int) RETURN int IS
BEGIN
    RETURN x + 1;
END;
/

SELECT object_name, object_type, status, temporary
FROM user_objects
WHERE object_name LIKE 'ORA_UOBJ_%'
ORDER BY object_name;

DROP FUNCTION ora_uobj_fn(int);
DROP SEQUENCE ora_uobj_seq;
DROP VIEW ora_uobj_vw;
DROP TABLE ora_uobj_tbl;
