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

/* Update the argument type projections, retaining each installed view's filters and grants. */
DO $$
DECLARE
	shared_view regclass := pg_catalog.to_regclass('sys._ora_arguments');
	view_oid regclass;
	views regclass[];
	base_cases text;
	pls_type_oid oid;
	view_definition text;
	updated_definition text;
	type_start integer;
	type_end integer;
	type_fields text;
	type_join text;
	field_name text;
	ref_alias text := CASE WHEN shared_view IS NULL THEN 'arg' ELSE 'a' END;
	view_options text;
	old_projection text;
	new_projection text;
	old_search_path text := pg_catalog.current_setting('search_path');
	old_length_semantics text := pg_catalog.current_setting('nls_length_semantics');
	old_compatible_mode text := pg_catalog.current_setting('ivorysql.compatible_mode');
	old_quote_all text := pg_catalog.current_setting('quote_all_identifiers');
BEGIN
	/* Before package support, all three views had their own projection. */
	IF shared_view IS NULL THEN
		views := ARRAY['sys.dba_arguments'::regclass, 'sys.all_arguments'::regclass,
					   'sys.user_arguments'::regclass];
	ELSE
		views := ARRAY[shared_view];
	END IF;
	PERFORM pg_catalog.set_config('ivorysql.compatible_mode', 'pg', true);
	PERFORM pg_catalog.set_config('search_path', 'pg_catalog', true);
	PERFORM pg_catalog.set_config('quote_all_identifiers', 'off', true);
	FOREACH view_oid IN ARRAY views
	LOOP
		SELECT a.atttypid INTO STRICT pls_type_oid
		FROM pg_catalog.pg_attribute a
		WHERE a.attrelid = view_oid AND a.attname = 'pls_type' AND NOT a.attisdropped;
		IF pls_type_oid = 'sys.oravarcharbyte'::pg_catalog.regtype THEN
			PERFORM pg_catalog.set_config('nls_length_semantics', 'byte', true);
		ELSIF pls_type_oid = 'sys.oravarcharchar'::pg_catalog.regtype THEN
			PERFORM pg_catalog.set_config('nls_length_semantics', 'char', true);
		ELSE
			RAISE EXCEPTION 'cannot update %: unexpected PLS_TYPE type', view_oid;
		END IF;

		/* Early views used the type directly. Later DBA/ALL views also use ARG. */
		view_definition := pg_catalog.pg_get_viewdef(view_oid, true);
		IF shared_view IS NULL AND pg_catalog.strpos(view_definition, 'arg.pls_type') = 0 THEN
			base_cases := pg_catalog.format($expr$WHEN t.typtype = 'b'::"char" THEN sys.ora_case_trans(t.oid::regtype::%s(4000))$expr$,
				pls_type_oid::pg_catalog.regtype);
		ELSE
			base_cases := pg_catalog.format($expr$WHEN (t.typtype = 'b'::"char" OR t.typtype = 'c'::"char") AND %2$I.pls_type IS NOT NULL THEN sys.ora_case_trans(%2$I.pls_type::%1$s)
            WHEN t.typtype = 'b'::"char" AND %2$I.pls_type IS NULL THEN sys.ora_case_trans(t.oid::regtype::%1$s(4000))$expr$,
				pls_type_oid::pg_catalog.regtype,
				ref_alias);
		END IF;

		/* Only replace a recognized CASE, including the output alias. */
		old_projection := pg_catalog.format($expr$CASE
            %2$s
            WHEN t.typtype = 'd'::"char" AND t.typname = 'raw'::name THEN 'RAW'::%1$s
            WHEN t.typtype = 'd'::"char" AND t.typname = 'blob'::name THEN 'BLOB'::%1$s
            WHEN t.typtype = 'd'::"char" AND t.typname = 'clob'::name THEN 'CLOB'::%1$s
            WHEN t.typtype = 'd'::"char" AND t.typname = 'nclob'::name THEN 'CLOB'::%1$s
            WHEN t.typtype = 'd'::"char" AND t.typname = 'long'::name THEN 'LONG'::%1$s
            WHEN t.typtype = 'd'::"char" AND t.typname = 'long_raw'::name THEN 'LONG_RAW'::%1$s
            ELSE NULL::%1$s
        END::%1$s(30) AS pls_type,$expr$, pls_type_oid::pg_catalog.regtype, base_cases);
		new_projection := pg_catalog.format($expr$CASE
            %2$s
            ELSE NULL::%1$s
        END::%1$s(30) AS pls_type,$expr$, pls_type_oid::pg_catalog.regtype,
			pg_catalog.replace(base_cases, 'WHEN ', 'WHEN t.typcategory = ''N''::"char" AND '));
		IF pg_catalog.strpos(view_definition, old_projection) = 0 AND
		   pg_catalog.strpos(view_definition, new_projection) = 0 THEN
			RAISE EXCEPTION 'cannot update %: unexpected PLS_TYPE definition', view_oid;
		END IF;
		updated_definition := pg_catalog.replace(view_definition, old_projection, new_projection);

		/* Limit the name checks to DATA_TYPE through RADIX. Keep other uses
		 * of t.typname, including any view-specific filters, unchanged. */
		type_start := pg_catalog.strpos(updated_definition, ' AS data_level,');
		type_end := pg_catalog.strpos(updated_definition, ' AS radix,');
		IF type_start = 0 OR type_end <= type_start THEN
			RAISE EXCEPTION 'cannot update %: unexpected argument type fields', view_oid;
		END IF;
		type_fields := pg_catalog.substr(updated_definition, type_start, type_end - type_start);
		IF pg_catalog.strpos(type_fields, 'WHEN t.typname = ') > 0 THEN
			IF pg_catalog.regexp_count(updated_definition, 'LEFT JOIN pg_type t ON ') <> 1
			   OR pg_catalog.strpos(updated_definition, 't.builtin_name') <> 0 THEN
				RAISE EXCEPTION 'cannot update %: unexpected argument type join', view_oid;
			END IF;
			type_fields := pg_catalog.replace(type_fields, 'WHEN t.typname = ', 'WHEN t.builtin_name = ');
			updated_definition := pg_catalog.overlay(updated_definition, type_fields,
				type_start, type_end - type_start);
			updated_definition := pg_catalog.replace(updated_definition, 'LEFT JOIN pg_type t ON ',
				$join$LEFT JOIN (
					SELECT pgt.*,
					       CASE WHEN typnamespace IN ('pg_catalog'::regnamespace, 'sys'::regnamespace)
					                 AND typtype IN ('b', 'd') THEN typname END AS builtin_name
					FROM pg_catalog.pg_type pgt
				) t ON $join$);
		END IF;

		IF pg_catalog.strpos(type_fields, 'WHEN t.builtin_name = ') = 0
		   OR pg_catalog.strpos(type_fields, 't.typname') > 0 THEN
			RAISE EXCEPTION 'cannot update %: unexpected argument type fields', view_oid;
		END IF;

		/* Identify standalone composites by the argument OID. Match only
		 * known NULL or reference-type projections, including legacy views
		 * where the USER view had no reference-type information. */
		type_join := CASE WHEN shared_view IS NULL THEN ') t ON sq.data_type = t.oid'
		                  ELSE ') t ON t.oid = a.data_type' END;
		IF pg_catalog.strpos(updated_definition, 'obj.reltype = t.oid') = 0 THEN
			IF pg_catalog.array_length(pg_catalog.string_to_array(updated_definition, type_join), 1) <> 2
			   OR pg_catalog.strpos(updated_definition, 'obj.') > 0 THEN
				RAISE EXCEPTION 'cannot update %: unexpected object type join', view_oid;
			END IF;
			updated_definition := pg_catalog.replace(updated_definition, type_join, type_join ||
				$join$
				LEFT JOIN (
					SELECT c.reltype, c.relname::text COLLATE pg_catalog.default AS relname,
					       n.nspname::text COLLATE pg_catalog.default AS nspname
					FROM pg_catalog.pg_class c
					JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
					WHERE c.relkind = 'c' AND n.nspname NOT IN ('sys', 'information_schema')
					  AND n.nspname !~ '^pg_'
				) obj ON t.typtype = 'c' AND obj.reltype = t.oid$join$);
		END IF;

		FOREACH field_name IN ARRAY ARRAY['type_owner', 'type_name', 'type_object_type']
		LOOP
			base_cases := '';
			old_projection := pg_catalog.format('NULL::%s(128) AS %I,', pls_type_oid::regtype, field_name);
			IF field_name <> 'type_owner'
			   AND pg_catalog.strpos(updated_definition, 'WHEN ' || ref_alias || '.' || field_name || ' <> ') > 0 THEN
				base_cases := pg_catalog.format($expr$
            WHEN %1$I.%2$I <> '_NULL_'::text THEN sys.ora_case_trans(%1$I.%2$I::%3$s(4000))::%3$s(128)$expr$,
					ref_alias, field_name, pls_type_oid::regtype);
				old_projection := pg_catalog.format($expr$CASE%1$s
            ELSE NULL::%2$s
        END::%2$s(128) AS %3$I,$expr$, base_cases, pls_type_oid::regtype, field_name);
			END IF;
			new_projection := pg_catalog.format($expr$CASE
            WHEN obj.reltype IS NOT NULL THEN %1$s%2$s
            ELSE NULL::%3$s
        END::%3$s(128) AS %4$I,$expr$,
				pg_catalog.format(CASE field_name
					WHEN 'type_owner' THEN 'sys.ora_case_trans(obj.nspname::%s(4000))'
					WHEN 'type_name' THEN 'sys.ora_case_trans(obj.relname::%s(4000))'
					ELSE '''TYPE''::%s(4000)' END, pls_type_oid::regtype),
				base_cases, pls_type_oid::regtype, field_name);
			IF pg_catalog.strpos(updated_definition, old_projection) > 0 THEN
				updated_definition := pg_catalog.replace(updated_definition, old_projection, new_projection);
			ELSIF pg_catalog.strpos(updated_definition, new_projection) = 0 THEN
				RAISE EXCEPTION 'cannot update %: unexpected % definition', view_oid, field_name;
			END IF;
		END LOOP;

		IF updated_definition <> view_definition THEN
			SELECT pg_catalog.string_agg(pg_catalog.format('%I = %L', o.option_name, o.option_value), ', ')
			INTO view_options
			FROM pg_catalog.pg_class c
			CROSS JOIN LATERAL pg_catalog.pg_options_to_table(c.reloptions) o
			WHERE c.oid = view_oid;
			EXECUTE pg_catalog.format('CREATE OR REPLACE VIEW %s%s AS %s',
				view_oid,
				CASE WHEN view_options IS NULL THEN '' ELSE pg_catalog.format(' WITH (%s)', view_options) END,
				updated_definition);
		END IF;
	END LOOP;
	PERFORM pg_catalog.set_config('quote_all_identifiers', old_quote_all, true);
	PERFORM pg_catalog.set_config('nls_length_semantics', old_length_semantics, true);
	PERFORM pg_catalog.set_config('ivorysql.compatible_mode', old_compatible_mode, true);
	PERFORM pg_catalog.set_config('search_path', old_search_path, true);
END
$$ LANGUAGE plpgsql;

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
