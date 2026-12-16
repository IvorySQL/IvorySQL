--
-- INTERVAL YEAR TO MONTH
--

-- Valid Interval Literals
SELECT INTERVAL'1-1' YEAR TO MONTH;

SELECT INTERVAL '123-2' YEAR(3) TO MONTH;

SELECT INTERVAL'11' YEAR;

SELECT INTERVAL'356' YEAR(3);

SELECT INTERVAL'12' MONTH;

SELECT INTERVAL'1200' MONTH(3);


-- If the leading field is YEAR and the trailing field is MONTH, 
-- then the range of integer values for the month field is 0 to 11.
SELECT INTERVAL'1-11' YEAR TO MONTH;

SELECT INTERVAL'1-12' YEAR TO MONTH;	

CREATE TABLE TEST_YMINTERVAL(a interval year(4) to month);

INSERT INTO TEST_YMINTERVAL (a) VALUES ('0-1');

INSERT INTO TEST_YMINTERVAL (a) VALUES ('1-2');

INSERT INTO TEST_YMINTERVAL (a) VALUES ('12-3');

INSERT INTO TEST_YMINTERVAL (a) VALUES ('123-4');

INSERT INTO TEST_YMINTERVAL (a) VALUES ('1234-5');

-- Precision out of range
INSERT INTO TEST_YMINTERVAL (a) VALUES ('12345-6');


-- Comparison operator
SELECT * FROM TEST_YMINTERVAL WHERE TEST_YMINTERVAL.a = interval'12-3' year to month;

SELECT * FROM TEST_YMINTERVAL WHERE TEST_YMINTERVAL.a <> interval'12-3' year to month;

SELECT * FROM TEST_YMINTERVAL WHERE TEST_YMINTERVAL.a > interval'12-3' year to month;

SELECT * FROM TEST_YMINTERVAL WHERE TEST_YMINTERVAL.a >= interval'12-3' year to month;

SELECT * FROM TEST_YMINTERVAL WHERE TEST_YMINTERVAL.a < interval'12-3' year to month;

SELECT * FROM TEST_YMINTERVAL WHERE TEST_YMINTERVAL.a <= interval'12-3' year to month;


-- "+" operator
SELECT TEST_YMINTERVAL.a + interval'1-1' year to month FROM TEST_YMINTERVAL;

-- "-" operator
SELECT TEST_YMINTERVAL.a - interval'1-1' year to month FROM TEST_YMINTERVAL;


-- AGGREGATE
SELECT MAX(a) FROM TEST_YMINTERVAL;

SELECT MIN(a) FROM TEST_YMINTERVAL;


-- index 
CREATE INDEX test_yminterval_btree on TEST_YMINTERVAL(a);

CREATE INDEX test_yminterval_hash on TEST_YMINTERVAL USING hash (a);

CREATE INDEX test_yminterval_brin on TEST_YMINTERVAL USING brin (a);


--
-- INTERVAL DAY TO SECOND
--

-- Valid Interval Literals
SELECT INTERVAL '4 5:12:10.222' DAY TO SECOND(3);

SELECT INTERVAL '4 5:12' DAY TO MINUTE;

SELECT INTERVAL '400 5' DAY(3) TO HOUR;

SELECT INTERVAL '400' DAY(3);

SELECT INTERVAL '11:12:10.2222222' HOUR TO SECOND(7);

SELECT INTERVAL '11:20' HOUR TO MINUTE;

SELECT INTERVAL '10' HOUR;

SELECT INTERVAL '10:22' MINUTE TO SECOND;

SELECT INTERVAL '10' MINUTE;

SELECT INTERVAL '4' DAY;

SELECT INTERVAL '25' HOUR;

SELECT INTERVAL '40' MINUTE;

SELECT INTERVAL '120' HOUR(3);

SELECT INTERVAL '30.12345' SECOND(2,4);


-- The valid range of values for the trailing field are as follows:
-- HOUR: 0 to 23
-- MINUTE: 0 to 59
-- SECOND: 0 to 59.999999999
SELECT INTERVAL '400 24' DAY(3) TO HOUR;	--ERROR

SELECT INTERVAL '4 5:60' DAY TO MINUTE;		--ERROR

SELECT INTERVAL '4 5:12:60' DAY TO SECOND(3);	--ERROR	


CREATE TABLE TEST_DSINTERVAL(a interval day(4) to second(6));

INSERT INTO TEST_DSINTERVAL (a) VALUES ('0 0:0:0');

INSERT INTO TEST_DSINTERVAL (a) VALUES ('1 1:1:1.123');

INSERT INTO TEST_DSINTERVAL (a) VALUES ('12 1:1:1.123456');

INSERT INTO TEST_DSINTERVAL (a) VALUES ('123 1:1:1.123456789');

INSERT INTO TEST_DSINTERVAL (a) VALUES ('1234 1:1:1.123456789');

-- Precision out of range
INSERT INTO TEST_DSINTERVAL (a) VALUES ('12345 1:1:1.123456');


-- Comparison operator
SELECT * FROM TEST_DSINTERVAL WHERE TEST_DSINTERVAL.a = interval'12 1:1:1.123456' day to second;

SELECT * FROM TEST_DSINTERVAL WHERE TEST_DSINTERVAL.a <> interval'12 1:1:1.123456' day to second;

SELECT * FROM TEST_DSINTERVAL WHERE TEST_DSINTERVAL.a > interval'12 1:1:1.123456' day to second;

SELECT * FROM TEST_DSINTERVAL WHERE TEST_DSINTERVAL.a >= interval'12 1:1:1.123456' day to second;

SELECT * FROM TEST_DSINTERVAL WHERE TEST_DSINTERVAL.a < interval'12 1:1:1.123456' day to second;

SELECT * FROM TEST_DSINTERVAL WHERE TEST_DSINTERVAL.a <= interval'12 1:1:1.123456' day to second;


-- "+" operator
SELECT TEST_DSINTERVAL.a + interval'1 1:1:1' day to second FROM TEST_DSINTERVAL;

-- "-" operator
SELECT TEST_DSINTERVAL.a - interval'1 1:1:1' day to second FROM TEST_DSINTERVAL;

-- AGGREGATE
SELECT MAX(a) FROM TEST_DSINTERVAL;

SELECT MIN(a) FROM TEST_DSINTERVAL;


-- index
CREATE INDEX test_dsinterval_btree on TEST_DSINTERVAL(a);

CREATE INDEX test_dsinterval_hash on TEST_DSINTERVAL USING hash (a);

CREATE INDEX test_dsinterval_brin on TEST_DSINTERVAL USING brin (a);


--
-- Converting an interval to text uses the precision of its type
--

-- Column of INTERVAL DAY(4) TO SECOND(6)
SELECT a, TO_CHAR(a), a || '', 'x' || a, a || 'x' FROM TEST_DSINTERVAL ORDER BY a;

-- Column of INTERVAL YEAR(4) TO MONTH
SELECT a, TO_CHAR(a), a || '' FROM TEST_YMINTERVAL ORDER BY a;

-- Other precisions, including negative values
CREATE TABLE TEST_INTERVAL_TEXT(a interval day(3) to second(2), b interval year(3) to month);

INSERT INTO TEST_INTERVAL_TEXT VALUES ('5 01:02:03.45', '1-6');

INSERT INTO TEST_INTERVAL_TEXT VALUES ('123 23:59:59.99', '123-11');

INSERT INTO TEST_INTERVAL_TEXT VALUES ('-5 01:02:03.45', '-1-6');

SELECT a, TO_CHAR(a), a || '', b, TO_CHAR(b), b || '' FROM TEST_INTERVAL_TEXT ORDER BY a;

-- Oracle raises ORA-25137 for CAST() of an interval to a character type, while
-- IvorySQL converts the value; the conversion prints the precision as well
SELECT a, CAST(a AS VARCHAR2(40)) AS a_vc2, a::varchar(30) AS a_vc, CAST(b AS VARCHAR2(10)) AS b_vc2
FROM TEST_INTERVAL_TEXT ORDER BY a;

-- The precision of a cast of the interval itself
SELECT TO_CHAR(CAST(INTERVAL '5 00:00:00.25' DAY TO SECOND AS INTERVAL DAY(4) TO SECOND(2)));

SELECT CAST(a AS INTERVAL DAY(9) TO SECOND) || '', CAST(b AS INTERVAL YEAR(5) TO MONTH) || '' FROM TEST_INTERVAL_TEXT ORDER BY a;

-- Literals follow the precision written in the literal
SELECT TO_CHAR(INTERVAL '5' DAY), INTERVAL '5' DAY || '';

SELECT TO_CHAR(INTERVAL '90' MINUTE), INTERVAL '999' DAY(3) || '', TO_CHAR(INTERVAL '1-6' YEAR TO MONTH);

-- The result of a function or an arithmetic operator has no declared precision
SELECT TO_CHAR(NUMTODSINTERVAL(90000, 'SECOND')), NUMTODSINTERVAL(90000, 'SECOND') || '',
       TO_CHAR(TO_DSINTERVAL('5 01:02:03.45')), TO_YMINTERVAL('1-6') || '';

SELECT TO_CHAR(a + INTERVAL '1' DAY), (a + INTERVAL '1' DAY) || '' FROM TEST_INTERVAL_TEXT WHERE a = INTERVAL '5 01:02:03.45' DAY TO SECOND;

-- Conversions in WHERE and ORDER BY
SELECT a FROM TEST_INTERVAL_TEXT WHERE TO_CHAR(a) LIKE '+005%';

SELECT a FROM TEST_INTERVAL_TEXT WHERE a || '' = '+005 01:02:03.45';

SELECT b FROM TEST_INTERVAL_TEXT WHERE b || '' = '-001-06';

SELECT a FROM TEST_INTERVAL_TEXT WHERE CAST(a AS VARCHAR2(40)) = '-005 01:02:03.45';

SELECT a FROM TEST_INTERVAL_TEXT ORDER BY a || '';

-- Index on the text of an interval
CREATE INDEX test_interval_text_idx ON TEST_INTERVAL_TEXT (TO_CHAR(a));

SET enable_seqscan = off;

SELECT a FROM TEST_INTERVAL_TEXT WHERE TO_CHAR(a) = '+123 23:59:59.99';

RESET enable_seqscan;

-- Implicit assignments print the declared precision as well
CREATE TABLE test_interval_mode(a interval day(3) to second(2));
INSERT INTO test_interval_mode VALUES ('5 01:02:03.45');
CREATE TABLE test_interval_mode_text(s varchar2(40));
INSERT INTO test_interval_mode_text SELECT a FROM test_interval_mode;
SELECT s FROM test_interval_mode_text;
UPDATE test_interval_mode_text SET s = 'x';
UPDATE test_interval_mode_text SET s = (SELECT a FROM test_interval_mode);
SELECT s FROM test_interval_mode_text;
DROP TABLE test_interval_mode_text;

-- Expression indexes keep the semantics of the mode that created them
SET ivorysql.compatible_mode = pg;
CREATE INDEX test_interval_mode_pg_idx ON test_interval_mode (sys.to_char(a));
SET enable_seqscan = off;
SELECT a FROM test_interval_mode WHERE sys.to_char(a) = '+000000005 01:02:03.450000000';
SET ivorysql.compatible_mode = oracle;
SELECT a FROM test_interval_mode WHERE TO_CHAR(a) = '+005 01:02:03.45';
SET enable_seqscan = on;
DROP INDEX test_interval_mode_pg_idx;
CREATE INDEX test_interval_mode_ora_idx ON test_interval_mode (TO_CHAR(a));
SET ivorysql.compatible_mode = pg;
SET enable_seqscan = off;
SELECT a FROM test_interval_mode WHERE sys.to_char(a) = '+000000005 01:02:03.450000000';
SET ivorysql.compatible_mode = oracle;
SELECT a FROM test_interval_mode WHERE TO_CHAR(a) = '+005 01:02:03.45';
SELECT s FROM test_interval_mode, LATERAL pg_catalog.unnest(ARRAY[sys.to_char(test_interval_mode.a)]) u(s);
SELECT s, t FROM test_interval_mode, LATERAL unnest(ARRAY[sys.to_char(test_interval_mode.a)], ARRAY['x']) u(s, t);
RESET enable_seqscan;
DROP TABLE test_interval_mode;

-- A stored generation expression keeps the semantics of the mode that created it
CREATE TABLE test_interval_gen(a interval day(3) to second(2));
INSERT INTO test_interval_gen(a) VALUES ('5 01:02:03.45');
SET ivorysql.compatible_mode = pg;
ALTER TABLE test_interval_gen ADD COLUMN g text GENERATED ALWAYS AS (sys.to_char(a)) STORED;
INSERT INTO test_interval_gen(a) VALUES ('7 01:02:03.45');
SET ivorysql.compatible_mode = oracle;
ALTER TABLE test_interval_gen ALTER COLUMN g TYPE text;
INSERT INTO test_interval_gen(a) VALUES ('6 01:02:03.45');
SELECT a, g FROM test_interval_gen ORDER BY a;
DROP TABLE test_interval_gen;

-- View
CREATE VIEW test_interval_text_view AS SELECT a, TO_CHAR(a) AS a_text, a || '' AS a_cat FROM TEST_INTERVAL_TEXT;

SELECT a_text, a_cat FROM test_interval_text_view ORDER BY a;

DROP VIEW test_interval_text_view;

-- PL/SQL variable
DECLARE
    v interval day(3) to second(2) := INTERVAL '5 01:02:03.45' DAY TO SECOND;
    line TEXT;
    status INTEGER;
BEGIN
    dbms_output.enable();
    dbms_output.put_line(TO_CHAR(v));
    dbms_output.get_line(line, status);
    RAISE NOTICE 'PL/SQL TO_CHAR: [%]', line;
    dbms_output.put_line(v || '');
    dbms_output.get_line(line, status);
    RAISE NOTICE 'PL/SQL concatenation: [%]', line;
END;
/

DROP TABLE TEST_INTERVAL_TEXT;

-- drop table
DROP TABLE TEST_YMINTERVAL;

DROP TABLE TEST_DSINTERVAL;
