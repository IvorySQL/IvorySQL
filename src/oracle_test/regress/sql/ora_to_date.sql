--
-- ORA_TO_DATE
-- Test Oracle-compatible TO_DATE format models.
--
-- Oracle parses the input according to the format model and the session
-- NLS_DATE_FORMAT.  These cases pin the behaviour that scripts migrated from
-- Oracle depend on: two-digit years (YY keeps the current century, RR moves
-- across centuries), exact matching with FX, the session default format,
-- fractional seconds in TO_TIMESTAMP, and the error cases.
--

-- A full format model, and the same value written back with TO_CHAR
SELECT TO_DATE('2026-05-15', 'YYYY-MM-DD');
SELECT TO_CHAR(TO_DATE('2026-05-15', 'YYYY-MM-DD'), 'YYYY-MM-DD');

-- Time components are accepted; a DATE keeps them
SELECT TO_CHAR(TO_DATE('2026-05-15 13:04:05', 'YYYY-MM-DD HH24:MI:SS'),
               'YYYY-MM-DD HH24:MI:SS');

-- Month names and compact input
SELECT TO_DATE('15-MAY-2026', 'DD-MON-YYYY');
SELECT TO_DATE('20260515', 'YYYYMMDD');

-- YY keeps the current century: the first two digits of the returned year are
-- those of the current year.  Expected values are computed from current_date
-- so the test does not go stale when the calendar century changes.
SELECT TO_CHAR(TO_DATE('75-01-01', 'YY-MM-DD'), 'YYYY') =
       SUBSTR(TO_CHAR(CURRENT_DATE, 'YYYY'), 1, 2) || '75' AS yy_75,
       TO_CHAR(TO_DATE('00-01-01', 'YY-MM-DD'), 'YYYY') =
       SUBSTR(TO_CHAR(CURRENT_DATE, 'YYYY'), 1, 2) || '00' AS yy_00;

-- RR keeps 00-49 in the current century when the current year ends in 00-49
-- and moves it to the next century otherwise; 50-99 goes to the previous
-- century when the current year ends in 00-49 and stays otherwise.
SELECT TO_CHAR(TO_DATE('49-01-01', 'RR-MM-DD'), 'YYYY') =
       (CASE WHEN TO_NUMBER(SUBSTR(TO_CHAR(CURRENT_DATE, 'YYYY'), 3, 2)) <= 49
             THEN SUBSTR(TO_CHAR(CURRENT_DATE, 'YYYY'), 1, 2)
             ELSE TO_CHAR(TO_NUMBER(SUBSTR(TO_CHAR(CURRENT_DATE, 'YYYY'), 1, 2)) + 1)
        END) || '49' AS rr_49,
       TO_CHAR(TO_DATE('75-01-01', 'RR-MM-DD'), 'YYYY') =
       (CASE WHEN TO_NUMBER(SUBSTR(TO_CHAR(CURRENT_DATE, 'YYYY'), 3, 2)) <= 49
             THEN TO_CHAR(TO_NUMBER(SUBSTR(TO_CHAR(CURRENT_DATE, 'YYYY'), 1, 2)) - 1)
             ELSE SUBSTR(TO_CHAR(CURRENT_DATE, 'YYYY'), 1, 2)
        END) || '75' AS rr_75;

-- FX requires an exact match between the input and the format model
SELECT TO_DATE('2026-05-15', 'FXYYYY-MM-DD');
SELECT TO_DATE('2026-5-15', 'FXYYYY-MM-DD');

-- The session default format is used when no model is given
ALTER SESSION SET nls_date_format = 'DD/MM/YYYY';
SELECT TO_DATE('15/05/2026');
ALTER SESSION SET nls_date_format = 'YYYY-MM-DD';
SELECT TO_DATE('2026-05-15');

-- Oracle has no empty string, so an empty input is NULL
SELECT TO_DATE('', 'YYYY-MM-DD') IS NULL AS empty_is_null;

-- Invalid input is rejected
SELECT TO_DATE('2026-13-01', 'YYYY-MM-DD');
SELECT TO_DATE('not-a-date', 'YYYY-MM-DD');

-- TO_TIMESTAMP keeps the fractional seconds
SELECT TO_TIMESTAMP('2026-05-15 13:04:05.123456', 'YYYY-MM-DD HH24:MI:SS.FF6');
