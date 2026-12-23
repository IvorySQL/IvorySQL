SET ivorysql.compatible_mode = oracle;

-- Issue #2385: basic Oracle BIN_TO_NUM cases
SELECT bin_to_num(1, 0, 1, 0) AS ten FROM dual;
SELECT bin_to_num() AS empty_zero,
       bin_to_num(0) AS zero_bit,
       bin_to_num(1) AS one_bit,
       bin_to_num(1, 1, 1, 1, 1, 1, 1, 1) AS byte_max
FROM dual;

-- Fractional values truncate toward zero as in Oracle
SELECT bin_to_num(1.9, 0.4, -0.5, 1.0) AS truncated FROM dual;

-- Arbitrary precision beyond 64 bits
SELECT bin_to_num(1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                  0) AS two_pow_64
FROM dual;

-- NULL propagation and explicit VARIADIC edge cases
SELECT bin_to_num(1, NULL, 0) IS NULL AS has_null,
       bin_to_num(NULL) IS NULL AS single_null
FROM dual;
SELECT bin_to_num(VARIADIC ARRAY[]::number[]) AS empty_arr,
       bin_to_num(VARIADIC NULL::number[]) IS NULL AS null_arr
FROM dual;

-- Out-of-range arguments must error
SELECT bin_to_num(2) FROM dual;
SELECT bin_to_num(1, -1, 0) FROM dual;
SELECT bin_to_num(2, NULL) FROM dual;
SELECT bin_to_num(NULL, 2) FROM dual;
