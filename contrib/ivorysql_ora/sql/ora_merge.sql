--
-- Ivory_merge
--
--SET compatible_mode = oracle;

CREATE TABLE people_source (
  person_id  INTEGER NOT NULL PRIMARY KEY,
  first_name VARCHAR(20) NOT NULL,
  last_name  VARCHAR(20) NOT NULL,
  title      VARCHAR(10) NOT NULL
);

CREATE TABLE people_target (
  person_id  INTEGER NOT NULL PRIMARY KEY,
  first_name VARCHAR(20) NOT NULL,
  last_name  VARCHAR(20) NOT NULL,
  title      VARCHAR(10) NOT NULL
);


INSERT INTO people_target VALUES (1, 'John', 'Smith', 'Mr');
INSERT INTO people_target VALUES (2, 'alice', 'jones', 'Mrs');
INSERT INTO people_target VALUES (3, 'tony', 'james', 'Mr');

INSERT INTO people_source VALUES (2, 'Alice', 'Jones', 'Mrs.');
INSERT INTO people_source VALUES (3, 'Jane', 'Doe', 'Miss');
INSERT INTO people_source VALUES (4, 'Dave', 'Brown', 'Mr');

SELECT * FROM people_target;
SELECT * FROM people_source;

--
-- Test WHEN MATCHED THEN update
--
BEGIN;

MERGE INTO people_target pt
USING people_source ps
ON    (pt.person_id = ps.person_id)
WHEN MATCHED THEN UPDATE
  SET pt.first_name = ps.first_name,
      pt.last_name = ps.last_name,
      pt.title = ps.title
;

SELECT * FROM people_target;

ROLLBACK;

-- Add WHERE condition
BEGIN;

MERGE INTO people_target pt
USING people_source ps
ON    (pt.person_id = ps.person_id)
WHEN MATCHED THEN UPDATE
  SET pt.first_name = ps.first_name,
      pt.last_name = ps.last_name,
      pt.title = ps.title
      WHERE pt.title = 'Mrs'
;

SELECT * FROM people_target;

ROLLBACK;

-- Append DELETE clause
-- 1
BEGIN;

MERGE INTO people_target pt
USING people_source ps
ON    (pt.person_id = ps.person_id)
WHEN MATCHED THEN UPDATE
  SET pt.first_name = ps.first_name,
      pt.last_name = ps.last_name,
      pt.title = ps.title
  DELETE WHERE pt.title  = 'Mrs.';

SELECT * FROM people_target;

ROLLBACK;


-- Append DELETE clause
-- 2
BEGIN;

MERGE INTO people_target pt
USING people_source ps
ON    (pt.person_id = ps.person_id)
WHEN MATCHED THEN
  UPDATE SET pt.first_name = ps.first_name,
             pt.last_name = ps.last_name,
             pt.title = ps.title
         WHERE pt.title = 'Mrs'
  DELETE WHERE pt.title  = 'Mrs.'
;

SELECT * FROM people_target;

ROLLBACK;


--
-- Test WHEN NOT MATCHED THEN insert
--
BEGIN;

MERGE INTO people_target pt
USING people_source ps
ON    (pt.person_id = ps.person_id)
WHEN NOT MATCHED THEN
  INSERT (person_id, first_name, last_name, title)
   VALUES (ps.person_id, ps.first_name, ps.last_name, ps.title)
;

SELECT * FROM people_target;

ROLLBACK;

--
-- Test WHEN MATCHED & WHEN NOT MATCHED
--
BEGIN;

MERGE INTO people_target pt
USING people_source ps
ON    (pt.person_id = ps.person_id)
WHEN MATCHED THEN
  UPDATE SET pt.first_name = ps.first_name,
             pt.last_name = ps.last_name,
             pt.title = ps.title
         WHERE pt.title = 'Mrs'
  DELETE WHERE pt.title  = 'Mrs.'
WHEN NOT MATCHED THEN
  INSERT (person_id, first_name, last_name, title)
   VALUES (ps.person_id, ps.first_name, ps.last_name, ps.title)
;

SELECT * FROM people_target;

ROLLBACK;


--
-- Test Columns referenced in the ON Clause cannot be updated
--
-- 1
MERGE INTO people_target pt
USING people_source ps
ON    (pt.person_id = ps.person_id)
WHEN MATCHED THEN UPDATE
  SET pt.person_id = pt.person_id + 10
;

-- 2
MERGE INTO people_target pt
USING people_source ps
ON    (pt.person_id + 1 = ps.person_id + 1)
WHEN MATCHED THEN UPDATE
  SET pt.person_id = pt.person_id + 10
;

-- 3
CREATE OR REPLACE FUNCTION tco(x int) RETURNS INT
AS $$
BEGIN
	RETURN x;
END;
$$ LANGUAGE plpgsql;
/

MERGE INTO people_target pt
USING people_source ps
ON    (tco(pt.person_id) = ps.person_id)
WHEN MATCHED THEN UPDATE
  SET pt.person_id = pt.person_id + 10
;

DROP FUNCTION tco;
SELECT * FROM people_target;


--
-- Test trigger
--

-- trigger functions
CREATE OR REPLACE FUNCTION up_trigg_before() RETURNS trigger
AS $$
BEGIN
    RAISE info 'Before update trigger -> Updating';
    RETURN old;
END;
$$ LANGUAGE plpgsql;
/

CREATE OR REPLACE FUNCTION up_trigg_after() RETURNS trigger
AS $$
BEGIN
    RAISE info 'After update trigger -> Updating';
    INSERT INTO people_target VALUES(23, 'LeBron', 'James', 'Mr');
    RETURN old;
END;
$$ LANGUAGE plpgsql;
/

CREATE OR REPLACE FUNCTION del_trigg_before() RETURNS trigger
AS $$
BEGIN
    RAISE info 'Before delete trigger -> Deleting';
    RETURN old;
END;
$$ LANGUAGE plpgsql;
/

CREATE OR REPLACE FUNCTION del_trigg_after() RETURNS trigger
AS $$
BEGIN
    RAISE info 'After delete trigger -> Deleting';
    RETURN old;
END;
$$ LANGUAGE plpgsql;
/

-- create statement-level trigger
CREATE TRIGGER tri_update_be BEFORE UPDATE ON people_target
 FOR EACH STATEMENT EXECUTE PROCEDURE up_trigg_before();

CREATE TRIGGER tri_update_af AFTER UPDATE ON people_target
 FOR EACH STATEMENT EXECUTE PROCEDURE up_trigg_after();

CREATE TRIGGER tri_delete_be BEFORE DELETE ON people_target
 FOR EACH STATEMENT EXECUTE PROCEDURE del_trigg_before();

CREATE TRIGGER tri_delete_af AFTER DELETE ON people_target
 FOR EACH STATEMENT EXECUTE PROCEDURE del_trigg_after();


-- Merge statement
BEGIN;

MERGE INTO people_target pt
USING people_source ps
ON    (pt.person_id = ps.person_id)
WHEN MATCHED THEN UPDATE
  SET pt.first_name = ps.first_name,
      pt.last_name = ps.last_name,
      pt.title = ps.title
  DELETE WHERE pt.title  = 'Mrs.';

select * from people_target;

ROLLBACK;

-- cleanup
drop trigger tri_update_be on people_target;
drop trigger tri_update_af on people_target;
drop trigger tri_delete_be on people_target;
drop trigger tri_delete_af on people_target;

drop function up_trigg_before;
drop function up_trigg_after;
drop function del_trigg_before;
drop function del_trigg_after;


-- row-level trigger function, modify the NEW.title
CREATE OR REPLACE FUNCTION trigger_test() RETURNS trigger
AS $$
BEGIN
  RAISE INFO 'trigger_test-> new.title';
  NEW.title := 'abc';
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;
/

CREATE TRIGGER row_tri_bef_up BEFORE UPDATE ON people_target
  FOR EACH ROW EXECUTE PROCEDURE trigger_test();

-- Merge statement
BEGIN;

MERGE INTO people_target pt
USING people_source ps
ON    (pt.person_id = ps.person_id)
WHEN MATCHED THEN UPDATE
  SET pt.first_name = ps.first_name,
      pt.last_name = ps.last_name
  DELETE WHERE pt.title  = 'Mrs.';

SELECT * FROM people_target;

ROLLBACK;

-- cleanup
drop trigger row_tri_bef_up on people_target;
drop function trigger_test;

drop table people_target;
drop table people_source;


CREATE TABLE members (
    member_id INT PRIMARY KEY,
    first_name VARCHAR(50) NOT NULL,
    last_name VARCHAR(50) NOT NULL,
    rank VARCHAR(20)
);

CREATE TABLE member_staging AS
SELECT * FROM members;

-- insert into members table
INSERT INTO members(member_id, first_name, last_name, rank) VALUES(1,'Abel','Wolf','Gold');
INSERT INTO members(member_id, first_name, last_name, rank) VALUES(2,'Clarita','Franco','Platinum');
INSERT INTO members(member_id, first_name, last_name, rank) VALUES(3,'Darryl','Giles','Silver');
INSERT INTO members(member_id, first_name, last_name, rank) VALUES(4,'Dorthea','Suarez','Silver');
INSERT INTO members(member_id, first_name, last_name, rank) VALUES(5,'Katrina','Wheeler','Silver');
INSERT INTO members(member_id, first_name, last_name, rank) VALUES(6,'Lilian','Garza','Silver');
INSERT INTO members(member_id, first_name, last_name, rank) VALUES(7,'Ossie','Summers','Gold');
INSERT INTO members(member_id, first_name, last_name, rank) VALUES(8,'Paige','Mcfarland','Platinum');
INSERT INTO members(member_id, first_name, last_name, rank) VALUES(9,'Ronna','Britt','Platinum');
INSERT INTO members(member_id, first_name, last_name, rank) VALUES(10,'Tressie','Short','Bronze');

-- insert into member_staging table
INSERT INTO member_staging(member_id, first_name, last_name, rank) VALUES(1,'Abel','Wolf','Silver');
INSERT INTO member_staging(member_id, first_name, last_name, rank) VALUES(2,'Clarita','Franco','Platinum');
INSERT INTO member_staging(member_id, first_name, last_name, rank) VALUES(3,'Darryl','Giles','Bronze');
INSERT INTO member_staging(member_id, first_name, last_name, rank) VALUES(4,'Dorthea','Gate','Gold');
INSERT INTO member_staging(member_id, first_name, last_name, rank) VALUES(5,'Katrina','Wheeler','Silver');
INSERT INTO member_staging(member_id, first_name, last_name, rank) VALUES(6,'Lilian','Stark','Silver');

SELECT * FROM members ORDER BY member_id;
SELECT * FROM member_staging ORDER BY member_id;

-- Test MATCHED and NOT MATCHED
BEGIN;

MERGE INTO member_staging x
USING (SELECT member_id, first_name, last_name, rank FROM members) y
ON (x.member_id  = y.member_id)
WHEN MATCHED THEN
    UPDATE SET x.first_name = y.first_name,
                        x.last_name = y.last_name,
                        x.rank = y.rank
    WHERE x.first_name <> y.first_name OR
           x.last_name <> y.last_name OR
           x.rank <> y.rank
WHEN NOT MATCHED THEN
    INSERT(member_id, first_name, last_name, rank)
    VALUES(y.member_id, y.first_name, y.last_name, y.rank)
;

SELECT * FROM member_staging ORDER BY member_id;

ROLLBACK;

-- Add DELETE clause
BEGIN;

MERGE INTO member_staging x
USING (SELECT member_id, first_name, last_name, rank FROM members) y
ON (x.member_id  = y.member_id)
WHEN MATCHED THEN
    UPDATE SET x.first_name = y.first_name,
                        x.last_name = y.last_name,
                        x.rank = y.rank
    WHERE x.first_name <> y.first_name OR
           x.last_name <> y.last_name OR
           x.rank <> y.rank
    DELETE WHERE x.rank = 'Silver'
WHEN NOT MATCHED THEN
    INSERT(member_id, first_name, last_name, rank)
    VALUES(y.member_id, y.first_name, y.last_name, y.rank)
;

SELECT * FROM member_staging ORDER BY member_id;

ROLLBACK;

-- EXPLAIN
BEGIN;

EXPLAIN (COSTS OFF) MERGE INTO member_staging x
USING (SELECT member_id, first_name, last_name, rank FROM members) y
ON (x.member_id  = y.member_id)
WHEN MATCHED THEN
    UPDATE SET x.first_name = y.first_name,
                        x.last_name = y.last_name,
                        x.rank = y.rank
    WHERE x.first_name <> y.first_name OR
           x.last_name <> y.last_name OR
           x.rank <> y.rank
    DELETE WHERE x.rank = 'Silver'
WHEN NOT MATCHED THEN
    INSERT(member_id, first_name, last_name, rank)
    VALUES(y.member_id, y.first_name, y.last_name, y.rank)
;

SELECT * FROM member_staging ORDER BY member_id;

ROLLBACK;

drop table members;
drop table member_staging;

CREATE TABLE target (tid integer, balance integer);
CREATE TABLE source (sid integer, delta integer);

INSERT INTO target VALUES (1, 10);
INSERT INTO target VALUES (2, 20);
INSERT INTO target VALUES (3, 30);

INSERT INTO source VALUES (2, 5);
INSERT INTO source VALUES (3, 20);
INSERT INTO source VALUES (2, 5);

SELECT * from target;
SELECT * from source;

-- Merge statement
MERGE INTO target t
USING source s
ON (t.tid = s.sid)
WHEN MATCHED THEN
	UPDATE SET balance = 0
	DELETE WHERE balance = 0;

drop table target;
drop table source;

CREATE TABLE wq_target_TIMU048170046 (tid integer not null, balance integer DEFAULT -1);
CREATE TABLE wq_source_TIMU048170046 (balance integer, sid integer);

INSERT INTO wq_source_TIMU048170046 (sid, balance) VALUES (1, 100);

select * from wq_target_TIMU048170046;
select * from wq_source_TIMU048170046;

create or replace function merge_when_and_write_TIMU048170046(bflag int)
RETURN int
IS
BEGIN
    IF bflag <10 then
        RETURN 1;
    ELSE
        RETURN 0;
    END IF;
    ROLLBACK;
END;
/

MERGE INTO wq_target_TIMU048170046 t
USING wq_source_TIMU048170046 s ON (t.tid = s.sid)
WHEN MATCHED THEN
UPDATE SET balance = t.balance + s.balance
  WHERE merge_when_and_write_TIMU048170046(8)=1;

MERGE INTO wq_source_TIMU048170046 t
USING wq_source_TIMU048170046 s ON (t.ctid = s.ctid)
WHEN MATCHED THEN
 UPDATE SET ctid = s.ctid;


INSERT INTO wq_target_TIMU048170046 (tid, balance) VALUES (1, 100);

MERGE INTO wq_target_TIMU048170046 t
USING wq_target_TIMU048170046 s ON (t.ctid = s.ctid)
WHEN MATCHED THEN
 UPDATE SET balance = t.balance + s.balance;

select * from wq_target_TIMU048170046;
DROP function merge_when_and_write_TIMU048170046;
DROP table wq_target_TIMU048170046;
DROP table wq_source_TIMU048170046;

--
-- Cross-partition MERGE UPDATE and DELETE WHERE
--
CREATE TABLE ora_merge_part (
  id   integer,
  part integer,
  val  integer
) PARTITION BY LIST (part);
CREATE TABLE ora_merge_p1 PARTITION OF ora_merge_part FOR VALUES IN (1);
CREATE TABLE ora_merge_p2 PARTITION OF ora_merge_part FOR VALUES IN (2);
CREATE INDEX ora_merge_part_val_idx ON ora_merge_part (val);

-- Seed p2 so a moved row lands at the same ctid offset as an updated p1 row;
-- DELETE WHERE must delete the migrated row in p2, not an unrelated p1 row.
INSERT INTO ora_merge_part VALUES (1, 1, 10), (2, 1, 20), (100, 2, 100), (101, 2, 101);

DO $$
DECLARE
  row_cnt integer;
BEGIN
  MERGE INTO ora_merge_part t
  USING (SELECT 1 AS id, 1 AS part, 100 AS val FROM dual
         UNION ALL
         SELECT 2, 2, 99 FROM dual) s
  ON (t.id = s.id)
  WHEN MATCHED THEN
    UPDATE SET part = s.part, val = s.val
    DELETE WHERE t.val = 99;
  GET DIAGNOSTICS row_cnt = ROW_COUNT;
  RAISE NOTICE 'multi-row cross-part ROW_COUNT = %', row_cnt;
END;
$$;

SELECT tableoid::regclass AS rel, id, part, val
FROM ora_merge_part ORDER BY id;

-- Verify triggers and ROW_COUNT for cross-partition UPDATE (with and without DELETE WHERE)
CREATE TABLE ora_merge_part_log (seq serial, ev text);
CREATE OR REPLACE FUNCTION ora_merge_part_trig() RETURNS trigger
AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    INSERT INTO ora_merge_part_log(ev)
      VALUES (TG_RELNAME || ':AFTER_DELETE:' || OLD.id || ':' || OLD.part || ':' || OLD.val);
  ELSIF TG_OP = 'INSERT' THEN
    INSERT INTO ora_merge_part_log(ev)
      VALUES (TG_RELNAME || ':AFTER_INSERT:' || NEW.id || ':' || NEW.part || ':' || NEW.val);
  ELSIF TG_OP = 'UPDATE' THEN
    INSERT INTO ora_merge_part_log(ev)
      VALUES (TG_RELNAME || ':AFTER_UPDATE:' || OLD.id || ':' || NEW.part);
  END IF;
  RETURN NULL;
END;
$$ LANGUAGE plpgsql;
/

CREATE TRIGGER ora_merge_part_au AFTER UPDATE ON ora_merge_part
  FOR EACH ROW EXECUTE FUNCTION ora_merge_part_trig();
CREATE TRIGGER ora_merge_part_ad AFTER DELETE ON ora_merge_part
  FOR EACH ROW EXECUTE FUNCTION ora_merge_part_trig();
CREATE TRIGGER ora_merge_part_ai AFTER INSERT ON ora_merge_part
  FOR EACH ROW EXECUTE FUNCTION ora_merge_part_trig();

DELETE FROM ora_merge_part;
INSERT INTO ora_merge_part VALUES (10, 1, 5);
TRUNCATE ora_merge_part_log RESTART IDENTITY;

DO $$
DECLARE
  row_cnt integer;
BEGIN
  MERGE INTO ora_merge_part t
  USING (SELECT 10 AS id, 2 AS part, 50 AS val FROM dual) s
  ON (t.id = s.id)
  WHEN MATCHED THEN UPDATE SET part = s.part, val = s.val;
  GET DIAGNOSTICS row_cnt = ROW_COUNT;
  RAISE NOTICE 'cross-part update ROW_COUNT = %', row_cnt;
END;
$$;

SELECT tableoid::regclass AS rel, id, part, val FROM ora_merge_part ORDER BY id;
SELECT ev FROM ora_merge_part_log ORDER BY seq;

DELETE FROM ora_merge_part;
INSERT INTO ora_merge_part VALUES (20, 1, 5);
TRUNCATE ora_merge_part_log RESTART IDENTITY;

DO $$
DECLARE
  row_cnt integer;
BEGIN
  MERGE INTO ora_merge_part t
  USING (SELECT 20 AS id, 2 AS part, 99 AS val FROM dual) s
  ON (t.id = s.id)
  WHEN MATCHED THEN
    UPDATE SET part = s.part, val = s.val
    DELETE WHERE t.val = 99;
  GET DIAGNOSTICS row_cnt = ROW_COUNT;
  RAISE NOTICE 'cross-part update+delete ROW_COUNT = %', row_cnt;
END;
$$;

SELECT tableoid::regclass AS rel, id, part, val FROM ora_merge_part ORDER BY id;
SELECT ev FROM ora_merge_part_log ORDER BY seq;

-- Destination partition with reordered and dropped columns, plus trigger suppression
CREATE TABLE ora_merge_reord (
  id   integer,
  part integer,
  val  integer
) PARTITION BY LIST (part);
CREATE TABLE ora_merge_reord_p1 PARTITION OF ora_merge_reord FOR VALUES IN (1);
CREATE TABLE ora_merge_reord_p2 (val integer, drop_me text, part integer, id integer);
ALTER TABLE ora_merge_reord_p2 DROP COLUMN drop_me;
ALTER TABLE ora_merge_reord ATTACH PARTITION ora_merge_reord_p2 FOR VALUES IN (2);

INSERT INTO ora_merge_reord VALUES (1, 1, 10), (2, 1, 20), (3, 1, 30);

MERGE INTO ora_merge_reord t
USING (SELECT 1 AS id, 2 AS part, 99 AS val FROM dual
       UNION ALL
       SELECT 2, 2, 50 FROM dual
       UNION ALL
       SELECT 3, 1, 99 FROM dual) s
ON (t.id = s.id)
WHEN MATCHED THEN
  UPDATE SET part = s.part, val = s.val
  DELETE WHERE t.val = 99;

SELECT tableoid::regclass AS rel, id, part, val
FROM ora_merge_reord ORDER BY id;

-- BEFORE INSERT trigger returning NULL on destination partition must not error
CREATE OR REPLACE FUNCTION ora_merge_skip_row() RETURNS trigger
AS $$
BEGIN
  RETURN NULL;
END;
$$ LANGUAGE plpgsql;
/

CREATE TRIGGER ora_merge_reord_p2_bi BEFORE INSERT ON ora_merge_reord_p2
  FOR EACH ROW EXECUTE FUNCTION ora_merge_skip_row();

DELETE FROM ora_merge_reord;
INSERT INTO ora_merge_reord VALUES (1, 1, 10), (2, 1, 20);

MERGE INTO ora_merge_reord t
USING (SELECT 1 AS id, 2 AS part, 99 AS val FROM dual) s
ON (t.id = s.id)
WHEN MATCHED THEN
  UPDATE SET part = s.part, val = s.val
  DELETE WHERE t.val = 99;

SELECT tableoid::regclass AS rel, id, part, val
FROM ora_merge_reord ORDER BY id;

-- BEFORE DELETE trigger returning NULL on source partition must keep row intact
DROP TRIGGER ora_merge_reord_p2_bi ON ora_merge_reord_p2;
CREATE TRIGGER ora_merge_reord_p1_bd BEFORE DELETE ON ora_merge_reord_p1
  FOR EACH ROW EXECUTE FUNCTION ora_merge_skip_row();

MERGE INTO ora_merge_reord t
USING (SELECT 2 AS id, 2 AS part, 99 AS val FROM dual) s
ON (t.id = s.id)
WHEN MATCHED THEN
  UPDATE SET part = s.part, val = s.val
  DELETE WHERE t.val = 99;

SELECT tableoid::regclass AS rel, id, part, val
FROM ora_merge_reord ORDER BY id;

-- Destination BEFORE INSERT trigger rewriting values on a reordered partition
-- must affect DELETE WHERE evaluation
DROP TRIGGER ora_merge_reord_p1_bd ON ora_merge_reord_p1;

CREATE OR REPLACE FUNCTION ora_merge_bi_rewrite() RETURNS trigger
AS $$
BEGIN
  IF NEW.val = 99 THEN
    NEW.val := 50;
  ELSIF NEW.val = 50 THEN
    NEW.val := 99;
  END IF;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;
/

CREATE TRIGGER ora_merge_reord_p2_bi_rw BEFORE INSERT ON ora_merge_reord_p2
  FOR EACH ROW EXECUTE FUNCTION ora_merge_bi_rewrite();

DELETE FROM ora_merge_reord;
INSERT INTO ora_merge_reord VALUES (1, 1, 10), (2, 1, 20), (3, 1, 30);

MERGE INTO ora_merge_reord t
USING (SELECT 1 AS id, 2 AS part, 99 AS val FROM dual
       UNION ALL
       SELECT 2, 2, 50 FROM dual) s
ON (t.id = s.id)
WHEN MATCHED THEN
  UPDATE SET part = s.part, val = s.val
  DELETE WHERE t.val = 99;

SELECT tableoid::regclass AS rel, id, part, val
FROM ora_merge_reord ORDER BY id;

-- Destination BEFORE DELETE trigger must fire on the moved same-command tuple
-- (returning OLD permits delete; returning NULL preserves the moved row)
DROP TRIGGER ora_merge_reord_p2_bi_rw ON ora_merge_reord_p2;
DELETE FROM ora_merge_reord;
DELETE FROM ora_merge_part_log;

CREATE OR REPLACE FUNCTION ora_merge_dest_bd() RETURNS trigger
AS $$
BEGIN
  INSERT INTO ora_merge_part_log(ev)
  VALUES ('DEST_BD:' || OLD.id || ':' || OLD.part || ':' || OLD.val);
  IF OLD.id = 20 THEN
    RETURN NULL;
  END IF;
  RETURN OLD;
END;
$$ LANGUAGE plpgsql;
/

CREATE TRIGGER ora_merge_reord_p2_bd BEFORE DELETE ON ora_merge_reord_p2
  FOR EACH ROW EXECUTE FUNCTION ora_merge_dest_bd();

INSERT INTO ora_merge_reord VALUES (10, 1, 1), (20, 1, 2), (30, 1, 3);

MERGE INTO ora_merge_reord t
USING (SELECT 10 AS id, 2 AS part, 99 AS val FROM dual
       UNION ALL
       SELECT 20, 2, 99 FROM dual) s
ON (t.id = s.id)
WHEN MATCHED THEN
  UPDATE SET part = s.part, val = s.val
  DELETE WHERE t.val = 99;

SELECT tableoid::regclass AS rel, id, part, val
FROM ora_merge_reord ORDER BY id;
SELECT ev FROM ora_merge_part_log ORDER BY seq;

-- Converted predicate slot must preserve destination tableoid/ctid
DROP TRIGGER ora_merge_reord_p2_bd ON ora_merge_reord_p2;
DELETE FROM ora_merge_reord;
INSERT INTO ora_merge_reord VALUES (1, 1, 10), (2, 1, 20);

MERGE INTO ora_merge_reord t
USING (SELECT 1 AS id, 2 AS part, 99 AS val FROM dual) s
ON (t.id = s.id)
WHEN MATCHED THEN
  UPDATE SET part = s.part, val = s.val
  DELETE WHERE t.tableoid = 'ora_merge_reord_p2'::regclass;

SELECT tableoid::regclass AS rel, id, part, val
FROM ora_merge_reord ORDER BY id;

-- Destination BEFORE DELETE trigger modifying the moved row must raise
-- triggered_data_change_violation instead of overwriting the trigger's update
CREATE OR REPLACE FUNCTION ora_merge_dest_bd_modify() RETURNS trigger
AS $$
BEGIN
  UPDATE ora_merge_reord_p2 SET val = 777 WHERE id = OLD.id;
  RETURN OLD;
END;
$$ LANGUAGE plpgsql;
/

CREATE TRIGGER ora_merge_reord_p2_bd_mod BEFORE DELETE ON ora_merge_reord_p2
  FOR EACH ROW EXECUTE FUNCTION ora_merge_dest_bd_modify();

MERGE INTO ora_merge_reord t
USING (SELECT 2 AS id, 2 AS part, 99 AS val FROM dual) s
ON (t.id = s.id)
WHEN MATCHED THEN
  UPDATE SET part = s.part, val = s.val
  DELETE WHERE t.val = 99;

SELECT tableoid::regclass AS rel, id, part, val
FROM ora_merge_reord ORDER BY id;

DROP TABLE ora_merge_part, ora_merge_part_log, ora_merge_reord;
DROP FUNCTION ora_merge_part_trig, ora_merge_skip_row, ora_merge_bi_rewrite, ora_merge_dest_bd, ora_merge_dest_bd_modify;
