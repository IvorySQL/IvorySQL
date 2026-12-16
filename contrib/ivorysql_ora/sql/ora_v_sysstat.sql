-- Test SYS.V$SYSSTAT dynamic performance view (#2724)
SET IVORYSQL.COMPATIBLE_MODE TO ORACLE;
SET IVORYSQL.IDENTIFIER_CASE_SWITCH = INTERCHANGE;

\pset format unaligned

-- Verify expected columns and order on SYS.V$SYSSTAT
SELECT attname
FROM pg_catalog.pg_attribute
WHERE attrelid = 'sys.v$sysstat'::pg_catalog.regclass
  AND attnum > 0
  AND NOT attisdropped
ORDER BY attnum;

-- Verify static metadata rows (statistic#, name, class, stat_id, con_id)
SELECT "statistic#", name, class, stat_id, con_id
FROM v$sysstat
ORDER BY "statistic#";

-- Verify all values are non-null and non-negative
SELECT count(*) = 21 AS total_ok,
       bool_and(value IS NOT NULL AND value >= 0) AS values_ok
FROM sys.v$sysstat;

-- Verify mapped counters match source PostgreSQL statistics within one snapshot
BEGIN;
SELECT
    (SELECT value FROM sys.v$sysstat WHERE name = 'user commits') = COALESCE(db.xact_commit, 0)::sys.number AS commits_match,
    (SELECT value FROM sys.v$sysstat WHERE name = 'user rollbacks') = COALESCE(db.xact_rollback, 0)::sys.number AS rollbacks_match,
    (SELECT value FROM sys.v$sysstat WHERE name = 'session logical reads') = (COALESCE(db.blks_hit, 0) + COALESCE(db.blks_read, 0))::sys.number AS logical_reads_match,
    (SELECT value FROM sys.v$sysstat WHERE name = 'redo entries') = COALESCE(w.wal_records, 0)::sys.number AS redo_entries_match,
    (SELECT value FROM sys.v$sysstat WHERE name = 'redo size') = COALESCE(w.wal_bytes, 0)::sys.number AS redo_size_match,
    (SELECT value FROM sys.v$sysstat WHERE name = 'background checkpoints completed') = COALESCE(ck.num_done, 0)::sys.number AS ckpt_done_match
FROM pg_catalog.pg_stat_database db
CROSS JOIN pg_catalog.pg_stat_wal w
CROSS JOIN pg_catalog.pg_stat_checkpointer ck
WHERE db.datname = pg_catalog.current_database();
COMMIT;

-- Verify key Oracle statistics are present and queryable by name
SELECT name
FROM v$sysstat
WHERE name IN ('user commits', 'user rollbacks', 'logons current', 'session logical reads', 'physical reads', 'redo size')
ORDER BY name;

-- Verify ordinary non-superuser role can query V$SYSSTAT (GRANT SELECT TO PUBLIC)
CREATE USER regress_v_sysstat_user;
SET SESSION AUTHORIZATION regress_v_sysstat_user;
SELECT count(*) = 21 AS public_read_ok FROM v$sysstat;
RESET SESSION AUTHORIZATION;
DROP USER regress_v_sysstat_user;
