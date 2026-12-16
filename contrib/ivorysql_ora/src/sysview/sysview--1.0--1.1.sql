DO $$
DECLARE
	flag_type text;
BEGIN
	/* The existing flag columns use the VARCHAR2 type selected at install time. */
	SELECT pg_catalog.format('%I.%I', n.nspname, t.typname) INTO STRICT flag_type
	FROM pg_catalog.pg_attribute a
	JOIN pg_catalog.pg_type t ON t.oid = a.atttypid
	JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace
	WHERE a.attrelid = 'sys.all_sequences'::pg_catalog.regclass
	  AND a.attname = 'scale_flag';

	EXECUTE pg_catalog.format($view$
CREATE OR REPLACE VIEW sys.all_sequences WITH (security_barrier = true) AS
SELECT
	c.relowner::regrole AS sequence_owner,
	c.relname AS sequence_name,
	s.seqmin AS min_value,
	s.seqmax AS max_value,
	s.seqincrement AS increment_by,
	s.seqcycle AS cycle_flag,
	NULL AS order_flag,
	s.seqcache AS cache_size,
	CASE
		WHEN pg_catalog.has_sequence_privilege(c.oid, 'SELECT,USAGE'::text)
			THEN pg_catalog.pg_sequence_last_value(c.oid::regclass)
		ELSE NULL::bigint
	END AS last_number,
	(CASE WHEN sys.bitand(s.flags, 16) = 16 THEN 'Y' ELSE 'N' END)::%1$s AS scale_flag,
	(CASE WHEN sys.bitand(s.flags, 2048) = 2048 THEN 'Y' ELSE 'N' END)::%1$s AS extend_flag,
	NULL AS shared_flag,
	(CASE WHEN sys.bitand(s.flags, 64) = 64 THEN 'Y' ELSE 'N' END)::%1$s AS session_flag,
	NULL AS keep_value
FROM pg_catalog.pg_sequence s
JOIN pg_catalog.pg_class c ON s.seqrelid = c.oid
WHERE pg_catalog.has_schema_privilege(c.relnamespace, 'USAGE')
  AND NOT pg_catalog.pg_is_other_temp_schema(c.relnamespace)
  AND (pg_catalog.pg_has_role(c.relowner, 'USAGE')
       OR pg_catalog.has_sequence_privilege(c.oid, 'SELECT,USAGE,UPDATE'::text))
	$view$, flag_type);
END
$$ LANGUAGE plpgsql;

GRANT SELECT ON sys.all_sequences TO PUBLIC;

CREATE OR REPLACE FUNCTION sys._ora_package_source(pkgname pg_catalog.name,
	spec_source text, body_source text)
RETURNS TABLE (type text, line bigint, text text)
LANGUAGE sql IMMUTABLE PARALLEL SAFE
SET search_path TO pg_catalog
AS $$
	SELECT s.type, l.line, l.text
	FROM (VALUES ('package', 'PACKAGE ', spec_source),
	             ('package body', 'PACKAGE BODY ', body_source)) AS s(type, heading, source)
	CROSS JOIN LATERAL pg_catalog.string_to_table(
		s.heading || CASE WHEN pg_catalog.quote_ident(pkgname::text) = pkgname::text
		                  THEN pg_catalog.upper(pkgname::text COLLATE pg_catalog.U&"C")
		                  ELSE pg_catalog.quote_ident(pkgname::text) END
		|| ' IS' || pg_catalog.chr(10)
		|| CASE WHEN pg_catalog.right(pg_catalog.rtrim(s.source, E' \t\r\n'), 1) = ';'
		        THEN s.source ELSE pg_catalog.rtrim(s.source, E' \t\r\n') || ';' END,
		pg_catalog.chr(10)) WITH ORDINALITY AS l(text, line)
	WHERE s.source IS NOT NULL
$$;

/* The Oracle lexer stores unquoted package identifiers in lowercase. */
CREATE OR REPLACE FUNCTION sys._ora_source_package_name_matches(
	source_name text, requested_name text, source_type text)
RETURNS boolean
LANGUAGE sql IMMUTABLE STRICT PARALLEL SAFE
RETURN source_name COLLATE pg_catalog.U&"C" = requested_name COLLATE pg_catalog.U&"C"
	OR (source_type COLLATE pg_catalog.U&"C" IN ('package', 'package body')
	    AND source_name COLLATE pg_catalog.U&"C" = pg_catalog.lower(source_name COLLATE pg_catalog.U&"C")
	    AND requested_name COLLATE pg_catalog.U&"C" = pg_catalog.upper(source_name COLLATE pg_catalog.U&"C"));

DO $$
DECLARE
	varchar2_type text;
BEGIN
	/* Keep the view's existing VARCHAR2 byte or character semantics. */
	SELECT pg_catalog.format('%I.%I', n.nspname, t.typname) INTO STRICT varchar2_type
	FROM pg_catalog.pg_attribute a
	JOIN pg_catalog.pg_type t ON t.oid = a.atttypid
	JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace
	WHERE a.attrelid = 'sys.all_source'::pg_catalog.regclass
	  AND a.attname = 'name';

	/* Preserve the original DBA_SOURCE.TEXT collation inherited from prosrc. */
	EXECUTE pg_catalog.format($view$
CREATE OR REPLACE VIEW sys.dba_source AS
SELECT
	sys.ora_case_trans(pg_catalog.pg_get_userbyid(p.proowner)::%1$s)::%1$s(128) AS owner,
	sys.ora_case_trans(p.proname::%1$s)::%1$s(128) AS name,
	(CASE WHEN p.prokind = 'f' THEN 'FUNCTION' ELSE 'PROCEDURE' END)::%1$s(12) AS type,
	l.line::sys.number AS line,
	l.text::%1$s(4000) COLLATE pg_catalog.U&"C" AS text,
	0::%1$s(256) AS origin_con_id
FROM pg_catalog.pg_proc p
LEFT JOIN pg_catalog.pg_trigger t ON p.oid = t.tgfoid
CROSS JOIN LATERAL pg_catalog.string_to_table(
	pg_catalog.substring(pg_catalog.pg_get_functiondef(p.oid),
		pg_catalog.length('CREATE OR REPLACE ') + 1), pg_catalog.chr(10))
	WITH ORDINALITY AS l(text, line)
WHERE p.prokind IN ('p', 'f')
  AND t.oid IS NULL
  AND p.pronamespace NOT IN ('pg_catalog'::pg_catalog.regnamespace,
							 'pg_toast'::pg_catalog.regnamespace,
							 'information_schema'::pg_catalog.regnamespace)
UNION ALL
SELECT
	sys.ora_case_trans(pg_catalog.pg_get_userbyid(p.pkgowner)::%1$s)::%1$s(128),
	p.pkgname::%1$s(128),
	s.type::%1$s(12),
	s.line::sys.number,
	s.text::%1$s(4000) COLLATE pg_catalog.U&"C",
	0::%1$s(256)
FROM pg_catalog.pg_package p
/* DBA_SOURCE is publicly readable. Body access requires ownership or a data-reading role. */
LEFT JOIN pg_catalog.pg_package_body b ON b.pkgoid = p.oid
	AND (pg_catalog.pg_has_role(p.pkgowner, 'USAGE')
	     OR pg_catalog.pg_has_role('pg_read_all_data', 'USAGE'))
CROSS JOIN LATERAL sys._ora_package_source(p.pkgname, p.pkgsrc, b.bodysrc) s
WHERE NOT pg_catalog.pg_is_other_temp_schema(p.pkgnamespace)
	$view$, varchar2_type);

	EXECUTE pg_catalog.format($view$
CREATE OR REPLACE VIEW sys.all_source WITH (security_barrier = true) AS
SELECT
	sys.ora_case_trans(pg_catalog.pg_get_userbyid(p.proowner)::%1$s)::%1$s(128) AS owner,
	sys.ora_case_trans(p.proname::%1$s)::%1$s(128) AS name,
	(CASE WHEN p.prokind = 'f' THEN 'FUNCTION' ELSE 'PROCEDURE' END)::%1$s(12) AS type,
	pg_catalog.generate_series(1, sys._ora_src_count(p.oid))::sys.number AS line,
	pg_catalog.unnest(pg_catalog.string_to_array(
		pg_catalog.substring(pg_catalog.pg_get_functiondef(p.oid),
			pg_catalog.length('CREATE OR REPLACE ') + 1), pg_catalog.chr(10)))::%1$s(4000) AS text,
	0::%1$s(256) AS origin_con_id
FROM pg_catalog.pg_proc p
LEFT JOIN pg_catalog.pg_trigger t ON p.oid = t.tgfoid
WHERE p.prokind IN ('p', 'f')
  AND t.oid IS NULL
  AND p.pronamespace NOT IN ('pg_catalog'::pg_catalog.regnamespace,
							 'pg_toast'::pg_catalog.regnamespace,
							 'information_schema'::pg_catalog.regnamespace)
  AND pg_catalog.has_schema_privilege(p.pronamespace, 'USAGE')
  AND pg_catalog.has_function_privilege(p.oid, 'EXECUTE')
UNION ALL
SELECT
	sys.ora_case_trans(pg_catalog.pg_get_userbyid(p.pkgowner)::%1$s)::%1$s(128),
	p.pkgname::%1$s(128),
	s.type::%1$s(12),
	s.line::sys.number,
	s.text::%1$s(4000) COLLATE pg_catalog.default,
	0::%1$s(256)
FROM pg_catalog.pg_package p
LEFT JOIN pg_catalog.pg_package_body b
	ON b.pkgoid = p.oid AND pg_catalog.pg_has_role(p.pkgowner, 'USAGE')
CROSS JOIN LATERAL sys._ora_package_source(p.pkgname, p.pkgsrc, b.bodysrc) s
WHERE pg_catalog.has_schema_privilege(p.pkgnamespace, 'USAGE')
  AND pg_catalog.has_package_privilege(p.oid, 'EXECUTE')
  AND NOT pg_catalog.pg_is_other_temp_schema(p.pkgnamespace)
	$view$, varchar2_type);

	EXECUTE pg_catalog.format($view$
CREATE OR REPLACE VIEW sys.user_source AS
SELECT
	sys.ora_case_trans(p.proname::%1$s)::%1$s(128) AS name,
	(CASE WHEN p.prokind = 'f' THEN 'FUNCTION' ELSE 'PROCEDURE' END)::%1$s(12) AS type,
	pg_catalog.generate_series(1, sys._ora_src_count(p.oid))::sys.number AS line,
	pg_catalog.unnest(pg_catalog.string_to_array(
		pg_catalog.substring(pg_catalog.pg_get_functiondef(p.oid),
			pg_catalog.length('CREATE OR REPLACE ') + 1), pg_catalog.chr(10)))::%1$s(4000) AS text,
	0::%1$s(256) AS origin_con_id
FROM pg_catalog.pg_proc p
LEFT JOIN pg_catalog.pg_trigger t ON p.oid = t.tgfoid
WHERE p.prokind IN ('p', 'f')
  AND t.oid IS NULL
  AND p.pronamespace NOT IN ('pg_catalog'::pg_catalog.regnamespace,
							 'pg_toast'::pg_catalog.regnamespace,
							 'information_schema'::pg_catalog.regnamespace)
  AND p.proowner = current_user::pg_catalog.regrole
UNION ALL
SELECT
	p.pkgname::%1$s(128),
	s.type::%1$s(12),
	s.line::sys.number,
	s.text::%1$s(4000) COLLATE pg_catalog.default,
	0::%1$s(256)
FROM pg_catalog.pg_package p
LEFT JOIN pg_catalog.pg_package_body b ON b.pkgoid = p.oid
CROSS JOIN LATERAL sys._ora_package_source(p.pkgname, p.pkgsrc, b.bodysrc) s
WHERE p.pkgowner = current_user::pg_catalog.regrole
	$view$, varchar2_type);
END
$$ LANGUAGE plpgsql;

CREATE OR REPLACE VIEW SYS.V$SYSSTAT AS
WITH db_stat AS (
    SELECT
        COALESCE(numbackends, 0) AS numbackends,
        COALESCE(xact_commit, 0) AS xact_commit,
        COALESCE(xact_rollback, 0) AS xact_rollback,
        COALESCE(blks_read, 0) AS blks_read,
        COALESCE(blks_hit, 0) AS blks_hit,
        COALESCE(tup_returned, 0) AS tup_returned,
        COALESCE(tup_fetched, 0) AS tup_fetched,
        COALESCE(tup_inserted, 0) AS tup_inserted,
        COALESCE(tup_updated, 0) AS tup_updated,
        COALESCE(tup_deleted, 0) AS tup_deleted,
        COALESCE(conflicts, 0) AS conflicts,
        COALESCE(temp_files, 0) AS temp_files,
        COALESCE(temp_bytes, 0) AS temp_bytes,
        COALESCE(deadlocks, 0) AS deadlocks
    FROM pg_catalog.pg_stat_database
    WHERE datname = pg_catalog.current_database()
),
wal_stat AS (
    SELECT
        COALESCE(wal_records, 0) AS wal_records,
        COALESCE(wal_bytes, 0) AS wal_bytes,
        COALESCE(wal_buffers_full, 0) AS wal_buffers_full
    FROM pg_catalog.pg_stat_wal
),
ckpt_stat AS (
    SELECT
        COALESCE(num_timed, 0) + COALESCE(num_requested, 0) AS ckpt_started,
        COALESCE(num_done, 0) AS ckpt_completed,
        COALESCE(buffers_written, 0) AS buffers_written
    FROM pg_catalog.pg_stat_checkpointer
)
SELECT
    s.stat_num::sys.number AS "statistic#",
    s.name::varchar2(64) AS name,
    s.class::sys.number AS class,
    s.value::sys.number AS value,
    s.stat_id::sys.number AS stat_id,
    0::sys.number AS con_id
FROM (
    SELECT 1 AS stat_num, 'logons current' AS name, 1 AS class, db.numbackends::numeric AS value, 1001 AS stat_id FROM db_stat db
    UNION ALL
    SELECT 2, 'user commits', 1, db.xact_commit::numeric, 1002 FROM db_stat db
    UNION ALL
    SELECT 3, 'user rollbacks', 1, db.xact_rollback::numeric, 1003 FROM db_stat db
    UNION ALL
    SELECT 4, 'session logical reads', 1, (db.blks_hit + db.blks_read)::numeric, 1004 FROM db_stat db
    UNION ALL
    SELECT 5, 'consistent gets', 8, db.blks_hit::numeric, 1005 FROM db_stat db
    UNION ALL
    SELECT 6, 'physical reads', 8, db.blks_read::numeric, 1006 FROM db_stat db
    UNION ALL
    SELECT 7, 'physical writes', 8, ck.buffers_written::numeric, 1007 FROM ckpt_stat ck
    UNION ALL
    SELECT 8, 'table scan rows gotten', 64, db.tup_returned::numeric, 1008 FROM db_stat db
    UNION ALL
    SELECT 9, 'table fetch by rowid', 64, db.tup_fetched::numeric, 1009 FROM db_stat db
    UNION ALL
    SELECT 10, 'rows inserted', 64, db.tup_inserted::numeric, 1010 FROM db_stat db
    UNION ALL
    SELECT 11, 'rows updated', 64, db.tup_updated::numeric, 1011 FROM db_stat db
    UNION ALL
    SELECT 12, 'rows deleted', 64, db.tup_deleted::numeric, 1012 FROM db_stat db
    UNION ALL
    SELECT 13, 'sorts (disk)', 64, db.temp_files::numeric, 1013 FROM db_stat db
    UNION ALL
    SELECT 14, 'temp space allocated (bytes)', 64, db.temp_bytes::numeric, 1014 FROM db_stat db
    UNION ALL
    SELECT 15, 'enqueue deadlocks', 4, db.deadlocks::numeric, 1015 FROM db_stat db
    UNION ALL
    SELECT 16, 'recovery conflicts', 32, db.conflicts::numeric, 1016 FROM db_stat db
    UNION ALL
    SELECT 17, 'redo entries', 2, w.wal_records::numeric, 1017 FROM wal_stat w
    UNION ALL
    SELECT 18, 'redo size', 2, w.wal_bytes::numeric, 1018 FROM wal_stat w
    UNION ALL
    SELECT 19, 'redo buffer allocation retries', 2, w.wal_buffers_full::numeric, 1019 FROM wal_stat w
    UNION ALL
    SELECT 20, 'background checkpoints started', 8, ck.ckpt_started::numeric, 1020 FROM ckpt_stat ck
    UNION ALL
    SELECT 21, 'background checkpoints completed', 8, ck.ckpt_completed::numeric, 1021 FROM ckpt_stat ck
) s;

GRANT SELECT ON SYS.V$SYSSTAT TO PUBLIC;
