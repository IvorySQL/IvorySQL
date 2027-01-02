--
-- ORA_NUMERIC_PRECEDENCE
-- Oracle result types for numeric expressions follow the numeric precedence
-- BINARY_DOUBLE > BINARY_FLOAT > NUMBER.  CASE, DECODE and set operations
-- must use that precedence instead of preferring the first typed argument.
--

-- CASE: a binary floating-point arm decides the result type
SELECT pg_typeof(CASE WHEN true THEN 1.5::binary_float ELSE 1::number END) AS case_bf_else_num,
       pg_typeof(CASE WHEN true THEN 1.5::binary_double ELSE 1::number END) AS case_bd_else_num,
       pg_typeof(CASE WHEN false THEN 1::number ELSE 1.5::binary_float END) AS case_bf_then_num,
       pg_typeof(CASE WHEN false THEN 1::number ELSE 1.5::binary_double END) AS case_bd_then_num;

-- the selected NUMBER value is converted to the resulting binary type
SELECT CASE WHEN false THEN 0::binary_double ELSE 9007199254740993::number END AS case_value;

-- DECODE result type follows the same precedence
SELECT pg_typeof(DECODE(1, 1, 1.5::binary_float, 2.5::binary_float)) AS decode_bf,
       pg_typeof(DECODE(1, 0, 1::number, 1.5::binary_double)) AS decode_bd,
       pg_typeof(DECODE(1, 0, 1.5::binary_float, 1.5::binary_double)) AS decode_bf_bd;

SELECT DECODE(1, 1, 9007199254740993::number, 0::binary_double) AS decode_value;

-- set operations follow the same precedence
SELECT pg_typeof(x) AS union_type
FROM (SELECT 16777217::number AS x UNION ALL SELECT 16777216::binary_float) t
LIMIT 1;

SELECT count(*) AS union_count
FROM (SELECT 9007199254740993::number AS x
      UNION SELECT 9007199254740992::binary_double) t;

-- PostgreSQL numeric types without an Oracle type keep their usual type
SELECT pg_typeof(CASE WHEN true THEN 1::int4 ELSE 2::int8 END) AS pg_int_case,
       pg_typeof(CASE WHEN true THEN 1.0::numeric ELSE 2::float4 END) AS pg_numeric_case;

-- PostgreSQL mode is unchanged
SET ivorysql.compatible_mode = pg;
SELECT pg_typeof(CASE WHEN true THEN 1.5::sys.binary_float ELSE 1::sys.number END) AS pg_case_type;
SELECT pg_typeof(CASE WHEN true THEN 1.5::sys.binary_double ELSE 1::sys.number END) AS pg_case_bd_type;
SELECT pg_typeof(x) AS pg_union_type
FROM (SELECT 1::sys.number AS x UNION ALL SELECT 2::sys.binary_float) t
LIMIT 1;
RESET ivorysql.compatible_mode;
