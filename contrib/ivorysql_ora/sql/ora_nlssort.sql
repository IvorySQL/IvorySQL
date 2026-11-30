--
-- Oracle-compatible NLSSORT(char [, 'nlsparam']) tests
--

-- 1-arg default collation & BINARY
SELECT nlssort('abc');
SELECT nlssort('abc', 'NLS_SORT = BINARY');
SELECT nlssort('abc', 'nls_sort=binary');
SELECT nlssort('abc', '  NLS_SORT = C  ');
SELECT nlssort('abc', 'NLS_SORT = POSIX');

-- Case-insensitive binary sort (BINARY_CI)
SELECT nlssort('AbC', 'NLS_SORT=BINARY_CI') = nlssort('abc', 'NLS_SORT=BINARY_CI');
SELECT nlssort('abc', 'NLS_SORT = BINARY_CI') < nlssort('ABD', 'NLS_SORT = BINARY_CI');

-- ICU named collation
SELECT nlssort('abc', 'NLS_SORT = en-x-icu') < nlssort('bcd', 'NLS_SORT = en-x-icu');
SELECT nlssort('a', 'NLS_SORT = en-x-icu') = nlssort('a', 'NLS_SORT = EN-X-ICU');

-- ORDER BY usage with VARCHAR2 and CHAR
CREATE TEMP TABLE t_nlssort (id int, name varchar2(20));
INSERT INTO t_nlssort VALUES (1, 'charlie'), (2, 'Alpha'), (3, 'bravo');
SELECT id, name FROM t_nlssort ORDER BY nlssort(name, 'NLS_SORT = BINARY_CI');
SELECT id, name FROM t_nlssort ORDER BY nlssort(name, 'NLS_SORT = BINARY');

-- NULL and empty string handling in Oracle mode
SELECT nlssort(NULL) IS NULL;
SELECT nlssort(NULL, 'NLS_SORT = BINARY') IS NULL;
SELECT nlssort('abc', NULL) = nlssort('abc');
SELECT nlssort('abc', '   ') = nlssort('abc');
SELECT nlssort(''::text, 'NLS_SORT = BINARY');

-- Invalid nlsparam errors
SELECT nlssort('abc', 'INVALID=BINARY');
SELECT nlssort('abc', 'NLS_SORT=');
SELECT nlssort('abc', 'NLS_SORT=BINARY EXTRA');
SELECT nlssort('abc', 'NLS_SORT=NONEXISTENT_SORT_XYZ');

DROP TABLE t_nlssort;
