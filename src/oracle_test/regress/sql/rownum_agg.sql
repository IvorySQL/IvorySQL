--
-- Tests for aggregates over ROWNUM when the input cannot project
--
-- An aggregate with ROWNUM in its arguments needs ROWNUM as an input column.
-- Append (partitioned table, UNION ALL) and MergeAppend only pass their
-- children's tuples through, so ROWNUM must be computed above them.
--
CREATE TABLE rownum_agg_t (id int, v int);
INSERT INTO rownum_agg_t SELECT i, i * 2 FROM generate_series(1, 8) i;

CREATE TABLE rownum_agg_p (id int, v int) PARTITION BY RANGE (id);
CREATE TABLE rownum_agg_p1 PARTITION OF rownum_agg_p FOR VALUES FROM (1) TO (5);
CREATE TABLE rownum_agg_p2 PARTITION OF rownum_agg_p FOR VALUES FROM (5) TO (100);
INSERT INTO rownum_agg_p SELECT * FROM rownum_agg_t;

-- partitioned table
SELECT max(ROWNUM) FROM rownum_agg_p;
SELECT max(ROWNUM), min(ROWNUM), count(*) FROM rownum_agg_p WHERE v > 4;
SELECT sum(ROWNUM) FROM rownum_agg_p WHERE id BETWEEN 3 AND 6;
SELECT id, max(ROWNUM) FROM rownum_agg_p GROUP BY id ORDER BY id;
EXPLAIN (COSTS OFF) SELECT max(ROWNUM) FROM rownum_agg_p;
EXPLAIN (COSTS OFF) SELECT id, max(ROWNUM) FROM rownum_agg_p GROUP BY id;

-- only one partition left after pruning: no Append, nothing changes
SELECT max(ROWNUM) FROM rownum_agg_p WHERE id = 2;

-- UNION ALL
SELECT count(*), max(ROWNUM)
FROM (SELECT id FROM rownum_agg_t UNION ALL SELECT id FROM rownum_agg_t) s;
SELECT avg(ROWNUM) FROM (SELECT * FROM rownum_agg_p1 UNION ALL SELECT * FROM rownum_agg_p2) s;

DROP TABLE rownum_agg_p, rownum_agg_t;
