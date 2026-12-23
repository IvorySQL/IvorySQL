-- sanity check of system catalog
\set EXECUTE_RUN_PREPARE on
SELECT attrelid, attname, attisinvisible FROM pg_attribute WHERE attisinvisible;


CREATE TABLE htest0 (a int PRIMARY KEY, b text NOT NULL INVISIBLE);
INSERT INTO htest0 (a, b) VALUES (1, 'htest0 one');
INSERT INTO htest0 (a, b) VALUES (2, 'htest0 two');
-- we allow that all columns of a relation be invisible
ALTER TABLE htest0 MODIFY a INVISIBLE;
SELECT * FROM htest0;
ALTER TABLE htest0 MODIFY a VISIBLE;

CREATE TABLE htest1 (a bigserial PRIMARY KEY INVISIBLE, b text);
ALTER TABLE htest1 MODIFY a INVISIBLE;
-- Insert without named column must not include the invisible column
INSERT INTO htest1 VALUES ('htest1 one');
INSERT INTO htest1 VALUES ('htest1 two');
-- INSERT + SELECT * should handle the invisible column
CREATE TABLE htest1_1 (a bigserial PRIMARY KEY, b text);
ALTER TABLE htest1_1 MODIFY a INVISIBLE;
INSERT INTO htest1_1 VALUES ('htest1 one');
WITH cte AS (
	DELETE FROM htest1_1 RETURNING *
) SELECT * FROM cte;
INSERT INTO htest1_1 SELECT * FROM htest0;
SELECT a, b FROM htest1_1;
DROP TABLE htest1_1;

SELECT attrelid::regclass, attname, attisinvisible FROM pg_attribute WHERE attisinvisible;

\d+ htest1

-- DROP/SET invisible attribute
ALTER TABLE htest0 MODIFY b VISIBLE;

\d+ htest0

ALTER TABLE htest0 MODIFY b INVISIBLE;

-- Hidden column are not expandable and must not be returned
SELECT * FROM htest0; -- return only column a
SELECT t.* FROM htest1 t; -- return only column b
-- the whole-row syntax do not take care of the invisible attribute
SELECT t FROM htest1 t; -- return column a and b

-- CTEs based on SELECT * only have visible column returned
WITH foo AS (SELECT * FROM htest1) SELECT * FROM foo; -- Only column b is returned here

-- Use of wildcard or whole-row in a function do not apply the invisible attribute
SELECT row_to_json(t.*) FROM htest0 t;
SELECT row_to_json(t) FROM htest0 t;

-- inheritance, the invisible attribute is inherited
CREATE TABLE htest1_1 () INHERITS (htest1);
SELECT * FROM htest1_1;
\pset format unaligned
\d htest1_1
SET COLINVISIBLE ON
\d htest1_1
SELECT * FROM htest1_1;
SET colinvisible = off;
\d htest1_1
SET COLINVI ON;
SET COLINVISI ON;
SET COLINVISIBL ON;
\d htest1_1
SET colinvis = off;
SET COLINVISIB OFF;
\d htest1_1
\pset format aligned
INSERT INTO htest1_1 VALUES ('htest1 three');
SELECT * FROM htest1_1;
SELECT * FROM htest1;

-- invisible column must be explicitely named to be returned
SELECT a,b FROM htest1_1;
SELECT a,b FROM htest1;
DROP TABLE htest1_1;

-- Default CREATE TABLE ... LIKE includes invisible columns, and they are not uinexpanded in the new table.
CREATE TABLE htest_like1 (LIKE htest1);
\d+ htest_like1
-- CREATE TABLE ... LIKE includes invisible columns, and they are invisible if requested
CREATE TABLE htest_like2 (LIKE htest1 INCLUDING INVISIBLE);
\d+ htest_like2
CREATE TABLE htest_like3 (LIKE htest1 INCLUDING ALL);
\d+ htest_like3
DROP TABLE htest_like1, htest_like2, htest_like3;

-- Insert without named column with and a not null invisible column must have a default value
INSERT INTO htest0 VALUES (3); -- error
ALTER TABLE htest0 ALTER COLUMN b SET DEFAULT 'unknown';
INSERT INTO htest0 VALUES (3);
-- Same with COPY
COPY htest0 TO stdout;
COPY htest0 (a, b) TO stdout;
COPY htest0 FROM stdin;
4
5
\.
SELECT a,b FROM htest0;

-- same but with drop/add the column between invisible columns (virtual columns can be made invisible)
CREATE TABLE htest2 (a serial, b int, c int GENERATED ALWAYS AS (a * 2) STORED);
ALTER TABLE htest2 MODIFY a INVISIBLE;
ALTER TABLE htest2 MODIFY c INVISIBLE;
SELECT * FROM htest2;
INSERT INTO htest2 VALUES (2);
SELECT a,b,c FROM htest2;
ALTER TABLE htest2 DROP COLUMN b;
ALTER TABLE htest2 ADD COLUMN b int;
INSERT INTO htest2 VALUES (4);
SELECT a,b,c FROM htest2;
DROP TABLE htest2 CASCADE;

-- a table can NOT have all columns invisible
CREATE TABLE htest3 (a serial INVISIBLE, b int INVISIBLE);

CREATE TABLE htest3 (a serial, b int);
ALTER TABLE htest3
    ALTER COLUMN a SET INVISIBLE,
    MODIFY b INVISIBLE; -- error
DROP TABLE htest3;

-- Parenthesized visibility changes are applied as one ALTER TABLE statement.
\pset format unaligned
CREATE TABLE htest3_modify (id int, name varchar2(30), age int);
INSERT INTO htest3_modify VALUES (1, 'Alice', 30);
ALTER TABLE htest3_modify MODIFY (id INVISIBLE, name INVISIBLE, age INVISIBLE); -- error
SELECT * FROM htest3_modify;
ALTER TABLE htest3_modify MODIFY (name INVISIBLE, age INVISIBLE);
SELECT * FROM htest3_modify;
ALTER TABLE htest3_modify MODIFY (name VISIBLE, age VISIBLE);
SELECT * FROM htest3_modify;
DROP TABLE htest3_modify;
\pset format aligned

-- inheritance with an additional single invisible column is possible
CREATE TABLE htest3 (a serial INVISIBLE, b int);
SELECT * FROM htest3;
CREATE TABLE htest3_1 (c int INVISIBLE) INHERITS (htest3);
SELECT * FROM htest3_1;
\d+ htest3_1
DROP TABLE htest3_1, htest3;

-- Ordering do not include the invisible column
CREATE TABLE t1 (col1 integer NOT NULL INVISIBLE, col2 integer);
INSERT INTO t1 (col1, col2) VALUES (1, 6), (3, 4);
SELECT * FROM t1 ORDER BY 1 DESC;
SELECT col1,col2 FROM t1 ORDER BY 2 DESC;
-- unless it is called explicitly
SELECT * FROM t1 ORDER BY col1 DESC;
DROP TABLE t1;

-- A table can be partitioned by an invisible column
CREATE TABLE measurement (
	city_id         int not null,
	logdate         date not null INVISIBLE,
	peaktemp        int,
	unitsales       int
) PARTITION BY RANGE (logdate);
CREATE TABLE measurement_y2006m02 PARTITION OF measurement
    FOR VALUES FROM ('2021-01-01') TO ('2021-03-01');
CREATE TABLE measurement_y2006m03 PARTITION OF measurement
    FOR VALUES FROM ('2021-03-01') TO ('2021-05-01');
INSERT INTO measurement (city_id, logdate, peaktemp, unitsales) VALUES (1, '2021-02-28', 34, 4);
INSERT INTO measurement (city_id, logdate, peaktemp, unitsales) VALUES (1, '2021-04-12', 42, 6);
EXPLAIN VERBOSE SELECT * FROM measurement;
SELECT * FROM measurement;
SELECT city_id, logdate, peaktemp, unitsales FROM measurement;
DROP TABLE measurement CASCADE;
-- Same but unitsales is invisible instead of the partition key
CREATE TABLE measurement (
	city_id         int not null,
	logdate         date not null,
	peaktemp        int,
	unitsales       int INVISIBLE
) PARTITION BY RANGE (logdate);
CREATE TABLE measurement_y2006m02 PARTITION OF measurement
    FOR VALUES FROM ('2021-01-01') TO ('2021-03-01');
CREATE TABLE measurement_y2006m03 PARTITION OF measurement
    FOR VALUES FROM ('2021-03-01') TO ('2021-05-01');
INSERT INTO measurement (city_id, logdate, peaktemp, unitsales) VALUES (1, '2021-02-28', 34, 4);
INSERT INTO measurement (city_id, logdate, peaktemp, unitsales) VALUES (1, '2021-04-12', 42, 6);
EXPLAIN VERBOSE SELECT * FROM measurement;
SELECT * FROM measurement;
SELECT city_id, logdate, peaktemp, unitsales FROM measurement;
SELECT * FROM measurement_y2006m03;
DROP TABLE measurement CASCADE;

-- Temporary tables can have invisible columns too.
CREATE TEMPORARY TABLE htest_tmp (col1 integer NOT NULL INVISIBLE, col2 integer);
ALTER TABLE htest_tmp MODIFY col1 INVISIBLE;
INSERT INTO htest_tmp (col1, col2) VALUES (1, 6), (3, 4);
SELECT * FROM htest_tmp ORDER BY 1 DESC;
DROP TABLE htest_tmp;

-- A table can use a composite type as an invisible column
CREATE TYPE compfoo AS (f1 int, f2 text);
CREATE TABLE htest4 (
    a int,
    b compfoo INVISIBLE
);
SELECT * FROM htest4;
DROP TABLE htest4;
DROP TYPE compfoo;

-- Foreign key constraints can be defined on invisible columns, or invisible columns can be referenced.
CREATE TABLE t1 (col1 integer UNIQUE INVISIBLE, col2 integer);
CREATE TABLE t2 (col1 integer PRIMARY KEY INVISIBLE, col2 integer);
ALTER TABLE t1 ADD CONSTRAINT fk_t1_col1 FOREIGN KEY (col1) REFERENCES t2(col1);
ALTER TABLE t2 ADD CONSTRAINT fk_t2_col1 FOREIGN KEY (col1) REFERENCES t1(col1);
DROP TABLE t1, t2 CASCADE;

-- CHECK constraints can be defined on invisible columns.
CREATE TABLE t1 (col1 integer CHECK (col1 > 2) INVISIBLE, col2 integer NOT NULL);
ALTER TABLE t1 MODIFY col1 INVISIBLE;
INSERT INTO t1 (col1, col2) VALUES (1, 6); -- error
INSERT INTO t1 (col1, col2) VALUES (3, 6);
-- An index can reference a invisible column
CREATE INDEX ON t1 (col1);
ALTER TABLE t1
  ALTER COLUMN col1 TYPE bigint,
  ALTER COLUMN col1 DROP INVISIBLE,
  MODIFY col2 INVISIBLE;
\d+ t1
DROP TABLE t1;

-- View must not include the invisible column when not explicitly listed
CREATE VIEW viewt1 AS SELECT * FROM htest1;
\d viewt1
SELECT * FROM viewt1;
-- If the invisible attribute on the column is removed the view result must not change
ALTER TABLE htest1 MODIFY a VISIBLE;
SELECT * FROM viewt1;
ALTER TABLE htest1 MODIFY a INVISIBLE;
DROP VIEW viewt1;
-- Materialized view must include the invisible column when explicitly listed
-- but the column is not invisible in the materialized view.
CREATE VIEW viewt1 AS SELECT a, b FROM htest1;
\d viewt1
SELECT * FROM viewt1;

-- Materialized view must not include the invisible column when not explicitly listed
CREATE MATERIALIZED VIEW mviewt1 AS SELECT * FROM htest1;
\d mviewt1
REFRESH MATERIALIZED VIEW mviewt1;
SELECT * FROM mviewt1;
DROP MATERIALIZED VIEW mviewt1;
-- Materialized view must include the invisible column when explicitly listed
-- but the column is not invisible in the materialized view.
CREATE MATERIALIZED VIEW mviewt1 AS SELECT a, b FROM htest1;
\d mviewt1
REFRESH MATERIALIZED VIEW mviewt1;
SELECT * FROM mviewt1;

-- typed tables with invisible column is not supported
CREATE TYPE htest_type AS (f1 integer, f2 text, f3 bigint);
CREATE TABLE htest28 OF htest_type (f1 WITH OPTIONS DEFAULT 3);
ALTER TABLE htest28 MODIFY f1 INVISIBLE; -- error
DROP TYPE htest_type CASCADE;

-- Prepared statements
PREPARE q1 AS SELECT * FROM htest1 WHERE a > $1;
EXECUTE q1(0);
ALTER TABLE htest1 MODIFY a VISIBLE;
EXECUTE q1(0); -- error: cached plan change result type
ALTER TABLE htest1 MODIFY a INVISIBLE;
EXECUTE q1(0);
DEALLOCATE q1;

-- Oracle documents VISIBLE | INVISIBLE before DEFAULT and the inline
-- constraints: column datatype [VISIBLE | INVISIBLE] [DEFAULT expr] [constraints]
CREATE TABLE htest_ord (
    a int,
    b int INVISIBLE DEFAULT 5,
    c int INVISIBLE NOT NULL,
    d int INVISIBLE PRIMARY KEY,
    e int VISIBLE DEFAULT 7 CHECK (e > 0),
    f int INVISIBLE GENERATED ALWAYS AS (a * 2)
);
SELECT attname, attisinvisible FROM pg_attribute
  WHERE attrelid = 'htest_ord'::regclass AND attnum > 0 ORDER BY attnum;
INSERT INTO htest_ord (a, c, d) VALUES (1, 10, 20);
SELECT * FROM htest_ord ORDER BY a;
SELECT a, b, c, d, e, f FROM htest_ord ORDER BY a;
ALTER TABLE htest_ord ADD (g int INVISIBLE DEFAULT 9);
SELECT * FROM htest_ord ORDER BY a;
SELECT a, g FROM htest_ord ORDER BY a;
-- The trailing form keeps working.
CREATE TABLE htest_ord2 (a int, b int DEFAULT 1 NOT NULL INVISIBLE);
SELECT attname, attisinvisible FROM pg_attribute
  WHERE attrelid = 'htest_ord2'::regclass AND attnum > 0 ORDER BY attnum;
-- Only one visibility clause per column.
CREATE TABLE htest_ord3 (a int, b int INVISIBLE DEFAULT 1 VISIBLE);
-- Visibility before DEFAULT plus NOT NULL, before an identity clause and
-- before an inline REFERENCES constraint (Oracle's documented order).
CREATE TABLE htest_ord4 (
    a int PRIMARY KEY,
    b int INVISIBLE DEFAULT 5 NOT NULL,
    c int INVISIBLE GENERATED ALWAYS AS IDENTITY,
    d int INVISIBLE REFERENCES htest_ord (d)
);
SELECT attname, attisinvisible, attnotnull, attidentity FROM pg_attribute
  WHERE attrelid = 'htest_ord4'::regclass AND attnum > 0 ORDER BY attnum;
INSERT INTO htest_ord4 (a, d) VALUES (1, 20);
INSERT INTO htest_ord4 (a) VALUES (2);
SELECT * FROM htest_ord4 ORDER BY a;
SELECT a, b, c, d FROM htest_ord4 ORDER BY a;
INSERT INTO htest_ord4 (a, b) VALUES (3, NULL); -- error: not null
INSERT INTO htest_ord4 (a, c) VALUES (4, 100); -- error: identity always
INSERT INTO htest_ord4 (a, d) VALUES (5, 99); -- error: foreign key
DROP TABLE htest_ord4;
-- COLLATE may precede the visibility clause, as in Oracle.
CREATE TABLE htest_ord5 (a int, b varchar2(10) COLLATE "C" INVISIBLE DEFAULT 'x');
SELECT attname, attisinvisible FROM pg_attribute
  WHERE attrelid = 'htest_ord5'::regclass AND attnum > 0 ORDER BY attnum;
DROP TABLE htest_ord5;
-- COLLATE may not follow it (Oracle: datatype [COLLATE ...] [VISIBLE | INVISIBLE]).
CREATE TABLE htest_ord6 (a int, b varchar2(10) INVISIBLE COLLATE "C" DEFAULT 'x');
CREATE TABLE htest_ord6 (a int, b varchar2(10) INVISIBLE COLLATE "C");
-- The trailing form still accepts COLLATE among the qualifiers.
CREATE TABLE htest_ord7 (a int, b varchar2(10) DEFAULT 'x' COLLATE "C" INVISIBLE);
SELECT attname, attisinvisible,
       attcollation = (SELECT oid FROM pg_collation WHERE collname = 'C') AS c_coll
  FROM pg_attribute
  WHERE attrelid = 'htest_ord7'::regclass AND attnum > 0 ORDER BY attnum;
DROP TABLE htest_ord7;
-- Oracle rejects the visibility clause between other column qualifiers;
-- only its documented position and the trailing form are accepted.
CREATE TABLE htest_ord6 (a int, b int DEFAULT 5 INVISIBLE NOT NULL);
CREATE TABLE htest_ord6 (a int, b int GENERATED ALWAYS AS IDENTITY INVISIBLE NOT NULL);
CREATE TABLE htest_ord6 (a int, b int NOT NULL VISIBLE DEFAULT 5);
DROP TABLE htest_ord, htest_ord2;


-- SELECT * INTO and RETURNING * INTO has the same
-- behavior, the invisible column is not returned.
CREATE OR REPLACE PROCEDURE test_plpgsq_returning (p_a integer)
AS $$
DECLARE
    v_lbl text;
BEGIN
    SELECT * INTO v_lbl FROM htest1 WHERE a = p_a;
    RAISE NOTICE 'SELECT INTO Col b : %', v_lbl;

    DELETE FROM htest1 WHERE a = p_a
        RETURNING * INTO v_lbl; 
    IF FOUND THEN
	RAISE NOTICE 'RETURNING INTO Col b : %', v_lbl;
    ELSE
        RAISE NOTICE 'Noting found';
    END IF;
END
$$
LANGUAGE plpgsql;

CALL test_plpgsq_returning(1);

-- Cleanup
DROP TABLE htest0, htest1 CASCADE;

