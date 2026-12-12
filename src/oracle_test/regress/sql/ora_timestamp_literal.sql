--
-- ORA_TIMESTAMP_LITERAL
-- A TIMESTAMP literal without a time part is accepted in Oracle mode and starts
-- at midnight; the forms that already worked must keep working.
--

SELECT TIMESTAMP '2024-09-18' AS date_only;
SELECT TIMESTAMP '2024-02-29' AS leap_day;
SELECT TIMESTAMP '0001-01-01' AS first_year;

-- forms that already worked
SELECT TIMESTAMP '2024-09-18 00:00:00' AS with_time;
SELECT TIMESTAMP '2024-09-18 13:45:56' AS with_clock;
SELECT '2024-09-18'::timestamp AS cast_form;
SELECT DATE '2024-09-18' AS date_literal;

-- still rejected
SELECT TIMESTAMP '2024-13-01';
SELECT TIMESTAMP 'not a date';
