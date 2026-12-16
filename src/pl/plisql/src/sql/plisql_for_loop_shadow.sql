--
-- The loop index of a query FOR loop is implicitly declared as a record
-- local to the loop, and it overrides any variable of the same name
-- declared outside the loop (Oracle compatibility).
--
CREATE TABLE for_shadow_t (a number, b number, name varchar2(10));
INSERT INTO for_shadow_t VALUES (1, 10, 'x');
INSERT INTO for_shadow_t VALUES (2, 20, 'y');

-- Test 1: outer %ROWTYPE variable of the same name, columns in another order
DECLARE
  rec for_shadow_t%ROWTYPE;
  s number := 0;
BEGIN
  FOR rec IN (SELECT b, a, name FROM for_shadow_t ORDER BY a) LOOP
    s := s + rec.a;
  END LOOP;
  RAISE INFO 'sum(a) = %, rec.a after loop = %', s, rec.a;
END;
/

-- Test 2: query selects a subset of the columns
DECLARE
  rec for_shadow_t%ROWTYPE;
  s number := 0;
BEGIN
  FOR rec IN (SELECT b FROM for_shadow_t) LOOP
    s := s + rec.b;
  END LOOP;
  RAISE INFO 'sum(b) = %', s;
END;
/

-- Test 3: computed column with the name of another field
DECLARE
  rec for_shadow_t%ROWTYPE;
  s number := 0;
BEGIN
  FOR rec IN (SELECT a * 100 AS b, a FROM for_shadow_t) LOOP
    s := s + rec.b;
  END LOOP;
  RAISE INFO 'sum(b) = %', s;
END;
/

-- Test 4: the outer record keeps its value
DECLARE
  rec for_shadow_t%ROWTYPE;
  tot number := 0;
BEGIN
  SELECT * INTO rec FROM for_shadow_t WHERE a = 1;
  FOR rec IN (SELECT * FROM for_shadow_t WHERE a = 2) LOOP
    tot := tot + rec.b;
  END LOOP;
  RAISE INFO 'tot = %, rec.a = %, rec.name = %', tot, rec.a, rec.name;
END;
/

-- Test 5: TYPE ... IS RECORD variable of the same name
DECLARE
  TYPE rt IS RECORD (a number);
  r rt;
  s number := 0;
BEGIN
  r.a := 100;
  FOR r IN (SELECT 1 a FROM dual UNION ALL SELECT 2 FROM dual) LOOP
    s := s + r.a;
  END LOOP;
  RAISE INFO 's = %, r.a = %', s, r.a;
END;
/

-- Test 6: variable of an enclosing block; the query itself still sees it
DECLARE
  rec for_shadow_t%ROWTYPE;
  s number := 0;
BEGIN
  rec.a := 1;
  BEGIN
    FOR rec IN (SELECT b, a FROM for_shadow_t WHERE a > rec.a) LOOP
      s := s + rec.a;
    END LOOP;
  END;
  RAISE INFO 's = %, rec.a = %', s, rec.a;
END;
/

-- Test 7: an explicit cursor FOR loop behaves the same way
DECLARE
  CURSOR c IS SELECT b, a FROM for_shadow_t ORDER BY a;
  rec for_shadow_t%ROWTYPE;
  s number := 0;
BEGIN
  FOR rec IN c LOOP
    s := s + rec.a;
  END LOOP;
  RAISE INFO 's = %, rec.a after loop = %', s, rec.a;
END;
/

-- Test 8: scalar targets keep working
DECLARE
  x number;
  y number;
  s number := 0;
BEGIN
  FOR x, y IN (SELECT a, b FROM for_shadow_t) LOOP
    s := s + x * y;
  END LOOP;
  RAISE INFO 's = %', s;
END;
/

DROP TABLE for_shadow_t;
