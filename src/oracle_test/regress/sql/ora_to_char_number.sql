--
-- ORA_TO_CHAR_NUMBER
-- Test Oracle-compatible TO_CHAR(number, format) overflow handling (#3349)
--
-- When a value does not fit the format model, Oracle replaces the whole field
-- with '#', including the positions of the sign and of the decimal character.
-- The width of that field is the width of the format model with fill mode
-- (FM) disabled: FM only suppresses the padding.
--

-- Basic overflow: digits, sign and decimal point are all replaced
SELECT TO_CHAR(12345, '999') AS pos,
       TO_CHAR(-12345, '999') AS neg,
       TO_CHAR(12.5, '9.9') AS dec,
       TO_CHAR(1000, '99') AS small;

-- Sign elements do not widen the field
SELECT TO_CHAR(12345, 'S9999') AS s_pre,
       TO_CHAR(12345, '9999S') AS s_post,
       TO_CHAR(12345, '9999MI') AS mi,
       TO_CHAR(12345, '9999PR') AS pr,
       TO_CHAR(12345, 'B9999') AS b;

-- Fill mode still reserves the sign position when a value overflows
SELECT TO_CHAR(12345, 'FM9999') AS fm,
       TO_CHAR(12345, 'FM9999MI') AS fm_mi,
       TO_CHAR(12345, 'FM9999PR') AS fm_pr,
       TO_CHAR(12345, 'FM9,999') AS fm_group;

-- Group separators and decimal characters count towards the width
SELECT TO_CHAR(12345, '9,999') AS grp,
       TO_CHAR(12345, '9,999.99') AS grp_dec,
       TO_CHAR(12345, '999.99') AS dec;

-- Values that fit the format model are not affected
SELECT TO_CHAR(1234, '99999') AS fits,
       TO_CHAR(1234, '9,999.99') AS fits_dec;

-- The field width does not depend on the input type: int8, float4 and float8
-- use the same format model, and a value that fits is still rendered normally
SELECT TO_CHAR(12345::int8, '999') AS int8_over,
       TO_CHAR(12.5::float8, '9.9') AS float8_over,
       TO_CHAR(12345::float4, '999') AS float4_over,
       TO_CHAR(123::int8, '999') AS int8_fits,
       TO_CHAR(12.5::float8, '99.9') AS float8_fits;

-- Negative values use the same width
SELECT TO_CHAR(-12345, '9999PR') AS neg_pr,
       TO_CHAR(-12345, '9999MI') AS neg_mi,
       TO_CHAR(-12345, 'S9999') AS neg_s;

-- The width follows the format model even where the fractional precision is
-- clamped for float4 and float8 input
SELECT TO_CHAR('12345678901'::float8,
               'FM9999999999D9999900000000000000000') AS float8_long,
       TO_CHAR('12345678901'::float4,
               'FM9999999999D9999900000000000000000') AS float4_long;

-- A '#' that comes from a quoted literal is not an overflow marker.  Quoted
-- literals are a PostgreSQL extension; Oracle rejects them in number format
-- models (ORA-01481), so only the IvorySQL behaviour is pinned here.
SELECT TO_CHAR(12, 'FM99"#"') AS literal_fits,
       TO_CHAR(123, 'FM99"#"') AS literal_overflow;

-- A format model with no digit position before the decimal character still
-- overflows; the overflow marker is not lost even though the decimal
-- character overwrites the only '#' placeholder
SELECT TO_CHAR('1e20'::float8, '.99') AS no_int_position,
       TO_CHAR('1e20'::float8, '.0') AS one_decimal,
       TO_CHAR('-1e20'::float8, '.99') AS no_int_position_neg,
       TO_CHAR('1e20'::float4, '.99') AS no_int_position_f4,
       TO_CHAR('1e20'::float4, '.0') AS one_decimal_f4;

-- A format model with no digit position before the decimal character ('.99',
-- 'D99', '.') also accommodates a value whose rounded integer part is zero.
-- Oracle never puts a '0' in front of the decimal character for such a model:
--
--   SQL> SELECT TO_CHAR(0.5, '.99') FROM dual;
--
--   TO_CHAR(0
--   ---------
--    .50
SELECT TO_CHAR(0.5, '.99') AS frac,
       TO_CHAR(0.5, 'FM.99') AS fm_frac,
       TO_CHAR(0, '.99') AS zero,
       TO_CHAR(0, 'FM.99') AS fm_zero,
       TO_CHAR(0.123, '.999') AS milli,
       TO_CHAR(0.123, 'FM.999') AS fm_milli;

SELECT TO_CHAR(-0.5, '.99') AS neg,
       TO_CHAR(-0.5, 'FM.99') AS fm_neg,
       TO_CHAR(-0.123, '.999') AS neg_milli,
       TO_CHAR(-0.123, 'FM.999') AS fm_neg_milli,
       TO_CHAR(0.005, '.00') AS round_up,
       TO_CHAR(0.005, 'FM.00') AS fm_round_up;

-- 'D' is the same model spelled with the session's decimal character
SELECT TO_CHAR(0.5, 'D99') AS d_frac,
       TO_CHAR(0.5, 'FMD99') AS fm_d_frac,
       TO_CHAR(0, 'D') AS d_zero,
       TO_CHAR(0, 'FMD') AS fm_d_zero;

-- MI, PR and S take the positions they take around the integer digit positions
-- of '9.99', and a leading 'S' stays in front of the decimal character
SELECT TO_CHAR(0.5, '.99MI') AS mi,
       TO_CHAR(-0.5, '.99MI') AS neg_mi,
       TO_CHAR(0.5, '.99PR') AS pr,
       TO_CHAR(-0.5, '.99PR') AS neg_pr,
       TO_CHAR(0.5, '.99S') AS s_post,
       TO_CHAR(-0.5, '.99S') AS neg_s_post,
       TO_CHAR(0.5, 'S.99') AS s_pre,
       TO_CHAR(-0.5, 'S.99') AS neg_s_pre,
       TO_CHAR(0.5, 'FM.99PR') AS fm_pr,
       TO_CHAR(-0.5, 'FM.99PR') AS fm_neg_pr;

-- A model that consists of the decimal character alone accommodates zero and
-- values that round to zero; the sign takes the position in front of the
-- decimal character
SELECT TO_CHAR(0, '.') AS dot,
       TO_CHAR(0, 'FM.') AS fm_dot,
       TO_CHAR(0, 'S.') AS s_dot,
       TO_CHAR(0, '.PR') AS pr_dot,
       TO_CHAR(0.4, '.') AS round_down,
       TO_CHAR(0.5, '.') AS round_up,
       TO_CHAR(1, '.') AS one;

-- A value of one or more, or one that rounds up to one, still overflows
SELECT TO_CHAR(1, '.99') AS one,
       TO_CHAR(-1, '.99') AS neg_one,
       TO_CHAR(0.995, '.99') AS round_up,
       TO_CHAR(-0.995, '.99') AS neg_round_up,
       TO_CHAR(1, 'FM.99') AS fm_one,
       TO_CHAR(1, 'S.99') AS s_one,
       TO_CHAR(-1, '.99PR') AS neg_pr_one;

-- The input types follow the same rule.  Oracle has no equivalent for int8,
-- float4 and float8, so only the IvorySQL behaviour is pinned for them.
SELECT TO_CHAR(0::int4, '.99') AS int4_zero,
       TO_CHAR(0::int8, '.99') AS int8_zero,
       TO_CHAR(0::int8, '.') AS int8_dot,
       TO_CHAR(0.5::float4, '.99') AS float4_frac,
       TO_CHAR(0.5::float8, '.99') AS float8_frac,
       TO_CHAR(-0.5::float8, '.99S') AS float8_neg_s,
       TO_CHAR(0::float8, '.') AS float8_dot_zero,
       TO_CHAR(0.5::float8, '.') AS float8_dot_frac;

-- float4 and float8 input has 6 and 15 significant digits.  When the model has
-- more fractional digit positions than that, not every position gets a digit,
-- and the value keeps the overflow result instead of a number with missing
-- positions, as it does with integer digit positions ('9.999999').
SELECT TO_CHAR(0.5::float4, '.999999') AS float4_long,
       TO_CHAR(-0.5::float4, '.999999MI') AS float4_long_mi,
       TO_CHAR(0.5::float8, '.999999999999999') AS float8_long,
       TO_CHAR(0.5::float4, '.99999') AS float4_last,
       TO_CHAR(-0.5::float4, '.99999MI') AS float4_last_mi;

-- BINARY_FLOAT and BINARY_DOUBLE input is formatted like NUMBER when the model
-- has fractional digit positions
SELECT TO_CHAR(CAST(0 AS BINARY_FLOAT), '.99') AS bf_zero,
       TO_CHAR(CAST(0.5 AS BINARY_FLOAT), '.99') AS bf_frac,
       TO_CHAR(CAST(0.5 AS BINARY_DOUBLE), '.99') AS bd_frac,
       TO_CHAR(CAST(0.5 AS BINARY_DOUBLE), '.99PR') AS bd_pr,
       TO_CHAR(CAST(-0.5 AS BINARY_DOUBLE), '.99S') AS bd_neg_s,
       TO_CHAR(CAST(0 AS BINARY_DOUBLE), 'D99') AS bd_d_zero,
       TO_CHAR(CAST(0.5 AS BINARY_DOUBLE), 'D99') AS bd_d_frac;

-- ... but only zero fits a model that has no fractional digit position ('.'):
-- every other BINARY_FLOAT/BINARY_DOUBLE value overflows there
SELECT TO_CHAR(CAST(0 AS BINARY_FLOAT), '.') AS bf_zero,
       TO_CHAR(CAST(0 AS BINARY_DOUBLE), '.') AS bd_zero,
       TO_CHAR(CAST(0 AS BINARY_DOUBLE), 'S.') AS bd_s_zero,
       TO_CHAR(CAST(0.5 AS BINARY_DOUBLE), '.') AS bd_frac,
       TO_CHAR(CAST(-0.5 AS BINARY_FLOAT), '.') AS bf_neg,
       TO_CHAR(CAST(0.5 AS BINARY_DOUBLE), 'S.') AS bd_s_frac,
       TO_CHAR(CAST(1 AS BINARY_DOUBLE), '.') AS bd_one;

-- The overflow decision follows the session mode, not the mode the cluster was
-- initialised with: an Oracle cluster whose session switched to PostgreSQL mode
-- keeps the PostgreSQL output.  Without this the check could silently regress to
-- an initdb-time test.
SET ivorysql.compatible_mode = pg;
SELECT TO_CHAR(12345, '999') AS pg_session,
       TO_CHAR(12345, 'FM9999') AS pg_session_fm,
       TO_CHAR(0.5, '.99') AS pg_session_leading,
       TO_CHAR(0, '.') AS pg_session_dot;
RESET ivorysql.compatible_mode;
