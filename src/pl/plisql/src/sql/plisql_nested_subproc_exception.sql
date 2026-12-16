--
-- Assignments a nested subprogram makes to the variables of its enclosing
-- blocks are kept when the subprogram is left by an exception.
--
CREATE TABLE nsx_t (id number PRIMARY KEY);
INSERT INTO nsx_t VALUES (1);

-- The step marker set by the failing subprogram reaches the handler.
CREATE OR REPLACE PROCEDURE nsx_steps IS
  v_step varchar2(30) := 'start';
  PROCEDURE load_rows IS
  BEGIN
    v_step := 'load_rows';
    RAISE no_data_found;
  END;
BEGIN
  load_rows;
EXCEPTION
  WHEN OTHERS THEN
    raise notice 'failed at step %', v_step;
END;
/
CALL nsx_steps();

-- Same in an anonymous block, with the handler in an inner block.
DECLARE
  x number := 1;
  boom EXCEPTION;
  PROCEDURE p IS
  BEGIN
    x := 2;
    RAISE boom;
  END;
BEGIN
  BEGIN
    p;
  EXCEPTION
    WHEN boom THEN NULL;
  END;
  raise notice 'x = %', x;
END;
/

-- Two levels of nesting, error caught by the outermost block.
DECLARE
  x number := 0;
  PROCEDURE inner_p IS BEGIN x := x + 10; RAISE no_data_found; END;
  PROCEDURE outer_p IS BEGIN x := x + 1; inner_p; END;
BEGIN
  BEGIN
    outer_p;
  EXCEPTION
    WHEN no_data_found THEN NULL;
  END;
  raise notice 'x = %', x;
END;
/

-- Error caught in the middle subprogram, which then returns normally.
DECLARE
  x number := 0;
  PROCEDURE inner_p IS BEGIN x := x + 10; RAISE no_data_found; END;
  PROCEDURE outer_p IS
  BEGIN
    x := x + 1;
    BEGIN
      inner_p;
    EXCEPTION
      WHEN no_data_found THEN x := x + 100;
    END;
  END;
BEGIN
  outer_p;
  raise notice 'x = %', x;
END;
/

-- A nested function failing inside an expression.
DECLARE
  calls number := 0;
  r number;
  FUNCTION f(a number) RETURN number IS
  BEGIN
    calls := calls + 1;
    RETURN 1 / a;
  END;
BEGIN
  BEGIN
    r := f(1) + f(0);
  EXCEPTION
    WHEN OTHERS THEN NULL;
  END;
  raise notice 'calls = %', calls;
END;
/

-- Record and character variables, error from a SQL statement.
DECLARE
  r nsx_t%ROWTYPE;
  s varchar2(100) := 'a';
  done number := 0;
  PROCEDURE ins(i number) IS
  BEGIN
    r.id := i;
    s := s || i;
    INSERT INTO nsx_t VALUES (i);
    done := done + 1;
  END;
BEGIN
  BEGIN
    ins(2);
    ins(1);
    ins(3);
  EXCEPTION
    WHEN OTHERS THEN NULL;
  END;
  raise notice 'r.id = %, s = %, done = %', r.id, s, done;
END;
/

-- The error comes from a standalone function called by a query inside the
-- nested subprogram, so deeper SPI levels are still open when it is caught.
CREATE OR REPLACE FUNCTION nsx_div(a number) RETURN number IS
BEGIN
  RETURN 1 / a;
END;
/
DECLARE
  x number := 0;
  PROCEDURE p IS
    v number;
  BEGIN
    x := 9;
    SELECT nsx_div(0) INTO v FROM dual;
  END;
BEGIN
  BEGIN
    p;
  EXCEPTION
    WHEN OTHERS THEN NULL;
  END;
  raise notice 'x = %', x;
END;
/

-- The original error is still the one reported when nothing handles it.
DECLARE
  x number := 0;
  v number;
  PROCEDURE p IS BEGIN x := 5; v := 1 / x; v := 1 / (x - 5); END;
BEGIN
  p;
END;
/

-- OUT parameters are still not passed back when the subprogram fails.
DECLARE
  g number := 0;
  o number := 1;
  PROCEDURE p(r OUT number) IS
  BEGIN
    r := 99;
    g := 7;
    RAISE no_data_found;
  END;
BEGIN
  BEGIN
    p(o);
  EXCEPTION
    WHEN no_data_found THEN NULL;
  END;
  raise notice 'o = %, g = %', o, g;
END;
/

DROP FUNCTION nsx_div;
DROP PROCEDURE nsx_steps;
DROP TABLE nsx_t;
