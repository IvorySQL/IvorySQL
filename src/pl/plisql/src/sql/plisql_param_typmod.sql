--
-- Formal parameters of explicit cursors, nested subprograms and package
-- subprograms are unconstrained, as in Oracle: they do not inherit the
-- size, precision or scale of an anchored (%TYPE) or sized declaration,
-- and an unconstrained CHAR parameter is not CHAR(1).  Standalone
-- routines already behave this way.
--
create table param_typmod_t(n number(5,2), s varchar2(3));

-- explicit cursor parameters
declare
  v number(5,2);
  cursor c_num(p param_typmod_t.n%type) is select p as x from dual;
  cursor c_var(p param_typmod_t.s%type) is select p as x from dual;
  cursor c_loc(p v%type) is select p as x from dual;
  cursor c_chr(p char) is select '[' || p || ']' as x from dual;
  r varchar2(100);
begin
  open c_num(1.239); fetch c_num into r; close c_num;
  raise notice 'cursor n%%type: %', r;
  open c_var('abcdef'); fetch c_var into r; close c_var;
  raise notice 'cursor s%%type: %', r;
  open c_loc(1.239); fetch c_loc into r; close c_loc;
  raise notice 'cursor v%%type: %', r;
  open c_chr('abc'); fetch c_chr into r; close c_chr;
  raise notice 'cursor char: %', r;
  for rec in c_num(3.14159) loop
    raise notice 'cursor for loop n%%type: %', rec.x;
  end loop;
end;
/

-- nested subprogram OUT and IN OUT parameters
declare
  x number;
  y number := 1.2;
  s varchar2(20);
  c char(10);
  procedure p_out(p out param_typmod_t.n%type) is begin p := 1.239; end;
  procedure p_inout(p in out param_typmod_t.n%type) is begin p := p + 0.001; end;
  procedure p_str(p out param_typmod_t.s%type) is begin p := 'abcdef'; end;
  procedure p_chr(p out char) is begin p := 'abc'; end;
begin
  p_out(x);
  raise notice 'nested OUT n%%type: %', x;
  p_inout(y);
  raise notice 'nested IN OUT n%%type: %', y;
  p_str(s);
  raise notice 'nested OUT s%%type: %', s;
  p_chr(c);
  raise notice 'nested OUT char: [%]', c;
end;
/

-- the caller's own variable still enforces its constraint
declare
  s varchar2(3);
  procedure p_str(p out param_typmod_t.s%type) is begin p := 'abcdef'; end;
begin
  p_str(s);
end;
/

-- package subprogram parameters and package cursors
create or replace package param_typmod_pkg is
  g number(5,2);
  cursor pc(p char) is select '[' || p || ']' as x from dual;
  procedure p_out(p out g%type);
  procedure p_inout(p in out param_typmod_t.n%type);
  procedure p_chr(p out char);
end;
/
create or replace package body param_typmod_pkg is
  procedure p_out(p out g%type) is begin p := 1.239; end;
  procedure p_inout(p in out param_typmod_t.n%type) is begin p := p + 0.001; end;
  procedure p_chr(p out char) is begin p := 'abc'; end;
end;
/

declare
  x number;
  y number := 1.2;
  c char(10);
  r varchar2(20);
begin
  param_typmod_pkg.p_out(x);
  raise notice 'package OUT g%%type: %', x;
  param_typmod_pkg.p_inout(y);
  raise notice 'package IN OUT n%%type: %', y;
  param_typmod_pkg.p_chr(c);
  raise notice 'package OUT char: [%]', c;
  open param_typmod_pkg.pc('xyz');
  fetch param_typmod_pkg.pc into r;
  close param_typmod_pkg.pc;
  raise notice 'package cursor char: %', r;
end;
/

-- standalone routines, for comparison (unchanged)
create or replace procedure param_typmod_proc(p out param_typmod_t.n%type,
                                              q in out param_typmod_t.n%type) is
begin
  p := 1.239;
  q := q + 0.001;
end;
/
declare
  x number;
  y number := 1.2;
begin
  param_typmod_proc(x, y);
  raise notice 'standalone OUT/IN OUT n%%type: % %', x, y;
end;
/

drop procedure param_typmod_proc;
drop package param_typmod_pkg;
drop table param_typmod_t;
