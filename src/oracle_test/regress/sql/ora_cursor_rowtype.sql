--
-- Cursor %ROWTYPE / %TYPE declarations (issue #3492)
--
-- An explicit cursor has no compile-time row type, so cursor%ROWTYPE is
-- rejected with a clear error instead of "relation "cs1" does not exist".
-- cursor%TYPE keeps its existing PL/iSQL meaning: it resolves to REFCURSOR
-- (the existing plisql_type_rowtype test relies on that), which this file
-- pins down as well.
--
CREATE TABLE ora_crt_t1 (col1 int, col2 varchar2(10));
INSERT INTO ora_crt_t1 VALUES (1, 'sam'), (2, 'amy'), (3, 'dam');
CREATE TABLE ora_crt_t2 (id int, name varchar(10));

-- 1. %ROWTYPE on explicit cursors is rejected with an actionable error
DECLARE
  CURSOR cs1 IS SELECT * FROM ora_crt_t1;
  rt cs1%ROWTYPE;
BEGIN
  NULL;
END;
/

-- explicit column list
DECLARE
  CURSOR cs2 IS SELECT col2, col1 FROM ora_crt_t1;
  rt cs2%ROWTYPE;
BEGIN
  NULL;
END;
/

-- parameterized cursor
DECLARE
  CURSOR cs3(p int) IS SELECT col1 FROM ora_crt_t1 WHERE col1 = p;
  rt cs3%ROWTYPE;
BEGIN
  NULL;
END;
/

-- block-qualified cursor name
<<b>>
DECLARE
  CURSOR cs1 IS SELECT col1 FROM ora_crt_t1;
  r b.cs1%ROWTYPE;
BEGIN
  NULL;
END;
/

-- %ROWTYPE works on a table, which is the supported alternative
CREATE OR REPLACE PROCEDURE ora_crt_normal IS
  CURSOR cs IS SELECT col1, col2 FROM ora_crt_t1 ORDER BY col1;
  r ora_crt_t1%ROWTYPE;
  r2 r%TYPE;
  v1 ora_crt_t1.col2%TYPE;
  v2 v1%TYPE;
BEGIN
  v1 := 'ok';
  v2 := v1;
  OPEN cs;
  FETCH cs INTO r;
  CLOSE cs;
  INSERT INTO ora_crt_t2 VALUES (r.col1, r.col2);
  r2 := r;
  INSERT INTO ora_crt_t2 VALUES (r2.col1, r2.col2);
  INSERT INTO ora_crt_t2 VALUES (99, v2);
END;
/

CALL ora_crt_normal();
SELECT * FROM ora_crt_t2 ORDER BY id;

-- parameterized cursor with a table%ROWTYPE target
CREATE OR REPLACE PROCEDURE ora_crt_arg(pid int) IS
  CURSOR cs(p int) IS SELECT col1, col2 FROM ora_crt_t1 WHERE col1 = p;
  r ora_crt_t1%ROWTYPE;
BEGIN
  OPEN cs(pid);
  FETCH cs INTO r;
  CLOSE cs;
  INSERT INTO ora_crt_t2 VALUES (r.col1, r.col2);
END;
/

CALL ora_crt_arg(2);
SELECT * FROM ora_crt_t2 ORDER BY id;

-- 2. %TYPE on an explicit cursor keeps resolving to REFCURSOR
DECLARE
  CURSOR cs1 IS SELECT * FROM ora_crt_t1;
  c refcursor;
  rt cs1%TYPE;
BEGIN
  rt := c;
END;
/

-- parameterized cursor
DECLARE
  CURSOR cs3(p int) IS SELECT col1 FROM ora_crt_t1 WHERE col1 = p;
  c refcursor;
  rt cs3%TYPE;
BEGIN
  rt := c;
END;
/

-- block-qualified cursor name
<<b>>
DECLARE
  CURSOR cs1 IS SELECT col1 FROM ora_crt_t1;
  c refcursor;
  r b.cs1%TYPE;
BEGIN
  r := c;
END;
/

-- package cursor %TYPE from inside the package body
CREATE OR REPLACE PACKAGE ora_crt_pkg IS
  CURSOR pc IS SELECT col1 FROM ora_crt_t1;
  PROCEDURE p_type;
END;
/

CREATE OR REPLACE PACKAGE BODY ora_crt_pkg IS
  PROCEDURE p_type IS
    c refcursor;
    r pc%TYPE;
  BEGIN
    r := c;
  END;
END;
/

-- package cursor %TYPE from outside the package
DECLARE
  c refcursor;
  r ora_crt_pkg.pc%TYPE;
BEGIN
  r := c;
END;
/

-- a refcursor variable's %TYPE is REFCURSOR, as before
DECLARE
  c refcursor;
  d c%TYPE;
BEGIN
  d := c;
END;
/

-- 3. %ROWTYPE on a package cursor is rejected too
DECLARE
  r ora_crt_pkg.pc%ROWTYPE;
BEGIN
  NULL;
END;
/

CREATE OR REPLACE PACKAGE ora_crt_pkg2 IS
  CURSOR pc2 IS SELECT col1 FROM ora_crt_t1;
  PROCEDURE p_rowtype;
END;
/

CREATE OR REPLACE PACKAGE BODY ora_crt_pkg2 IS
  PROCEDURE p_rowtype IS
    r pc2%ROWTYPE;
  BEGIN
    NULL;
  END;
END;
/

DROP PROCEDURE ora_crt_normal();
DROP PROCEDURE ora_crt_arg(int);
DROP PACKAGE ora_crt_pkg;
DROP PACKAGE ora_crt_pkg2;
DROP TABLE ora_crt_t2;
DROP TABLE ora_crt_t1;
