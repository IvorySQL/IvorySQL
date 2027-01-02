--
-- ORA_TO_CHAR_FF_PRECISION
-- In Oracle mode the bare FF element prints as many fractional digits as the
-- timestamp precision declares.
--

-- A timestamp with an explicit precision
SELECT '[' || TO_CHAR(CAST(TIMESTAMP '2024-03-05 14:22:05.123456' AS TIMESTAMP(3)), 'FF') || ']' AS ts3;
SELECT '[' || TO_CHAR(CAST(TIMESTAMP '2024-03-05 14:22:05.123456' AS TIMESTAMP(6)), 'FF') || ']' AS ts6;

-- A timestamp with time zone behaves the same way
SELECT '[' || TO_CHAR(CAST(TIMESTAMP '2024-03-05 14:22:05.123456' AS TIMESTAMP(3) WITH TIME ZONE), 'FF') || ']' AS tstz3;
SELECT '[' || TO_CHAR(CAST(TIMESTAMP '2024-03-05 14:22:05.123456' AS TIMESTAMP(6) WITH TIME ZONE), 'FF') || ']' AS tstz6;

-- A precision of zero produces no digits, so Oracle returns NULL
SELECT TO_CHAR(CAST(TIMESTAMP '2024-03-05 14:22:05.123456' AS TIMESTAMP(0)), 'FF') IS NULL AS ff0_is_null;
SELECT '[' || TO_CHAR(CAST(TIMESTAMP '2024-03-05 14:22:05.123456' AS TIMESTAMP(0)), 'SS.FF') || ']' AS ssff;

-- The precision follows a table column as well as an expression
CREATE TABLE ff_prec (t3 timestamp(3), t6 timestamp(6), tz3 timestamp(3) with time zone, tz6 timestamp(6) with time zone);
INSERT INTO ff_prec VALUES ('2024-03-05 14:22:05.123456', '2024-03-05 14:22:05.123456',
                            '2024-03-05 14:22:05.123456', '2024-03-05 14:22:05.123456');
SELECT '[' || TO_CHAR(t3, 'FF') || ']' AS col_ts3,
       '[' || TO_CHAR(t6, 'FF') || ']' AS col_ts6,
       '[' || TO_CHAR(tz3, 'FF') || ']' AS col_tstz3,
       '[' || TO_CHAR(tz6, 'FF') || ']' AS col_tstz6
FROM ff_prec;
DROP TABLE ff_prec;

-- Explicit digit counts are not affected
SELECT '[' || TO_CHAR(CAST(TIMESTAMP '2024-03-05 14:22:05.123456' AS TIMESTAMP(3)), 'FF1') || ']' AS ff1;
SELECT '[' || TO_CHAR(CAST(TIMESTAMP '2024-03-05 14:22:05.123456' AS TIMESTAMP(3)), 'FF6') || ']' AS ff6;
SELECT '[' || TO_CHAR(CAST(TIMESTAMP '2024-03-05 14:22:05.123456' AS TIMESTAMP(3)), 'MS') || ']' AS ms;

-- PostgreSQL mode still prints six digits
SET ivorysql.compatible_mode = pg;
SELECT '[' || TO_CHAR(CAST(TIMESTAMP '2024-03-05 14:22:05.123456' AS TIMESTAMP(3)), 'FF') || ']' AS pg_ts3;
RESET ivorysql.compatible_mode;
