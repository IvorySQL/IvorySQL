--
-- Tests for ROWNUM with common table expressions (WITH clause)
--
-- A CTE that is not inlined (it uses ROWNUM, is referenced more than once,
-- is recursive, is MATERIALIZED or is a data-modifying statement) is run
-- through a CTE scan.  Its rows must be numbered by its own ROWNUM counter,
-- and reading the CTE must not change the ROWNUM of the query that reads it.
--
CREATE TABLE rownum_cte_t (id int, g int);
INSERT INTO rownum_cte_t SELECT i, mod(i, 3) FROM generate_series(1, 6) i;

-- ROWNUM projected by the CTE, filtered by the outer query
WITH c AS (SELECT id, ROWNUM r FROM rownum_cte_t)
SELECT * FROM c WHERE r BETWEEN 3 AND 4;

WITH c AS (SELECT id, ROWNUM r FROM rownum_cte_t)
SELECT ROWNUM, c.* FROM c;

WITH c AS (SELECT id, ROWNUM r FROM rownum_cte_t WHERE g = 1)
SELECT ROWNUM, c.* FROM c WHERE r >= 1;

WITH c AS (SELECT id, ROWNUM r FROM rownum_cte_t)
SELECT max(r), count(*) FROM c WHERE r >= 2;

-- top-N through a chain of CTEs
WITH c AS (SELECT id FROM rownum_cte_t ORDER BY id DESC),
     d AS (SELECT id, ROWNUM r FROM c)
SELECT * FROM d WHERE r <= 2;

-- CTE referenced twice: both references see the same numbering
WITH c AS (SELECT id, ROWNUM r FROM rownum_cte_t)
SELECT a.id, a.r, b.r FROM c a JOIN c b ON a.id = b.id ORDER BY a.id;

-- ROWNUM of the outer query over a materialized CTE
WITH c AS MATERIALIZED (SELECT id FROM rownum_cte_t)
SELECT ROWNUM, id FROM c;

WITH c AS MATERIALIZED (SELECT id, g FROM rownum_cte_t)
SELECT ROWNUM, id FROM c WHERE g = 1;

WITH c AS MATERIALIZED (SELECT id FROM rownum_cte_t ORDER BY id DESC)
SELECT count(*) FROM c WHERE ROWNUM <= 2;

WITH c AS MATERIALIZED (SELECT id FROM rownum_cte_t)
SELECT * FROM (SELECT ROWNUM rn, id FROM c) WHERE rn BETWEEN 2 AND 3;

-- CTE nested in a subquery in FROM
SELECT x.* FROM (WITH c AS (SELECT id, ROWNUM r FROM rownum_cte_t)
                 SELECT c.*, ROWNUM o FROM c) x;

-- recursive CTE
WITH RECURSIVE r(n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 5)
SELECT n, ROWNUM FROM r;

WITH RECURSIVE r(n) AS (SELECT 1 FROM dual UNION ALL SELECT n + 1 FROM r WHERE n < 5)
SELECT count(*) FROM r WHERE ROWNUM <= 3;

-- CTE rescanned for every outer row
WITH c AS MATERIALIZED (SELECT id FROM rownum_cte_t)
SELECT t.id, (SELECT count(*) FROM c WHERE c.id <= t.id AND ROWNUM <= 2) cnt
FROM rownum_cte_t t ORDER BY t.id;

-- INSERT ... SELECT numbering rows read from a CTE
CREATE TABLE rownum_cte_ins (id int, rn int);
INSERT INTO rownum_cte_ins
WITH c AS MATERIALIZED (SELECT id FROM rownum_cte_t) SELECT id, ROWNUM FROM c;
SELECT * FROM rownum_cte_ins ORDER BY id;

-- data-modifying CTE
CREATE TABLE rownum_cte_dml (id int);
WITH ins AS (INSERT INTO rownum_cte_dml SELECT id FROM rownum_cte_t RETURNING id)
SELECT ROWNUM, id FROM ins;

DROP TABLE rownum_cte_t, rownum_cte_ins, rownum_cte_dml;
