-- Check enforcement of a temporal primary key in Oracle mode.
-- Use range types for both columns to avoid a dependency on btree_gist.
CREATE TABLE oracle_temporal_no_overlaps (
  id int4range,
  valid_at int4range,
  CONSTRAINT oracle_temporal_no_overlaps_pk
    PRIMARY KEY (id, valid_at WITHOUT OVERLAPS)
);

-- Adjacent ranges for one ID and overlapping ranges for different IDs are valid.
INSERT INTO oracle_temporal_no_overlaps VALUES
  ('[1,2)', '[1,5)'),
  ('[1,2)', '[5,9)'),
  ('[2,3)', '[1,5)');

-- An overlap for the same ID is rejected and leaves the rows intact.
INSERT INTO oracle_temporal_no_overlaps VALUES ('[1,2)', '[2,4)');
SELECT id, valid_at FROM oracle_temporal_no_overlaps ORDER BY id, valid_at;

DROP TABLE oracle_temporal_no_overlaps;
