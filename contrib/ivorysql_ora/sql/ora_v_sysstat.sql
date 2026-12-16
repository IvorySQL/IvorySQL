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
