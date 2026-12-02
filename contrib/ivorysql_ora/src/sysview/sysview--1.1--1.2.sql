/*
 * ivorysql_ora 1.1 -> 1.2: fix the *_CONS_COLUMNS row semantics.
 * 1.1 synthesized "<table>_<column>_NOT_NULL" rows from pg_attribute and, in
 * DBA_CONS_COLUMNS, did not exclude system columns or primary-key columns.
 * All three views now report the real constraint names and one row per
 * constraint column, including exclusion constraints and CHECK constraints
 * on foreign tables.  Column names, order and types are unchanged from 1.1,
 * so CREATE OR REPLACE VIEW keeps the owner, ACLs, comments, pg_init_privs
 * and dependent objects; only reloptions are reset (restored below).
 * VARCHAR2 is taken from the existing views because nls_length_semantics
 * selects sys.oravarcharbyte or sys.oravarcharchar; the name does not exist in pg mode.
 */
DO $upgrade$
DECLARE
    v_strtype text;
    v_user_options text[];
    v_dba_options text[];
    v_all_options text[];
    v_views text[] := ARRAY['sys.user_cons_columns', 'sys.dba_cons_columns',
                            'sys.all_cons_columns'];
    v_view text;
    v_options text[];
BEGIN
    SELECT pg_catalog.format('%I.%I', n.nspname, t.typname) INTO STRICT v_strtype
      FROM pg_catalog.pg_attribute a
      JOIN pg_catalog.pg_type t ON t.oid = a.atttypid
      JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace
     WHERE a.attrelid = 'sys.user_cons_columns'::pg_catalog.regclass
       AND a.attname = 'owner';
    SELECT reloptions INTO v_user_options FROM pg_catalog.pg_class WHERE oid = 'sys.user_cons_columns'::pg_catalog.regclass;
    SELECT reloptions INTO v_dba_options FROM pg_catalog.pg_class WHERE oid = 'sys.dba_cons_columns'::pg_catalog.regclass;
    SELECT reloptions INTO v_all_options FROM pg_catalog.pg_class WHERE oid = 'sys.all_cons_columns'::pg_catalog.regclass;

    EXECUTE pg_catalog.format($view$
CREATE OR REPLACE VIEW SYS.USER_CONS_COLUMNS AS
SELECT
    SYS.ORA_CASE_TRANS(pg_catalog.pg_get_userbyid(cls.relowner)::%1$s)::%1$s(128) AS owner,
    SYS.ORA_CASE_TRANS(cls.relname::%1$s)::%1$s(128)                              AS table_name,
    SYS.ORA_CASE_TRANS(con.conname::%1$s)::%1$s(128)                              AS constraint_name,
    SYS.ORA_CASE_TRANS(attr.attname::%1$s)::%1$s(128)                             AS column_name,
    pos.pos::sys.number                                                          AS position
FROM pg_catalog.pg_constraint con
JOIN pg_catalog.pg_class cls      ON con.conrelid = cls.oid
JOIN pg_catalog.pg_namespace nsp  ON cls.relnamespace = nsp.oid
CROSS JOIN LATERAL pg_catalog.unnest(con.conkey) WITH ORDINALITY AS pos(attnum, pos)
JOIN pg_catalog.pg_attribute attr ON attr.attrelid = cls.oid AND attr.attnum = pos.attnum
WHERE con.contype IN ('p', 'u', 'f', 'c', 'n', 'x')
  AND cls.relowner = CURRENT_USER::pg_catalog.regrole
  AND nsp.nspname NOT IN ('pg_catalog', 'information_schema', 'pg_toast')
  AND cls.relkind IN ('r', 'v', 'm', 'p', 'f')
  AND attr.attnum > 0 AND NOT attr.attisdropped
  AND (con.contype <> 'n' OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_constraint pk
        WHERE pk.conrelid = cls.oid AND pk.contype = 'p'
          AND pk.conkey && ARRAY[attr.attnum]))
ORDER BY owner, table_name, constraint_name, position;
$view$, v_strtype);

    EXECUTE pg_catalog.format($view$
CREATE OR REPLACE VIEW sys.dba_cons_columns AS
SELECT
    SYS.ORA_CASE_TRANS(pg_catalog.pg_get_userbyid(cls.relowner)::%1$s(128)) AS owner,
    SYS.ORA_CASE_TRANS(con.conname::%1$s(128))                              AS constraint_name,
    SYS.ORA_CASE_TRANS(cls.relname::%1$s(128))                              AS table_name,
    SYS.ORA_CASE_TRANS(attr.attname::%1$s(128))                             AS column_name,
    pos.pos::sys.number                                                          AS position
FROM pg_catalog.pg_constraint con
JOIN pg_catalog.pg_class cls      ON con.conrelid = cls.oid
JOIN pg_catalog.pg_namespace nsp  ON cls.relnamespace = nsp.oid
CROSS JOIN LATERAL pg_catalog.unnest(con.conkey) WITH ORDINALITY AS pos(attnum, pos)
JOIN pg_catalog.pg_attribute attr ON attr.attrelid = cls.oid AND attr.attnum = pos.attnum
WHERE con.contype IN ('p', 'u', 'f', 'c', 'n', 'x')
  AND nsp.nspname NOT IN ('pg_catalog', 'information_schema', 'pg_toast')
  AND cls.relkind IN ('r', 'v', 'm', 'p', 'f')
  AND attr.attnum > 0 AND NOT attr.attisdropped
  AND (con.contype <> 'n' OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_constraint pk
        WHERE pk.conrelid = cls.oid AND pk.contype = 'p'
          AND pk.conkey && ARRAY[attr.attnum]))
ORDER BY owner, table_name, constraint_name, position;
$view$, v_strtype);

    EXECUTE pg_catalog.format($view$
CREATE OR REPLACE VIEW SYS.all_cons_columns AS
SELECT
    SYS.ORA_CASE_TRANS(pg_catalog.pg_get_userbyid(cls.relowner)::%1$s(128)) AS owner,
    SYS.ORA_CASE_TRANS(con.conname::%1$s(128))                              AS constraint_name,
    SYS.ORA_CASE_TRANS(cls.relname::%1$s(128))                              AS table_name,
    SYS.ORA_CASE_TRANS(attr.attname::%1$s(4000))                            AS column_name,
    pos.pos::sys.number                                                          AS position
FROM pg_catalog.pg_constraint con
JOIN pg_catalog.pg_class cls      ON con.conrelid = cls.oid
JOIN pg_catalog.pg_namespace nsp  ON cls.relnamespace = nsp.oid
CROSS JOIN LATERAL pg_catalog.unnest(con.conkey) WITH ORDINALITY AS pos(attnum, pos)
JOIN pg_catalog.pg_attribute attr ON attr.attrelid = cls.oid AND attr.attnum = pos.attnum
WHERE con.contype IN ('p', 'u', 'f', 'c', 'n', 'x')
  AND nsp.nspname NOT IN ('pg_catalog', 'information_schema', 'pg_toast')
  AND cls.relkind IN ('r', 'v', 'm', 'p', 'f')
  AND attr.attnum > 0 AND NOT attr.attisdropped
  AND pg_catalog.has_schema_privilege(nsp.oid, 'USAGE')
  AND pg_catalog.has_table_privilege(cls.oid, 'SELECT')
  AND (con.contype <> 'n' OR NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_constraint pk
        WHERE pk.conrelid = cls.oid AND pk.contype = 'p'
          AND pk.conkey && ARRAY[attr.attnum]))
ORDER BY owner, table_name, constraint_name, position;
$view$, v_strtype);

    /* CREATE OR REPLACE VIEW resets reloptions; restore them. */
    FOREACH v_view IN ARRAY v_views LOOP
        v_options := CASE v_view WHEN 'sys.user_cons_columns' THEN v_user_options
                                 WHEN 'sys.dba_cons_columns' THEN v_dba_options
                                 ELSE v_all_options END;
        IF v_options IS NOT NULL AND pg_catalog.array_length(v_options, 1) > 0 THEN
            EXECUTE pg_catalog.format('ALTER VIEW %s SET (%s)', v_view,
                                      pg_catalog.array_to_string(v_options, ', '));
        END IF;
    END LOOP;
END
$upgrade$;
