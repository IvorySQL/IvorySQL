--
-- ORA_TO_CHAR_EEEE_DECORATIONS
-- Oracle allows B, FM and S together with the EEEE format element.
--

-- FM removes the padding and the blank sign of a positive value
SELECT '[' || TO_CHAR(1234.5678, 'FM999999.9999EEEE') || ']' AS fm;
SELECT '[' || TO_CHAR(-1234.5678, 'FM999999.9999EEEE') || ']' AS fm_neg;

-- FM also trims trailing zeroes down to the last mandatory digit
SELECT '[' || TO_CHAR(1.5, 'FM9.99EEEE') || ']' AS fm_trim;
SELECT '[' || TO_CHAR(1.5, 'FM9.9900EEEE') || ']' AS fm_keep;
SELECT '[' || TO_CHAR(0, 'FM9.99EEEE') || ']' AS fm_zero;

-- S prints an explicit sign; FM keeps it
SELECT '[' || TO_CHAR(1234.5678, 'S999999.99EEEE') || ']' AS sign;
SELECT '[' || TO_CHAR(-1234.5678, 'S999999.99EEEE') || ']' AS sign_neg;
SELECT '[' || TO_CHAR(1234.5678, 'FMS999999.9999EEEE') || ']' AS fm_sign;
SELECT '[' || TO_CHAR(0, 'FMS9.99EEEE') || ']' AS fm_sign_zero;

-- B prints blanks for a zero value and keeps the two sign positions
SELECT '[' || TO_CHAR(0, 'B999999.9999EEEE') || ']' AS blank_zero;
SELECT '[' || TO_CHAR(1234.5678, 'B999999.9999EEEE') || ']' AS blank_pos;

-- Other decorations remain invalid
SELECT TO_CHAR(1234.5678, 'PL999999.99EEEE');
SELECT TO_CHAR(1234.5678, 'MI999999.99EEEE');
SELECT TO_CHAR(1234.5678, 'PR999999.99EEEE');
SELECT TO_CHAR(1234.5678, 'SG999999.99EEEE');

-- FM and B remain rejected in PostgreSQL mode
SET ivorysql.compatible_mode = pg;
SELECT TO_CHAR(1234.5678, 'FM999999.99EEEE');
SELECT TO_CHAR(1234.5678, 'B999999.99EEEE');
RESET ivorysql.compatible_mode;
