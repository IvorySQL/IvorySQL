-- Oracle-mode SELECT ... INTO must raise NO_DATA_FOUND / TOO_MANY_ROWS
create table plisql_sio_t (id int);
insert into plisql_sio_t values (1), (2);

do $$
declare
  v int := -99;
begin
  begin
    select id into v from plisql_sio_t where id = 42;
    raise notice 'zero rows: no error, v=%', v;
  exception
    when no_data_found then
      raise notice 'zero rows: caught NO_DATA_FOUND';
  end;

  begin
    select id into v from plisql_sio_t order by id;
    raise notice 'many rows: no error, v=%', v;
  exception
    when too_many_rows then
      raise notice 'many rows: caught TOO_MANY_ROWS';
  end;

  select id into v from plisql_sio_t where id = 2;
  raise notice 'one row: v=%', v;
end
$$;

-- A scalar INTO list must match the number of SELECT columns.
do $$
declare
  a int := -1;
  b int := -2;
  r record;
begin
  -- Check the target count before NO_DATA_FOUND or TOO_MANY_ROWS.
  for n in 0..2 loop
    begin
      select id, id + 1 into a from plisql_sio_t where id <= n;
    exception
      when datatype_mismatch then
        raise notice 'extra column (rows=%): a=%', n, a;
    end;
  end loop;

  begin
    select 1 into a, b from dual;
  exception
    when datatype_mismatch then
      raise notice 'missing column: a=%, b=%', a, b;
  end;

  select 1, 2 into a, b from dual;
  select 3 as x, 4 as y into r from dual;
  raise notice 'matched: a=%, b=%, record=(%,%)', a, b, r.x, r.y;
end
$$;

-- DML ... RETURNING INTO is not an implicit cursor: zero affected rows
-- still sets the target to NULL instead of raising NO_DATA_FOUND.
create table plisql_sio_dml (id int);
insert into plisql_sio_dml values (1);

do $$
declare
  v int := -99;
begin
  update plisql_sio_dml set id = id + 1 where id = 42 returning id into v;
  raise notice 'dml zero rows: v=%', v;
end
$$;

-- EXPLAIN ... INTO is not an implicit cursor.  Even a multi-line plan must
-- keep the lax behavior instead of raising TOO_MANY_ROWS.
do $$
declare
  v text;
begin
  explain select * from plisql_sio_t a join plisql_sio_t b on true into v;
  raise notice 'explain into: got row = %', v is not null;
end
$$;

drop table plisql_sio_dml;
drop table plisql_sio_t;
