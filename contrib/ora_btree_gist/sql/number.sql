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


CREATE INDEX numberidx ON numbertmp USING gist ( a );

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

-- Test index-only scans
SET enable_bitmapscan=off;
EXPLAIN (COSTS OFF)
SELECT * FROM numbertmp WHERE a BETWEEN 1 AND 300 ORDER BY a;
SELECT * FROM numbertmp WHERE a BETWEEN 1 AND 300 ORDER BY a;

-- Combine Oracle NUMBER equality with a range overlap in a deferred
-- exclusion constraint. A conflicting reservation can be moved before commit.
CREATE TABLE gist_reservations (
    room_no number,
    slots int4range,
    CONSTRAINT no_overlap EXCLUDE USING gist (room_no WITH =, slots WITH &&)
        DEFERRABLE INITIALLY IMMEDIATE
);
INSERT INTO gist_reservations VALUES (101, '[1,4)'), (102, '[2,5)'), (101, '[4,6)');
\pset format unaligned
BEGIN;
SAVEPOINT before_overlap;
INSERT INTO gist_reservations VALUES (101, '[2,3)');
ROLLBACK TO before_overlap;
SET CONSTRAINTS no_overlap DEFERRED;
INSERT INTO gist_reservations VALUES (101, '[2,3)');
UPDATE gist_reservations SET slots = '[8,9)' WHERE room_no = 101 AND slots = '[2,3)';
COMMIT;
SELECT room_no, slots FROM gist_reservations ORDER BY room_no, slots;
\pset format aligned
DROP TABLE gist_reservations;
