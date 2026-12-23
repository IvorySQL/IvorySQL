--
-- Mainly contains bug-modified test cases for built-in datatypes and built-in functions.
--

create table dtos_tb1tidid004134318(dtos_clo interval day to second);
insert into dtos_tb1tidid004134318 values(interval '--2 07:16:23' day to second);
insert into dtos_tb1tidid004134318 values(interval ' 2 07:16:23' day to second);
insert into dtos_tb1tidid004134318 values(interval ' -2 07:16:23' day to second);
select * from dtos_tb1tidid004134318;
CREATE FUNCTION f_noparam() 
RETURN int 
IS 
BEGIN  
RETURN 1; 
END;
/

alter session set NLS_DATE_FORMAT='yyyy-mm-dd hh24:mi:ss';
select add_months('2022-08-23',3) from dual;
alter session set NLS_LENGTH_SEMANTICS='BYTE';
create table char_tb(char_clo char(3));
insert into char_tb values('测试');
alter session set NLS_LENGTH_SEMANTICS='CHAR';
create table char_tb2(char_clo char(3));
insert into char_tb2 values('测试');
create schema s1;
create function s1.f_alter(arg1 number)
return int
is
begin
return 1;
end;
/

create function s1.f_alter(arg1 number, arg2 number)
return int
is
begin
return 1;
end;
/

create function s1.f_alter(arg1 OUT int)
return number
is
begin
return;
end;
/

create function s1.f_alter(arg1 text)
return int
is
begin
return 1;
end;
/

create function s1.f_alter(arg1 number, arg2 number, arg3 number default 10)
return int
is
begin
return 1;
end;
/

alter function s1.f_alter compile;
alter function s1.f_alter(arg1 number) compile;
alter function s1.f_alter(arg1 number, arg2 number) compile;
alter function s1.f_alter(arg1 OUT int) compile;
alter function s1.f_alter(arg1 text) compile;
alter function s1.f_alter(arg1 number, arg2 number, arg3 number default 10) compile;
alter function s1.f_alter(arg1 number, arg2 number, arg3 number) compile;
-- clean
drop table dtos_tb1tidid004134318;
drop table char_tb2;
drop table char_tb;
drop function f_noparam();
drop function s1.f_alter(arg1 number);
drop function s1.f_alter(arg1 number, arg2 number);
drop function s1.f_alter(arg1 OUT int);
drop function s1.f_alter(arg1 text);
drop function s1.f_alter(arg1 number, arg2 number, arg3 number);

-- Oracle mode: hour format specifiers (HH/HH12/HH24) may only appear once in parsing
SELECT TO_DATE('2025-05-01 08 08', 'YYYY-MM-DD HH HH24') FROM dual;
SELECT TO_DATE('2025-05-01 08 08', 'YYYY-MM-DD HH12 HH24') FROM dual;
SELECT TO_DATE('2025-05-01 08 08', 'YYYY-MM-DD HH HH12') FROM dual;
SELECT TO_DATE('2025-05-01 08 08', 'YYYY-MM-DD HH24 HH24') FROM dual;
SELECT TO_DATE('2025-05-01 08 08', 'YYYY-MM-DD hh12 hh12') FROM dual;
SELECT TO_DATE('2025-05-01 08 08', 'YYYY-MM-DD hh hh') FROM dual;
SELECT TO_DATE('2025-05-01 08', 'YYYY-MM-DD HH HH24') FROM dual;
SELECT TO_TIMESTAMP('2025-05-01 08 08', 'YYYY-MM-DD HH12 HH24') FROM dual;
SELECT TO_TIMESTAMP_TZ('2025-05-01 08 08 +00:00', 'YYYY-MM-DD HH12 HH24 TZH:TZM') FROM dual;
-- Quoted literal "HH24", NULL input, TO_CHAR, and single hour specifier remain valid
SELECT TO_CHAR(TO_DATE('2025-05-01 08 HH24', 'YYYY-MM-DD HH "HH24"'), 'YYYY-MM-DD HH24:MI:SS') FROM dual;
SELECT TO_DATE(NULL, 'YYYY-MM-DD HH12 HH24') IS NULL AS null_ok FROM dual;
SELECT TO_CHAR(TIMESTAMP '2025-05-01 14:30:00', 'HH HH12 HH24') FROM dual;
-- A value that is empty at run time is not checked: Oracle treats an empty
-- string as NULL, so the empty-input path is taken and the conflict is not
-- reported.  The value is the one an empty value yields under the same model
-- without the conflict
SELECT (TO_DATE(repeat('x', 0), 'YYYY-MM-DD HH12 HH24') = TO_DATE(repeat('x', 0), 'YYYY-MM-DD HH12')) AS empty_to_date_ok FROM dual;
SELECT (TO_TIMESTAMP(repeat('x', 0), 'YYYY-MM-DD HH12 HH24') = TO_TIMESTAMP(repeat('x', 0), 'YYYY-MM-DD HH12')) AS empty_to_timestamp_ok FROM dual;
SELECT (TO_TIMESTAMP_TZ(repeat('x', 0), 'YYYY-MM-DD HH12 HH24 TZH:TZM') = TO_TIMESTAMP_TZ(repeat('x', 0), 'YYYY-MM-DD HH12 TZH:TZM')) AS empty_to_timestamp_tz_ok FROM dual;
-- PostgreSQL mode is unaffected
SET ivorysql.compatible_mode = pg;
SELECT to_char(to_timestamp('2025-05-01 08 08', 'YYYY-MM-DD HH12 HH24'), 'YYYY-MM-DD HH24:MI:SS');
RESET ivorysql.compatible_mode;
