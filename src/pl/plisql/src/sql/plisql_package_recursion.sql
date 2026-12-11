-- Recursive package routines must preserve each invocation's datums.
CREATE TABLE pkg_rec_row (n NUMBER, s VARCHAR2(20));
CREATE TABLE pkg_rec_nested_row (n int, detail pkg_rec_row, s VARCHAR2(20));

CREATE FUNCTION pkg_rec_int(n int) RETURN int IS
  subtotal int := 0;
BEGIN
  IF n > 0 THEN
    subtotal := pkg_rec_int(n - 1);
    subtotal := subtotal + n;
  END IF;
  RETURN subtotal;
END;
/

CREATE FUNCTION pkg_rec_values(n NUMBER) RETURN VARCHAR2 IS
  a NUMBER[] := ARRAY[n, n + 10];
  r pkg_rec_row%ROWTYPE;
  s VARCHAR2(20) := '[' || n || ']';
  tail VARCHAR2(100);
BEGIN
  r.n := a[2];
  r.s := s;
  IF n > 0 THEN
    tail := pkg_rec_values(n - 1);
  END IF;
  RETURN r.s || ':' || r.n || ':' || a[1] || ':' || s || tail;
END;
/

CREATE FUNCTION pkg_rec_num(n NUMBER) RETURN NUMBER IS
  subtotal NUMBER := 0;
BEGIN
  IF n > 0 THEN
    subtotal := pkg_rec_num(n - 1);
    subtotal := subtotal + n;
  END IF;
  RETURN subtotal;
END;
/

CREATE PROCEDURE pkg_rec_out(n int, total IN OUT NUMBER, path OUT VARCHAR2) IS
  child_path VARCHAR2(20);
BEGIN
  total := total + n;
  IF n = 0 THEN
    path := '0';
  ELSE
    pkg_rec_out(n - 1, total, child_path);
    path := child_path || n;
  END IF;
END;
/

CREATE PACKAGE pkg_rec IS
  visits NUMBER := 0;
  init_value VARCHAR2(40) := 'public';
  init_array_preserved boolean := false;
  g_row pkg_rec_row%ROWTYPE;
  FUNCTION sum_int(n int) RETURN int;
  FUNCTION sum_num(n NUMBER) RETURN NUMBER;
  FUNCTION vals(n NUMBER) RETURN VARCHAR2;
  PROCEDURE tally(n int, total IN OUT NUMBER, path OUT VARCHAR2);
  FUNCTION step_a(n int) RETURN int;
  FUNCTION step_b(n int) RETURN int;
  FUNCTION nested(n int) RETURN VARCHAR2;
  FUNCTION captured_write RETURN VARCHAR2;
  FUNCTION captured_fields RETURN VARCHAR2;
  FUNCTION lexical_frames(n int, fail boolean) RETURN VARCHAR2;
  FUNCTION handled(n int) RETURN VARCHAR2;
  FUNCTION cursor_sum(n int) RETURN int;
  FUNCTION cursor_fetch(n int) RETURN int;
  FUNCTION cursor_loop(n int) RETURN VARCHAR2;
  FUNCTION state RETURN VARCHAR2;
  FUNCTION failed_captured_assignment RETURN boolean;
  FUNCTION failed_local_assignment RETURN boolean;
  FUNCTION append_captured_count RETURN int[];
END;
/

CREATE PACKAGE BODY pkg_rec IS
  CURSOR shared_cur(base int) IS
    SELECT base + i FROM generate_series(1, 3) AS g(i) ORDER BY i;

  FUNCTION sum_int(n int) RETURN int IS
    subtotal int := 0;
  BEGIN
    IF n > 0 THEN
      subtotal := sum_int(n - 1);
      subtotal := subtotal + n;
    END IF;
    RETURN subtotal;
  END;

  FUNCTION sum_num(n NUMBER) RETURN NUMBER IS
    subtotal NUMBER := 0;
  BEGIN
    IF n > 0 THEN
      subtotal := pkg_rec.sum_num(n - 1);
      subtotal := subtotal + n;
    END IF;
    RETURN subtotal;
  END;

  FUNCTION vals(n NUMBER) RETURN VARCHAR2 IS
    a NUMBER[] := ARRAY[n, n + 10];
    r pkg_rec_row%ROWTYPE;
    s VARCHAR2(20) := '[' || n || ']';
    tail VARCHAR2(100);
  BEGIN
    r.n := a[2];
    r.s := s;
    IF n > 0 THEN
      tail := vals(n - 1);
    END IF;
    RETURN r.s || ':' || r.n || ':' || a[1] || ':' || s || tail;
  END;

  PROCEDURE tally(n int, total IN OUT NUMBER, path OUT VARCHAR2) IS
    child_path VARCHAR2(20);
  BEGIN
    total := total + n;
    IF n = 0 THEN
      path := '0';
    ELSE
      tally(n - 1, total, child_path);
      path := child_path || n;
    END IF;
  END;

  FUNCTION step_a(n int) RETURN int IS
    subtotal int := 0;
  BEGIN
    visits := visits + 1;
    g_row.n := g_row.n + n;
    IF n > 0 THEN
      subtotal := step_b(n - 1);
    END IF;
    RETURN subtotal + n;
  END;

  FUNCTION nested(n int) RETURN VARCHAR2 IS
    captured VARCHAR2(20) := 'x';
    prefix CONSTANT VARCHAR2(20) := n || ':';
    FUNCTION inner_call(k int) RETURN VARCHAR2 IS
      saved VARCHAR2(20) := '[' || k || ']';
      tail VARCHAR2(100);
    BEGIN
      captured := captured || k;
      IF k > 0 THEN
        tail := inner_call(k - 1);
      END IF;
      RETURN prefix || saved || tail;
    END;
    result VARCHAR2(100);
  BEGIN
    result := inner_call(n);
    RETURN captured || ':' || result;
  END;

  FUNCTION step_b(n int) RETURN int IS
    subtotal int := 0;
  BEGIN
    visits := visits + 1;
    g_row.n := g_row.n + n;
    IF n > 0 THEN
      subtotal := step_a(n - 1);
    END IF;
    RETURN subtotal + n * 10;
  END;

  -- Assignments to enclosing locals survive a caught exception.
  FUNCTION captured_write RETURN VARCHAR2 IS
    captured_int int := 1;
    captured_text VARCHAR2(40) := 'before';
    captured_array NUMBER[] := ARRAY[1, 2];
    captured_row pkg_rec_row%ROWTYPE;
    write_error EXCEPTION;
    FUNCTION array_value RETURN NUMBER[] IS
    BEGIN
      RETURN captured_array;
    END;
    PROCEDURE change_values IS
    BEGIN
      captured_int := 2;
      captured_text := captured_text || ':after';
      captured_row.s := 'record';
      captured_array[1] := 8;
      PERFORM array_length(array_value(), 1);
      RAISE write_error;
    END;
    result VARCHAR2(100);
  BEGIN
    BEGIN
      change_values();
    EXCEPTION
      WHEN write_error THEN
        result := captured_int || ':' || captured_text || ':' ||
                  captured_row.s || ':' || captured_array[1];
    END;
    RETURN result;
  END;

  -- Each sibling resolves fields in its own datum table.
  FUNCTION captured_fields RETURN VARCHAR2 IS
    r pkg_rec_nested_row%ROWTYPE;
    FUNCTION read_values RETURN VARCHAR2 IS
    BEGIN
      RETURN r.n || ':' || r.detail.n;
    END;
    FUNCTION read_text RETURN VARCHAR2 IS
    BEGIN
      RETURN r.s;
    END;
  BEGIN
    r.n := 7;
    r.detail := ROW(8, 'detail')::pkg_rec_row;
    r.s := 'sibling';
    RETURN read_values() || ':' || read_text();
  END;

  -- The forward-declared sibling captures late_value through the SPI stack.
  FUNCTION lexical_frames(n int, fail boolean) RETURN VARCHAR2 IS
    outer_value VARCHAR2(40) := '[' || n || ']';
    FUNCTION sibling RETURN VARCHAR2;
    FUNCTION middle_call RETURN VARCHAR2 IS
      middle_value VARCHAR2(40) := '{' || n || '}';
      FUNCTION inner_call RETURN VARCHAR2 IS
        child VARCHAR2(100);
      BEGIN
        IF n > 0 THEN
          child := pkg_rec.lexical_frames(n - 1, fail);
        END IF;
        middle_value := middle_value || '!';
        RETURN child || sibling();
      END;
      result VARCHAR2(100);
    BEGIN
      BEGIN
        result := inner_call();
      EXCEPTION
        WHEN division_by_zero THEN
          result := 'caught:' || outer_value;
      END;
      RETURN result || middle_value;
    END;
    late_value VARCHAR2(40) := '<' || n || '>';
    FUNCTION sibling RETURN VARCHAR2 IS
    BEGIN
      outer_value := outer_value || late_value;
      IF fail AND n = 0 THEN
        RAISE EXCEPTION 'bottom' USING ERRCODE = '22012';
      END IF;
      RETURN outer_value;
    END;
    result VARCHAR2(100);
  BEGIN
    result := middle_call();
    RETURN result || outer_value;
  END;

  FUNCTION handled(n int) RETURN VARCHAR2 IS
    saved VARCHAR2(20) := '[' || n || ']';
    child VARCHAR2(100);
  BEGIN
    IF n = 0 THEN
      RAISE EXCEPTION 'bottom' USING ERRCODE = '22012';
    ELSIF n = 2 THEN
      RETURN handled(n - 1);
    END IF;
    RAISE EXCEPTION 'outer' USING ERRCODE = 'P0001';
  EXCEPTION
    WHEN raise_exception THEN
      child := handled(n - 1);
      RETURN saved || ':' || SQLSTATE || ':' || SQLERRM || '/' || child;
    WHEN division_by_zero THEN
      IF n = 0 THEN
        RAISE;
      END IF;
      RETURN saved || ':' || SQLSTATE || ':' || SQLERRM;
  END;

  FUNCTION cursor_sum(n int) RETURN int IS
    CURSOR local_cur(base int) IS SELECT base + n FROM dual;
    result int;
    subtotal int := 0;
  BEGIN
    OPEN local_cur(10);
    IF n > 0 THEN
      subtotal := cursor_sum(n - 1);
    END IF;
    FETCH local_cur INTO result;
    CLOSE local_cur;
    RETURN result + subtotal;
  END;

  FUNCTION cursor_fetch(n int) RETURN int IS
    result int;
    subtotal int := 0;
  BEGIN
    IF n = 2 THEN
      OPEN shared_cur(10);
    END IF;
    FETCH shared_cur INTO result;
    IF n > 0 THEN
      subtotal := cursor_fetch(n - 1);
    END IF;
    IF n = 2 THEN
      CLOSE shared_cur;
    END IF;
    RETURN result + subtotal;
  END;

  FUNCTION state RETURN VARCHAR2 IS
  BEGIN
    RETURN visits || ':' || g_row.n || ':' || g_row.s;
  END;

  FUNCTION cursor_loop(n int) RETURN VARCHAR2 IS
    CURSOR local_cur(base int) IS
      SELECT base + i AS val FROM generate_series(1, 2) AS g(i) ORDER BY i;
    result VARCHAR2(100);
    shared_value int;
  BEGIN
    IF n = 0 THEN
      BEGIN
        FOR r IN local_cur(30) LOOP
          RAISE EXCEPTION 'reopen cursor' USING ERRCODE = '22012';
        END LOOP;
      EXCEPTION
        WHEN division_by_zero THEN
          result := 'caught';
      END;
      FOR r IN local_cur(40) LOOP
        result := result || ':' || r.val;
      END LOOP;
    ELSE
      result := 'outer';
      OPEN shared_cur(50);
      FOR r IN local_cur(10) LOOP
        result := result || ':' || r.val;
        IF r.val = 11 THEN
          result := result || ':' || cursor_loop(n - 1);
        END IF;
      END LOOP;
      FETCH shared_cur INTO shared_value;
      CLOSE shared_cur;
      result := result || ':' || shared_value;
    END IF;
    RETURN result;
  END;

  -- A nested routine's failed assignment must preserve the caller's array.
  FUNCTION failed_captured_assignment RETURN boolean IS
    a int[] := ARRAY[[1, 2]];
    PROCEDURE assign_array IS
    BEGIN
      a := array_cat(a, ARRAY[[3, 4, 5]]);
    END;
  BEGIN
    assign_array();
    RETURN false;
  EXCEPTION
    WHEN OTHERS THEN
      RETURN SQLSTATE = '2202E' AND a IS NOT DISTINCT FROM ARRAY[[1, 2]];
  END;

  -- A handler in the same routine must also see the original array.
  FUNCTION failed_local_assignment RETURN boolean IS
    a int[] := ARRAY[[1, 2]];
  BEGIN
    BEGIN
      a := array_cat(a, ARRAY[[3, 4, 5]]);
    EXCEPTION
      WHEN OTHERS THEN
        RETURN SQLSTATE = '2202E' AND a IS NOT DISTINCT FROM ARRAY[[1, 2]];
    END;
    RETURN false;
  END;

  -- The RHS can read the old array through a nested function.
  FUNCTION append_captured_count RETURN int[] IS
    a int[] := ARRAY[10, 20];
    FUNCTION current_count RETURN int IS
    BEGIN
      RETURN cardinality(a);
    END;
  BEGIN
    a := array_append(a, current_count());
    RETURN a;
  END;
BEGIN
  visits := 10 + sum_int(0);
  g_row.n := 100;
  g_row.s := 'initialized';
  DECLARE
    init_value VARCHAR2(40) := 'shadow';
    a int[] := ARRAY[[1, 2]];
  BEGIN
    pkg_rec.init_value := pkg_rec.init_value || ':' || init_value;
    BEGIN
      a := array_cat(a, ARRAY[[3, 4, 5]]);
    EXCEPTION
      WHEN OTHERS THEN
        init_array_preserved := SQLSTATE = '2202E' AND
                                a IS NOT DISTINCT FROM ARRAY[[1, 2]];
    END;
  END;
END;
/

SELECT pkg_rec_int(5) AS standalone, pkg_rec.sum_int(5) AS packaged;
SELECT pkg_rec_num(5) AS standalone, pkg_rec.sum_num(5) AS packaged;
SELECT pkg_rec_values(2) AS standalone, pkg_rec.vals(2) AS packaged;
CALL pkg_rec_out(3, 10, NULL);
CALL pkg_rec.tally(3, 10, NULL);

SELECT pkg_rec.state();
SELECT pkg_rec.step_a(4) AS mutual;
SELECT pkg_rec.state();
SELECT pkg_rec.step_b(1) AS mutual;
SELECT pkg_rec.state();

SELECT pkg_rec.nested(3);
SELECT pkg_rec.captured_write();
SELECT pkg_rec.captured_fields();
SELECT pkg_rec.lexical_frames(1, false) AS normal;
SELECT pkg_rec.lexical_frames(1, true) AS caught;
SELECT pkg_rec.handled(3);
SELECT pkg_rec.handled(1);
SELECT pkg_rec.cursor_sum(2), pkg_rec.cursor_fetch(2);
SELECT pkg_rec.cursor_sum(2), pkg_rec.cursor_fetch(2);
SELECT pkg_rec.cursor_loop(1);
SELECT pkg_rec.failed_captured_assignment() AS captured_preserved;
SELECT pkg_rec.failed_local_assignment() AS local_preserved;
SELECT pkg_rec.append_captured_count() AS appended;

BEGIN
  RAISE NOTICE 'init_value = %', pkg_rec.init_value;
  RAISE NOTICE 'init_array_preserved = %', pkg_rec.init_array_preserved;
END;
/
CALL dbms_session.reset_package();
BEGIN
  RAISE NOTICE 'init_value = %', pkg_rec.init_value;
  RAISE NOTICE 'init_array_preserved = %', pkg_rec.init_array_preserved;
END;
/
SELECT pkg_rec.state();
SELECT pkg_rec.step_a(2) AS mutual;

DROP PACKAGE pkg_rec;
DROP PROCEDURE pkg_rec_out;
DROP FUNCTION pkg_rec_num;
DROP FUNCTION pkg_rec_values;
DROP FUNCTION pkg_rec_int;
DROP TABLE pkg_rec_nested_row;
DROP TABLE pkg_rec_row;
