--
-- dbms_lock.sql
--
-- tests for DBMS_LOCK
--
call dbms_lock.sleep(1);
create table handle(h text);
--
-- test DBMS_LOCK.S
--
begin;
declare
 v_lockname varchar2(10) = 'LOCKS';
 v_handle text;
 v_rc int;
begin
 dbms_lock.allocate_unique(v_lockname, v_handle);
 v_rc := dbms_lock.request(v_handle, dbms_lock.s_mode, 0);  
 raise notice 'request rc=%', v_rc;
 assert v_rc = 0, format('DBMS_LOCK.request failed: rc=%s', v_rc);
 insert into handle values(v_handle);
end;
/
do
$$
declare
 v_lockmode text;
begin
 select mode into v_lockmode from pg_locks where pid = pg_backend_pid() and locktype ='advisory' and mode = 'ShareLock';
  if not found then
  v_lockmode := 'not found';
 end if;
 raise notice 'mode=%', v_lockmode;
end
$$;
--
declare
 v_rc int;
 v_handle text;
begin
 select h into v_handle from handle;
 v_rc := dbms_lock.release(v_handle); 
 raise notice 'release rc=%', v_rc;
 assert v_rc = 0, format('DBMS_LOCK.release failed: rc=%s', v_rc);
 delete from handle;
end;
/
do
$$
declare
 v_lockmode text;
begin
 select mode into v_lockmode from pg_locks where pid = pg_backend_pid() and locktype ='advisory' and mode = 'ShareLock';
 if not found then
  v_lockmode := 'not found';
 end if;
 raise notice 'mode=%', v_lockmode;
exception
 when no_data_found then
  raise notice 'mode=not found';
end
$$;
--
commit;
--
-- test DBMS_LOCK.X
--
begin;
declare
 v_lockname varchar2(10) = 'LOCKX';
 v_handle text;
 v_rc int;
begin
 dbms_lock.allocate_unique(v_lockname, v_handle);
 v_rc := dbms_lock.request(v_handle, dbms_lock.x_mode, 0);  
 raise notice 'request rc=%', v_rc;
 assert v_rc = 0, format('DBMS_LOCK.request failed: rc=%s', v_rc);
 insert into handle values(v_handle);
end;
/
do
$$
declare
 v_lockmode text;
begin
 select mode into v_lockmode from pg_locks where pid = pg_backend_pid() and locktype='advisory' and mode = 'ExclusiveLock';
 if not found then
  v_lockmode := 'not found';
 end if;
 raise notice 'mode=%', v_lockmode;
end
$$;
--
declare
 v_rc int;
 v_handle text;
begin
 select h into v_handle from handle;
 v_rc := dbms_lock.release(v_handle); 
 raise notice 'release rc=%', v_rc;
 assert v_rc = 0, format('DBMS_LOCK.release failed: rc=%s', v_rc);
 delete from handle;
end;
/
do
$$
declare
 v_lockmode text ;
begin
 select mode into v_lockmode from pg_locks where pid = pg_backend_pid() and locktype = 'advisory' and mode = 'ExclusiveLock';
 if not found then
  v_lockmode := 'not found';
 end if;
 raise notice 'mode=%', v_lockmode;
exception
 when no_data_found then
  raise notice 'mode=not found';
end
$$;
commit;

--
-- timeout values above Oracle MAXWAIT are rejected
--
declare
 v_handle text;
 v_rc int;
begin
 dbms_lock.allocate_unique('ivorysql_timeout_limit', v_handle);
 v_rc := dbms_lock.request(v_handle, 4, 32768);
 raise notice 'timeout above MAXWAIT rc=%', v_rc;
 assert v_rc = 3, format('DBMS_LOCK.request should reject timeout above MAXWAIT: rc=%s', v_rc);
 v_rc := dbms_lock.request(v_handle, 4, 32767);
 raise notice 'timeout at MAXWAIT rc=%', v_rc;
 assert v_rc = 0, format('DBMS_LOCK.request failed at MAXWAIT: rc=%s', v_rc);
 v_rc := dbms_lock.release(v_handle);
 assert v_rc = 0, format('DBMS_LOCK.release failed: rc=%s', v_rc);
end;
/
