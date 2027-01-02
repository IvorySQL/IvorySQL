--
-- ORA_TO_CHAR_BINARY_ROUNDING
-- Oracle rounds BINARY_FLOAT and BINARY_DOUBLE half away from zero when
-- formatting them with TO_CHAR.
--

-- Fixed-point formats round ties away from zero
SELECT '[' || TO_CHAR(0.5::binary_float, '9999') || ']' AS bf_half;
SELECT '[' || TO_CHAR(2.5::binary_float, '9999') || ']' AS bf_tie;
SELECT '[' || TO_CHAR(-2.5::binary_float, '9999') || ']' AS bf_tie_neg;
SELECT '[' || TO_CHAR(0.5::binary_double, '9999') || ']' AS bd_half;
SELECT '[' || TO_CHAR(2.5::binary_double, '9999') || ']' AS bd_tie;
SELECT '[' || TO_CHAR(-2.5::binary_double, '9999') || ']' AS bd_tie_neg;
SELECT '[' || TO_CHAR(0.125::binary_double, '9.99') || ']' AS bd_tie_frac;
SELECT '[' || TO_CHAR(2.675::binary_double, '9.99') || ']' AS bd_noise;

-- EEEE rounds to the requested number of significant digits
SELECT '[' || TO_CHAR(1.25::binary_double, '9.9EEEE') || ']' AS bd_eeee;
SELECT '[' || TO_CHAR(2.5::binary_double, '9EEEE') || ']' AS bd_eeee_tie;
SELECT '[' || TO_CHAR(1.25::binary_float, '9.9EEEE') || ']' AS bf_eeee;

-- RN keeps its own half-even rounding, like Oracle
SELECT '[' || TO_CHAR(2.5::binary_double, 'RN') || ']' AS rn_two_half;
SELECT '[' || TO_CHAR(0.5::binary_double, 'RN') || ']' AS rn_half;

-- PostgreSQL mode keeps the printf rounding
SET ivorysql.compatible_mode = pg;
SELECT '[' || TO_CHAR(0.5::float8, '9999') || ']' AS pg_half;
SELECT '[' || TO_CHAR(2.5::float8, '9999') || ']' AS pg_two_half;
SELECT '[' || TO_CHAR(0.125::float8, '9.99') || ']' AS pg_frac;
RESET ivorysql.compatible_mode;
