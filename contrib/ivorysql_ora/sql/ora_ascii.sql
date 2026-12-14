--
-- ora_ascii.sql: test ASCII function
--
--
select ascii(321) from dual;

select ascii(213.3f) from dual;

select ascii(123.4d) from dual;

select ascii('abc') from dual;

select ascii('xyz') from dual;

select ascii(to_char('2026-01-01'::date,'DD-MON-YYYY HH24:MI:SS')) from dual;

select ascii(to_char('2026-01-11 01:02:03.00'::timestamp,'DD-MON-YYYY HH24:MI:SS.FF6')) from dual;

select ascii(to_char('2026-01-22 01:02:03.00 +01:00'::timestamptz,'DD-MON-YYYY HH24:MI:SS TZH:TZM')) from dual;

select ascii('') is null from dual;

-- Exact-match overloads for every character type: an all-blank CHAR must
-- not be rtrimmed to the empty string (NULL) by the implicit cast to
-- VARCHAR2; Oracle returns the code of the first character, a space.
select ascii(cast('abc' as char(5 char))) from dual;

select ascii(cast('abc' as char(5 byte))) from dual;

select ascii(cast('   ' as char(3 char))) from dual;

select ascii(cast('   ' as char(3 byte))) from dual;

select ascii(cast('xyz' as varchar2(5 byte))) from dual;

select ascii(cast(null as char(3 char))) is null from dual;
