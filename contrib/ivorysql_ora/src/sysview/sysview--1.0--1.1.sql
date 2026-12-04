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

-- Preserve the VARCHAR2 type chosen when the dictionary view was installed.
DO $$
DECLARE
	varchar2_type text;
BEGIN
	SELECT pg_catalog.format('%I.%I', n.nspname, t.typname) INTO STRICT varchar2_type
	FROM pg_catalog.pg_attribute a
	JOIN pg_catalog.pg_type t ON t.oid = a.atttypid
	JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace
	WHERE a.attrelid = 'sys.all_tab_columns'::pg_catalog.regclass
	  AND a.attname = 'owner';

	EXECUTE pg_catalog.format($view$
CREATE OR REPLACE VIEW SYS.ALL_TAB_COLUMNS AS
SELECT
  sys.ora_case_trans(pg_namespace.nspname::%1$s)::%1$s(128) AS owner,
  sys.ora_case_trans(pg_class.relname::%1$s)::%1$s(128) AS table_name,
  sys.ora_case_trans(pg_attribute.attname::%1$s)::%1$s(128) AS column_name,
  CASE WHEN pg_attribute.attisinvisible THEN NULL
    ELSE COUNT(*) FILTER (WHERE NOT pg_attribute.attisinvisible) OVER (
      PARTITION BY pg_class.oid
      ORDER BY pg_attribute.attnum ROWS UNBOUNDED PRECEDING
    )
  END::numeric AS column_id,

  CASE
    WHEN pg_type.typname IN ('int2', 'int4', 'int8') THEN 'NUMBER'
    WHEN pg_type.typname IN ('float4', 'float8') THEN 'FLOAT'
    WHEN pg_type.typname = 'numeric' THEN 'NUMBER'
    WHEN pg_type.typname IN ('varchar', 'oravarcharbyte') THEN 'VARCHAR2'
    WHEN pg_type.typname IN ('bpchar', 'oracharbyte') THEN 'CHAR'
    WHEN pg_type.typname IN ('text', 'clob') THEN 'CLOB'
    WHEN pg_type.typname IN ('bytea', 'blob') THEN 'BLOB'
    WHEN pg_type.typname IN ('date', 'oradate') THEN 'DATE'
    WHEN pg_type.typname IN ('timestamp', 'timestamptz', 'oratimestamp', 'oratimestamptz') THEN 'TIMESTAMP'
    WHEN pg_type.typname = 'raw' THEN 'RAW'
    WHEN pg_type.typname = 'rowid' THEN 'ROWID'
    ELSE sys.ora_case_trans(pg_type.typname::%1$s)::%1$s(128)
  END::%1$s(128) AS data_type,

  NULL::%1$s(3) AS data_type_mod,

  CASE
    WHEN pg_type.typnamespace NOT IN ('pg_catalog'::regnamespace, 'sys'::regnamespace)
    THEN sys.ora_case_trans(pg_get_userbyid(pg_type.typowner)::%1$s)::%1$s(128)
    ELSE NULL
  END AS data_type_owner,

  CASE
    WHEN pg_type.typnamespace = 'SYS'::regnamespace AND pg_type.typname = 'number' THEN 22
    WHEN pg_type.typnamespace = 'SYS'::regnamespace AND pg_type.typname = 'oradate' THEN 7
    WHEN pg_type.typnamespace = 'SYS'::regnamespace AND pg_type.typname = 'oratimestamp' THEN
      CASE WHEN pg_attribute.atttypmod = 0 THEN 7 ELSE 11 END
    WHEN pg_type.typnamespace = 'SYS'::regnamespace AND pg_type.typname = 'oratimestamptz' THEN 13
    WHEN pg_type.typnamespace = 'SYS'::regnamespace AND pg_type.typname = 'oratimestampltz' THEN 11
    WHEN pg_type.typname = 'binary_float' THEN 4
    WHEN pg_type.typname = 'binary_double' THEN 8
    WHEN pg_type.typname IN ('oravarcharbyte','oracharbyte','raw') AND pg_attribute.atttypmod > 4
      THEN pg_attribute.atttypmod - 4
    WHEN pg_type.typname IN ('oravarcharchar','oracharchar','varchar','bpchar') AND pg_attribute.atttypmod > 4
      THEN (pg_attribute.atttypmod - 4) * pg_catalog.pg_encoding_max_length(
            (SELECT d.encoding FROM pg_catalog.pg_database d WHERE d.datname = current_database()))
    WHEN pg_type.typname IN ('clob','blob') THEN 4000
    WHEN pg_type.typname = 'rowid' THEN 10
    WHEN pg_attribute.atttypid = 'PG_CATALOG.INT2'::regtype THEN 2
    WHEN pg_attribute.atttypid = 'PG_CATALOG.INT4'::regtype THEN 4
    WHEN pg_attribute.atttypid = 'PG_CATALOG.INT8'::regtype THEN 8
    WHEN pg_attribute.atttypid = 'PG_CATALOG.FLOAT4'::regtype THEN 4
    WHEN pg_attribute.atttypid = 'PG_CATALOG.FLOAT8'::regtype THEN 8
    WHEN pg_attribute.atttypid = 'PG_CATALOG.NUMERIC'::regtype THEN 22
    WHEN pg_type.typname IN ('text','xml','json','jsonb') THEN 4000
    WHEN pg_attribute.attlen > 0 THEN pg_attribute.attlen
    ELSE 0
  END::numeric AS data_length,

  CASE
    WHEN pg_type.typname IN ('number','numeric') AND pg_attribute.atttypmod > 4
      THEN nullif(((pg_attribute.atttypmod - 4) >> 16) & 65535, 0)
    WHEN pg_type.typname = 'int2' THEN 5
    WHEN pg_type.typname = 'int4' THEN 10
    WHEN pg_type.typname = 'int8' THEN 19
    WHEN pg_type.typname IN ('float4','binary_float') THEN 63
    WHEN pg_type.typname IN ('float8','binary_double') THEN 126
    ELSE NULL
  END::numeric AS data_precision,

  CASE
    WHEN pg_type.typname IN ('number','numeric') AND pg_attribute.atttypmod > 4
      THEN (((pg_attribute.atttypmod - 4) & 2047) # 1024) - 1024
    WHEN pg_type.typname IN ('int2','int4','int8') THEN 0
    ELSE NULL
  END::numeric AS data_scale,

  CASE WHEN pg_attribute.attnotnull THEN 'N' ELSE 'Y' END::%1$s(1) AS nullable,
  def.adbin_text::%1$s(4000) AS data_default,
  NULL::numeric AS num_distinct,
  NULL::raw AS low_value,
  NULL::raw AS high_value,
  NULL::numeric AS density,

  CASE WHEN pg_class.reltuples >= 0
    THEN (pg_stats.null_frac * pg_class.reltuples)::numeric
    ELSE NULL
  END AS num_nulls,

  NULL::numeric AS num_buckets,
  pg_stat_get_last_analyze_time(pg_class.oid) AS last_analyzed,
  NULL::numeric AS sample_size,

  CASE
    WHEN pg_type.typname IN (
      'bpchar', 'varchar', 'text', 'clob',
      'oracharbyte', 'oravarcharbyte',
      'oracharchar', 'oravarcharchar'
    ) THEN 'CHAR_CS'
    ELSE NULL
  END::%1$s(44) AS character_set_name,

  CASE
    WHEN pg_type.typname IN ('oracharbyte','oravarcharbyte','raw') AND pg_attribute.atttypmod > 4
      THEN pg_attribute.atttypmod - 4
    WHEN pg_type.typname IN ('oracharchar','oravarcharchar','bpchar','varchar') AND pg_attribute.atttypmod > 4
      THEN pg_attribute.atttypmod - 4
    ELSE NULL
  END::numeric AS char_col_decl_length,

  'YES'::%1$s(3) AS global_stats,
  'NO'::%1$s(3) AS user_stats,

  pg_stats.avg_width::numeric AS avg_col_len,

  CASE
    WHEN pg_type.typname IN ('bpchar','varchar','oracharchar','oracharbyte','oravarcharchar','oravarcharbyte')
         AND pg_attribute.atttypmod > 4
      THEN pg_attribute.atttypmod - 4
    ELSE NULL
  END::numeric AS char_length,

  CASE
    WHEN pg_type.typname IN ('oravarcharbyte','oracharbyte') THEN 'B'
    WHEN pg_type.typname IN ('oravarcharchar','oracharchar') THEN 'C'
    ELSE NULL
  END::%1$s(1) AS char_used,

  'NO'::%1$s(10) AS v80_fmt_image,
  'NO'::%1$s(10) AS data_upgraded,
  NULL::%1$s(10) AS histogram,

  def.adbin_blen::numeric AS default_length,
  NULL::%1$s(128) AS collation,

  CASE WHEN pg_attribute.attidentity <> '' THEN 'YES' ELSE 'NO' END::%1$s(10) AS identity_column,
  'NO'::%1$s(3) AS default_on_null

FROM pg_class
JOIN pg_namespace ON pg_class.relnamespace = pg_namespace.oid
JOIN pg_attribute ON pg_class.oid = pg_attribute.attrelid
JOIN pg_type ON pg_type.oid = pg_attribute.atttypid

LEFT JOIN pg_stats ON
  pg_stats.schemaname = pg_namespace.nspname
  AND pg_stats.tablename = pg_class.relname
  AND pg_stats.attname = pg_attribute.attname

LEFT JOIN LATERAL (
  SELECT
    pg_get_expr(adbin, adrelid) AS adbin_text,
    octet_length(pg_get_expr(adbin, adrelid)) AS adbin_blen
  FROM pg_attrdef
  WHERE adrelid = pg_attribute.attrelid
    AND adnum = pg_attribute.attnum
) def ON true

WHERE
  pg_class.relkind IN ('r','v','m','p','f')
  AND pg_attribute.attnum > 0
  AND NOT pg_attribute.attisdropped
  AND pg_namespace.nspname NOT IN ('pg_catalog','pg_toast','information_schema')
  AND has_table_privilege(current_user, pg_class.oid,
       'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')
  AND NOT pg_class.relispartition;
	$view$, varchar2_type);
END
$$ LANGUAGE plpgsql;
