--
-- Tests for WITH READ ONLY views (Oracle compatibility)
--

CREATE TABLE t_ro (a int, b varchar2(100));
INSERT INTO t_ro VALUES (1, 'hello'), (2, 'world');

-- 1. Basic WITH READ ONLY view: SELECT succeeds, DML fails
CREATE VIEW ro_view AS SELECT * FROM t_ro WITH READ ONLY;
SELECT * FROM ro_view ORDER BY a;

INSERT INTO ro_view VALUES (3, 'fail');
UPDATE ro_view SET b = 'fail' WHERE a = 1;
DELETE FROM ro_view WHERE a = 1;

-- 2. CREATE OR REPLACE behaviour across the read-only boundary
-- 2a. Column-compatible replace WITH READ ONLY: DML is still blocked
CREATE OR REPLACE VIEW ro_view AS SELECT a, b FROM t_ro WITH READ ONLY;
INSERT INTO ro_view VALUES (3, 'fail');

-- 2b. Replacing WITHOUT WITH READ ONLY clears read_only reloption: view becomes writable
CREATE OR REPLACE VIEW ro_view AS SELECT a, b FROM t_ro;
INSERT INTO ro_view VALUES (3, 'now_writable');
SELECT * FROM ro_view ORDER BY a;
DELETE FROM t_ro WHERE a = 3;

-- Restore ro_view as read-only for subsequent tests
CREATE OR REPLACE VIEW ro_view AS SELECT a, b FROM t_ro WITH READ ONLY;

-- 3. Plain view (no WITH READ ONLY) remains updatable
CREATE VIEW writable_view AS SELECT * FROM t_ro;
INSERT INTO writable_view VALUES (3, 'ok');
SELECT * FROM writable_view ORDER BY a;

-- 4. WITH READ ONLY and WITH CHECK OPTION are mutually exclusive
CREATE VIEW bad_view AS SELECT * FROM t_ro WITH CHECK OPTION WITH READ ONLY;
CREATE VIEW bad_view AS SELECT * FROM t_ro WITH READ ONLY WITH CHECK OPTION;

-- 5. WITH READ ONLY on RECURSIVE VIEW is allowed
CREATE RECURSIVE VIEW ro_recursive_view (a) AS
    SELECT 1
    UNION ALL
    SELECT a + 1 FROM ro_recursive_view WHERE a < 3
WITH READ ONLY;
SELECT * FROM ro_recursive_view ORDER BY a;
INSERT INTO ro_recursive_view VALUES (99);

-- 6. FORCE VIEW with WITH READ ONLY
-- Create while base table does not yet exist
CREATE FORCE VIEW force_ro_view AS SELECT * FROM nonexistent_for_ro WITH READ ONLY;
-- Create the base table and compile the force view
CREATE TABLE nonexistent_for_ro (a int, b varchar2(100));
ALTER VIEW force_ro_view COMPILE;
-- DML must be blocked after compilation
INSERT INTO force_ro_view VALUES (1, 'fail');

-- 7. Verify reloptions stores read_only (including force view)
SELECT relname, reloptions
FROM pg_class
WHERE relname IN ('ro_view', 'writable_view', 'ro_recursive_view', 'force_ro_view')
ORDER BY relname;

-- 8. MERGE with INSERT action against WITH READ ONLY view must fail
MERGE INTO ro_view USING (SELECT 4 AS a, 'merge_ins' AS b) src
ON (ro_view.a = src.a)
WHEN NOT MATCHED THEN INSERT VALUES (src.a, src.b);

-- 9. MERGE with UPDATE action against WITH READ ONLY view must fail
MERGE INTO ro_view USING (SELECT 1 AS a, 'merge_upd' AS b) src
ON (ro_view.a = src.a)
WHEN MATCHED THEN UPDATE SET b = src.b;

-- 10. MERGE with both UPDATE and INSERT against WITH READ ONLY view must fail
MERGE INTO ro_view USING (SELECT 1 AS a, 'test' AS b) src
ON (ro_view.a = src.a)
WHEN MATCHED THEN UPDATE SET b = src.b
WHEN NOT MATCHED THEN INSERT VALUES (src.a, src.b);

-- 11. Updatability metadata: WITH READ ONLY views (and views built on top of them)
-- must report non-updatable in pg_relation_is_updatable(), pg_column_is_updatable(),
-- and information_schema.views / information_schema.columns.
CREATE VIEW view_over_ro AS SELECT a, b FROM ro_view;
SELECT pg_relation_is_updatable('ro_view'::regclass, false) AS ro_rel,
       pg_relation_is_updatable('ro_view'::regclass, true) AS ro_rel_trig,
       pg_relation_is_updatable('view_over_ro'::regclass, false) AS over_ro_rel,
       pg_relation_is_updatable('writable_view'::regclass, false) AS writable_rel,
       pg_column_is_updatable('ro_view'::regclass, 1::smallint, false) AS ro_col,
       pg_column_is_updatable('view_over_ro'::regclass, 1::smallint, false) AS over_ro_col,
       pg_column_is_updatable('writable_view'::regclass, 1::smallint, false) AS writable_col;

SELECT table_name, is_updatable, is_insertable_into
FROM information_schema.views
WHERE table_name IN ('ro_view', 'view_over_ro', 'writable_view')
ORDER BY table_name;

SELECT table_name, column_name, is_updatable
FROM information_schema.columns
WHERE table_name IN ('ro_view', 'view_over_ro', 'writable_view')
ORDER BY table_name, column_name;

-- 12. Mutual exclusion between read_only and check_option via WITH (...) and ALTER VIEW
CREATE VIEW bad_opt1 WITH (check_option = local) AS SELECT a, b FROM t_ro WITH READ ONLY;
CREATE VIEW bad_opt2 WITH (read_only = true) AS SELECT a, b FROM t_ro WITH CHECK OPTION;
CREATE VIEW bad_opt3 WITH (read_only = true, check_option = local) AS SELECT a, b FROM t_ro;
CREATE VIEW bad_opt4 WITH (read_only = yes, check_option = local) AS SELECT a, b FROM t_ro;
CREATE VIEW bad_opt5 WITH (read_only = 'yes', check_option = local) AS SELECT a, b FROM t_ro;
CREATE VIEW bad_opt6 WITH (read_only = 1, check_option = local) AS SELECT a, b FROM t_ro;
CREATE VIEW bad_opt7 WITH (read_only = y, check_option = local) AS SELECT a, b FROM t_ro;
CREATE VIEW bad_opt_invalid WITH (read_only = 'invalid', check_option = local) AS SELECT a, b FROM t_ro;
CREATE FORCE VIEW bad_force_opt WITH (check_option = local) AS SELECT * FROM nonexistent_for_ro_opt WITH READ ONLY;

-- read_only = false / no does not conflict with check_option
CREATE VIEW ro_false_ck WITH (read_only = false) AS SELECT a, b FROM t_ro WITH CHECK OPTION;
SELECT relname, reloptions FROM pg_class WHERE relname = 'ro_false_ck';
CREATE VIEW ro_no_ck WITH (read_only = no, check_option = local) AS SELECT a, b FROM t_ro;
SELECT relname, reloptions FROM pg_class WHERE relname = 'ro_no_ck';

-- ALTER VIEW must also enforce mutual exclusion across all boolean reloption spellings
ALTER VIEW ro_view SET (check_option = local);
CREATE VIEW ck_view AS SELECT a, b FROM t_ro WHERE a > 0 WITH CHECK OPTION;
ALTER VIEW ck_view SET (read_only = true);
ALTER VIEW ck_view SET (read_only = yes);
ALTER VIEW ck_view SET (read_only = '1');
-- Setting read_only = false / 'no' on a check_option view is allowed, and retained
-- non-true spellings must not break unrelated ALTERs
ALTER VIEW ck_view SET (read_only = false);
ALTER VIEW ck_view SET (read_only = 'no');
ALTER VIEW ck_view SET (security_barrier = true);
-- Clearing read_only allows setting check_option, and clearing check_option allows setting read_only
ALTER VIEW ro_view RESET (read_only);
SELECT pg_relation_is_updatable('ro_view'::regclass, false) AS ro_after_reset;
ALTER VIEW ro_view SET (check_option = local);
ALTER VIEW ro_view RESET (check_option);
ALTER VIEW ro_view SET (read_only = 'yes');
ALTER VIEW ro_view SET (security_barrier = true);
ALTER VIEW ro_view SET (check_option = local);
ALTER VIEW ro_view SET (read_only = 'no', check_option = local);
ALTER VIEW ro_view RESET (check_option);
ALTER VIEW ro_view SET (read_only = true);
SELECT pg_relation_is_updatable('ro_view'::regclass, false) AS ro_after_re_enable;

-- Cleanup
DROP VIEW IF EXISTS view_over_ro;
DROP VIEW IF EXISTS ro_no_ck;
DROP VIEW IF EXISTS ro_false_ck;
DROP VIEW IF EXISTS ck_view;
DROP VIEW IF EXISTS ro_view;
DROP VIEW IF EXISTS writable_view;
DROP VIEW IF EXISTS ro_recursive_view;
DROP VIEW IF EXISTS force_ro_view;
DROP TABLE IF EXISTS nonexistent_for_ro;
DROP TABLE t_ro;
