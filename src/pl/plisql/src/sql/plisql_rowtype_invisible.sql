--
-- %ROWTYPE and invisible columns
--
-- Oracle leaves invisible columns out of a table's %ROWTYPE, so
-- "SELECT * INTO rec" fills the visible fields in order.  The values
-- must never shift into an invisible field.
--
CREATE TABLE inv_rt (a int, b int INVISIBLE, c int, d varchar2(10));
INSERT INTO inv_rt (a, b, c, d) VALUES (1, 2, 3, 'x');

-- SELECT * INTO
DECLARE
  r inv_rt%ROWTYPE;
BEGIN
  SELECT * INTO r FROM inv_rt;
  RAISE NOTICE 'a=% b=% c=% d=%', r.a, r.b, r.c, r.d;
END;
/

-- explicit visible column list
DECLARE
  r inv_rt%ROWTYPE;
BEGIN
  SELECT a, c, d INTO r FROM inv_rt;
  RAISE NOTICE 'a=% b=% c=% d=%', r.a, r.b, r.c, r.d;
END;
/

-- full column list still works positionally
DECLARE
  r inv_rt%ROWTYPE;
BEGIN
  SELECT a, b, c, d INTO r FROM inv_rt;
  RAISE NOTICE 'a=% b=% c=% d=%', r.a, r.b, r.c, r.d;
END;
/

-- FETCH from a SELECT * cursor
DECLARE
  r inv_rt%ROWTYPE;
  CURSOR cu IS SELECT * FROM inv_rt;
BEGIN
  OPEN cu;
  FETCH cu INTO r;
  CLOSE cu;
  RAISE NOTICE 'a=% b=% c=% d=%', r.a, r.b, r.c, r.d;
END;
/

-- EXECUTE ... INTO
DECLARE
  r inv_rt%ROWTYPE;
BEGIN
  EXECUTE 'SELECT * FROM inv_rt' INTO r;
  RAISE NOTICE 'a=% b=% c=% d=%', r.a, r.b, r.c, r.d;
END;
/

-- copying a SELECT * record into another table must not move data
CREATE TABLE inv_rt2 (a int, b int INVISIBLE, c int, d varchar2(10));
DECLARE
  r inv_rt%ROWTYPE;
BEGIN
  SELECT * INTO r FROM inv_rt;
  INSERT INTO inv_rt2 (a, b, c, d) VALUES (r.a, r.b, r.c, r.d);
END;
/
SELECT a, b, c, d FROM inv_rt2;

-- column made invisible after creation (a dropped column in between, too)
CREATE TABLE inv_rt3 (a int, x int, b int, c int);
ALTER TABLE inv_rt3 DROP COLUMN x;
INSERT INTO inv_rt3 VALUES (10, 20, 30);
ALTER TABLE inv_rt3 MODIFY (b INVISIBLE);
DECLARE
  r inv_rt3%ROWTYPE;
BEGIN
  SELECT * INTO r FROM inv_rt3;
  RAISE NOTICE 'a=% b=% c=%', r.a, r.b, r.c;
END;
/

-- a table without invisible columns is unaffected
CREATE TABLE inv_rt4 (a int, b int, c int);
INSERT INTO inv_rt4 VALUES (1, 2, 3);
DECLARE
  r inv_rt4%ROWTYPE;
BEGIN
  SELECT a, b INTO r FROM inv_rt4;
  RAISE NOTICE 'a=% b=% c=%', r.a, r.b, r.c;
END;
/

DROP TABLE inv_rt, inv_rt2, inv_rt3, inv_rt4;
