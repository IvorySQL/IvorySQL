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

-- EXTRACT accepts TIMESTAMP WITH LOCAL TIME ZONE
SET timezone = 'UTC';
SELECT EXTRACT(HOUR FROM CAST(TIMESTAMP '2024-01-15 10:30:00 +08:00' AS TIMESTAMP WITH LOCAL TIME ZONE)) AS ltz_hour FROM dual;
SELECT EXTRACT(YEAR FROM CAST(TIMESTAMP '2024-01-15 10:30:00 +08:00' AS TIMESTAMP WITH LOCAL TIME ZONE)) AS ltz_year FROM dual;
CREATE TABLE extract_ltz_tb(id int, c TIMESTAMP(3) WITH LOCAL TIME ZONE);
INSERT INTO extract_ltz_tb VALUES (1, TIMESTAMP '2024-03-10 08:15:30.25 +00:00');
INSERT INTO extract_ltz_tb VALUES (2, NULL);
SELECT id, EXTRACT(YEAR FROM c) AS y, EXTRACT(MONTH FROM c) AS mo, EXTRACT(DAY FROM c) AS d,
       EXTRACT(HOUR FROM c) AS h, EXTRACT(MINUTE FROM c) AS mi, EXTRACT(SECOND FROM c) AS s
  FROM extract_ltz_tb ORDER BY id;
-- same result as for TIMESTAMP WITH TIME ZONE
SELECT EXTRACT(DAY FROM c) = EXTRACT(DAY FROM CAST(c AS TIMESTAMP WITH TIME ZONE)) AS same_day
  FROM extract_ltz_tb WHERE id = 1;
DROP TABLE extract_ltz_tb;
RESET timezone;

-- same instant in a non-UTC session crosses the year boundary
SET timezone = 'Asia/Shanghai';
SELECT EXTRACT(YEAR FROM CAST(TIMESTAMP '2023-12-31 23:30:00 +00:00' AS TIMESTAMP WITH LOCAL TIME ZONE)) AS ltz_year_sh,
       EXTRACT(DAY FROM CAST(TIMESTAMP '2023-12-31 23:30:00 +00:00' AS TIMESTAMP WITH LOCAL TIME ZONE)) AS ltz_day_sh,
       EXTRACT(HOUR FROM CAST(TIMESTAMP '2023-12-31 23:30:00 +00:00' AS TIMESTAMP WITH LOCAL TIME ZONE)) AS ltz_hour_sh;
RESET timezone;
