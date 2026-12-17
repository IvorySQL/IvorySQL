-- number check

CREATE TABLE numbertmp (a number);

\copy numbertmp from 'data/int8.data'
\copy numbertmp from 'data/number.data'
\copy numbertmp from 'data/binary_float.data'

SET enable_seqscan=on;

SELECT count(*) FROM numbertmp WHERE a <  -1890.0;

SELECT count(*) FROM numbertmp WHERE a <= -1890.0;

SELECT count(*) FROM numbertmp WHERE a  = -1890.0;

SELECT count(*) FROM numbertmp WHERE a >= -1890.0;

SELECT count(*) FROM numbertmp WHERE a >  -1890.0;


SELECT count(*) FROM numbertmp WHERE a <  'NaN' ;

SELECT count(*) FROM numbertmp WHERE a <= 'NaN' ;

SELECT count(*) FROM numbertmp WHERE a  = 'NaN' ;

SELECT count(*) FROM numbertmp WHERE a >= 'NaN' ;

SELECT count(*) FROM numbertmp WHERE a >  'NaN' ;

SELECT count(*) FROM numbertmp WHERE a <  0 ;

SELECT count(*) FROM numbertmp WHERE a <= 0 ;

SELECT count(*) FROM numbertmp WHERE a  = 0 ;

SELECT count(*) FROM numbertmp WHERE a >= 0 ;

SELECT count(*) FROM numbertmp WHERE a >  0 ;


CREATE INDEX numberidx ON numbertmp USING gin ( a );

SET enable_seqscan=off;

SELECT count(*) FROM numbertmp WHERE a <  -1890.0;

SELECT count(*) FROM numbertmp WHERE a <= -1890.0;

SELECT count(*) FROM numbertmp WHERE a  = -1890.0;

SELECT count(*) FROM numbertmp WHERE a >= -1890.0;

SELECT count(*) FROM numbertmp WHERE a >  -1890.0;


SELECT count(*) FROM numbertmp WHERE a <  'NaN' ;

SELECT count(*) FROM numbertmp WHERE a <= 'NaN' ;

SELECT count(*) FROM numbertmp WHERE a  = 'NaN' ;

SELECT count(*) FROM numbertmp WHERE a >= 'NaN' ;

SELECT count(*) FROM numbertmp WHERE a >  'NaN' ;


SELECT count(*) FROM numbertmp WHERE a <  0 ;

SELECT count(*) FROM numbertmp WHERE a <= 0 ;

SELECT count(*) FROM numbertmp WHERE a  = 0 ;

SELECT count(*) FROM numbertmp WHERE a >= 0 ;

SELECT count(*) FROM numbertmp WHERE a >  0 ;

EXPLAIN (COSTS OFF)
SELECT * FROM numbertmp WHERE a BETWEEN 1 AND 300 ORDER BY a;
SELECT * FROM numbertmp WHERE a BETWEEN 1 AND 300 ORDER BY a;

-- A multicolumn GIN scan combines a partial NUMBER match with an exact
-- VARCHAR2 key. Check postings from both pending inserts and the main index.
CREATE TABLE gin_inventory (item_id integer, quantity number, category varchar2(8));
INSERT INTO gin_inventory VALUES
  (1, 8, 'parts'), (2, 10, 'parts'), (3, 12, 'parts'),
  (4, 12, 'tools'), (5, NULL, 'parts'), (6, 15, NULL);
CREATE INDEX gin_inventory_idx ON gin_inventory USING gin (quantity, category)
  WITH (fastupdate = on);
UPDATE gin_inventory SET category = 'parts' WHERE item_id = 4;
DELETE FROM gin_inventory WHERE item_id = 3;
INSERT INTO gin_inventory VALUES (7, 10.25, 'parts');
SET enable_seqscan = off;
\pset format unaligned
EXPLAIN (COSTS OFF)
SELECT item_id FROM gin_inventory WHERE quantity >= 10 AND category = 'parts';
SELECT item_id FROM gin_inventory WHERE quantity >= 10 AND category = 'parts' ORDER BY item_id;
VACUUM gin_inventory;
SELECT item_id FROM gin_inventory WHERE quantity >= 10 AND category = 'parts' ORDER BY item_id;
SELECT item_id FROM gin_inventory WHERE quantity IS NULL AND category = 'parts' ORDER BY item_id;
\pset format aligned
RESET enable_seqscan;
DROP TABLE gin_inventory;
