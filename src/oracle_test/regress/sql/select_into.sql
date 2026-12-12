--
-- SELECT_INTO
--

set ivorysql.enable_emptystring_to_null to false;
SELECT *
   INTO TABLE sitmp1
   FROM onek
   WHERE onek.unique1 < 2;

DROP TABLE sitmp1;

SELECT *
   INTO TABLE sitmp1
   FROM onek2
   WHERE onek2.unique1 < 2;

DROP TABLE sitmp1;

--
-- SELECT INTO and INSERT permission, if owner is not allowed to insert.
--
CREATE SCHEMA selinto_schema;
CREATE USER regress_selinto_user;
ALTER DEFAULT PRIVILEGES FOR ROLE regress_selinto_user
	  REVOKE INSERT ON TABLES FROM regress_selinto_user;
GRANT ALL ON SCHEMA selinto_schema TO public;

SET SESSION AUTHORIZATION regress_selinto_user;
-- WITH DATA, passes.
CREATE TABLE selinto_schema.tbl_withdata1 (a)
  AS SELECT generate_series(1,3) WITH DATA;
INSERT INTO selinto_schema.tbl_withdata1 VALUES (4);
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY OFF, TIMING OFF, BUFFERS OFF)
  CREATE TABLE selinto_schema.tbl_withdata2 (a) AS
  SELECT generate_series(1,3) WITH DATA;
-- WITH NO DATA, passes.
CREATE TABLE selinto_schema.tbl_nodata1 (a) AS
  SELECT generate_series(1,3) WITH NO DATA;
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY OFF, TIMING OFF, BUFFERS OFF)
  CREATE TABLE selinto_schema.tbl_nodata2 (a) AS
  SELECT generate_series(1,3) WITH NO DATA;
-- EXECUTE and WITH DATA, passes.
PREPARE data_sel AS SELECT generate_series(1,3);
CREATE TABLE selinto_schema.tbl_withdata3 (a) AS
  EXECUTE data_sel WITH DATA;
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY OFF, TIMING OFF, BUFFERS OFF)
  CREATE TABLE selinto_schema.tbl_withdata4 (a) AS
  EXECUTE data_sel WITH DATA;
-- EXECUTE and WITH NO DATA, passes.
CREATE TABLE selinto_schema.tbl_nodata3 (a) AS
  EXECUTE data_sel WITH NO DATA;
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY OFF, TIMING OFF, BUFFERS OFF)
  CREATE TABLE selinto_schema.tbl_nodata4 (a) AS
  EXECUTE data_sel WITH NO DATA;
RESET SESSION AUTHORIZATION;

ALTER DEFAULT PRIVILEGES FOR ROLE regress_selinto_user
	  GRANT INSERT ON TABLES TO regress_selinto_user;

SET SESSION AUTHORIZATION regress_selinto_user;
RESET SESSION AUTHORIZATION;

DEALLOCATE data_sel;
DROP SCHEMA selinto_schema CASCADE;
DROP USER regress_selinto_user;

-- Tests for WITH NO DATA and column name consistency
CREATE TABLE ctas_base (i int, j int);
INSERT INTO ctas_base VALUES (1, 2);
CREATE TABLE ctas_nodata (ii, jj, kk) AS SELECT i, j FROM ctas_base; -- Error
CREATE TABLE ctas_nodata (ii, jj, kk) AS SELECT i, j FROM ctas_base WITH NO DATA; -- Error
CREATE TABLE ctas_nodata (ii, jj) AS SELECT i, j FROM ctas_base; -- OK
CREATE TABLE ctas_nodata_2 (ii, jj) AS SELECT i, j FROM ctas_base WITH NO DATA; -- OK
CREATE TABLE ctas_nodata_3 (ii) AS SELECT i, j FROM ctas_base; -- OK
CREATE TABLE ctas_nodata_4 (ii) AS SELECT i, j FROM ctas_base WITH NO DATA; -- OK
SELECT * FROM ctas_nodata;
SELECT * FROM ctas_nodata_2;
SELECT * FROM ctas_nodata_3;
SELECT * FROM ctas_nodata_4;
DROP TABLE ctas_base;
DROP TABLE ctas_nodata;
DROP TABLE ctas_nodata_2;
DROP TABLE ctas_nodata_3;
DROP TABLE ctas_nodata_4;

--
-- CREATE TABLE AS/SELECT INTO as last command in a SQL function
-- have been known to cause problems
--
CREATE FUNCTION make_table() RETURNS VOID
AS $$
  CREATE TABLE created_table AS SELECT * FROM int8_tbl;
$$ LANGUAGE SQL;
/

SELECT make_table();

SELECT * FROM created_table;

-- Try EXPLAIN ANALYZE SELECT INTO and EXPLAIN ANALYZE CREATE TABLE AS
-- WITH NO DATA, but hide the outputs since they won't be stable.
DO $$
BEGIN
	EXECUTE 'EXPLAIN ANALYZE SELECT * INTO TABLE easi FROM int8_tbl';
	EXECUTE 'EXPLAIN ANALYZE CREATE TABLE easi2 AS SELECT * FROM int8_tbl WITH NO DATA';
END$$;

DROP TABLE created_table;
DROP TABLE easi, easi2;

--
-- Disallowed uses of SELECT ... INTO.  All should fail
--
DECLARE foo CURSOR FOR SELECT 1 INTO int4_tbl;
COPY (SELECT 1 INTO frak UNION SELECT 2) TO 'blob';
SELECT * FROM (SELECT 1 INTO f) bar;
CREATE VIEW foo AS SELECT 1 INTO int4_tbl;
INSERT INTO int4_tbl SELECT 1 INTO f;

-- Test CREATE TABLE AS ... IF NOT EXISTS
CREATE TABLE ctas_ine_tbl AS SELECT 1;
CREATE TABLE ctas_ine_tbl AS SELECT 1 / 0; -- error
CREATE TABLE IF NOT EXISTS ctas_ine_tbl AS SELECT 1 / 0; -- ok
CREATE TABLE ctas_ine_tbl AS SELECT 1 / 0 WITH NO DATA; -- error
CREATE TABLE IF NOT EXISTS ctas_ine_tbl AS SELECT 1 / 0 WITH NO DATA; -- ok
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY OFF, TIMING OFF)
  CREATE TABLE ctas_ine_tbl AS SELECT 1 / 0; -- error
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY OFF, TIMING OFF)
  CREATE TABLE IF NOT EXISTS ctas_ine_tbl AS SELECT 1 / 0; -- ok
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY OFF, TIMING OFF)
  CREATE TABLE ctas_ine_tbl AS SELECT 1 / 0 WITH NO DATA; -- error
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY OFF, TIMING OFF)
  CREATE TABLE IF NOT EXISTS ctas_ine_tbl AS SELECT 1 / 0 WITH NO DATA; -- ok
PREPARE ctas_ine_query AS SELECT 1 / 0;
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY OFF, TIMING OFF)
  CREATE TABLE ctas_ine_tbl AS EXECUTE ctas_ine_query; -- error
EXPLAIN (ANALYZE, COSTS OFF, SUMMARY OFF, TIMING OFF)
  CREATE TABLE IF NOT EXISTS ctas_ine_tbl AS EXECUTE ctas_ine_query; -- ok
DROP TABLE ctas_ine_tbl;
reset ivorysql.enable_emptystring_to_null;

--
-- CREATE TABLE AS carries over explicitly created NOT NULL constraints of
-- columns the subquery selects directly, but not those implied by a primary
-- key or an identity column, nor those of expressions or of columns from
-- the nullable side of an outer join.
--
CREATE TABLE ctas_nn_src (a number(5,2) NOT NULL, b varchar2(10) NOT NULL,
  c int, d int PRIMARY KEY, e int GENERATED ALWAYS AS IDENTITY, f int NOT NULL);
INSERT INTO ctas_nn_src (a, b, c, d, f) VALUES (1.5, 'x', NULL, 1, 10);
CREATE TABLE ctas_nn1 AS SELECT * FROM ctas_nn_src;
CREATE TABLE ctas_nn2 AS SELECT a + 0 AS a, b || 'y' AS b, f FROM ctas_nn_src;
CREATE TABLE ctas_nn3 (p, q) AS SELECT a, c FROM ctas_nn_src;
CREATE TABLE ctas_nn4 AS SELECT s.a, t.f FROM ctas_nn_src s
  LEFT JOIN ctas_nn_src t ON s.d = t.d + 100;
CREATE TABLE ctas_nn5 AS SELECT a FROM ctas_nn_src
  UNION ALL SELECT a FROM ctas_nn_src;
CREATE TABLE ctas_nn6 AS SELECT * FROM ctas_nn_src WITH NO DATA;
SELECT attrelid::regclass AS tab, attname, attnotnull
  FROM pg_attribute
 WHERE attrelid IN ('ctas_nn1'::regclass, 'ctas_nn2'::regclass,
                    'ctas_nn3'::regclass, 'ctas_nn4'::regclass,
                    'ctas_nn5'::regclass, 'ctas_nn6'::regclass)
   AND attnum > 0
 ORDER BY attrelid::regclass::text, attnum;
SELECT * FROM ctas_nn4;
INSERT INTO ctas_nn1 (a, b, f) VALUES (NULL, 'z', 1); -- error
INSERT INTO ctas_nn1 (a, b, d, f) VALUES (2, 'z', NULL, 1); -- ok
DROP TABLE ctas_nn1, ctas_nn2, ctas_nn3, ctas_nn4, ctas_nn5, ctas_nn6, ctas_nn_src;

-- A NO INHERIT NOT NULL constraint does not cover the rows of child tables,
-- so it is carried over only when the parent is read alone (ONLY).  An
-- inheritable one is.
CREATE TABLE ctas_nn_p (a int NOT NULL NO INHERIT, b int NOT NULL);
CREATE TABLE ctas_nn_c () INHERITS (ctas_nn_p);
INSERT INTO ctas_nn_p VALUES (1, 1);
INSERT INTO ctas_nn_c VALUES (NULL, 2);
CREATE TABLE ctas_nn7 AS SELECT a, b FROM ctas_nn_p;
CREATE TABLE ctas_nn8 AS SELECT a, b FROM ONLY ctas_nn_p;
CREATE TABLE ctas_nn9 AS SELECT a, b FROM ctas_nn_p WITH NO DATA;
-- CREATE TABLE AS EXECUTE carries them over like the direct statement
CREATE TABLE ctas_nn_s (a int NOT NULL, c int);
INSERT INTO ctas_nn_s VALUES (1, NULL);
PREPARE ctas_nn_q AS SELECT a, c FROM ctas_nn_s;
CREATE TABLE ctas_nn10 AS EXECUTE ctas_nn_q;
CREATE TABLE ctas_nn11 AS EXECUTE ctas_nn_q WITH NO DATA;
SELECT attrelid::regclass AS tab, attname, attnotnull
  FROM pg_attribute
 WHERE attrelid IN ('ctas_nn7'::regclass, 'ctas_nn8'::regclass,
                    'ctas_nn9'::regclass, 'ctas_nn10'::regclass,
                    'ctas_nn11'::regclass)
   AND attnum > 0
 ORDER BY attrelid::regclass::text, attnum;
SELECT * FROM ctas_nn7 ORDER BY b;
DEALLOCATE ctas_nn_q;
DROP TABLE ctas_nn7, ctas_nn8, ctas_nn9, ctas_nn10, ctas_nn11, ctas_nn_s;
DROP TABLE ctas_nn_c, ctas_nn_p;
