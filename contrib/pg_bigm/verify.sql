CREATE EXTENSION pg_bigm;
SELECT 'version=' || extversion FROM pg_catalog.pg_extension WHERE extname = 'pg_bigm';

CREATE TABLE bigm_documents (id int, body text);
INSERT INTO bigm_documents VALUES (1, '北京市'), (2, '上海市'), (3, '欢迎来到北京');
CREATE INDEX bigm_documents_idx ON bigm_documents USING gin (body gin_bigm_ops);
SET enable_seqscan = off;
EXPLAIN (COSTS OFF) SELECT id FROM bigm_documents WHERE body LIKE '%北京%';
SELECT 'match=' || id FROM bigm_documents WHERE body LIKE '%北京%' ORDER BY id;
SELECT CASE WHEN bigm_similarity('北京市', '北京市') = 1 THEN 'similarity=ok' ELSE 'similarity=bad' END;
