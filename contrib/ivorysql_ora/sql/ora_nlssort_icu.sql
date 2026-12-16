--
-- Oracle-compatible NLSSORT ICU collation tests
-- (only run when built with ICU support)
--

-- ICU named collation ordering & case-insensitive sort name lookup
SELECT nlssort('abc', 'NLS_SORT = en-x-icu') < nlssort('bcd', 'NLS_SORT = en-x-icu');
SELECT nlssort('a', 'NLS_SORT = en-x-icu') < nlssort('Z', 'NLS_SORT = en-x-icu');
SELECT nlssort('a', 'NLS_SORT = en-x-icu') = nlssort('a', 'NLS_SORT = EN-X-ICU');

-- Independent checks for input expression's explicit COLLATE clause
SELECT nlssort('abc' COLLATE "en-x-icu") = nlssort('abc', 'NLS_SORT = en-x-icu');
SELECT nlssort('abc' COLLATE "en-x-icu") <> nlssort('abc', 'NLS_SORT = BINARY');
SELECT nlssort('a' COLLATE "en-x-icu") < nlssort('Z' COLLATE "en-x-icu");
SELECT nlssort('abc' COLLATE "en-x-icu", NULL) = nlssort('abc', 'NLS_SORT = en-x-icu');
SELECT nlssort('abc' COLLATE "en-x-icu", '   ') = nlssort('abc', 'NLS_SORT = en-x-icu');

-- Explicit COLLATE on argument 1 (nlsparam) must not override argument 0's collation
CREATE TEMP TABLE t_nlssort_icu (s_c text COLLATE "C", s_icu varchar2(20) COLLATE "en-x-icu");
INSERT INTO t_nlssort_icu VALUES ('abc', 'abc');
SELECT nlssort(s_c, NULL::text COLLATE "en-x-icu") = nlssort('abc' COLLATE "C") FROM t_nlssort_icu;
SELECT nlssort(s_c, '   '::text COLLATE "en-x-icu") = nlssort('abc' COLLATE "C") FROM t_nlssort_icu;
SELECT nlssort(s_icu, NULL::text COLLATE "C") = nlssort('abc', 'NLS_SORT = en-x-icu') FROM t_nlssort_icu;
SELECT nlssort(s_icu, '   '::text COLLATE "C") = nlssort('abc', 'NLS_SORT = en-x-icu') FROM t_nlssort_icu;
DROP TABLE t_nlssort_icu;
