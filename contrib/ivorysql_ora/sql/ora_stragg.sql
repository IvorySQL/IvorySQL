--
-- ora_stragg.sql: test Oracle-compatible STRAGG aggregate function
--

-- Basic usage
CREATE TABLE stragg_test (dept TEXT, name TEXT);
INSERT INTO stragg_test VALUES ('HR', 'Alice');
INSERT INTO stragg_test VALUES ('HR', 'Bob');
INSERT INTO stragg_test VALUES ('HR', 'Carol');
INSERT INTO stragg_test VALUES ('IT', 'Dave');
INSERT INTO stragg_test VALUES ('IT', 'Eve');

-- Simple aggregation (sort result for determinism)
SELECT sys.stragg(name ORDER BY name) FROM stragg_test WHERE dept = 'HR';

-- GROUP BY usage (sort for determinism)
SELECT dept, sys.stragg(name ORDER BY name) FROM stragg_test GROUP BY dept ORDER BY dept;

-- NULL handling: NULLs are ignored
INSERT INTO stragg_test VALUES ('HR', NULL);
SELECT sys.stragg(name ORDER BY name) FROM stragg_test WHERE dept = 'HR';

-- All-NULL input returns NULL
SELECT sys.stragg(name) IS NULL FROM stragg_test WHERE name IS NULL;

-- Empty set returns NULL
SELECT sys.stragg(name) IS NULL FROM stragg_test WHERE dept = 'NONE';

-- Single value (no comma)
SELECT sys.stragg(name) FROM stragg_test WHERE dept = 'IT' AND name = 'Dave';

-- Works in PG mode too
SET ivorysql.compatible_mode = pg;
SELECT sys.stragg(name ORDER BY name) FROM stragg_test WHERE dept = 'HR';
RESET ivorysql.compatible_mode;

DROP TABLE stragg_test;

-- STRAGG uses string_agg's serialization and combine functions. Unordered
-- partial states may arrive in any order, but no value or delimiter may be lost.
CREATE TABLE stragg_parallel AS
SELECT i, CASE WHEN i % 5 <> 0 THEN i::text END AS val
FROM generate_series(1, 4000) AS g(i);
ALTER TABLE stragg_parallel SET (parallel_workers = 2);
ANALYZE stragg_parallel;
SET min_parallel_table_scan_size = 0;
SET parallel_setup_cost = 0;
SET parallel_tuple_cost = 0;
SET max_parallel_workers_per_gather = 2;
\pset format unaligned
EXPLAIN (COSTS OFF) SELECT sys.stragg(val) FROM stragg_parallel;
WITH combined AS (SELECT sys.stragg(val) AS packed FROM stragg_parallel)
SELECT ARRAY(SELECT item::integer FROM combined,
             unnest(string_to_array(packed, ',')) AS u(item) ORDER BY item::integer)
       = ARRAY(SELECT i FROM stragg_parallel WHERE val IS NOT NULL ORDER BY i)
       AS preserved_all_values;
SELECT sys.stragg(val) FILTER (WHERE val IS NULL) IS NULL AS no_values
FROM stragg_parallel;
\pset format aligned
RESET max_parallel_workers_per_gather;
RESET parallel_tuple_cost;
RESET parallel_setup_cost;
RESET min_parallel_table_scan_size;
DROP TABLE stragg_parallel;
