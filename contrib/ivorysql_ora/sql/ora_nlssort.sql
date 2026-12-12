--
-- Oracle-compatible NLSSORT(char [, 'nlsparam']) tests
--

-- 1-arg explicit C collation & BINARY/C/POSIX
SELECT nlssort('abc' COLLATE "C");
SELECT nlssort('abc', 'NLS_SORT = BINARY');
SELECT nlssort('abc', 'nls_sort=binary');
SELECT nlssort('abc', '  NLS_SORT = C  ');
SELECT nlssort('abc', 'NLS_SORT = POSIX');
SELECT nlssort('abc' COLLATE "C") = nlssort('abc', 'NLS_SORT = BINARY');

-- Case-insensitive, accent-sensitive binary sort (BINARY_CI)
SELECT nlssort('AbC', 'NLS_SORT=BINARY_CI') = nlssort('abc', 'NLS_SORT=BINARY_CI');
SELECT nlssort('abc', 'NLS_SORT = BINARY_CI') < nlssort('ABD', 'NLS_SORT = BINARY_CI');
SELECT nlssort('É', 'NLS_SORT = BINARY_CI') = nlssort('é', 'NLS_SORT = BINARY_CI');
SELECT nlssort('é', 'NLS_SORT = BINARY_CI') <> nlssort('e', 'NLS_SORT = BINARY_CI');
SELECT nlssort('Ü', 'NLS_SORT = BINARY_CI') = nlssort('ü', 'NLS_SORT = BINARY_CI');
SELECT nlssort('ü', 'NLS_SORT = BINARY_CI') <> nlssort('u', 'NLS_SORT = BINARY_CI');

-- Non-C libc linguistic collation (if installed and linguistic) must not fall back to binary
DO LANGUAGE plpgsql $$
DECLARE
    v_coll text;
    v_coll_lt boolean;
    v_nls_lt boolean;
    v_diff boolean;
    v_input_eq boolean;
    v_null_eq boolean;
    v_blank_eq boolean;
BEGIN
    SELECT collname INTO v_coll
    FROM pg_catalog.pg_collation
    WHERE collprovider = 'c'
      AND collencoding IN (pg_char_to_encoding(getdatabaseencoding()), -1)
      AND lower(collname) IN ('en_us.utf8', 'en_us.utf-8')
    ORDER BY collname
    LIMIT 1;

    IF v_coll IS NOT NULL THEN
        EXECUTE format('SELECT (%L COLLATE %I) < (%L COLLATE %I)', 'a', v_coll, 'Z', v_coll)
            INTO v_coll_lt;
        IF v_coll_lt THEN
            SELECT nlssort('a', 'NLS_SORT = ' || v_coll) < nlssort('Z', 'NLS_SORT = ' || v_coll),
                   nlssort('a', 'NLS_SORT = ' || v_coll) <> nlssort('a', 'NLS_SORT = BINARY')
              INTO v_nls_lt, v_diff;
            EXECUTE format(
                'SELECT nlssort(%L COLLATE %I) = nlssort(%L, %L), nlssort(%L COLLATE %I, NULL) = nlssort(%L, %L), '
                'nlssort(%L COLLATE %I, %L) = nlssort(%L, %L)',
                'a', v_coll, 'a', 'NLS_SORT = ' || v_coll,
                'a', v_coll, 'a', 'NLS_SORT = ' || v_coll,
                'a', v_coll, '   ', 'a', 'NLS_SORT = ' || v_coll)
              INTO v_input_eq, v_null_eq, v_blank_eq;
            IF v_nls_lt IS NOT TRUE OR v_diff IS NOT TRUE OR
               v_input_eq IS NOT TRUE OR v_null_eq IS NOT TRUE OR v_blank_eq IS NOT TRUE THEN
                RAISE EXCEPTION 'expected linguistic sort key for libc collation %', v_coll;
            END IF;
        END IF;
    END IF;
END;
$$;

-- ORDER BY usage with VARCHAR2
CREATE TEMP TABLE t_nlssort (id int, name varchar2(20));
INSERT INTO t_nlssort VALUES (1, 'charlie'), (2, 'Alpha'), (3, 'bravo'), (4, 'Zebra');
SELECT id, name FROM t_nlssort ORDER BY nlssort(name, 'NLS_SORT = BINARY_CI');
SELECT id, name FROM t_nlssort ORDER BY nlssort(name, 'NLS_SORT = BINARY');

-- NULL, empty string, and fallback equivalence handling in Oracle mode
SELECT nlssort(NULL) IS NULL;
SELECT nlssort(NULL, 'NLS_SORT = BINARY') IS NULL;
SELECT nlssort('abc', NULL) = nlssort('abc');
SELECT nlssort('abc', '   ') = nlssort('abc');
SELECT nlssort('abc' COLLATE "C", NULL) = nlssort('abc' COLLATE "C");
SELECT nlssort('abc' COLLATE "C", '   ') = nlssort('abc' COLLATE "C");
SELECT nlssort(''::text, 'NLS_SORT = BINARY');

-- Invalid nlsparam errors
SELECT nlssort('abc', 'INVALID=BINARY');
SELECT nlssort('abc', 'NLS_SORT=');
SELECT nlssort('abc', 'NLS_SORT=BINARY EXTRA');
SELECT nlssort('abc', 'NLS_SORT=NONEXISTENT_SORT_XYZ');

DROP TABLE t_nlssort;
