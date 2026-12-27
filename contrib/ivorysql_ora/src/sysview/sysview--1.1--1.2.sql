DO $$
DECLARE
	varchar2_type text;
BEGIN
	/* Keep the view's existing VARCHAR2 byte or character semantics. */
	SELECT pg_catalog.format('%I.%I', n.nspname, t.typname) INTO STRICT varchar2_type
	FROM pg_catalog.pg_attribute a
	JOIN pg_catalog.pg_type t ON t.oid = a.atttypid
	JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace
	WHERE a.attrelid = 'sys.user_source'::pg_catalog.regclass
	  AND a.attname = 'name';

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
  AND pg_catalog.pg_get_userbyid(p.proowner) = current_user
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
WHERE pg_catalog.pg_get_userbyid(p.pkgowner) = current_user
	$view$, varchar2_type);
END
$$ LANGUAGE plpgsql;

/*
 * USER_PROCEDURES and USER_CONS_COLUMNS: match the owner by role name.
 * Casting CURRENT_USER to regrole re-parses the name as an identifier, so
 * it fails for role names that are numeric ("12345" is read as an OID),
 * mixed case, or not valid identifiers ("app-user").
 */
DO $$
DECLARE
	varchar2_type text;
BEGIN
	/* Keep the views' existing VARCHAR2 byte or character semantics. */
	SELECT pg_catalog.format('%I.%I', n.nspname, t.typname) INTO STRICT varchar2_type
	FROM pg_catalog.pg_attribute a
	JOIN pg_catalog.pg_type t ON t.oid = a.atttypid
	JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace
	WHERE a.attrelid = 'sys.user_procedures'::pg_catalog.regclass
	  AND a.attname = 'object_name';

	EXECUTE pg_catalog.format($view$
CREATE OR REPLACE VIEW sys.user_procedures AS
	SELECT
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
	FROM
		pg_catalog.pg_proc AS p
	LEFT JOIN pg_catalog.pg_trigger AS t
		ON p.oid = t.tgfoid
	WHERE
		t.oid IS NULL
		AND p.pronamespace != 'pg_catalog'::pg_catalog.regnamespace::oid
		AND p.pronamespace != 'pg_toast'::pg_catalog.regnamespace::oid
		AND p.pronamespace != 'information_schema'::pg_catalog.regnamespace::oid
		AND pg_catalog.pg_get_userbyid(p.proowner) = current_user
UNION ALL
	SELECT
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
	FROM
		pg_catalog.pg_trigger AS t
		LEFT JOIN pg_catalog.pg_proc AS p
			ON t.tgfoid = p.oid
	WHERE
		t.tgparentid = 0
		AND p.pronamespace != 'pg_catalog'::pg_catalog.regnamespace::oid
		AND p.pronamespace != 'pg_toast'::pg_catalog.regnamespace::oid
		AND p.pronamespace != 'information_schema'::pg_catalog.regnamespace::oid
		AND pg_catalog.pg_get_userbyid(p.proowner) = current_user
ORDER BY
	object_id
	$view$, varchar2_type);

	EXECUTE pg_catalog.format($view$
CREATE OR REPLACE VIEW sys.user_cons_columns AS
	SELECT
		sys.ora_case_trans(pg_catalog.pg_get_userbyid(c.relowner)::%1$s)::%1$s(128) AS owner,
		sys.ora_case_trans(c.relname::%1$s)::%1$s(128) AS table_name,
		sys.ora_case_trans(con.conname::%1$s)::%1$s(128) AS constraint_name,
		sys.ora_case_trans(att.attname::%1$s)::%1$s(128) AS column_name,
		pg_catalog.array_position(con.conkey, att.attnum)::sys.number AS position
	FROM
		pg_catalog.pg_constraint AS con
	JOIN pg_catalog.pg_class AS c
		ON con.conrelid = c.oid
	JOIN pg_catalog.pg_attribute AS att
		ON att.attrelid = c.oid
		AND att.attnum = ANY(con.conkey)
	WHERE
		pg_catalog.pg_get_userbyid(c.relowner) = current_user
		AND c.relnamespace != 'pg_catalog'::pg_catalog.regnamespace::oid
		AND c.relnamespace != 'pg_toast'::pg_catalog.regnamespace::oid
		AND c.relnamespace != 'information_schema'::pg_catalog.regnamespace::oid
ORDER BY
	table_name, constraint_name, column_name
	$view$, varchar2_type);
END
$$ LANGUAGE plpgsql;
