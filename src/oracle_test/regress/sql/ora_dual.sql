--
-- SYS.DUAL protection (issue #3489)
--
-- SYS.DUAL is a fixed one-row table created by initdb for Oracle
-- compatibility.  DML on it is rejected by the ora_dual_read_only trigger,
-- and DROP, RENAME and SET SCHEMA are refused by RemoveRelations() and the
-- rename/namespace paths.  A user table of the same name elsewhere stays
-- fully manageable.
--

-- 1. The fixed one-row table is readable, qualified and unqualified
SELECT * FROM dual;
SELECT * FROM sys.dual;

-- 2. DML is rejected by the read-only trigger
INSERT INTO dual VALUES ('Y');
UPDATE dual SET dummy = 'Y';
DELETE FROM dual;
TRUNCATE dual;

-- 3. DROP is refused, both unqualified (resolved through the implicit sys
-- schema in Oracle mode) and schema-qualified
DROP TABLE dual;
DROP TABLE sys.dual;

-- 4. IF EXISTS does not bypass the protection while the table exists
DROP TABLE IF EXISTS sys.dual;
DROP TABLE IF EXISTS dual;

-- 5. Neither does CASCADE
DROP TABLE dual CASCADE;
DROP TABLE sys.dual CASCADE;

-- 6. A multi-object DROP fails as a whole, without dropping anything, even
-- when an ordinary table is listed before sys.dual
CREATE TABLE public.ora_dual_multi (a int);
INSERT INTO public.ora_dual_multi VALUES (1);
DROP TABLE public.ora_dual_multi, sys.dual;
SELECT * FROM public.ora_dual_multi;
SELECT * FROM sys.dual;
DROP TABLE public.ora_dual_multi;

-- 7. RENAME and SET SCHEMA are refused as well
ALTER TABLE dual RENAME TO ora_dual_renamed;
ALTER TABLE sys.dual RENAME TO ora_dual_renamed;
ALTER TABLE dual SET SCHEMA public;
ALTER TABLE sys.dual SET SCHEMA public;

-- 8. IF EXISTS on a name that does not exist stays silent
DROP TABLE IF EXISTS sys.ora_dual_nonexistent;

-- 9. A user table literally named dual in another schema is not protected:
-- it can be created, renamed, moved to another schema and dropped
CREATE TABLE public.dual (a int);
ALTER TABLE public.dual RENAME TO dual_renamed;
CREATE SCHEMA ora_dual_schema;
ALTER TABLE public.dual_renamed SET SCHEMA ora_dual_schema;
ALTER TABLE ora_dual_schema.dual_renamed RENAME TO dual;
DROP TABLE ora_dual_schema.dual;
DROP SCHEMA ora_dual_schema;

-- 10. None of the refusals changed anything
SELECT * FROM dual;
SELECT n.nspname, c.relkind
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
 WHERE c.relname = 'dual';
