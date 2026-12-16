--
-- ALTER TABLE ... MODIFY / ALTER COLUMN TYPE rebuilds the dependent CHECK
-- constraints, indexes and extended statistics from their printed
-- definitions.  Oracle-compatible DATE and TIMESTAMP constants in those
-- definitions must survive the round trip whatever the session NLS formats.
--
SET nls_date_format = 'YYYY-MM-DD HH24:MI:SS';
SET nls_timestamp_format = 'YYYY-MM-DD HH24:MI:SS.FF6';
CREATE TABLE nls_rebuild (
  id number(5),
  d date,
  ts timestamp,
  CONSTRAINT nls_rebuild_ck1 CHECK (id IS NULL OR d >= '2024-01-01 08:00:00'),
  CONSTRAINT nls_rebuild_ck2 CHECK (id IS NULL OR d < '2060-05-06 12:30:00'),
  CONSTRAINT nls_rebuild_ck3 CHECK (id IS NULL OR ts < '2030-01-01 10:00:00.5')
);
CREATE INDEX nls_rebuild_pi ON nls_rebuild (id) WHERE d > '2024-02-03 10:00:00';
CREATE INDEX nls_rebuild_ei ON nls_rebuild
  ((CASE WHEN d < '2060-05-06 12:30:00' THEN id END));
CREATE STATISTICS nls_rebuild_st ON (d < '2024-02-03 10:00:00'), id
  FROM nls_rebuild;
CREATE TABLE nls_rebuild2 (
  id number(5),
  d date CONSTRAINT nls_rebuild2_ck CHECK (d < '2060-05-06 12:30:00')
);

-- the default nls_date_format has no time of day
RESET nls_date_format;
RESET nls_timestamp_format;
ALTER TABLE nls_rebuild MODIFY (id number(10));
-- a format without the century
SET nls_date_format = 'DD-MON-RR';
SET nls_timestamp_format = 'DD-MON-RR HH24.MI.SS.FF';
ALTER TABLE nls_rebuild ALTER COLUMN id TYPE number(12);
ALTER TABLE nls_rebuild2 MODIFY (d date);
-- a constraint added by the same command still uses the session format
ALTER TABLE nls_rebuild2 MODIFY (id number(10)),
  ADD CONSTRAINT nls_rebuild2_new CHECK (d > '01-JAN-25');
-- the session settings are unchanged afterwards
SHOW nls_date_format;
SHOW nls_timestamp_format;

SET nls_date_format = 'YYYY-MM-DD HH24:MI:SS';
SET nls_timestamp_format = 'YYYY-MM-DD HH24:MI:SS.FF6';
SELECT conrelid::regclass, conname, pg_get_constraintdef(oid) FROM pg_constraint
  WHERE conrelid IN ('nls_rebuild'::regclass, 'nls_rebuild2'::regclass)
  ORDER BY conname;
SELECT pg_get_indexdef('nls_rebuild_pi'::regclass);
SELECT pg_get_indexdef('nls_rebuild_ei'::regclass);
SELECT pg_get_statisticsobjdef(oid) FROM pg_statistic_ext
  WHERE stxname = 'nls_rebuild_st';
-- the constraints still accept and reject the same rows
INSERT INTO nls_rebuild VALUES (1, '2024-01-01 07:00:00', NULL);	-- error
INSERT INTO nls_rebuild VALUES (2, '2060-05-06 13:00:00', NULL);	-- error
INSERT INTO nls_rebuild VALUES (3, '2024-06-01 00:00:00', '2030-01-01 10:00:00.75');	-- error
INSERT INTO nls_rebuild VALUES (4, '2060-05-06 12:00:00', '2030-01-01 10:00:00.25');
INSERT INTO nls_rebuild2 VALUES (1, '2030-01-01 00:00:00');
INSERT INTO nls_rebuild2 VALUES (2, '2061-01-01 00:00:00');	-- error
SELECT id, d, ts FROM nls_rebuild ORDER BY id;
SELECT id, d FROM nls_rebuild2 ORDER BY id;

-- an error while rebuilding leaves the session formats alone
SET nls_date_format = 'DD-MON-RR';
ALTER TABLE nls_rebuild2 ALTER COLUMN id TYPE number(1) USING id * 10;
ALTER TABLE nls_rebuild MODIFY (d varchar2(30));
SHOW nls_date_format;
DROP TABLE nls_rebuild, nls_rebuild2;
RESET nls_date_format;
RESET nls_timestamp_format;
