create view v_bug193 as select * from t_bug193;
create force view v_bug193 as select * from t_bug193;
select pg_get_viewdef('v_bug193');
create force view v_bug193 as select * from t_bug193_1;
select pg_get_viewdef('v_bug193');		-- force view defination not change
create or replace force view v_bug193 as select * from t_bug193_1;
select pg_get_viewdef('v_bug193');		-- force view defination be changed

create table test_bug193(a int);
insert into test_bug193 values(123456);
create view bug193_ok as select * from test_bug193;
select * from bug193_ok;

create force view bug193_ok as select * from t_bug193_2;
select * from bug193_ok;	-- ok
select pg_get_viewdef('bug193_ok');

create or replace force view bug193_ok as select * from t_bug193_2;
select * from bug193_ok;	-- error, view has errors
select pg_get_viewdef('bug193_ok');

create view bug193_ok_1 as select * from test_bug193;
select * from bug193_ok_1;

create table test_bug193_1(a int);
insert into test_bug193_1 values(987654);
create force view bug193_ok_1 as select * from test_bug193_1;	-- error
select pg_get_viewdef('bug193_ok_1');

create or replace force view bug193_ok_1 as select * from test_bug193_1;
select * from bug193_ok_1;
select pg_get_viewdef('bug193_ok_1');

drop table test_bug193_1 cascade;
drop table test_bug193 cascade;
drop view v_bug193;
drop view bug193_ok;

-- compile view
create force view bug193_ok_3 as select * from test_bug193_fail;
create force view bug193_ok_4 as select * from bug193_ok_3;
select * from bug193_ok_3;
select * from bug193_ok_4;

alter view bug193_ok_4 compile;		--View altered with compilation errors

create table test_bug193_fail(a int);
insert into test_bug193_fail values(1314);
alter view bug193_ok_4 compile;

select * from bug193_ok_3;
select * from bug193_ok_4;

drop table test_bug193_fail cascade;

-- the view becomes invalid after the dependent object of the view is deleted.
create table test_193(a int);
insert into test_193 values(2023);
create view v1 as select * from test_193;
create view v2 as select * from v1;
select * from v1;
select * from v2;
drop table test_193;
select * from v1;
select * from v2;
create table test_193(a int);
insert into test_193 values(2024);
select * from v1;
select * from v2;
drop table test_193;
drop view v1;
drop view v2;

-- circular dependency
create force view v1 as select * from v2;
create force view v2 as select * from v1;
select * from v1;
select * from v2;
ALTER VIEW V1 COMPILE;
ALTER VIEW V2 COMPILE;
drop view v1;
drop view v2;

-- function depend view.
create table test_193(a int);
insert into test_193 values(2023);
create view v1 as select * from test_193;
select * from v1;
create or replace function ftest193(x int) return text as
 var v1%ROWTYPE;
begin
SELECT * INTO var FROM v1;
RETURN 'a = ' || var.a;
end;
/
select ftest193(1);
drop table test_193;
select * from v1;		-- err
select ftest193(1);		-- err
create table test_193(a int);
insert into test_193 values(2024);
select * from v1;
select ftest193(1);
drop table test_193;
drop view v1;
drop function ftest193;

create table user_info(id int, uname varchar2(64));
insert into user_info values(1, '111');
insert into user_info values(2, '222');
insert into user_info values(3, '333');
insert into user_info values(4, null);

-- success
select id, (case uname when null then null else uname end) as bm from user_info order by bm;
select id, (case uname when null then null else uname end) as bm from user_info order by length(bm);
select id, (case uname when null then null else uname end) as bm from user_info order by length(case uname when null then null else uname end);
select id, uname as id from user_info tbl order by tbl.id;

-- error
select id, uname as id from user_info order by id;
select id, (case uname when null then null else uname end) as id from user_info order by length(id);
select id, (case uname when null then null else uname end) as id from user_info order by id-100;

drop table user_info;


create table test193(a int, b int);
insert into test193 values(1, 123);
select * from test193;
create view vtest193 as select * from test193;
select * from vtest193;
alter table test193 alter column b type varchar2(128);
select * from vtest193;
insert into test193 values(1, 'abc');
select * from vtest193;
drop view vtest193;
drop table test193;

-- NOFORCE has the same semantics as NO FORCE and remains unreserved.
\pset format unaligned
CREATE TABLE noforce (noforce int);
INSERT INTO noforce VALUES (1), (2);
CREATE NOFORCE VIEW noforce_plain AS SELECT noforce noforce FROM noforce;
SELECT * FROM noforce_plain ORDER BY noforce;

CREATE OR REPLACE NOFORCE VIEW noforce_view AS SELECT * FROM noforce;
CREATE ROLE regress_noforce_reader;
GRANT SELECT ON noforce_view TO regress_noforce_reader;
SELECT 'noforce_view'::regclass::oid AS noforce_view_oid \gset
CREATE OR REPLACE NOFORCE VIEW noforce_view AS SELECT * FROM noforce WHERE noforce = 2;
SELECT * FROM noforce_view;
SELECT 'noforce_view'::regclass::oid = :'noforce_view_oid'::oid AS same_oid,
       has_table_privilege('regress_noforce_reader', 'noforce_view', 'SELECT') AS keeps_grant;

CREATE NOFORCE VIEW noforce_missing AS SELECT * FROM noforce_absent;
CREATE OR REPLACE NOFORCE VIEW noforce_view AS SELECT * FROM noforce_absent;
SELECT * FROM noforce_view;

DROP VIEW noforce_plain, noforce_view;
DROP TABLE noforce;
DROP ROLE regress_noforce_reader;
\pset format aligned


-- Oracle CREATE VIEW clauses: a named WITH READ ONLY / WITH CHECK OPTION
-- constraint, EDITIONABLE / NONEDITIONABLE, and FORCE views whose definition
-- ends in WITH [LOCAL] CHECK OPTION.  View constraints are not stored, so a
-- constraint name is accepted and discarded; there are no editions, so the
-- edition keywords have no effect.  DEFAULT COLLATION USING_NLS_COMP (written
-- by DBMS_METADATA) is accepted; other collations are rejected.
CREATE TABLE vwc_t (a int, b varchar2(10));
INSERT INTO vwc_t VALUES (1, 'x');
CREATE VIEW vwc_ro AS SELECT a, b FROM vwc_t WITH READ ONLY CONSTRAINT vwc_ro_c;
INSERT INTO vwc_ro VALUES (2, 'y');
CREATE VIEW vwc_ck AS SELECT a, b FROM vwc_t WHERE a > 0
  WITH CHECK OPTION CONSTRAINT vwc_ck_c;
INSERT INTO vwc_ck VALUES (-1, 'n');
INSERT INTO vwc_ck VALUES (3, 'z');
CREATE OR REPLACE VIEW vwc_ck AS SELECT a, b FROM vwc_t WHERE a > 1
  WITH CHECK OPTION CONSTRAINT "Vwc_Ck";
INSERT INTO vwc_ck VALUES (1, 'n');
SELECT * FROM vwc_ck ORDER BY a;
CREATE VIEW vwc_bad AS SELECT a FROM vwc_t WITH CHECK OPTION CONSTRAINT;
CREATE EDITIONABLE VIEW vwc_e1 AS SELECT a FROM vwc_t;
CREATE OR REPLACE EDITIONABLE VIEW vwc_e1 AS SELECT a FROM vwc_t WHERE a = 1;
SELECT * FROM vwc_e1;
CREATE OR REPLACE NONEDITIONABLE VIEW vwc_e2 AS SELECT a FROM vwc_t
  WITH READ ONLY CONSTRAINT vwc_e2_c;
DELETE FROM vwc_e2;
CREATE OR REPLACE FORCE EDITIONABLE VIEW vwc_e3 AS SELECT a FROM vwc_t;
CREATE OR REPLACE NOFORCE NONEDITIONABLE VIEW vwc_e4 AS SELECT a FROM vwc_t;
CREATE NO FORCE EDITIONABLE VIEW vwc_e5 AS SELECT a FROM vwc_t;
SELECT (SELECT count(*) FROM vwc_e3) AS e3, (SELECT count(*) FROM vwc_e4) AS e4,
       (SELECT count(*) FROM vwc_e5) AS e5;
CREATE OR REPLACE FORCE EDITIONABLE VIEW "VWC_DDL" ("A", "B") DEFAULT COLLATION "USING_NLS_COMP"  AS
  SELECT a, b FROM vwc_t;
SELECT * FROM "VWC_DDL";
CREATE VIEW vwc_coll DEFAULT COLLATION binary_ci AS SELECT a FROM vwc_t;
CREATE VIEW vwc_coll2 (x) DEFAULT COLLATION using_nls_comp AS SELECT a FROM vwc_t;
CREATE FORCE VIEW vwc_f1 AS SELECT a FROM vwc_absent WHERE a > 0 WITH CHECK OPTION;
CREATE FORCE VIEW vwc_f2 AS SELECT a FROM vwc_absent WHERE a > 0 WITH LOCAL CHECK OPTION;
CREATE FORCE VIEW vwc_f3 AS SELECT a FROM vwc_absent WHERE a > 0
  WITH CHECK OPTION CONSTRAINT vwc_f3_c;
CREATE FORCE VIEW vwc_f4 AS SELECT a FROM vwc_absent WITH READ ONLY CONSTRAINT vwc_f4_c;
CREATE OR REPLACE FORCE EDITIONABLE VIEW vwc_f5 AS SELECT a FROM vwc_absent;
CREATE FORCE VIEW vwc_f6 AS SELECT a FROM vwc_absent WHERE a > 0 WITH CASCADED CHECK OPTION;
-- the stored definitions must end with the complete clause
SELECT source FROM pg_force_view f JOIN pg_class c ON c.oid = f.fvoid
  WHERE c.relname LIKE 'vwc_f%' ORDER BY c.relname;
CREATE TABLE vwc_absent (a int);
INSERT INTO vwc_absent VALUES (1);
SELECT * FROM vwc_f1;
SELECT * FROM vwc_f2;
SELECT * FROM vwc_f3;
SELECT * FROM vwc_f4;
SELECT * FROM vwc_f5;
SELECT * FROM vwc_f6;
INSERT INTO vwc_f2 VALUES (-1);
INSERT INTO vwc_f1 VALUES (-1);
INSERT INTO vwc_f3 VALUES (-1);
INSERT INTO vwc_f4 VALUES (2);
SELECT relname, reloptions FROM pg_class WHERE relname LIKE 'vwc_f%' ORDER BY relname;
DROP VIEW "VWC_DDL", vwc_coll2, vwc_ro, vwc_ck, vwc_e1, vwc_e2, vwc_e3, vwc_e4, vwc_e5;
DROP VIEW vwc_f1, vwc_f2, vwc_f3, vwc_f4, vwc_f5, vwc_f6;
DROP TABLE vwc_t, vwc_absent;
