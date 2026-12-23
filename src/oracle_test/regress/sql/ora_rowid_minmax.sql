SET ivorysql.default_with_rowids = on;
CREATE TABLE rowid_dup (id int, v int);
INSERT INTO rowid_dup SELECT g % 3, g FROM generate_series(1, 9) g;
-- comparison with a scalar subquery returning MIN/MAX(ROWID)
SELECT count(*) FROM rowid_dup WHERE rowid > (SELECT min(rowid) FROM rowid_dup);
SELECT count(*) FROM rowid_dup WHERE rowid = (SELECT min(rowid) FROM rowid_dup);
SELECT count(*) FROM rowid_dup WHERE rowid <> (SELECT max(rowid) FROM rowid_dup);
SELECT count(*) FROM rowid_dup WHERE (SELECT min(rowid) FROM rowid_dup) < rowid;
SELECT count(*) FROM rowid_dup a
 WHERE a.rowid > (SELECT min(b.rowid) FROM rowid_dup b WHERE b.id = a.id);
-- column of a CTE holding MIN(ROWID)
WITH m AS (SELECT min(rowid) mr FROM rowid_dup)
SELECT count(*) FROM rowid_dup, m WHERE rowid_dup.rowid > m.mr;
-- ROWID compared with ROWID, unknown literals and other types as before
SELECT count(*) FROM rowid_dup WHERE rowid = (SELECT rowid FROM rowid_dup WHERE v = 1);
SELECT count(*) FROM rowid_dup WHERE rowid = '(1,1)';
SELECT count(*) FROM rowid_dup WHERE rowid = 5;
-- the usual Oracle way to remove duplicate rows
BEGIN;
DELETE FROM rowid_dup a
 WHERE a.rowid > (SELECT min(b.rowid) FROM rowid_dup b WHERE b.id = a.id);
SELECT id, v FROM rowid_dup ORDER BY id;
ROLLBACK;
BEGIN;
UPDATE rowid_dup SET v = -v WHERE rowid = (SELECT max(rowid) FROM rowid_dup);
SELECT id, v FROM rowid_dup WHERE v < 0;
ROLLBACK;
DROP TABLE rowid_dup;
RESET ivorysql.default_with_rowids;
