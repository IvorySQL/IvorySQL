SET ivorysql.compatible_mode = oracle;

-- Issue #2417: Oracle-compatible SYS.ALL_TABLES view
CREATE TABLE ora_all_tab_basic (id int);
INSERT INTO ora_all_tab_basic VALUES (1), (2), (3);
ANALYZE ora_all_tab_basic;

SELECT owner IS NOT NULL AS has_owner,
       table_name,
       tablespace_name IS NOT NULL AS has_ts,
       status,
       num_rows,
       last_analyzed IS NOT NULL AS analyzed,
       partitioned,
       temporary,
       logging,
       row_movement
FROM all_tables
WHERE table_name = 'ORA_ALL_TAB_BASIC';

-- Partitioned table reports PARTITIONED = 'YES', NULL tablespace/logging, ENABLED row_movement
CREATE TABLE ora_all_tab_part (id int) PARTITION BY RANGE (id);
CREATE TABLE ora_all_tab_part_p1 PARTITION OF ora_all_tab_part FOR VALUES FROM (1) TO (100);

SELECT table_name,
       tablespace_name IS NULL AS ts_null,
       status,
       partitioned,
       temporary,
       logging IS NULL AS log_null,
       row_movement
FROM all_tables
WHERE table_name = 'ORA_ALL_TAB_PART';

-- Temporary table reports TEMPORARY = 'Y' and NULL tablespace
CREATE TEMP TABLE ora_all_tab_tmp (id int);

SELECT table_name,
       tablespace_name IS NULL AS ts_null,
       status,
       partitioned,
       temporary
FROM all_tables
WHERE table_name = 'ORA_ALL_TAB_TMP';

-- Restricted role visibility and column-level privilege access
CREATE USER regress_ora_all_tab_reader;
SET SESSION AUTHORIZATION regress_ora_all_tab_reader;
SELECT table_name FROM all_tables WHERE table_name = 'ORA_ALL_TAB_BASIC';
RESET SESSION AUTHORIZATION;

GRANT SELECT (id) ON ora_all_tab_basic TO regress_ora_all_tab_reader;
SET SESSION AUTHORIZATION regress_ora_all_tab_reader;
SELECT table_name FROM all_tables WHERE table_name = 'ORA_ALL_TAB_BASIC';
RESET SESSION AUTHORIZATION;

REVOKE ALL ON ora_all_tab_basic FROM regress_ora_all_tab_reader;
DROP USER regress_ora_all_tab_reader;

DROP TABLE ora_all_tab_tmp;
DROP TABLE ora_all_tab_part;
DROP TABLE ora_all_tab_basic;
