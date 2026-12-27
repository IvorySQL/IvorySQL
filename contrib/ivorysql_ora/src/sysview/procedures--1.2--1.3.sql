/* Refresh all three dictionaries, including installations already at 1.2.
 * Keep the installed VARCHAR2 semantics even if nls_length_semantics changed.
 */
DO $$
DECLARE
	dictionary text;
	varchar2_type text;
	owner_column text;
	visible text;
	sort_keys text;
BEGIN
	FOREACH dictionary IN ARRAY ARRAY['dba_procedures', 'all_procedures', 'user_procedures']
	LOOP
		SELECT pg_catalog.format('%I.%I', n.nspname, t.typname) INTO STRICT varchar2_type
		FROM pg_catalog.pg_attribute a
		JOIN pg_catalog.pg_type t ON t.oid = a.atttypid
		JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace
		WHERE a.attrelid = ('sys.' || dictionary)::pg_catalog.regclass
		  AND a.attname = 'object_name';

		owner_column := pg_catalog.format(
			'sys.ora_case_trans(pg_catalog.pg_get_userbyid(p.proowner)::%1$s)::%1$s(128) AS owner,',
			varchar2_type);
		sort_keys := 'owner, object_id';
		IF dictionary = 'user_procedures' THEN
			owner_column := '';
			sort_keys := 'object_id';
			visible := 'pg_catalog.pg_get_userbyid(p.proowner) = current_user';
		ELSIF dictionary = 'all_procedures' THEN
			/* In the trigger arm p.oid is the trigger function's OID. */
			visible := 'pg_catalog.has_schema_privilege(p.pronamespace, ''USAGE'')
						AND pg_catalog.has_function_privilege(p.oid, ''EXECUTE'')';
		ELSE
			visible := 'true';
		END IF;

		EXECUTE pg_catalog.format($view$
CREATE OR REPLACE VIEW sys.%2$I AS
	SELECT
		%3$s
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
		AND %4$s
UNION ALL
	SELECT
		%3$s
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
		AND %4$s
ORDER BY
	%5$s
		$view$, varchar2_type, dictionary, owner_column, visible, sort_keys);
	END LOOP;
END
$$ LANGUAGE plpgsql;
