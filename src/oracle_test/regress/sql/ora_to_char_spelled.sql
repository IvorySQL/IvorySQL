--
-- ORA_TO_CHAR_SPELLED
-- Oracle's SP, SPTH and THSP datetime suffixes spell a number out in
-- English: DDSP gives FOUR and DDSPTH gives FOURTH.  Capitalization follows
-- the format element, and spelled-out numbers are not padded.
--
SELECT TO_CHAR(DATE '2024-02-04', 'DDSP') AS ddsp,
       TO_CHAR(DATE '2024-02-04', 'DDSPTH') AS ddspth,
       TO_CHAR(DATE '2024-02-04', 'DDTHSP') AS ddthsp;

-- lower-case elements give lower-case words
SELECT TO_CHAR(DATE '2024-02-04', 'ddsp') AS ddsp_lower,
       TO_CHAR(DATE '2024-02-04', 'ddspth') AS ddspth_lower,
       TO_CHAR(DATE '2024-02-04', 'ddthsp') AS ddthsp_lower;

-- a one-letter element takes its case from the suffix
SELECT TO_CHAR(DATE '2024-02-04', 'DSP') AS dsp,
       TO_CHAR(DATE '2024-02-04', 'Dsp') AS dsp_initcap,
       TO_CHAR(DATE '2024-02-04', 'dsp') AS dsp_lower;

-- other numeric elements
SELECT TO_CHAR(DATE '2024-02-04', 'MMSP') AS mmsp,
       TO_CHAR(DATE '2024-12-31', 'DDDSP') AS dddsp,
       TO_CHAR(DATE '2024-12-31', 'YYYYSP') AS yyyysp,
       TO_CHAR(DATE '2024-12-31', 'QSPTH') AS qspth;

SELECT TO_CHAR(TIMESTAMP '2024-02-04 13:21:12', 'HH24SP') AS hh24sp,
       TO_CHAR(TIMESTAMP '2024-02-04 13:21:12', 'MISPTH') AS mispth,
       TO_CHAR(TIMESTAMP '2024-02-04 13:21:12', 'SSSPTH') AS ssspth,
       TO_CHAR(TIMESTAMP '2024-02-04 13:20:12', 'MISPTH') AS mispth_20;

-- ordinals of regular and irregular words
SELECT d, TO_CHAR(DATE '2024-01-01' + (d - 1), 'DDSPTH') AS spelled
FROM (VALUES (1), (2), (3), (5), (8), (9), (11), (12), (13), (20), (22),
             (30), (31)) AS v(d)
ORDER BY d;

-- spelled-out numbers are not padded, with or without FM, and literals
-- and other elements are kept
SELECT TO_CHAR(DATE '2024-02-04', 'DDSP-MON-YYYY') AS mixed,
       TO_CHAR(DATE '2024-02-04', 'FMDDSPTH "of" MON') AS fm_mixed,
       LENGTH(TO_CHAR(DATE '2024-02-04', 'DDSP')) AS ddsp_len;

-- a long result fits even for a short format
SELECT TO_CHAR(DATE '2024-02-04', 'JSP') AS jsp,
       TO_CHAR(DATE '2024-02-04', 'JSPTH') AS jspth;

-- TH alone keeps its numeric form
SELECT TO_CHAR(DATE '2024-02-04', 'DDTH') AS ddth,
       TO_CHAR(DATE '2024-02-04', 'ddth') AS ddth_lower;

-- spelled out, FF7 and FF9 name the fraction in nanoseconds, as Oracle does
SELECT TO_CHAR(TIMESTAMP '2024-02-04 13:21:12.000001', 'FF7SP') AS ff7sp,
       TO_CHAR(TIMESTAMP '2024-02-04 13:21:12.000001', 'FF7SPTH') AS ff7spth,
       TO_CHAR(TIMESTAMP '2024-02-04 13:21:12.000001', 'FF9SPTH') AS ff9spth;
-- a negative fraction cannot be spelled out and keeps its numeric form,
-- ordinal included, as with TH alone
SELECT pg_catalog.to_char('-0.000001 seconds'::pg_catalog.interval, 'FF7SPTH') =
         pg_catalog.to_char('-0.000001 seconds'::pg_catalog.interval, 'FF7TH') AS ff7_neg,
       pg_catalog.to_char('-0.000001 seconds'::pg_catalog.interval, 'FF8SPTH') =
         pg_catalog.to_char('-0.000001 seconds'::pg_catalog.interval, 'FF8TH') AS ff8_neg,
       pg_catalog.to_char('-0.000001 seconds'::pg_catalog.interval, 'FF9SPTH') =
         pg_catalog.to_char('-0.000001 seconds'::pg_catalog.interval, 'FF9TH') AS ff9_neg,
       pg_catalog.to_char('-0.000001 seconds'::pg_catalog.interval, 'FF7SPTH') AS ff7spth_neg;

-- the case comes from the first two letters of the element as written
SELECT TO_CHAR(DATE '2024-02-04', 'Y,YYYSP') AS y_yyysp,
       TO_CHAR(DATE '2024-02-04', 'Y,YYYsp') AS y_yyysp_lower_suffix,
       TO_CHAR(DATE '2024-02-04', 'y,yyysp') AS y_yyysp_lower,
       TO_CHAR(DATE '2024-02-04', 'DDsp') AS ddsp_lower_suffix,
       TO_CHAR(DATE '2024-02-04', 'Ddspth') AS ddspth_initcap;

-- TO_DATE accepts the suffixes, as Oracle does
SELECT TO_DATE('2024-02-04', 'YYYY-MM-DDSPTH');
SELECT TO_DATE('2024-02-04', 'YYYY-MM-DDSP');
SELECT TO_DATE('2024-02-04', 'YYYY-MM-DDTH');

-- an SPTH or THSP suffix skips ordinal text only when it is present, so the
-- separator and the next field are kept
SELECT TO_DATE('04-12-2024', 'DDSPTH-MM-YYYY') AS spth_no_ordinal,
       TO_DATE('04TH-12-2024', 'DDSPTH-MM-YYYY') AS spth_ordinal,
       TO_DATE('04th-12-2024', 'DDspth-MM-YYYY') AS spth_lower;
SELECT TO_DATE('04-12-2024', 'DDTHSP-MM-YYYY') AS thsp_no_ordinal,
       TO_DATE('04.12.2024', 'DDSPTH.MM.YYYY') AS spth_dot,
       TO_DATE('04 12 2024', 'DDSPTH MM YYYY') AS spth_space,
       TO_DATE('2024-12-04', 'YYYYSPTH-MM-DD') AS yyyyspth;
SELECT TO_TIMESTAMP('04-12-2024 10', 'DDSPTH-MM-YYYY HH24') AS ts_spth;

-- PostgreSQL mode keeps its own behavior, and a format parsed in one mode
-- is not reused in the other
SET ivorysql.compatible_mode = pg;
SELECT pg_catalog.to_char(TIMESTAMP '2024-02-04', 'DDSP') AS pg_ddsp,
       pg_catalog.to_char(TIMESTAMP '2024-02-04', 'DDsp') AS pg_ddsp_lower;
RESET ivorysql.compatible_mode;
SELECT TO_CHAR(DATE '2024-02-04', 'DDSP') AS ddsp,
       TO_CHAR(DATE '2024-02-04', 'DDsp') AS ddsp_lower;
SET ivorysql.compatible_mode = pg;
SELECT pg_catalog.to_char(TIMESTAMP '2024-02-04', 'DDsp') AS pg_ddsp_lower_again;
RESET ivorysql.compatible_mode;
