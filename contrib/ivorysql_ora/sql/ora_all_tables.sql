SET ivorysql.compatible_mode = oracle;

-- Issue #2417: Oracle-compatible SYS.ALL_TABLES view
CREATE TABLE ora_all_tab_basic (id int);
INSERT INTO ora_all_tab_basic VALUES (1), (2), (3);
ANALYZE ora_all_tab_basic;

SELECT owner IS NOT NULL AS has_owner,
       table_name,
       status,
       num_rows,
       last_analyzed IS NOT NULL AS analyzed,
       partitioned,
       temporary
FROM all_tables
WHERE table_name = 'ORA_ALL_TAB_BASIC';

-- Partitioned table reports PARTITIONED = 'YES'
CREATE TABLE ora_all_tab_part (id int) PARTITION BY RANGE (id);
CREATE TABLE ora_all_tab_part_p1 PARTITION OF ora_all_tab_part FOR VALUES FROM (1) TO (100);

SELECT table_name, status, partitioned, temporary
FROM all_tables
WHERE table_name = 'ORA_ALL_TAB_PART';

-- Temporary table reports TEMPORARY = 'Y'
CREATE TEMP TABLE ora_all_tab_tmp (id int);

SELECT table_name, status, partitioned, temporary
FROM all_tables
WHERE table_name = 'ORA_ALL_TAB_TMP';

DROP TABLE ora_all_tab_tmp;
DROP TABLE ora_all_tab_part;
DROP TABLE ora_all_tab_basic;
