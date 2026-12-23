--
-- ORA_TO_CHAR_YEAR
-- Test the Oracle-compatible TO_CHAR(datetime, 'YEAR' / 'SYEAR') elements,
-- which spell the year in English words.  The spelling rules follow Oracle:
-- an ending of 10 through 99 is spelled as its own two-digit group behind
-- the leading digits (1999 -> "NINETEEN NINETY-NINE"), any other ending
-- spells the whole year as a plain number (1900 -> "ONE THOUSAND NINE
-- HUNDRED").  YEAR spells a B.C. year without a sign; SYEAR takes the same
-- sign slot as SYYYY, a blank for a positive year and '-' for a negative
-- one.  The letter case of the output follows the pattern: all upper case,
-- all lower case, or one capitalized word per capital letter in the
-- pattern.  PostgreSQL mode does not recognize the elements and keeps the
-- pre-existing output.
--

-- Ending 10..99: leading digits plus the two-digit group
SELECT TO_CHAR(DATE '1999-05-10', 'YEAR') AS y1999,
       TO_CHAR(DATE '2024-05-10', 'YEAR') AS y2024,
       TO_CHAR(DATE '2050-05-10', 'YEAR') AS y2050,
       TO_CHAR(DATE '2010-05-10', 'YEAR') AS y2010,
       TO_CHAR(DATE '1010-05-10', 'YEAR') AS y1010,
       TO_CHAR(DATE '1110-05-10', 'YEAR') AS y1110,
       TO_CHAR(DATE '9999-05-10', 'YEAR') AS y9999;

-- Ending 00..09: the whole year spelled as a plain number
SELECT TO_CHAR(DATE '2000-05-10', 'YEAR') AS y2000,
       TO_CHAR(DATE '1900-05-10', 'YEAR') AS y1900,
       TO_CHAR(DATE '1901-05-10', 'YEAR') AS y1901,
       TO_CHAR(DATE '2009-05-10', 'YEAR') AS y2009;

-- Three-digit years and small years
SELECT TO_CHAR(DATE '0999-05-10', 'YEAR') AS y0999,
       TO_CHAR(DATE '1099-05-10', 'YEAR') AS y1099,
       TO_CHAR(DATE '1050-05-10', 'YEAR') AS y1050,
       TO_CHAR(DATE '1000-05-10', 'YEAR') AS y1000,
       TO_CHAR(DATE '1009-05-10', 'YEAR') AS y1009,
       TO_CHAR(DATE '0050-05-10', 'YEAR') AS y0050,
       TO_CHAR(DATE '0015-05-10', 'YEAR') AS y0015,
       TO_CHAR(DATE '0011-05-10', 'YEAR') AS y0011,
       TO_CHAR(DATE '0100-05-10', 'YEAR') AS y0100,
       TO_CHAR(DATE '0101-05-10', 'YEAR') AS y0101;

-- A B.C. year is spelled without a sign
SELECT TO_CHAR(DATE '-0099-05-10', 'YEAR') AS bc99,
       TO_CHAR(DATE '-0030-05-10', 'YEAR') AS bc30,
       TO_CHAR(DATE '-1900-05-10', 'YEAR') AS bc1900,
       TO_CHAR(DATE '-0050-05-10', 'YEAR') AS bc50;

-- SYEAR takes the same sign slot as SYYYY
SELECT TO_CHAR(DATE '1999-05-10', 'SYEAR') AS y1999,
       TO_CHAR(DATE '2050-05-10', 'SYEAR') AS y2050,
       TO_CHAR(DATE '0005-05-10', 'SYEAR') AS y0005,
       TO_CHAR(DATE '0030-05-10', 'SYEAR') AS y0030,
       TO_CHAR(DATE '9999-05-10', 'SYEAR') AS y9999,
       TO_CHAR(DATE '-0099-05-10', 'SYEAR') AS bc99,
       TO_CHAR(DATE '-0030-05-10', 'SYEAR') AS bc30,
       TO_CHAR(DATE '-1900-05-10', 'SYEAR') AS bc1900;

-- Letter case of the output follows the pattern
SELECT TO_CHAR(DATE '1999-05-10', 'year') AS lower,
       TO_CHAR(DATE '1999-05-10', 'Year') AS capital,
       TO_CHAR(DATE '1999-05-10', 'YEAR') AS upper,
       TO_CHAR(DATE '1900-05-10', 'Year') AS capital_plain,
       TO_CHAR(DATE '9999-05-10', 'syear') AS s_lower,
       TO_CHAR(DATE '9999-05-10', 'Syear') AS s_capital;

-- FM does not change the element, and the sign slot of SYEAR survives it
SELECT TO_CHAR(DATE '1999-05-10', 'FMYEAR') AS fm_year,
       TO_CHAR(DATE '2050-05-10', 'FMSYEAR') AS fm_syear_pos,
       TO_CHAR(DATE '-0099-05-10', 'FMSYEAR') AS fm_syear_neg,
       TO_CHAR(DATE '-0099-05-10', 'FMYEAR') AS fm_year_neg;

-- TH and SP suffixes are rejected, as in Oracle
SELECT TO_CHAR(DATE '1999-05-10', 'YEARTH') AS year_th;
SELECT TO_CHAR(DATE '1999-05-10', 'Yearth') AS year_th;
SELECT TO_CHAR(DATE '1999-05-10', 'YEARSP') AS year_sp;
SELECT TO_CHAR(DATE '1999-05-10', 'TMYEAR') AS tm_year;

-- The element works next to other elements and quoted literals
SELECT TO_CHAR(DATE '1999-05-10', 'YEAR-MON') AS year_mon,
       TO_CHAR(DATE '1999-05-10', 'year,yyyy') AS year_yyyy,
       TO_CHAR(DATE '1999-05-10', '"FY"YEAR') AS quoted;

-- The digit year elements keep their old output
SELECT TO_CHAR(DATE '1999-05-10', 'YYYY') AS yyyy,
       TO_CHAR(DATE '1999-05-10', 'YYY') AS yyy,
       TO_CHAR(DATE '1999-05-10', 'YY') AS yy,
       TO_CHAR(DATE '1999-05-10', 'Y') AS y,
       TO_CHAR(DATE '1999-05-10', 'Y,YYY') AS y_comma,
       TO_CHAR(DATE '1999-05-10', 'SYYYY') AS syyyy;

-- to_date rejects the elements, as in Oracle
SELECT to_date('10-MAY-1999', 'YEAR') AS to_date_year;

-- PostgreSQL mode keeps the pre-existing output: 'YEAR' is a 'Y' element
-- followed by literal text, and 'SYEAR' is not recognized at all
SET ivorysql.compatible_mode = pg;
SELECT TO_CHAR(TIMESTAMP '1999-05-10 01:02:03', 'YEAR') AS pg_year,
       TO_CHAR(TIMESTAMP '1999-05-10 01:02:03', 'year') AS pg_lower,
       TO_CHAR(TIMESTAMP '1999-05-10 01:02:03', 'Year') AS pg_capital,
       TO_CHAR(TIMESTAMP '1999-05-10 01:02:03', 'YEARTH') AS pg_yearth,
       TO_CHAR(TIMESTAMP '1999-05-10 01:02:03', 'SYEAR') AS pg_syear;
RESET ivorysql.compatible_mode;

-- After the mode is back, the picture is parsed again
SELECT TO_CHAR(DATE '1999-05-10', 'YEAR') AS back_to_oracle,
       TO_CHAR(DATE '-0099-05-10', 'SYEAR') AS back_to_oracle_s;
