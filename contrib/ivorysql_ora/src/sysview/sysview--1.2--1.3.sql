DO $$
DECLARE
	varchar2_type text;
BEGIN
	/* Keep the view's existing VARCHAR2 byte or character semantics. */
	SELECT pg_catalog.format('%I.%I', n.nspname, t.typname) INTO STRICT varchar2_type
	FROM pg_catalog.pg_attribute a
	JOIN pg_catalog.pg_type t ON t.oid = a.atttypid
	JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace
	WHERE a.attrelid = 'sys.all_tab_columns'::pg_catalog.regclass
	  AND a.attname = 'owner';

	EXECUTE pg_catalog.format($view$
CREATE OR REPLACE VIEW sys.all_tab_columns AS
SELECT
  sys.ora_case_trans(pg_namespace.nspname::%1$s)::%1$s(128) AS owner,
  sys.ora_case_trans(pg_class.relname::%1$s)::%1$s(128) AS table_name,
  sys.ora_case_trans(pg_attribute.attname::%1$s)::%1$s(128) AS column_name,
  ROW_NUMBER() OVER (
    PARTITION BY pg_class.oid
    ORDER BY pg_attribute.attnum
  )::pg_catalog.numeric AS column_id,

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
    ELSE sys.ora_case_trans(pg_type.declared_name::%1$s)::%1$s(128)
  END::%1$s(128) AS data_type,

  NULL::%1$s(3) AS data_type_mod,

  CASE
    WHEN pg_type.typnamespace NOT IN ('pg_catalog'::pg_catalog.regnamespace, 'sys'::pg_catalog.regnamespace)
    THEN sys.ora_case_trans(pg_get_userbyid(pg_type.typowner)::%1$s)::%1$s(128)
    ELSE NULL
  END AS data_type_owner,

  CASE
    WHEN pg_type.typnamespace = 'sys'::pg_catalog.regnamespace AND pg_type.typname = 'number' THEN 22
    WHEN pg_type.typnamespace = 'sys'::pg_catalog.regnamespace AND pg_type.typname = 'oradate' THEN 7
    WHEN pg_type.typnamespace = 'sys'::pg_catalog.regnamespace AND pg_type.typname = 'oratimestamp' THEN
      CASE WHEN pg_attribute.atttypmod = 0 THEN 7 ELSE 11 END
    WHEN pg_type.typnamespace = 'sys'::pg_catalog.regnamespace AND pg_type.typname = 'oratimestamptz' THEN 13
    WHEN pg_type.typnamespace = 'sys'::pg_catalog.regnamespace AND pg_type.typname = 'oratimestampltz' THEN 11
    WHEN pg_type.typname = 'binary_float' THEN 4
    WHEN pg_type.typname = 'binary_double' THEN 8
    WHEN pg_type.typname IN ('oravarcharbyte','oracharbyte','raw') AND pg_attribute.atttypmod > 4
      THEN pg_attribute.atttypmod - 4
    WHEN pg_type.typname IN ('oravarcharchar','oracharchar','varchar','bpchar') AND pg_attribute.atttypmod > 4
      THEN (pg_attribute.atttypmod - 4) * pg_catalog.pg_encoding_max_length(
            (SELECT d.encoding FROM pg_catalog.pg_database d WHERE d.datname = current_database()))
    WHEN pg_type.typname IN ('clob','blob') THEN 4000
    WHEN pg_type.typname = 'rowid' THEN 10
    WHEN pg_attribute.atttypid = 'pg_catalog.int2'::pg_catalog.regtype THEN 2
    WHEN pg_attribute.atttypid = 'pg_catalog.int4'::pg_catalog.regtype THEN 4
    WHEN pg_attribute.atttypid = 'pg_catalog.int8'::pg_catalog.regtype THEN 8
    WHEN pg_attribute.atttypid = 'pg_catalog.float4'::pg_catalog.regtype THEN 4
    WHEN pg_attribute.atttypid = 'pg_catalog.float8'::pg_catalog.regtype THEN 8
    WHEN pg_attribute.atttypid = 'pg_catalog.numeric'::pg_catalog.regtype THEN 22
    WHEN pg_type.typname IN ('text','xml','json','jsonb') THEN 4000
    WHEN pg_attribute.attlen > 0 THEN pg_attribute.attlen
    ELSE 0
  END::pg_catalog.numeric AS data_length,

  CASE
    WHEN pg_type.typname IN ('number','numeric') AND pg_attribute.atttypmod > 4
      THEN nullif(((pg_attribute.atttypmod - 4) >> 16) & 65535, 0)
    WHEN pg_type.typname = 'int2' THEN 5
    WHEN pg_type.typname = 'int4' THEN 10
    WHEN pg_type.typname = 'int8' THEN 19
    WHEN pg_type.typname IN ('float4','binary_float') THEN 63
    WHEN pg_type.typname IN ('float8','binary_double') THEN 126
    ELSE NULL
  END::pg_catalog.numeric AS data_precision,

  CASE
    WHEN pg_type.typname IN ('number','numeric') AND pg_attribute.atttypmod > 4
      THEN (((pg_attribute.atttypmod - 4) & 2047) # 1024) - 1024
    WHEN pg_type.typname IN ('int2','int4','int8') THEN 0
    ELSE NULL
  END::pg_catalog.numeric AS data_scale,

  CASE WHEN pg_attribute.attnotnull THEN 'N' ELSE 'Y' END::%1$s(1) AS nullable,
  def.adbin_text::%1$s(4000) AS data_default,
  NULL::pg_catalog.numeric AS num_distinct,
  NULL::sys.raw AS low_value,
  NULL::sys.raw AS high_value,
  NULL::pg_catalog.numeric AS density,

  CASE WHEN pg_class.reltuples >= 0
    THEN (pg_stats.null_frac * pg_class.reltuples)::pg_catalog.numeric
    ELSE NULL
  END AS num_nulls,

  NULL::pg_catalog.numeric AS num_buckets,
  pg_stat_get_last_analyze_time(pg_class.oid) AS last_analyzed,
  NULL::pg_catalog.numeric AS sample_size,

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
  END::pg_catalog.numeric AS char_col_decl_length,

  'YES'::%1$s(3) AS global_stats,
  'NO'::%1$s(3) AS user_stats,

  pg_stats.avg_width::pg_catalog.numeric AS avg_col_len,

  CASE
    WHEN pg_type.typname IN ('bpchar','varchar','oracharchar','oracharbyte','oravarcharchar','oravarcharbyte')
         AND pg_attribute.atttypmod > 4
      THEN pg_attribute.atttypmod - 4
    ELSE NULL
  END::pg_catalog.numeric AS char_length,

  CASE
    WHEN pg_type.typname IN ('oravarcharbyte','oracharbyte') THEN 'B'
    WHEN pg_type.typname IN ('oravarcharchar','oracharchar') THEN 'C'
    ELSE NULL
  END::%1$s(1) AS char_used,

  'NO'::%1$s(10) AS v80_fmt_image,
  'NO'::%1$s(10) AS data_upgraded,
  NULL::%1$s(10) AS histogram,

  def.adbin_blen::pg_catalog.numeric AS default_length,
  NULL::%1$s(128) AS collation,

  CASE WHEN pg_attribute.attidentity <> '' THEN 'YES' ELSE 'NO' END::%1$s(10) AS identity_column,
  'NO'::%1$s(3) AS default_on_null

FROM pg_catalog.pg_class
JOIN pg_catalog.pg_namespace ON pg_class.relnamespace = pg_namespace.oid
JOIN pg_catalog.pg_attribute ON pg_class.oid = pg_attribute.attrelid
-- Keep the declared name for display, but only use system type names
-- for the built-in type, size, precision and character mappings above.
JOIN (
  SELECT oid, typnamespace, typowner, typtype, typnotnull, typname AS declared_name,
         CASE WHEN typnamespace IN ('pg_catalog'::pg_catalog.regnamespace, 'sys'::pg_catalog.regnamespace)
              THEN typname END AS typname
  FROM pg_catalog.pg_type
) AS pg_type ON pg_type.oid = pg_attribute.atttypid

LEFT JOIN pg_catalog.pg_stats ON
  pg_stats.schemaname = pg_namespace.nspname
  AND pg_stats.tablename = pg_class.relname
  AND pg_stats.attname = pg_attribute.attname

LEFT JOIN LATERAL (
  SELECT
    pg_get_expr(adbin, adrelid) AS adbin_text,
    octet_length(pg_get_expr(adbin, adrelid)) AS adbin_blen
  FROM pg_catalog.pg_attrdef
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
  AND NOT pg_class.relispartition
	$view$, varchar2_type);
END
$$ LANGUAGE plpgsql;
