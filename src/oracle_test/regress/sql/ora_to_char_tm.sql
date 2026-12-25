--
-- ORA_TO_CHAR_TM
-- Oracle's TM/TM9/TME number format elements: the shortest possible form, with
-- no padding, no trailing fractional zeroes and no leading zero before the
-- decimal point.  TM prints fixed-point notation unless that would take more
-- than 64 characters; TME always prints scientific notation.
--

SELECT '[' || TO_CHAR(0, 'TM') || ']' AS zero,
       '[' || TO_CHAR(0.5, 'TM') || ']' AS fraction,
       '[' || TO_CHAR(-0.5, 'TM') || ']' AS fraction_neg;

SELECT '[' || TO_CHAR(1000, 'TM') || ']' AS integer,
       '[' || TO_CHAR(123.456, 'TM') || ']' AS decimals,
       '[' || TO_CHAR(1234567.89, 'TM') || ']' AS large;

-- trailing fractional zeroes are dropped
SELECT '[' || TO_CHAR(1.500, 'TM') || ']' AS trimmed;

-- TM9 is another name for TM; FM only suppresses padding
SELECT '[' || TO_CHAR(1.5, 'TM9') || ']' AS with_digit,
       '[' || TO_CHAR(1.5, 'FMTM') || ']' AS with_fm,
       '[' || TO_CHAR(1.5, 'FMTM9') || ']' AS with_fm9,
       '[' || TO_CHAR(1.5, 'tm') || ']' AS lower;

-- TME always uses scientific notation
SELECT '[' || TO_CHAR(123.45, 'TME') || ']' AS tme,
       '[' || TO_CHAR(0, 'TME') || ']' AS tme_zero,
       '[' || TO_CHAR(0.5, 'TME') || ']' AS tme_fraction,
       '[' || TO_CHAR(0.0012, 'TME') || ']' AS tme_small,
       '[' || TO_CHAR(-1.5, 'TME') || ']' AS tme_neg;

-- mixed-case spellings are accepted like Oracle
SELECT '[' || TO_CHAR(1.5, 'TmE') || ']' AS mixed_tme_upper,
       '[' || TO_CHAR(1.5, 'Tme') || ']' AS mixed_tme_lower,
       '[' || TO_CHAR(1.5, 'Tm9') || ']' AS mixed_tm9;

-- S prints the sign; TM/TME take no other element
SELECT '[' || TO_CHAR(1.5, 'STM') || ']' AS s_tm,
       '[' || TO_CHAR(1.5, 'STME') || ']' AS s_tme,
       '[' || TO_CHAR(-1.5, 'STME') || ']' AS s_tme_neg,
       '[' || TO_CHAR(0, 'STM') || ']' AS s_tm_zero;

-- TM switches to scientific notation past 64 characters, TME is already there
SELECT length(TO_CHAR(1e63, 'TM')) AS tm_1e63,
       TO_CHAR(1e64, 'TM') AS tm_1e64,
       length(TO_CHAR(1e-63, 'TM')) AS tm_1e_63,
       TO_CHAR(1e-64, 'TM') AS tm_1e_64,
       TO_CHAR(1e63, 'TME') AS tme_1e63;
-- sources already in scientific notation must still fit the 64-character budget
SELECT length(TO_CHAR('1e63'::float8, 'TM')) AS float8_tm_1e63,
       TO_CHAR('1e100'::float8, 'TM') AS float8_tm_1e100,
       TO_CHAR('1e-100'::float8, 'TM') AS float8_tm_1e_100;

-- S on a non-finite float
SELECT '[' || TO_CHAR('Infinity'::float8, 'STM') || ']' AS s_infinity,
       '[' || TO_CHAR('NaN'::float8, 'STM') || ']' AS s_nan;

-- every numeric input type goes through the same path
SELECT '[' || TO_CHAR(0.5::int4, 'TM') || ']' AS int4_trunc,
       '[' || TO_CHAR(1000::int8, 'TM') || ']' AS int8,
       '[' || TO_CHAR(0.5::numeric, 'TM') || ']' AS numeric_in,
       '[' || TO_CHAR(0.5::float4, 'TM') || ']' AS float4_in,
       '[' || TO_CHAR(0.5::float8, 'TM') || ']' AS float8_in;

SELECT '[' || TO_CHAR(0.1::float4, 'TM') || ']' AS float4_exact,
       '[' || TO_CHAR(123.45::float4, 'TME') || ']' AS float4_sci,
       '[' || TO_CHAR(0.1::float8, 'TM') || ']' AS float8_exact,
       '[' || TO_CHAR(123.45::float8, 'TME') || ']' AS float8_sci;
SELECT '[' || TO_CHAR('1.5'::binary_float, 'TM') || ']' AS binary_float_tm,
       '[' || TO_CHAR('0.1'::binary_float, 'TM') || ']' AS binary_float_exact,
       '[' || TO_CHAR('123.45'::binary_float, 'TME') || ']' AS binary_float_sci,
       '[' || TO_CHAR('0.1'::binary_double, 'TM') || ']' AS binary_double_exact;

-- repeated FM is rejected even when S separates the two
SELECT '[' || TO_CHAR(1.5, 'FMFMTM') || ']' AS fm_fm_tm;
SELECT '[' || TO_CHAR(1.5, 'FMSFMTME') || ']' AS fm_s_fm_tme;
-- other elements cannot be combined with TM/TM9/TME
SELECT '[' || TO_CHAR(1.5, '9TM') || ']' AS nine_tm;
SELECT '[' || TO_CHAR(1.5, 'TM9E') || ']' AS tm9_e;
SELECT '[' || TO_CHAR(1.5, 'TMTM') || ']' AS tm_tm;
SELECT '[' || TO_CHAR(1.5, 'TMFM') || ']' AS tm_fm;
SELECT '[' || TO_CHAR(1.5, 'TMS') || ']' AS tm_s;
SELECT '[' || TO_CHAR(0, 'BTM') || ']' AS b_tm;
SELECT '[' || TO_CHAR(1.5, 'MITM') || ']' AS mi_tm;

-- TM/TM9/TME are not valid for numeric input
SELECT TO_NUMBER('123', 'TM') AS to_number_tm;
SELECT TO_NUMBER('123', 'TME') AS to_number_tme;
SELECT TO_NUMBER('123', 'TM9') AS to_number_tm9;

-- PostgreSQL mode keeps treating the letters as literal text
SET ivorysql.compatible_mode = pg;
SELECT '[' || TO_CHAR(1.5, 'TM') || ']' AS pg_tm,
       '[' || TO_CHAR(1.5, 'TM9') || ']' AS pg_tm9,
       '[' || TO_CHAR(1.5, 'TME') || ']' AS pg_tme,
       '[' || TO_CHAR(1.5, 'STM') || ']' AS pg_stm;
SELECT '[' || TO_CHAR(0.5::int4, 'TM9') || ']' AS pg_int4_tm9,
       '[' || TO_CHAR(1000::int8, 'TME') || ']' AS pg_int8_tme,
       '[' || TO_CHAR(1.5::numeric, 'TM9') || ']' AS pg_numeric_tm9,
       '[' || TO_CHAR(0.5::float4, 'TME') || ']' AS pg_float4_tme,
       '[' || TO_CHAR(0.5::float8, 'TM9') || ']' AS pg_float8_tm9;
RESET ivorysql.compatible_mode;

-- A TM inside a double-quoted literal is literal text, not the element;
-- a quoted literal cannot be combined with the TM element itself
SELECT '[' || TO_CHAR(1234, '9999" TM"') || ']' AS quoted_literal;
SELECT '[' || TO_CHAR(1.5, '"x"TM') || ']' AS quoted_then_tm;
