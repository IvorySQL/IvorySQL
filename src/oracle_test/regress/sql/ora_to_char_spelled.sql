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
