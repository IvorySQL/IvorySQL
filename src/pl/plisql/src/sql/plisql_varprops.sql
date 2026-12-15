--
-- Tests for PL/iSQL variable properties: CONSTANT, NOT NULL, initializers
--

create type var_record as (f1 int4, f2 int4);
create domain int_nn as int not null;
create domain var_record_nn as var_record not null;
create domain var_record_colnn as var_record check((value).f2 is not null);

-- CONSTANT

do $$
declare x constant int := 42;
begin
  raise notice 'x = %', x;
end$$;

do $$
declare x constant int;
begin
  x := 42;  -- fail
end$$;

do $$
declare x constant int; y int;
begin
  for x, y in select 1, 2 loop  -- fail
  end loop;
end$$;

do $$
declare x constant int[];
begin
  x[1] := 42;  -- fail
end$$;

do $$
declare x constant int[]; y int;
begin
  for x[1], y in select 1, 2 loop  -- fail (currently, unsupported syntax)
  end loop;
end$$;

do $$
declare x constant var_record;
begin
  x.f1 := 42;  -- fail
end$$;

do $$
declare x constant var_record; y int;
begin
  for x.f1, y in select 1, 2 loop  -- fail
  end loop;
end$$;

-- initializer expressions

do $$
declare x int := sin(0);
begin
  raise notice 'x = %', x;
end$$;

do $$
declare x int := 1/0;  -- fail
begin
  raise notice 'x = %', x;
end$$;

do $$
declare x bigint[] := array[1,3,5];
begin
  raise notice 'x = %', x;
end$$;

do $$
declare x record := row(1,2,3);
begin
  raise notice 'x = %', x;
end$$;

do $$
declare x var_record := row(1,2);
begin
  raise notice 'x = %', x;
end$$;

-- NOT NULL

do $$
declare x int not null;  -- fail
begin
  raise notice 'x = %', x;
end$$;

do $$
declare x int not null := 42;
begin
  raise notice 'x = %', x;
  x := null;  -- fail
end$$;

do $$
declare x int not null := null;  -- fail
begin
  raise notice 'x = %', x;
end$$;

do $$
declare x record not null;  -- fail
begin
  raise notice 'x = %', x;
end$$;

do $$
declare x record not null := row(42);
begin
  raise notice 'x = %', x;
  x := row(null);  -- ok
  raise notice 'x = %', x;
  x := null;  -- fail
end$$;

do $$
declare x record not null := null;  -- fail
begin
  raise notice 'x = %', x;
end$$;

do $$
declare x var_record not null;  -- fail
begin
  raise notice 'x = %', x;
end$$;

do $$
declare x var_record not null := row(41,42);
begin
  raise notice 'x = %', x;
  x := row(null,null);  -- ok
  raise notice 'x = %', x;
  x := null;  -- fail
end$$;

do $$
declare x var_record not null := null;  -- fail
begin
  raise notice 'x = %', x;
end$$;

-- Check that variables are reinitialized on block re-entry.

do $$
begin
  for i in 1..3 loop
    declare
      x int;
      y int := i;
      r record;
      c var_record;
    begin
      if i = 1 then
        x := 42;
        r := row(i, i+1);
        c := row(i, i+1);
      end if;
      raise notice 'x = %', x;
      raise notice 'y = %', y;
      raise notice 'r = %', r;
      raise notice 'c = %', c;
    end;
  end loop;
end$$;

-- Check enforcement of domain constraints during initialization

do $$
declare x int_nn;  -- fail
begin
  raise notice 'x = %', x;
end$$;

do $$
declare x int_nn := null;  -- fail
begin
  raise notice 'x = %', x;
end$$;

do $$
declare x int_nn := 42;
begin
  raise notice 'x = %', x;
  x := null;  -- fail
end$$;

do $$
declare x var_record_nn;  -- fail
begin
  raise notice 'x = %', x;
end$$;

do $$
declare x var_record_nn := null;  -- fail
begin
  raise notice 'x = %', x;
end$$;

do $$
declare x var_record_nn := row(1,2);
begin
  raise notice 'x = %', x;
  x := row(null,null);  -- ok
  x := null;  -- fail
end$$;

do $$
declare x var_record_colnn;  -- fail
begin
  raise notice 'x = %', x;
end$$;

do $$
declare x var_record_colnn := null;  -- fail
begin
  raise notice 'x = %', x;
end$$;

do $$
declare x var_record_colnn := row(1,null);  -- fail
begin
  raise notice 'x = %', x;
end$$;

do $$
declare x var_record_colnn := row(1,2);
begin
  raise notice 'x = %', x;
  x := null;  -- fail
end$$;

do $$
declare x var_record_colnn := row(1,2);
begin
  raise notice 'x = %', x;
  x := row(null,null);  -- fail
end$$;

--
-- Enclosing CONSTANT variables/records and EXCEPTION-block SQLSTATE/SQLERRM
-- captured by nested PL/iSQL subprograms
--

CREATE TYPE subproc_const_rec AS (f1 int4, f2 text);
CREATE TABLE subproc_const_tbl (id int4, label text);

-- 1. Enclosing CONSTANT scalars (static, dynamic, text, numeric, array, NULL)
CREATE OR REPLACE FUNCTION test_subproc_const_scalars(p_mult int) RETURN text AS
    c_int   CONSTANT int := 42;
    c_dyn   CONSTANT int := p_mult * 10;
    c_txt   CONSTANT varchar2(32) := 'hello_' || p_mult;
    c_num   CONSTANT number(10,2) := 123.45;
    c_arr   CONSTANT int[] := ARRAY[10, 20, 30];
    c_null  CONSTANT int := NULL;
    v_out   text;

    FUNCTION read_all RETURN text IS
    BEGIN
        RETURN coalesce(c_int::text, '<NULL>') || '|' ||
               coalesce(c_dyn::text, '<NULL>') || '|' ||
               coalesce(c_txt, '<NULL>') || '|' ||
               coalesce(c_num::text, '<NULL>') || '|' ||
               coalesce(array_append(c_arr, 40)::text, '<NULL>') || '|' ||
               coalesce(c_null::text, '<NULL>');
    END;

    PROCEDURE read_proc(p_res OUT text) IS
    BEGIN
        p_res := coalesce(c_int::text, '<NULL>') || ':' || coalesce(c_txt, '<NULL>');
    END;
BEGIN
    read_proc(v_out);
    -- Also verify outer CONSTANT array remains untouched after nested subprogram
    RETURN read_all() || ' // ' || v_out || ' // ' || c_arr::text;
END;
/
SELECT test_subproc_const_scalars(3) FROM dual;

-- 2. Enclosing CONSTANT composite, %ROWTYPE, RECORD, ROW(NULL,NULL) vs NULL
CREATE OR REPLACE FUNCTION test_subproc_const_records() RETURN text AS
    c_comp  CONSTANT subproc_const_rec := ROW(7, 'alpha');
    c_row   CONSTANT subproc_const_tbl%ROWTYPE := ROW(9, 'beta');
    c_rec   CONSTANT record := ROW(11, 'gamma');
    c_nvals CONSTANT subproc_const_rec := ROW(NULL, NULL);
    c_nrec  CONSTANT subproc_const_rec := NULL;

    FUNCTION read_recs RETURN text IS
    BEGIN
        RETURN coalesce(c_comp.f1::text, '<NULL>') || ',' ||
               coalesce(c_comp.f2, '<NULL>') || '|' ||
               coalesce(c_row.id::text, '<NULL>') || ',' ||
               coalesce(c_row.label, '<NULL>') || '|' ||
               coalesce(c_rec::text, '<NULL>') || '|' ||
               coalesce(c_nvals::text, '<NULL>') || '|' ||
               coalesce(c_nrec::text, '<NULL>');
    END;
BEGIN
    RETURN read_recs();
END;
/
SELECT test_subproc_const_records() FROM dual;

-- 3. Standalone PROCEDURE and anonymous block with enclosing CONSTANTs
CREATE OR REPLACE PROCEDURE test_subproc_const_proc(p_in int, p_out OUT text) AS
    c_tag CONSTANT text := 'proc_' || p_in;
    FUNCTION get_tag RETURN text IS
    BEGIN
        RETURN c_tag;
    END;
BEGIN
    p_out := get_tag();
END;
/
DECLARE
    c_val CONSTANT int := 99;
    c_rec CONSTANT subproc_const_rec := ROW(5, 'anon');
    v_p   text;
    FUNCTION get_anon RETURN text IS
    BEGIN
        RETURN c_val || '|' || c_rec.f1 || ':' || c_rec.f2;
    END;
BEGIN
    test_subproc_const_proc(7, v_p);
    RAISE NOTICE 'anon=% proc=%', get_anon(), v_p;
END;
/

-- 4. EXCEPTION-block SQLSTATE and SQLERRM in 1-level & 2-level nested subprograms,
--    including an inner EXCEPTION block that must not clobber outer SQLSTATE/SQLERRM
CREATE OR REPLACE FUNCTION test_subproc_const_exception() RETURN text AS
    v_dummy int;
BEGIN
    v_dummy := 1 / 0;
    RETURN 'no_error';
EXCEPTION
    WHEN division_by_zero THEN
        DECLARE
            v_inner_err text;
            FUNCTION fmt_err RETURN text IS
                FUNCTION deep_fmt RETURN text IS
                BEGIN
                    RETURN SQLSTATE || '|' || SQLERRM;
                END;
            BEGIN
                BEGIN
                    RAISE numeric_value_out_of_range;
                EXCEPTION
                    WHEN OTHERS THEN
                        v_inner_err := SQLSTATE || ':' || SQLERRM;
                END;
                RETURN SQLSTATE || '|' || SQLERRM || ' // ' || deep_fmt() || ' // ' || v_inner_err;
            END;
        BEGIN
            RETURN fmt_err() || ' // outer=' || SQLSTATE;
        END;
END;
/
SELECT test_subproc_const_exception() FROM dual;

-- 5. Multi-level nesting (3 levels) and stack-frame resolution
--    (plsql_init_glovalvar_from_stack)
CREATE OR REPLACE FUNCTION test_subproc_const_multilevel() RETURN text AS
    c_outer CONSTANT int := 100;

    FUNCTION f1 RETURN text;
    FUNCTION f2 RETURN text;

    FUNCTION f1 RETURN text IS
        c_mid CONSTANT int := 200;
        FUNCTION inner_f RETURN text IS
            c_inner CONSTANT int := 50;
            FUNCTION leaf_f RETURN text IS
            BEGIN
                RETURN c_outer || '+' || c_mid || '+' || c_inner;
            END;
        BEGIN
            RETURN c_outer || '+' || c_mid || ' / ' || leaf_f();
        END;
    BEGIN
        RETURN inner_f() || ' / ' || f2();
    END;

    c_late CONSTANT int := 300;

    FUNCTION f2 RETURN text IS
    BEGIN
        RETURN c_outer || '+' || c_late;
    END;
BEGIN
    RETURN f1();
END;
/
SELECT test_subproc_const_multilevel() FROM dual;

-- 6. Loop block re-entry reinitializing enclosing dynamic CONSTANT each iteration
DECLARE
    v_res text := '';
    v_cur int;
BEGIN
    FOR i IN 1..3 LOOP
        DECLARE
            c_iter CONSTANT int := i * 10;
            FUNCTION get_iter RETURN int IS
            BEGIN
                RETURN c_iter;
            END;
        BEGIN
            v_cur := get_iter();
            v_res := v_res || v_cur || ',';
        END;
    END LOOP;
    RAISE NOTICE 'loop_const=%', v_res;
END;
/

-- 7. Trigger function with CONSTANT + NEW + TG_OP + 0-arg TG_ARGV promise
CREATE OR REPLACE FUNCTION test_subproc_const_trig_fn() RETURN trigger AS
    c_prefix CONSTANT text := 'TRIG_';
    FUNCTION make_label RETURN text IS
    BEGIN
        RETURN c_prefix || TG_OP || '_' || NEW.label || '_' || coalesce(TG_ARGV[0], 'noarg');
    END;
BEGIN
    NEW.label := make_label();
    RETURN NEW;
END;
/
CREATE TRIGGER test_subproc_const_trig BEFORE INSERT ON subproc_const_tbl
    FOR EACH ROW EXECUTE FUNCTION test_subproc_const_trig_fn();
INSERT INTO subproc_const_tbl VALUES (1, 'row1') RETURNING id, label;

-- 8. Unentered sibling blocks with CONSTANT NOT NULL / domain NOT NULL
--    preceding a block that defines a nested subprogram
CREATE OR REPLACE FUNCTION test_subproc_const_unentered_sibling() RETURN int AS
    c_live CONSTANT int NOT NULL := 77;
BEGIN
    IF false THEN
        DECLARE
            c_dead1 CONSTANT int NOT NULL := 10;
            c_dead2 CONSTANT int_nn := 20;
            c_dead3 CONSTANT var_record_nn := ROW(1, 2);
            c_dead4 CONSTANT subproc_const_rec NOT NULL := ROW(1, 'dead');
        BEGIN
            RAISE NOTICE '% % % %', c_dead1, c_dead2, c_dead3, c_dead4;
        END;
    END IF;
    BEGIN
        NULL;
    EXCEPTION
        WHEN OTHERS THEN
            DECLARE
                c_dead5 CONSTANT int NOT NULL := 30;
            BEGIN
                RAISE NOTICE '%', c_dead5;
            END;
    END;
    DECLARE
        FUNCTION read_live RETURN int IS
        BEGIN
            RETURN c_live;
        END;
    BEGIN
        RETURN read_live();
    END;
END;
/
SELECT test_subproc_const_unentered_sibling() FROM dual;

-- 9. User-defined EXCEPTION alongside enclosing CONSTANT
CREATE OR REPLACE FUNCTION test_subproc_const_user_exc() RETURN text AS
    e_custom EXCEPTION;
    c_tag CONSTANT text := 'caught';
    PROCEDURE throw_it IS
    BEGIN
        RAISE e_custom;
    END;
BEGIN
    throw_it();
    RETURN 'missed';
EXCEPTION
    WHEN e_custom THEN
        DECLARE
            FUNCTION get_tag RETURN text IS
            BEGIN
                RETURN c_tag;
            END;
        BEGIN
            RETURN get_tag();
        END;
END;
/
SELECT test_subproc_const_user_exc() FROM dual;

-- 10. Package CONSTANT + local CONSTANT captured by nested subprogram
CREATE OR REPLACE PACKAGE test_subproc_const_pkg AS
    c_pkg CONSTANT int := 500;
    FUNCTION run_pkg(p_x int) RETURN text;
END test_subproc_const_pkg;
/
CREATE OR REPLACE PACKAGE BODY test_subproc_const_pkg AS
    FUNCTION run_pkg(p_x int) RETURN text IS
        c_loc CONSTANT int := p_x + 5;
        FUNCTION combine RETURN text IS
        BEGIN
            RETURN c_pkg || '+' || c_loc;
        END;
    BEGIN
        RETURN combine();
    END;
END test_subproc_const_pkg;
/
SELECT test_subproc_const_pkg.run_pkg(12) FROM dual;

-- 11. Immutability enforcement & OUT / IN OUT coexistence with enclosing CONSTANT
CREATE OR REPLACE FUNCTION test_subproc_const_mut_err1() RETURN int AS
    c_x CONSTANT int := 10;
    PROCEDURE bad IS
    BEGIN
        c_x := 20;
    END;
BEGIN
    bad();
    RETURN c_x;
END;
/

CREATE OR REPLACE FUNCTION test_subproc_const_mut_err2() RETURN int AS
    c_r CONSTANT subproc_const_rec := ROW(10, 'a');
    PROCEDURE bad IS
    BEGIN
        c_r.f1 := 20;
    END;
BEGIN
    bad();
    RETURN c_r.f1;
END;
/

CREATE OR REPLACE FUNCTION test_subproc_const_mut_err3() RETURN int AS
    c_x CONSTANT int := 10;
    PROCEDURE set_out(p OUT int) IS
    BEGIN
        p := 99;
    END;
BEGIN
    set_out(c_x);
    RETURN c_x;
END;
/
SELECT test_subproc_const_mut_err3() FROM dual;

CREATE OR REPLACE FUNCTION test_subproc_const_out_coexist() RETURN text AS
    c_base CONSTANT int := 50;
    v_mut  int := 1;
    v_out  int := 0;
    v_io   int := 5;
    PROCEDURE do_work(p_out OUT int, p_io IN OUT int) IS
    BEGIN
        p_out := c_base + v_mut;
        p_io  := p_io + c_base;
        v_mut := v_mut + 10;
    END;
BEGIN
    do_work(v_out, v_io);
    RETURN c_base || '|' || v_mut || '|' || v_out || '|' || v_io;
END;
/
SELECT test_subproc_const_out_coexist() FROM dual;

-- Cleanup
DROP PACKAGE test_subproc_const_pkg;
DROP TRIGGER test_subproc_const_trig ON subproc_const_tbl;
DROP FUNCTION test_subproc_const_trig_fn();
DROP FUNCTION test_subproc_const_scalars(int);
DROP FUNCTION test_subproc_const_records();
DROP PROCEDURE test_subproc_const_proc(int, OUT text);
DROP FUNCTION test_subproc_const_exception();
DROP FUNCTION test_subproc_const_multilevel();
DROP FUNCTION test_subproc_const_unentered_sibling();
DROP FUNCTION test_subproc_const_user_exc();
DROP FUNCTION test_subproc_const_mut_err1();
DROP FUNCTION test_subproc_const_mut_err2();
DROP FUNCTION test_subproc_const_mut_err3();
DROP FUNCTION test_subproc_const_out_coexist();
DROP TABLE subproc_const_tbl;
DROP TYPE subproc_const_rec;
