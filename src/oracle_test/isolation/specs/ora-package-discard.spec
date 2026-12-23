# DISCARD PACKAGE reinitializes only the package instance in its own session.
setup { CREATE PACKAGE tally AS FUNCTION advance RETURN integer; END; }
setup {
  CREATE PACKAGE BODY tally AS
    n integer := 0;
    FUNCTION advance RETURN integer IS
    BEGIN
      n := n + 1;
      RETURN n;
    END;
  END;
}
teardown { DROP PACKAGE tally; }

session s1
step inc1 { SELECT tally.advance() AS counter FROM dual; }
step reset1 { DISCARD PACKAGE; }

session s2
step inc2 { SELECT tally.advance() AS counter FROM dual; }

permutation inc1 inc1 inc2 reset1 inc2 inc1
