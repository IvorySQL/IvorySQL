--
-- A package variable passed as an argument of a CALL is copied.  The
-- procedure, or a routine it calls, can reassign the variable, and the
-- argument must keep the value it had at the call.
--
-- Each reassignment first stores a large value and then a small one, so
-- that an argument which still pointed at the freed storage would show
-- different contents.
--

CREATE TABLE pkg_call_rec (a int, b text);

CREATE OR REPLACE PACKAGE pkg_call AS
  g int[];
  s text;
  u uuid;
  r pkg_call_rec%ROWTYPE;
  PROCEDURE take_arr(x int[]);
  PROCEDURE take_inout(x IN OUT int[]);
  PROCEDURE take_text(x text);
  PROCEDURE take_uuid(x uuid);
  PROCEDURE take_field(x text);
  PROCEDURE take_rec(x pkg_call_rec);
  PROCEDURE recurse(x int[], n int);
  PROCEDURE reset_g;
  PROCEDURE reset_r;
  PROCEDURE call_unqualified;
  PROCEDURE call_private;
END;
/

CREATE OR REPLACE PACKAGE BODY pkg_call AS
  priv text[];

  PROCEDURE reset_g IS
  BEGIN
    g := array_fill(7, ARRAY[50]);
    g := '{42}';
  END;

  PROCEDURE reset_r IS
  BEGIN
    r.a := 99;
    r.b := repeat('z', 3000);
    r.b := 'replaced';
  END;

  PROCEDURE take_arr(x int[]) IS
  BEGIN
    reset_g;
    raise notice 'take_arr: x = %, g = %', x, g;
  END;

  PROCEDURE take_inout(x IN OUT int[]) IS
  BEGIN
    reset_g;
    x[2] := 5;
  END;

  PROCEDURE take_text(x text) IS
  BEGIN
    s := repeat('z', 3000);
    s := 'replaced';
    raise notice 'take_text: x = %, s = %', left(x, 5), s;
  END;

  PROCEDURE take_uuid(x uuid) IS
  BEGIN
    u := 'ffffffff-ffff-ffff-ffff-ffffffffffff';
    u := '00000000-0000-0000-0000-000000000002';
    raise notice 'take_uuid: x = %', x;
  END;

  PROCEDURE take_field(x text) IS
  BEGIN
    reset_r;
    raise notice 'take_field: x = %, r.b = %', left(x, 5), r.b;
  END;

  PROCEDURE take_rec(x pkg_call_rec) IS
  BEGIN
    reset_r;
    raise notice 'take_rec: x.a = %, r.a = %', x.a, r.a;
  END;

  PROCEDURE recurse(x int[], n int) IS
  BEGIN
    raise notice 'recurse: n = %, x = %', n, x;
    IF n > 0 THEN
      recurse(x, n - 1);
    END IF;
  END;

  -- the package's own global, referenced without qualification
  PROCEDURE call_unqualified IS
  BEGIN
    g := '{1,2,3}';
    g[1] := 1;
    take_arr(g);
  END;

  -- a global declared only in the package body
  PROCEDURE take_private(x text[]) IS
  BEGIN
    priv := array_fill('z'::text, ARRAY[50]);
    priv := '{q}';
    raise notice 'take_private: x = %, priv = %', x, priv;
  END;

  PROCEDURE call_private IS
  BEGIN
    priv := '{a,b,c}';
    priv[1] := 'a';
    take_private(priv);
  END;
END;
/

-- calls from inside the package
CALL pkg_call.call_unqualified();
CALL pkg_call.call_private();

-- calls from outside the package, by type
DO $$
BEGIN
  pkg_call.g := '{1,2,3}';
  pkg_call.g[1] := 1;
  pkg_call.take_arr(pkg_call.g);

  pkg_call.g := '{1,2,3}';
  pkg_call.g[1] := 1;
  pkg_call.take_inout(pkg_call.g);
  raise notice 'after take_inout: g = %', pkg_call.g;

  pkg_call.s := repeat('a', 2000);
  pkg_call.take_text(pkg_call.s);

  pkg_call.u := '00000000-0000-0000-0000-000000000001';
  pkg_call.take_uuid(pkg_call.u);

  pkg_call.r.a := 1;
  pkg_call.r.b := repeat('a', 2000);
  pkg_call.take_field(pkg_call.r.b);

  pkg_call.r.a := 1;
  pkg_call.r.b := 'first';
  pkg_call.take_rec(pkg_call.r);
END;
$$;

-- a procedure passing its own argument to itself
DO $$
BEGIN
  pkg_call.g := '{1,2,3}';
  pkg_call.g[1] := 1;
  pkg_call.recurse(pkg_call.g, 2);
END;
$$;

-- a procedure in another language; it reaches the package through a
-- standalone procedure
CREATE OR REPLACE PROCEDURE pkg_call_reset_g AS
BEGIN
  pkg_call.reset_g;
END;
/

CREATE PROCEDURE pkg_call_plpgsql(x int[]) LANGUAGE plpgsql AS $$
BEGIN
  CALL pkg_call_reset_g();
  RAISE NOTICE 'plpgsql procedure: x = %', x;
END
$$;
/

DO $$
BEGIN
  pkg_call.g := '{1,2,3}';
  pkg_call.g[1] := 1;
  pkg_call_plpgsql(pkg_call.g);
END;
$$;

-- a cursor opened on a package variable, which is then reassigned
DO $$
DECLARE
  c refcursor;
  v int[];
BEGIN
  pkg_call.g := '{1,2,3}';
  pkg_call.g[1] := 1;
  OPEN c FOR SELECT pkg_call.g;
  pkg_call.reset_g;
  FETCH c INTO v;
  CLOSE c;
  raise notice 'cursor: v = %', v;
END;
$$;

DROP PROCEDURE pkg_call_plpgsql(int[]);
DROP PROCEDURE pkg_call_reset_g;
DROP PACKAGE pkg_call;
DROP TABLE pkg_call_rec;
