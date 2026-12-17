--
-- dbms_scheduler.sql
--
-- tests for the DBMS_SCHEDULER package (EDB-parity subset):
--   CREATE_JOB (2 overloads), CREATE_PROGRAM, CREATE_SCHEDULE,
--   DEFINE_PROGRAM_ARGUMENT (2), DISABLE, DROP_JOB, DROP_PROGRAM,
--   DROP_PROGRAM_ARGUMENT (2), DROP_SCHEDULE, ENABLE,
--   EVALUATE_CALENDAR_STRING, PURGE_LOG, RUN_JOB, SET_JOB_ARGUMENT_VALUE (2)
-- plus the USER_/DBA_SCHEDULER_* dictionary views.
--
-- Background execution is exercised by the TAP test (t/001_dbms_scheduler.pl);
-- everything here is synchronous and deterministic.  Jobs that get enabled
-- use start dates far in the future so the background scheduler (if one is
-- attached to this database) never picks them up.
--

SET timezone TO 'UTC';

-- Run under a fixed role so that object owners embedded in error messages
-- are stable regardless of the OS/bootstrap user running the test.  A
-- superuser role is needed because the test later creates sub-users and
-- switches session authorization between them.
CREATE ROLE regress_dbms_scheduler SUPERUSER;
SET SESSION AUTHORIZATION regress_dbms_scheduler;

--
-- calendar syntax: EVALUATE_CALENDAR_STRING
-- (fixed anchor and probe dates make the results deterministic)
--
-- 2026-01-01 is a Thursday; 2026-07-01 is a Wednesday.
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=DAILY;BYHOUR=9;BYMINUTE=30',
  '2026-01-01 00:00:00+00', '2026-07-01 12:00:00+00') AS daily_930;
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=DAILY;INTERVAL=3',
  '2026-01-01 08:30:45+00', '2026-07-01 00:00:00+00') AS every3days_inherits_time;
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=WEEKLY;BYDAY=MON,WED,FRI;BYHOUR=6;BYMINUTE=0;BYSECOND=0',
  '2026-01-05 00:00:00+00', '2026-07-01 12:00:00+00') AS weekly_mwf;
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=MONTHLY;BYMONTHDAY=31;BYHOUR=12;BYMINUTE=0;BYSECOND=0',
  '2026-01-01 00:00:00+00', '2026-01-31 13:00:00+00') AS monthly_31st_skips_feb;
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=MONTHLY;BYMONTHDAY=-1;BYHOUR=23;BYMINUTE=0;BYSECOND=0',
  '2026-01-01 00:00:00+00', '2026-02-01 00:00:00+00') AS monthly_last_day;
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=MONTHLY;BYDAY=2FRI;BYHOUR=10;BYMINUTE=0;BYSECOND=0',
  '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00') AS second_friday;
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=MONTHLY;BYDAY=-1SUN;BYHOUR=10;BYMINUTE=0;BYSECOND=0',
  '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00') AS last_sunday;
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=YEARLY;BYMONTH=FEB;BYMONTHDAY=29;BYHOUR=0;BYMINUTE=0;BYSECOND=0',
  '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00') AS next_feb29_leap;
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=HOURLY;INTERVAL=6',
  '2026-01-01 01:15:00+00', '2026-07-01 03:00:00+00') AS hourly6;
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=MINUTELY;INTERVAL=30',
  '2026-01-01 00:05:00+00', '2026-07-01 00:20:00+00') AS minutely30;
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=SECONDLY;INTERVAL=15',
  '2026-01-01 00:00:00+00', '2026-07-01 00:00:05+00') AS secondly15;
-- lower case and embedded blanks are accepted
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  ' freq = daily ; byhour = 7 ; byminute = 0 ; bysecond = 0 ',
  '2026-01-01 00:00:00+00', '2026-07-01 12:00:00+00') AS case_blank_insensitive;

-- BYDATE: MMDD repeats every year, YYYYMMDD pins one absolute date
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=YEARLY;BYDATE=0101;BYHOUR=0;BYMINUTE=0;BYSECOND=0',
  '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00') AS bydate_mmdd;
-- a second date in another month must be reached even without BYMONTH
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=YEARLY;BYDATE=0101,0701;BYHOUR=2;BYMINUTE=0;BYSECOND=0',
  '2026-01-01 00:00:00+00', '2026-03-01 00:00:00+00') AS bydate_two_months;
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=YEARLY;BYDATE=20270315;BYHOUR=9;BYMINUTE=30;BYSECOND=0',
  '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00') AS bydate_absolute;
-- 0229 is accepted and simply skips non-leap years
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=DAILY;BYDATE=0229;BYHOUR=0;BYMINUTE=0;BYSECOND=0',
  '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00') AS bydate_leap_day;
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=MONTHLY;BYDATE=0115;BYHOUR=8;BYMINUTE=0;BYSECOND=0',
  '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00') AS bydate_monthly;
-- BY clauses intersect: only 0102 also satisfies BYMONTHDAY=2
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=YEARLY;BYDATE=0101,0102;BYMONTHDAY=2;BYHOUR=0;BYMINUTE=0;BYSECOND=0',
  '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00') AS bydate_intersects;

-- an ordinal on BYDAY narrows a BYMONTHDAY candidate set as well: the second
-- Monday falls on the 8th only in a month that starts on a Monday, so the
-- first match after the probe is 2027-02-08
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=MONTHLY;BYMONTHDAY=1,8,15;BYDAY=2MON;BYHOUR=0;BYMINUTE=0;BYSECOND=0',
  '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00') AS byday_ord_with_monthday;
-- a negative ordinal counts back from the last such weekday of the month
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=MONTHLY;BYMONTHDAY=1,8,15,22,29;BYDAY=-1WED;BYHOUR=0;BYMINUTE=0;BYSECOND=0',
  '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00') AS byday_negative_ord;

-- BYMONTH also accepts the numeric form
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=29;BYHOUR=0;BYMINUTE=0;BYSECOND=0',
  '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00') AS bymonth_numeric;

-- BYDAY also accepts the numeric form, 1 = Monday .. 7 = Sunday
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=WEEKLY;BYDAY=1;BYHOUR=6;BYMINUTE=0;BYSECOND=0',
  '2026-01-05 00:00:00+00', '2026-07-01 00:00:00+00') AS byday_numeric_monday;
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=WEEKLY;BYDAY=7;BYHOUR=6;BYMINUTE=0;BYSECOND=0',
  '2026-01-05 00:00:00+00', '2026-07-01 00:00:00+00') AS byday_numeric_sunday;

-- calendar errors
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'BYHOUR=9', '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00');
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=FORTNIGHTLY', '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00');
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=DAILY;INTERVAL=0', '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00');
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=DAILY;INTERVAL=100', '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00');
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=DAILY;BYHOUR=24', '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00');
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=WEEKLY;BYDAY=XYZ', '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00');
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=DAILY;BYHOUR=1;BYHOUR=2', '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00');
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=DAILY;BYSETPOS=1', '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00');
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=WEEKLY;BYDAY=2FRI', '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00');
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=WEEKLY;BYDAY=8', '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00');
-- BYDATE errors
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=YEARLY;BYDATE=123', '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00');
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=YEARLY;BYDATE=1301', '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00');
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=YEARLY;BYDATE=0132', '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00');
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=YEARLY;BYDATE=20260230', '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00');
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=YEARLY;BYDATE=0101;BYDATE=0202',
  '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00');
-- pattern that never yields a date
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=YEARLY;BYMONTH=FEB;BYMONTHDAY=30',
  '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00');
-- an absolute BYDATE entirely in the past yields nothing either
SELECT sys.ora_dbms_scheduler_evaluate_calendar_string(
  'FREQ=YEARLY;BYDATE=20200101',
  '2026-01-01 00:00:00+00', '2026-07-01 00:00:00+00');

-- package-level OUT parameter form
DECLARE
  next_d TIMESTAMP WITH TIME ZONE;
BEGIN
  dbms_scheduler.evaluate_calendar_string('FREQ=DAILY;BYHOUR=9;BYMINUTE=30;BYSECOND=0',
     TIMESTAMP '2026-01-01 00:00:00 +00:00', TIMESTAMP '2026-07-01 12:00:00 +00:00', next_d);
  RAISE NOTICE 'next: %', next_d;
END;
/

--
-- test fixtures
--
CREATE TABLE sched_reg_t (id int, note varchar2(200));
CREATE OR REPLACE PROCEDURE sched_reg_proc(x NUMBER, y VARCHAR2) IS
BEGIN
  INSERT INTO sched_reg_t VALUES (x, y);
END;
/

--
-- CREATE_PROGRAM / DEFINE_PROGRAM_ARGUMENT / DROP_PROGRAM_ARGUMENT
--
BEGIN
  dbms_scheduler.create_program('reg_prog', 'STORED_PROCEDURE', 'sched_reg_proc',
                                2, FALSE, 'regression test program');
END;
/
-- duplicate name
BEGIN
  dbms_scheduler.create_program('reg_prog', 'PLSQL_BLOCK', 'BEGIN NULL; END;');
END;
/
-- unsupported program type
BEGIN
  dbms_scheduler.create_program('reg_prog2', 'EXECUTABLE', '/bin/true');
END;
/
-- number_of_arguments is ignored (with a warning) for a PLSQL_BLOCK program
BEGIN
  dbms_scheduler.create_program('reg_prog_nargs', 'PLSQL_BLOCK', 'BEGIN NULL; END;',
                                number_of_arguments => 1);
END;
/
SELECT program_name, number_of_arguments FROM user_scheduler_programs
  WHERE program_name = 'REG_PROG_NARGS';
-- the range check still rejects an out-of-range count for either type
BEGIN
  dbms_scheduler.create_program('reg_prog_bad', 'PLSQL_BLOCK', 'BEGIN NULL; END;',
                                number_of_arguments => 300);
END;
/
-- PROCEDURE is accepted as a spelling of STORED_PROCEDURE
BEGIN
  dbms_scheduler.create_program('reg_prog_alias', 'PROCEDURE', 'sched_reg_proc', 0);
END;
/
SELECT program_name, program_type FROM user_scheduler_programs
  WHERE program_name = 'REG_PROG_ALIAS';
BEGIN
  dbms_scheduler.drop_program('reg_prog_alias');
END;
/
BEGIN
  dbms_scheduler.drop_program('reg_prog_nargs');
END;
/
-- cannot enable while arguments are undefined
BEGIN
  dbms_scheduler.enable('reg_prog');
END;
/
-- argument definitions (overload without and with default_value)
BEGIN
  dbms_scheduler.define_program_argument(program_name => 'reg_prog',
      argument_position => 1, argument_name => 'x', argument_type => 'NUMBER');
  dbms_scheduler.define_program_argument(program_name => 'reg_prog',
      argument_position => 2, argument_name => 'y', argument_type => 'VARCHAR2',
      default_value => 'y-default');
END;
/
-- argument position out of range
BEGIN
  dbms_scheduler.define_program_argument(program_name => 'reg_prog',
      argument_position => 3, argument_type => 'NUMBER');
END;
/
-- OUT arguments are not supported
BEGIN
  dbms_scheduler.define_program_argument(program_name => 'reg_prog',
      argument_position => 1, argument_type => 'NUMBER', out_argument => TRUE);
END;
/
BEGIN
  dbms_scheduler.enable('reg_prog');
END;
/
SELECT program_name, program_type, program_action, number_of_arguments, enabled
  FROM user_scheduler_programs ORDER BY program_name;
SELECT program_name, argument_position, argument_name, argument_type, default_value
  FROM user_scheduler_program_args ORDER BY argument_position;

-- drop argument by position and by name; errors on unknown ones
BEGIN
  dbms_scheduler.drop_program_argument('reg_prog', 1);
END;
/
BEGIN
  dbms_scheduler.drop_program_argument('reg_prog', 1);
END;
/
BEGIN
  dbms_scheduler.drop_program_argument('reg_prog', 'y');
END;
/
BEGIN
  dbms_scheduler.drop_program_argument('reg_prog', 'nosucharg');
END;
/
SELECT count(*) AS remaining_args FROM user_scheduler_program_args;
-- put them back for later job tests
BEGIN
  dbms_scheduler.define_program_argument(program_name => 'reg_prog',
      argument_position => 1, argument_name => 'x', argument_type => 'NUMBER');
  dbms_scheduler.define_program_argument(program_name => 'reg_prog',
      argument_position => 2, argument_name => 'y', argument_type => 'VARCHAR2',
      default_value => 'y-default');
END;
/

--
-- CREATE_SCHEDULE / DROP_SCHEDULE
--
BEGIN
  dbms_scheduler.create_schedule('reg_sched',
      start_date => TIMESTAMP '2199-01-01 00:00:00 +00:00',
      repeat_interval => 'FREQ=DAILY;BYHOUR=3;BYMINUTE=0;BYSECOND=0');
END;
/
-- at least one of start_date / repeat_interval is required
BEGIN
  dbms_scheduler.create_schedule('reg_sched2');
END;
/
-- calendar syntax is validated at creation
BEGIN
  dbms_scheduler.create_schedule('reg_sched2', repeat_interval => 'FREQ=BROKEN');
END;
/
-- end_date must be after start_date
BEGIN
  dbms_scheduler.create_schedule('reg_sched2',
      start_date => TIMESTAMP '2199-01-02 00:00:00 +00:00',
      end_date   => TIMESTAMP '2199-01-01 00:00:00 +00:00');
END;
/
-- BYDATE is accepted on the CREATE_SCHEDULE path too
BEGIN
  dbms_scheduler.create_schedule('reg_sched_bydate',
      start_date => TIMESTAMP '2199-01-01 00:00:00 +00:00',
      repeat_interval => 'FREQ=YEARLY;BYDATE=0101,0701;BYHOUR=4;BYMINUTE=0;BYSECOND=0');
END;
/
SELECT schedule_name, repeat_interval FROM user_scheduler_schedules ORDER BY schedule_name;
BEGIN
  dbms_scheduler.drop_schedule('reg_sched_bydate');
END;
/

--
-- CREATE_JOB (both overloads)
--
BEGIN
  dbms_scheduler.create_job(job_name => 'reg_job_inline', job_type => 'PLSQL_BLOCK',
      job_action => 'BEGIN INSERT INTO sched_reg_t VALUES (1, ''inline''); END;');
END;
/
-- jobs, programs and schedules share a namespace
BEGIN
  dbms_scheduler.create_job(job_name => 'reg_prog', job_type => 'PLSQL_BLOCK',
      job_action => 'BEGIN NULL; END;');
END;
/
-- number_of_arguments is ignored (with a warning) for a PLSQL_BLOCK job
BEGIN
  dbms_scheduler.create_job(job_name => 'reg_job_nargs', job_type => 'PLSQL_BLOCK',
      job_action => 'BEGIN NULL; END;', number_of_arguments => 2);
END;
/
SELECT job_name, number_of_arguments FROM user_scheduler_jobs
  WHERE job_name = 'REG_JOB_NARGS';
BEGIN
  dbms_scheduler.drop_job('reg_job_nargs');
END;
/
-- unsupported job type
BEGIN
  dbms_scheduler.create_job(job_name => 'reg_job_bad', job_type => 'CHAIN',
      job_action => 'c1');
END;
/
-- named-program job; job_class/auto_drop/comments are accepted
BEGIN
  dbms_scheduler.create_job(job_name => 'reg_job_named', program_name => 'reg_prog',
      schedule_name => 'reg_sched', job_class => 'SOME_CLASS',
      auto_drop => FALSE, comments => 'named job');
END;
/
-- referencing a missing program
BEGIN
  dbms_scheduler.create_job(job_name => 'reg_job_bad', program_name => 'no_prog',
      schedule_name => 'reg_sched');
END;
/
SELECT job_name, job_type, program_name, schedule_name, enabled, state
  FROM user_scheduler_jobs ORDER BY job_name;

--
-- SET_JOB_ARGUMENT_VALUE (by position and by name)
--
BEGIN
  dbms_scheduler.set_job_argument_value('reg_job_named', 1, '11');
END;
/
BEGIN
  dbms_scheduler.set_job_argument_value('reg_job_named', 'y', 'y-set');
END;
/
-- out of range / unknown name / job without named arguments
BEGIN
  dbms_scheduler.set_job_argument_value('reg_job_named', 3, 'x');
END;
/
BEGIN
  dbms_scheduler.set_job_argument_value('reg_job_named', 'nosucharg', 'x');
END;
/
BEGIN
  dbms_scheduler.set_job_argument_value('reg_job_inline', 'y', 'x');
END;
/
SELECT job_name, argument_position, value FROM user_scheduler_job_args
  ORDER BY argument_position;

--
-- ENABLE / DISABLE
--
-- schedules cannot be enabled or disabled
BEGIN
  dbms_scheduler.enable('reg_sched');
END;
/
BEGIN
  dbms_scheduler.disable('reg_sched');
END;
/
-- unknown object
BEGIN
  dbms_scheduler.enable('no_such_object');
END;
/
-- commit_semantics values are validated (and otherwise ignored)
BEGIN
  dbms_scheduler.enable('reg_job_named', commit_semantics => 'WHENEVER');
END;
/
-- Enabling a job warns when it will not run automatically, which depends on
-- ivorysql.scheduler and ivorysql.scheduler_databases in the instance
-- under test.  Silence it so the expected output is stable either way.
SET client_min_messages TO error;
BEGIN
  dbms_scheduler.enable('reg_job_named', commit_semantics => 'TRANSACTIONAL');
END;
/
RESET client_min_messages;
SELECT job_name, enabled, state FROM user_scheduler_jobs
  WHERE job_name = 'REG_JOB_NAMED';
BEGIN
  dbms_scheduler.disable('reg_job_named', force => TRUE,
                         commit_semantics => 'ABSORB_ERRORS');
END;
/
SELECT job_name, enabled, state FROM user_scheduler_jobs
  WHERE job_name = 'REG_JOB_NAMED';
-- enabling an inline job whose argument has neither value nor default
BEGIN
  dbms_scheduler.create_job(job_name => 'reg_job_args', job_type => 'STORED_PROCEDURE',
      job_action => 'sched_reg_proc', number_of_arguments => 2,
      start_date => TIMESTAMP '2199-01-01 00:00:00 +00:00');
END;
/
BEGIN
  dbms_scheduler.enable('reg_job_args');
END;
/
-- a job whose first run would fall after end_date cannot be enabled
BEGIN
  dbms_scheduler.create_job(job_name => 'reg_job_endd', job_type => 'PLSQL_BLOCK',
      job_action => 'BEGIN NULL; END;',
      start_date => TIMESTAMP '2199-01-02 00:00:00 +00:00',
      repeat_interval => 'FREQ=YEARLY;BYMONTH=1;BYMONTHDAY=1;BYHOUR=0;BYMINUTE=0;BYSECOND=0',
      end_date => TIMESTAMP '2199-06-01 00:00:00 +00:00');
END;
/
BEGIN
  dbms_scheduler.enable('reg_job_endd');
END;
/
BEGIN
  dbms_scheduler.drop_job('reg_job_endd');
END;
/
-- a disabled program cannot be put to work: neither ENABLE nor RUN_JOB
BEGIN
  dbms_scheduler.disable('reg_prog');
END;
/
BEGIN
  dbms_scheduler.enable('reg_job_named');
END;
/
BEGIN
  dbms_scheduler.run_job('reg_job_named');
END;
/
BEGIN
  dbms_scheduler.enable('reg_prog');
END;
/

--
-- RUN_JOB (current session)
--
BEGIN
  dbms_scheduler.run_job('reg_job_inline');
END;
/
-- program defaults vs job argument overrides
BEGIN
  dbms_scheduler.set_job_argument_value('reg_job_named', 1, '21');
  dbms_scheduler.run_job('reg_job_named');
END;
/
SELECT id, note FROM sched_reg_t ORDER BY id;
-- FG_JOB_ID and SCHEDULER_JOB are visible inside the running job
BEGIN
  dbms_scheduler.create_job(job_name => 'reg_job_ctx', job_type => 'PLSQL_BLOCK',
      job_action => 'BEGIN INSERT INTO sched_reg_t VALUES (90, ''fg=''||CASE WHEN SYS_CONTEXT(''USERENV'',''FG_JOB_ID'') IS NULL THEN ''unset'' ELSE ''set'' END||'' job=''||SYS_CONTEXT(''USERENV'',''SCHEDULER_JOB'')); END;');
  dbms_scheduler.run_job('reg_job_ctx');
END;
/
SELECT note FROM sched_reg_t WHERE id = 90;
-- a nested RUN_JOB puts the caller's identity back when it returns
BEGIN
  dbms_scheduler.create_job(job_name => 'reg_job_inner', job_type => 'PLSQL_BLOCK',
      job_action => 'BEGIN INSERT INTO sched_reg_t VALUES (91, ''inner job=''||SYS_CONTEXT(''USERENV'',''SCHEDULER_JOB'')); END;');
  dbms_scheduler.create_job(job_name => 'reg_job_outer', job_type => 'PLSQL_BLOCK',
      job_action => 'BEGIN dbms_scheduler.run_job(''reg_job_inner''); INSERT INTO sched_reg_t VALUES (92, ''outer job=''||SYS_CONTEXT(''USERENV'',''SCHEDULER_JOB'')); END;');
  dbms_scheduler.run_job('reg_job_outer');
END;
/
SELECT id, note FROM sched_reg_t WHERE id IN (91, 92) ORDER BY id;
-- arguments are passed with the type the program declares, so an overloaded
-- procedure resolves on that type rather than on an untyped literal
CREATE OR REPLACE PROCEDURE sched_reg_ovl(x NUMBER) IS
BEGIN
  INSERT INTO sched_reg_t VALUES (93, 'called with NUMBER');
END;
/
CREATE OR REPLACE PROCEDURE sched_reg_ovl(x VARCHAR2) IS
BEGIN
  INSERT INTO sched_reg_t VALUES (93, 'called with VARCHAR2');
END;
/
BEGIN
  dbms_scheduler.create_program('reg_prog_ovl', 'STORED_PROCEDURE', 'sched_reg_ovl', 1);
  dbms_scheduler.define_program_argument(program_name => 'reg_prog_ovl',
      argument_position => 1, argument_name => 'x', argument_type => 'NUMBER');
  dbms_scheduler.enable('reg_prog_ovl');
  dbms_scheduler.create_job(job_name => 'reg_job_ovl', program_name => 'reg_prog_ovl',
      schedule_name => 'reg_sched');
  dbms_scheduler.set_job_argument_value('reg_job_ovl', 1, '7');
  dbms_scheduler.run_job('reg_job_ovl');
END;
/
SELECT note FROM sched_reg_t WHERE id = 93;
BEGIN
  dbms_scheduler.drop_job('reg_job_ovl');
  dbms_scheduler.drop_program('reg_prog_ovl');
END;
/
DROP PROCEDURE sched_reg_ovl(NUMBER);
DROP PROCEDURE sched_reg_ovl(VARCHAR2);
BEGIN
  dbms_scheduler.drop_job('reg_job_inner');
  dbms_scheduler.drop_job('reg_job_outer');
END;
/
-- RUN_JOB records the running process on the log row (Oracle's SLAVE_PID)
SELECT job_name, slave_pid = pg_backend_pid() AS pid_is_this_session
  FROM user_scheduler_job_run_details WHERE job_name = 'REG_JOB_CTX';
--
-- STOP_JOB (background execution is covered by the TAP test)
--
-- nothing is running
BEGIN
  dbms_scheduler.stop_job('reg_job_ctx');
END;
/
-- not a job
BEGIN
  dbms_scheduler.stop_job('reg_sched');
END;
/
-- unknown object
BEGIN
  dbms_scheduler.stop_job('no_such_job');
END;
/
-- commit_semantics is validated here too
BEGIN
  dbms_scheduler.stop_job('reg_job_ctx', commit_semantics => 'WHENEVER');
END;
/
-- outside of a job both are NULL
SELECT SYS_CONTEXT('USERENV','FG_JOB_ID') IS NULL AS fg_null,
       SYS_CONTEXT('USERENV','BG_JOB_ID') IS NULL AS bg_null,
       SYS_CONTEXT('USERENV','SCHEDULER_JOB') IS NULL AS job_null;
-- a failing job surfaces its error to the caller
BEGIN
  dbms_scheduler.create_job(job_name => 'reg_job_fail', job_type => 'PLSQL_BLOCK',
      job_action => 'DECLARE v NUMBER; BEGIN v := 1/0; END;');
END;
/
BEGIN
  dbms_scheduler.run_job('reg_job_fail');
END;
/
-- only the current session mode is supported
BEGIN
  dbms_scheduler.run_job('reg_job_inline', use_current_session => FALSE);
END;
/
SELECT job_name, state, run_count FROM user_scheduler_jobs
  WHERE job_name IN ('REG_JOB_INLINE', 'REG_JOB_NAMED') ORDER BY job_name;
SELECT job_name, status FROM user_scheduler_job_run_details
  WHERE job_name IN ('REG_JOB_INLINE', 'REG_JOB_NAMED', 'REG_JOB_CTX')
  ORDER BY log_id;

--
-- quoted identifiers keep their case; unquoted ones are upper-cased
--
BEGIN
  dbms_scheduler.create_job(job_name => '"lower_job"', job_type => 'PLSQL_BLOCK',
      job_action => 'BEGIN NULL; END;');
END;
/
SELECT job_name FROM user_scheduler_jobs WHERE job_name = 'lower_job';
BEGIN
  dbms_scheduler.drop_job('"lower_job"');
END;
/
-- blanks around an unquoted name are not part of it
BEGIN
  dbms_scheduler.create_job(job_name => ' reg_job_blank ', job_type => 'PLSQL_BLOCK',
      job_action => 'BEGIN NULL; END;');
END;
/
SELECT job_name FROM user_scheduler_jobs WHERE job_name = 'REG_JOB_BLANK';
BEGIN
  dbms_scheduler.drop_job('reg_job_blank ');
END;
/

--
-- ownership and dictionary views
--
CREATE USER sched_regress_u1;
CREATE USER sched_regress_u2;
SET SESSION AUTHORIZATION sched_regress_u1;
BEGIN
  dbms_scheduler.create_job(job_name => 'u1_job', job_type => 'PLSQL_BLOCK',
      job_action => 'BEGIN NULL; END;');
END;
/
SELECT job_name, state FROM user_scheduler_jobs;
SET SESSION AUTHORIZATION sched_regress_u2;
-- u2 sees nothing and cannot touch u1's job or the base tables
SELECT count(*) AS visible FROM user_scheduler_jobs;
BEGIN
  dbms_scheduler.drop_job('sched_regress_u1.u1_job');
END;
/
SELECT count(*) FROM sys.scheduler_jobs;
SELECT count(*) FROM sys.dba_scheduler_jobs;
-- back to the fixed test owner (not RESET, which would revert to the
-- environment-dependent authenticated user)
SET SESSION AUTHORIZATION regress_dbms_scheduler;
-- the superuser sees and can drop everything
SELECT owner, job_name FROM dba_scheduler_jobs WHERE job_name = 'U1_JOB';
BEGIN
  dbms_scheduler.drop_job('sched_regress_u1.u1_job');
END;
/

--
-- DROP_PROGRAM / DROP_SCHEDULE (force semantics) and DROP_JOB
--
BEGIN
  dbms_scheduler.drop_program('reg_prog');
END;
/
BEGIN
  dbms_scheduler.drop_program('reg_prog', force => TRUE);
END;
/
-- force-dropping disabled the referencing job
SELECT job_name, enabled, state FROM user_scheduler_jobs
  WHERE job_name = 'REG_JOB_NAMED';
BEGIN
  dbms_scheduler.drop_schedule('reg_sched', force => TRUE);
END;
/
BEGIN
  dbms_scheduler.drop_job('no_such_job');
END;
/
BEGIN
  dbms_scheduler.drop_job('reg_job_named', force => TRUE, defer => TRUE);
END;
/
BEGIN
  dbms_scheduler.drop_job('reg_job_inline');
  dbms_scheduler.drop_job('reg_job_args');
  dbms_scheduler.drop_job('reg_job_ctx');
  dbms_scheduler.drop_job('reg_job_fail');
END;
/
-- job argument rows went with their jobs; run log rows are retained
SELECT count(*) AS jobs, (SELECT count(*) FROM user_scheduler_job_args) AS args
  FROM user_scheduler_jobs;
SELECT count(*) > 0 AS log_retained FROM user_scheduler_job_run_details;

--
-- PURGE_LOG
--
-- The log the tests above left behind is replaced with rows of known age,
-- owner and status.  log_date is written but never selected: every check here
-- is a count or a status, so nothing in the output moves with the clock.  All
-- the jobs have been dropped by now, which is the point of purging by name
-- below: history outlives its job, so a purge has to reach it anyway.
DELETE FROM sys.scheduler_job_run_details;
INSERT INTO sys.scheduler_job_run_details
    (job_owner, job_name, status, log_date)
  VALUES
    ('regress_dbms_scheduler', 'PURGE_OLD',  's', now() - '30 days'::pg_catalog.interval),
    ('regress_dbms_scheduler', 'PURGE_OLD',  'f', now() - '20 days'::pg_catalog.interval),
    ('regress_dbms_scheduler', 'PURGE_NEW',  's', now() - '1 day'::pg_catalog.interval),
    ('regress_dbms_scheduler', 'PURGE_LIVE', 'r', now() - '40 days'::pg_catalog.interval),
    ('sched_regress_u1',       'U1_LOG',     's', now() - '30 days'::pg_catalog.interval),
    ('sched_regress_u2',       'U2_LOG',     's', now() - '1 day'::pg_catalog.interval);
SELECT job_owner, job_name, status, count(*) FROM sys.scheduler_job_run_details
  GROUP BY 1, 2, 3 ORDER BY 1, 2, 3;

-- arguments that are refused purge nothing.  A null log_history is not read
-- as the default of 0: 0 deletes the whole log, so an unset variable would be
-- unrecoverable rather than merely wrong.
BEGIN
  dbms_scheduler.purge_log(log_history => NULL);
END;
/
BEGIN
  dbms_scheduler.purge_log(log_history => -1);
END;
/
BEGIN
  dbms_scheduler.purge_log(log_history => 1000001);
END;
/
BEGIN
  dbms_scheduler.purge_log(which_log => 'JOB_HISTORY');
END;
/
-- Oracle takes a comma-separated list of job and job class names here; one
-- name at a time is supported, and the list has to be refused rather than
-- parsed as a single odd name that matches nothing
BEGIN
  dbms_scheduler.purge_log(job_name => 'purge_old,purge_new');
END;
/
BEGIN
  dbms_scheduler.purge_log(job_name => 'no_such_owner.purge_old');
END;
/
SELECT count(*) AS rows_untouched FROM sys.scheduler_job_run_details;

-- there is no window log, so WINDOW_LOG succeeds and purges nothing
BEGIN
  dbms_scheduler.purge_log(which_log => 'WINDOW_LOG');
END;
/
-- a job name that matches nothing is not an error: the log has no foreign key
-- to the job, and a cleanup script has to stay safe to run twice
BEGIN
  dbms_scheduler.purge_log(job_name => 'no_such_job');
END;
/
-- keeping more history than exists purges nothing (upper end of the range)
BEGIN
  dbms_scheduler.purge_log(log_history => 1000000);
END;
/
SELECT count(*) AS rows_untouched FROM sys.scheduler_job_run_details;

-- retention confined to one job: that job's 30-day row goes, its 20-day row
-- stays, and no other owner is touched
BEGIN
  dbms_scheduler.purge_log(log_history => 25, which_log => 'JOB_LOG',
      job_name => 'purge_old');
END;
/
SELECT job_owner, job_name, status, count(*) FROM sys.scheduler_job_run_details
  GROUP BY 1, 2, 3 ORDER BY 1, 2, 3;

-- a plain user cannot reach another user's history by naming it ...
SET SESSION AUTHORIZATION sched_regress_u1;
BEGIN
  dbms_scheduler.purge_log(job_name => 'regress_dbms_scheduler.purge_new');
END;
/
-- ... and purging everything reaches only their own rows
BEGIN
  dbms_scheduler.purge_log();
END;
/
SELECT count(*) AS mine_left FROM user_scheduler_job_run_details;
SET SESSION AUTHORIZATION regress_dbms_scheduler;
SELECT job_owner, job_name, status, count(*) FROM sys.scheduler_job_run_details
  GROUP BY 1, 2, 3 ORDER BY 1, 2, 3;

-- a superuser purges every owner, but never a run still in progress
BEGIN
  dbms_scheduler.purge_log(which_log => 'job_and_window_log');
END;
/
SELECT job_owner, job_name, status FROM sys.scheduler_job_run_details
  ORDER BY job_owner, job_name;

-- STORED_PROCEDURE job_action is validated lexically as a 1-to-3 part
-- qualified identifier and resolved identically to a direct CALL.

-- 1. INTERCHANGE case handling: quoted lowercase, uppercase, mixed-case,
--    special-character quoted names, and unquoted names must all resolve to
--    the exact same procedure as a direct CALL (single case transform only).
SET ivorysql.enable_case_switch = true;
SET ivorysql.identifier_case_switch = interchange;

CREATE OR REPLACE PROCEDURE "sched_case_proc"() IS
BEGIN
  INSERT INTO sched_reg_t VALUES (9401, 'quoted_lower');
END;
/
CREATE OR REPLACE PROCEDURE "SCHED_CASE_PROC"() IS
BEGIN
  INSERT INTO sched_reg_t VALUES (9402, 'quoted_upper');
END;
/
CREATE OR REPLACE PROCEDURE "Sched_Case_Proc"() IS
BEGIN
  INSERT INTO sched_reg_t VALUES (9403, 'quoted_mixed');
END;
/
CREATE OR REPLACE PROCEDURE "p()"() IS
BEGIN
  INSERT INTO sched_reg_t VALUES (9404, 'quoted_parens_lower');
END;
/
CREATE OR REPLACE PROCEDURE "P()"() IS
BEGIN
  INSERT INTO sched_reg_t VALUES (9405, 'quoted_parens_upper');
END;
/

DECLARE
  v_direct varchar2(200);
  v_job    varchar2(200);

  PROCEDURE check_same(p_label VARCHAR2, p_action VARCHAR2, p_call_sql VARCHAR2) IS
  BEGIN
    DELETE FROM sched_reg_t WHERE id BETWEEN 9401 AND 9405;
    EXECUTE p_call_sql;
    SELECT note INTO v_direct FROM sched_reg_t WHERE id BETWEEN 9401 AND 9405;

    DELETE FROM sched_reg_t WHERE id BETWEEN 9401 AND 9405;
    dbms_scheduler.create_job(job_name => 'reg_job_case_cmp',
        job_type => 'STORED_PROCEDURE',
        job_action => p_action);
    dbms_scheduler.run_job('reg_job_case_cmp');
    dbms_scheduler.drop_job('reg_job_case_cmp');
    SELECT note INTO v_job FROM sched_reg_t WHERE id BETWEEN 9401 AND 9405;

    INSERT INTO sched_reg_t VALUES (9409,
        p_label || ': direct=' || v_direct || ', job=' || v_job);
  END;
BEGIN
  check_same('interchange_quoted_lower', '"sched_case_proc"', 'CALL "sched_case_proc"()');
  check_same('interchange_quoted_upper', '"SCHED_CASE_PROC"', 'CALL "SCHED_CASE_PROC"()');
  check_same('interchange_unquoted',     'sched_case_proc',   'CALL sched_case_proc()');
  check_same('interchange_quoted_mixed', '"Sched_Case_Proc"', 'CALL "Sched_Case_Proc"()');
  check_same('interchange_parens_lower', '"p()"',             'CALL "p()"()');
  check_same('interchange_parens_upper', '"P()"',             'CALL "P()"()');
END;
/
-- quote_all_identifiers must not alter INTERCHANGE resolution either
SET quote_all_identifiers = on;
DECLARE
  v_direct varchar2(200);
  v_job    varchar2(200);
BEGIN
  DELETE FROM sched_reg_t WHERE id BETWEEN 9401 AND 9405;
  CALL sched_case_proc();
  SELECT note INTO v_direct FROM sched_reg_t WHERE id BETWEEN 9401 AND 9405;

  DELETE FROM sched_reg_t WHERE id BETWEEN 9401 AND 9405;
  dbms_scheduler.create_job(job_name => 'reg_job_case_qai',
      job_type => 'STORED_PROCEDURE',
      job_action => 'sched_case_proc');
  dbms_scheduler.run_job('reg_job_case_qai');
  dbms_scheduler.drop_job('reg_job_case_qai');
  SELECT note INTO v_job FROM sched_reg_t WHERE id BETWEEN 9401 AND 9405;

  INSERT INTO sched_reg_t VALUES (9409,
      'interchange_qai_unquoted: direct=' || v_direct || ', job=' || v_job);
END;
/
RESET quote_all_identifiers;

SELECT note FROM sched_reg_t WHERE id = 9409 ORDER BY note;
DELETE FROM sched_reg_t WHERE id BETWEEN 9401 AND 9409;

DROP PROCEDURE "sched_case_proc"();
DROP PROCEDURE "SCHED_CASE_PROC"();
DROP PROCEDURE "Sched_Case_Proc"();
DROP PROCEDURE "p()"();
DROP PROCEDURE "P()"();
RESET ivorysql.identifier_case_switch;
RESET ivorysql.enable_case_switch;

-- 2. Valid 1-, 2-, and 3-component actions including quoted mixed-case,
--    parentheses, dots, and escaped double quotes.
CREATE OR REPLACE PROCEDURE "Sched_MixedCase_Proc"() IS
BEGIN
  INSERT INTO sched_reg_t VALUES (94, 'mixed_case_ok');
END;
/
CREATE OR REPLACE PROCEDURE "p()"() IS
BEGIN
  INSERT INTO sched_reg_t VALUES (9410, 'quoted_parens_ok');
END;
/
CREATE SCHEMA "sched.sch""1";
CREATE OR REPLACE PROCEDURE "sched.sch""1"."proc.a""b"() IS
BEGIN
  INSERT INTO sched_reg_t VALUES (9412, 'two_part_dot_quote_ok');
END;
/
CREATE OR REPLACE PACKAGE public.sched_reg_pkg IS
  PROCEDURE pkg_proc();
END;
/
CREATE OR REPLACE PACKAGE BODY public.sched_reg_pkg IS
  PROCEDURE pkg_proc() IS
  BEGIN
    INSERT INTO sched_reg_t VALUES (9413, 'three_part_unquoted_ok');
  END;
END;
/
CREATE OR REPLACE PACKAGE "sched.sch""1"."pkg.1""a" IS
  PROCEDURE "proc.2""b"();
END;
/
CREATE OR REPLACE PACKAGE BODY "sched.sch""1"."pkg.1""a" IS
  PROCEDURE "proc.2""b"() IS
  BEGIN
    INSERT INTO sched_reg_t VALUES (9414, 'three_part_dot_quote_ok');
  END;
END;
/

BEGIN
  -- 1-component quoted mixed-case
  dbms_scheduler.create_job(job_name => 'reg_job_mixed_proc',
      job_type => 'STORED_PROCEDURE',
      job_action => '"Sched_MixedCase_Proc"');
  dbms_scheduler.run_job('reg_job_mixed_proc');
  dbms_scheduler.drop_job('reg_job_mixed_proc');

  -- 1-component quoted with parentheses
  dbms_scheduler.create_job(job_name => 'reg_job_quoted_parens',
      job_type => 'STORED_PROCEDURE',
      job_action => '"p()"');
  dbms_scheduler.run_job('reg_job_quoted_parens');
  dbms_scheduler.drop_job('reg_job_quoted_parens');

  -- 2-component unquoted (schema.procedure) with arguments
  dbms_scheduler.create_job(job_name => 'reg_job_two_part',
      job_type => 'STORED_PROCEDURE',
      job_action => 'public.sched_reg_proc',
      number_of_arguments => 2);
  dbms_scheduler.set_job_argument_value('reg_job_two_part', 1, '9411');
  dbms_scheduler.set_job_argument_value('reg_job_two_part', 2, 'two_part_unquoted_ok');
  dbms_scheduler.run_job('reg_job_two_part');
  dbms_scheduler.drop_job('reg_job_two_part');

  -- 2-component quoted with embedded dot and escaped double quote
  dbms_scheduler.create_job(job_name => 'reg_job_two_part_quoted',
      job_type => 'STORED_PROCEDURE',
      job_action => '"sched.sch""1"."proc.a""b"');
  dbms_scheduler.run_job('reg_job_two_part_quoted');
  dbms_scheduler.drop_job('reg_job_two_part_quoted');

  -- 3-component unquoted (schema.package.procedure)
  dbms_scheduler.create_job(job_name => 'reg_job_three_part',
      job_type => 'STORED_PROCEDURE',
      job_action => 'public.sched_reg_pkg.pkg_proc');
  dbms_scheduler.run_job('reg_job_three_part');
  dbms_scheduler.drop_job('reg_job_three_part');

  -- 3-component quoted with embedded dots and escaped double quotes
  dbms_scheduler.create_job(job_name => 'reg_job_three_part_quoted',
      job_type => 'STORED_PROCEDURE',
      job_action => '"sched.sch""1"."pkg.1""a"."proc.2""b"');
  dbms_scheduler.run_job('reg_job_three_part_quoted');
  dbms_scheduler.drop_job('reg_job_three_part_quoted');
END;
/
SELECT id, note FROM sched_reg_t WHERE id IN (94, 9410, 9411, 9412, 9413, 9414)
  ORDER BY id;
DROP PACKAGE public.sched_reg_pkg;
DROP SCHEMA "sched.sch""1" CASCADE;
DROP PROCEDURE "p()"();
DROP PROCEDURE "Sched_MixedCase_Proc"();

-- 3. Invalid STORED_PROCEDURE job_action forms must fail with SQLSTATE 42602
--    (ERRCODE_INVALID_NAME) without executing any injected SQL.
BEGIN
  dbms_scheduler.create_job(job_name => 'reg_job_inj',
      job_type => 'STORED_PROCEDURE',
      job_action => 'sched_reg_proc(1, ''x''); INSERT INTO sched_reg_t VALUES (95, ''injected''); --');
END;
/
BEGIN
  dbms_scheduler.run_job('reg_job_inj');
END;
/
SELECT count(*) AS injected_rows FROM sched_reg_t WHERE id = 95;
BEGIN
  dbms_scheduler.drop_job('reg_job_inj', force => TRUE);
END;
/

DECLARE
  PROCEDURE check_invalid(p_label VARCHAR2, p_action VARCHAR2) IS
    v_state varchar2(16) := 'NO_ERROR';
  BEGIN
    dbms_scheduler.create_job(job_name => 'reg_job_bad_act',
        job_type => 'STORED_PROCEDURE',
        job_action => p_action);
    BEGIN
      dbms_scheduler.run_job('reg_job_bad_act');
    EXCEPTION
      WHEN OTHERS THEN
        v_state := SQLSTATE;
    END;
    dbms_scheduler.drop_job('reg_job_bad_act', force => TRUE);
    INSERT INTO sched_reg_t VALUES (9420, p_label || ':' || v_state);
  END;
BEGIN
  check_invalid('01_injection',    'sched_reg_proc(1, ''x''); INSERT INTO sched_reg_t VALUES (95, ''injected''); --');
  check_invalid('02_unquoted_par', 'p()');
  check_invalid('03_qual_par',     'public.p()');
  check_invalid('04_blank',        '   ');
  check_invalid('05_empty_quoted', '""');
  check_invalid('06_four_parts',   'a.b.c.d');
  check_invalid('07_leading_dot',  '.a');
  check_invalid('08_trailing_dot', 'a.');
  check_invalid('09_double_dot',   'a..b');
  check_invalid('10_unterminated', '"unterminated');
  check_invalid('11_trailing_chr', '"a"b');
  check_invalid('12_space_sep',    'a b');
  check_invalid('13_leading_dig',  '1bad_proc');
END;
/
-- Also verify truly empty string '' (non-NULL in PG mode) raises 42602
SET ivorysql.compatible_mode = pg;
SELECT sys.ora_dbms_scheduler_create_job_inline(
    'reg_job_empty_act', 'STORED_PROCEDURE', '',
    0, NULL, NULL, NULL, 'DEFAULT_JOB_CLASS', false, true, NULL);
RESET ivorysql.compatible_mode;
DECLARE
  v_state varchar2(16) := 'NO_ERROR';
BEGIN
  BEGIN
    dbms_scheduler.run_job('reg_job_empty_act');
  EXCEPTION
    WHEN OTHERS THEN
      v_state := SQLSTATE;
  END;
  dbms_scheduler.drop_job('reg_job_empty_act', force => TRUE);
  INSERT INTO sched_reg_t VALUES (9420, '14_empty_string:' || v_state);
END;
/
SELECT note AS invalid_action_sqlstate FROM sched_reg_t
  WHERE id = 9420 ORDER BY note;
SELECT count(*) AS injected_rows_after_matrix FROM sched_reg_t WHERE id = 95;

-- cleanup
RESET SESSION AUTHORIZATION;
DROP USER sched_regress_u1;
DROP USER sched_regress_u2;
DROP TABLE sched_reg_t;
DROP PROCEDURE sched_reg_proc;
-- load bearing: the PURGE_LOG tests deliberately leave an 'r' row behind, and
-- PURGE_LOG will never remove one.  Without this it would leak into whatever
-- runs next against this database.
DELETE FROM sys.scheduler_job_run_details;
DROP ROLE regress_dbms_scheduler;
RESET timezone;
