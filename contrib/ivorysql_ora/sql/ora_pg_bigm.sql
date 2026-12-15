-- Run against an Oracle-mode UTF8 database with pg_bigm installed via PGXS.
\pset format unaligned
\pset tuples_only on
BEGIN;
SET ivorysql.compatible_mode TO oracle;
CREATE EXTENSION pg_bigm;
SHOW ivorysql.compatible_mode;

CREATE TEMP TABLE bigm_documents (id integer, title varchar2(80 char));
INSERT INTO bigm_documents VALUES
    (1, '数据库入门'),
    (2, '学习数据库'),
    (3, '数据集和据库'),
    (4, '重复数据库数据库'),
    (5, NULL),
    (6, '数据_集');

-- Row 3 contains both bigrams but does not contain the substring.
SELECT id FROM bigm_documents WHERE title LIKE '%数据库%' ORDER BY id;

CREATE INDEX bigm_title_idx ON bigm_documents USING gin (title gin_bigm_ops);
SET LOCAL enable_seqscan = off;
EXPLAIN (COSTS OFF)
  SELECT id FROM bigm_documents WHERE title LIKE '%数据库%';
SELECT id FROM bigm_documents WHERE title LIKE '%数据库%' ORDER BY id;
-- An escaped underscore must remain literal on the indexed path.
SELECT id FROM bigm_documents WHERE title LIKE '%数据#_%' ESCAPE '#' ORDER BY id;
ROLLBACK;
