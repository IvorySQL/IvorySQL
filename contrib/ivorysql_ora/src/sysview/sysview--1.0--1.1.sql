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

DO $$
DECLARE
	varchar2_type text;
BEGIN
	/* Keep the view's existing VARCHAR2 byte or character semantics. */
	SELECT pg_catalog.format('%I.%I', n.nspname, t.typname) INTO STRICT varchar2_type
	FROM pg_catalog.pg_attribute a
	JOIN pg_catalog.pg_type t ON t.oid = a.atttypid
	JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace
	WHERE a.attrelid = 'sys.all_procedures'::pg_catalog.regclass
	  AND a.attname = 'owner';

	EXECUTE pg_catalog.format($view$
CREATE OR REPLACE VIEW sys.dba_procedures AS
SELECT
	sys.ora_case_trans(n.nspname::%1$s)::%1$s(128) AS owner,
	sys.ora_case_trans(p.proname::%1$s)::%1$s(128) AS object_name,
	NULL::%1$s(128) AS procedure_name,
	p.oid::%1$s(10)::sys.number AS object_id,
	1::sys.number AS subprogram_id,
	NULL::%1$s(40) AS overload,
	CASE
		WHEN p.prokind = 'p'
			THEN 'PROCEDURE'
		WHEN p.prokind = 'f'
			THEN 'FUNCTION'
		ELSE NULL
	END::%1$s(13) AS object_type,
	CASE
		WHEN p.prokind = 'a'
			THEN 'YES'
		ELSE 'NO'
	END::%1$s(3) AS aggregate,
	'NO'::%1$s(3) AS pipelined,
	NULL::%1$s(128) AS impltypowner,
	NULL::%1$s(128) AS impltypname,
	CASE
		WHEN p.proparallel = 'u'
			THEN 'NO'
		ELSE 'YES'
	END::%1$s(3) AS parallel,
	'NO'::%1$s(3) AS interface,
	CASE
		WHEN p.provolatile = 'i'
			THEN 'YES'
		ELSE 'NO'
	END::%1$s(3) AS deterministic,
	CASE
		WHEN p.prosecdef = 't'
			THEN 'DEFINER'
		ELSE 'CURRENT_USER'
	END::%1$s(12) AS authid,
	'NO'::%1$s(3) AS result_cache,
	0::%1$s(256) AS origin_con_id,
	'NULL'::%1$s(5) AS polymorphic,
	'NULL'::%1$s(6) AS sql_macro,
	NULL::%1$s(3) AS blockchain,
	NULL::%1$s(4000) AS blockchain_mandatory_votes
FROM pg_catalog.pg_proc AS p
JOIN pg_catalog.pg_namespace AS n
	ON p.pronamespace = n.oid
LEFT JOIN pg_catalog.pg_trigger AS t
	ON p.oid = t.tgfoid
WHERE t.oid IS NULL
  AND p.pronamespace != 'PG_CATALOG'::pg_catalog.regnamespace::oid
  AND p.pronamespace != 'PG_TOAST'::pg_catalog.regnamespace::oid
  AND p.pronamespace != 'INFORMATION_SCHEMA'::pg_catalog.regnamespace::oid
UNION ALL
SELECT
	sys.ora_case_trans(pg_catalog.pg_get_userbyid(p.proowner)::%1$s)::%1$s(128) AS owner,
	sys.ora_case_trans(t.tgname::%1$s)::%1$s(128) AS object_name,
	NULL::%1$s(128) AS procedure_name,
	t.oid::%1$s(10)::sys.number AS object_id,
	1::sys.number AS subprogram_id,
	NULL::%1$s(40) AS overload,
	'TRIGGER'::%1$s(13) AS object_type,
	'NO'::%1$s(3) AS aggregate,
	'NO'::%1$s(3) AS pipelined,
	NULL::%1$s(128) AS impltypowner,
	NULL::%1$s(128) AS impltypname,
	'NO'::%1$s(3) AS parallel,
	'NO'::%1$s(3) AS interface,
	'NO'::%1$s(3) AS deterministic,
	'DEFINER'::%1$s(12) AS authid,
	'NO'::%1$s(3) AS result_cache,
	0::%1$s(256) AS origin_con_id,
	NULL::%1$s(5) AS polymorphic,
	NULL::%1$s(6) AS sql_macro,
	NULL::%1$s(3) AS blockchain,
	NULL::%1$s(4000) AS blockchain_mandatory_votes
FROM pg_catalog.pg_trigger AS t
LEFT JOIN pg_catalog.pg_proc AS p
	ON t.tgfoid = p.oid
WHERE p.pronamespace != 'PG_CATALOG'::pg_catalog.regnamespace::oid
  AND p.pronamespace != 'PG_TOAST'::pg_catalog.regnamespace::oid
  AND p.pronamespace != 'INFORMATION_SCHEMA'::pg_catalog.regnamespace::oid
ORDER BY owner, object_id
	$view$, varchar2_type);

	EXECUTE pg_catalog.format($view$
CREATE OR REPLACE VIEW sys.all_procedures AS
SELECT
	sys.ora_case_trans(n.nspname::%1$s)::%1$s(128) AS owner,
	sys.ora_case_trans(p.proname::%1$s)::%1$s(128) AS object_name,
	NULL::%1$s(128) AS procedure_name,
	p.oid::%1$s(10)::sys.number AS object_id,
	1::sys.number AS subprogram_id,
	NULL::%1$s(40) AS overload,
	CASE
		WHEN p.prokind = 'p'
			THEN 'PROCEDURE'
		WHEN p.prokind = 'f'
			THEN 'FUNCTION'
		ELSE NULL
	END::%1$s(13) AS object_type,
	CASE
		WHEN p.prokind = 'a'
			THEN 'YES'
		ELSE 'NO'
	END::%1$s(3) AS aggregate,
	'NO'::%1$s(3) AS pipelined,
	NULL::%1$s(128) AS impltypowner,
	NULL::%1$s(128) AS impltypname,
	CASE
		WHEN p.proparallel = 'u'
			THEN 'NO'
		ELSE 'YES'
	END::%1$s(3) AS parallel,
	'NO'::%1$s(3) AS interface,
	CASE
		WHEN p.provolatile = 'i'
			THEN 'YES'
		ELSE 'NO'
	END::%1$s(3) AS deterministic,
	CASE
		WHEN p.prosecdef = 't'
			THEN 'DEFINER'
		ELSE 'CURRENT_USER'
	END::%1$s(12) AS authid,
	'NO'::%1$s(3) AS result_cache,
	0::%1$s(256) AS origin_con_id,
	'NULL'::%1$s(5) AS polymorphic,
	'NULL'::%1$s(6) AS sql_macro,
	NULL::%1$s(3) AS blockchain,
	NULL::%1$s(4000) AS blockchain_mandatory_votes
FROM pg_catalog.pg_proc AS p
JOIN pg_catalog.pg_namespace AS n
	ON p.pronamespace = n.oid
LEFT JOIN pg_catalog.pg_trigger AS t
	ON p.oid = t.tgfoid
WHERE t.oid IS NULL
  AND p.pronamespace != 'PG_CATALOG'::pg_catalog.regnamespace::oid
  AND p.pronamespace != 'PG_TOAST'::pg_catalog.regnamespace::oid
  AND p.pronamespace != 'INFORMATION_SCHEMA'::pg_catalog.regnamespace::oid
  AND pg_catalog.has_schema_privilege(p.pronamespace, 'USAGE')
  AND pg_catalog.has_function_privilege(p.oid, 'EXECUTE')
UNION ALL
SELECT
	sys.ora_case_trans(pg_catalog.pg_get_userbyid(p.proowner)::%1$s)::%1$s(128) AS owner,
	sys.ora_case_trans(t.tgname::%1$s)::%1$s(128) AS object_name,
	NULL::%1$s(128) AS procedure_name,
	t.oid::%1$s(10)::sys.number AS object_id,
	1::sys.number AS subprogram_id,
	NULL::%1$s(40) AS overload,
	'TRIGGER'::%1$s(13) AS object_type,
	'NO'::%1$s(3) AS aggregate,
	'NO'::%1$s(3) AS pipelined,
	NULL::%1$s(128) AS impltypowner,
	NULL::%1$s(128) AS impltypname,
	'NO'::%1$s(3) AS parallel,
	'NO'::%1$s(3) AS interface,
	'NO'::%1$s(3) AS deterministic,
	'DEFINER'::%1$s(12) AS authid,
	'NO'::%1$s(3) AS result_cache,
	0::%1$s(256) AS origin_con_id,
	NULL::%1$s(5) AS polymorphic,
	NULL::%1$s(6) AS sql_macro,
	NULL::%1$s(3) AS blockchain,
	NULL::%1$s(4000) AS blockchain_mandatory_votes
FROM pg_catalog.pg_trigger AS t
LEFT JOIN pg_catalog.pg_proc AS p
	ON t.tgfoid = p.oid
WHERE p.pronamespace != 'PG_CATALOG'::pg_catalog.regnamespace::oid
  AND p.pronamespace != 'PG_TOAST'::pg_catalog.regnamespace::oid
  AND p.pronamespace != 'INFORMATION_SCHEMA'::pg_catalog.regnamespace::oid
  AND pg_catalog.has_schema_privilege(p.pronamespace, 'USAGE')
  AND pg_catalog.has_function_privilege(t.tgfoid, 'EXECUTE')
ORDER BY owner, object_id
	$view$, varchar2_type);
END
$$ LANGUAGE plpgsql;

GRANT SELECT ON sys.dba_procedures TO PUBLIC;
GRANT SELECT ON sys.all_procedures TO PUBLIC;
