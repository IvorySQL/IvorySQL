--
-- Oracle-mode || must keep its NULL-as-empty semantics no matter which
-- compatible_mode later evaluates the stored expression.
--
SET ivorysql.compatible_mode = oracle;

SELECT NULL || 'b' AS o1, 'a' || NULL AS o2, (NULL || NULL) IS NULL AS o3;

CREATE TABLE concat_mode (id int, a varchar2(10), b varchar2(10),
	g varchar2(30) GENERATED ALWAYS AS (a || b) STORED);
CREATE UNIQUE INDEX concat_mode_ab ON concat_mode ((a || b));
CREATE VIEW concat_mode_v AS SELECT id, a || b AS ab FROM concat_mode;
INSERT INTO concat_mode (id, a, b) VALUES (1, NULL, 'k');

-- the definition still reads back as ||
SELECT pg_get_viewdef('concat_mode_v'::regclass);
SELECT pg_get_indexdef('concat_mode_ab'::regclass);
CREATE VIEW concat_mode_v2 AS SELECT a || (b || 'x') || a AS c,
	CAST(a || b AS varchar2(3)) AS c3, upper(a || b) AS u FROM concat_mode;
SELECT pg_get_viewdef('concat_mode_v2'::regclass, true);

-- rows written from a PostgreSQL-mode session
SET ivorysql.compatible_mode = pg;
SELECT NULL || 'b' AS p1, ('a' || NULL) IS NULL AS p2;
INSERT INTO concat_mode (id, a, b) VALUES (2, NULL, 'k');   -- duplicate key
INSERT INTO concat_mode (id, a, b) VALUES (3, 'm', NULL);
SELECT id, g, g IS NULL AS g_is_null FROM concat_mode ORDER BY id;
SELECT id, ab FROM concat_mode_v ORDER BY id;

SET ivorysql.compatible_mode = oracle;
SELECT id, g FROM concat_mode ORDER BY id;
-- index scan and sequential scan must agree
SET enable_seqscan = off; SET enable_bitmapscan = off;
SELECT id FROM concat_mode WHERE a || b = 'm';
RESET enable_seqscan; RESET enable_bitmapscan;
SET enable_indexscan = off; SET enable_bitmapscan = off;
SELECT id FROM concat_mode WHERE a || b = 'm';
RESET enable_indexscan; RESET enable_bitmapscan;
REINDEX INDEX concat_mode_ab;

-- an index built in PostgreSQL mode keeps PostgreSQL semantics in Oracle mode
SET ivorysql.compatible_mode = pg;
CREATE TABLE concat_pg (id int, a text, b text);
CREATE INDEX concat_pg_ab ON concat_pg ((a || b));
SET ivorysql.compatible_mode = oracle;
INSERT INTO concat_pg VALUES (1, NULL, 'k');
SET ivorysql.compatible_mode = pg;
SET enable_seqscan = off; SET enable_bitmapscan = off;
SELECT id FROM concat_pg WHERE a || b IS NULL;
RESET enable_seqscan; RESET enable_bitmapscan;
SET enable_indexscan = off; SET enable_bitmapscan = off;
SELECT id FROM concat_pg WHERE a || b IS NULL;
RESET enable_indexscan; RESET enable_bitmapscan;

SET ivorysql.compatible_mode = oracle;
DROP VIEW concat_mode_v;
DROP VIEW concat_mode_v2;
DROP TABLE concat_mode;
DROP TABLE concat_pg;
