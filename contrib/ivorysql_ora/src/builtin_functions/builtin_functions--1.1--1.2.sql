/*
 * Keep the old OIDs so that stored expressions retain their VARCHAR2 type.
 * Read the installed argument types to preserve VARCHAR2 length semantics.
 */
DO $upgrade$
DECLARE
    old_func record;
    signature text;
    new_acl pg_catalog.aclitem[];
    permission record;
    grantee_sql text;
    saved_case_switch text := pg_catalog.current_setting('ivorysql.enable_case_switch');
BEGIN
    /* Catalog names are already in their stored case. Re-parsing the
     * quoted owner or grantee must not select a different role. */
    PERFORM pg_catalog.set_config('ivorysql.enable_case_switch', 'off', true);

    FOR old_func IN
        SELECT p.proowner,
               COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner)) AS acl,
               (SELECT pg_catalog.string_agg(pg_catalog.format('%I.%I', n.nspname, t.typname),
                                             ', ' ORDER BY a.ord)
                  FROM pg_catalog.unnest(p.proargtypes) WITH ORDINALITY AS a(typid, ord)
                  JOIN pg_catalog.pg_type t ON t.oid = a.typid
                  JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace) AS arguments
        FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_depend d ON d.classid = 'pg_catalog.pg_proc'::pg_catalog.regclass
                                  AND d.objid = p.oid
                                  AND d.refclassid = 'pg_catalog.pg_extension'::pg_catalog.regclass
                                  AND d.deptype = 'e'
        JOIN pg_catalog.pg_extension e ON e.oid = d.refobjid
        WHERE e.extname = 'ivorysql_ora'
          AND p.pronamespace = 'sys'::pg_catalog.regnamespace
          AND p.proname = 'regexp_instr'
          AND p.prosrc = 'ora_regexp_instr'
    LOOP
        signature := pg_catalog.format('sys.regexp_instr(%s)', old_func.arguments);
        EXECUTE pg_catalog.format('ALTER FUNCTION %s RENAME TO _regexp_instr_varchar2', signature);
        EXECUTE pg_catalog.format($create$
            CREATE FUNCTION %s RETURNS sys.number
            AS 'MODULE_PATHNAME', 'ora_regexp_instr_number'
            LANGUAGE C PARALLEL SAFE STABLE
        $create$, signature);
        EXECUTE pg_catalog.format('ALTER FUNCTION %s OWNER TO %I', signature,
                                  pg_catalog.pg_get_userbyid(old_func.proowner));

        SELECT COALESCE(p.proacl, pg_catalog.acldefault('f', p.proowner))
        INTO STRICT new_acl
        FROM pg_catalog.pg_proc p WHERE p.oid = signature::pg_catalog.regprocedure;

        /* Carry over effective EXECUTE grants, including revocations of PUBLIC. */
        IF new_acl IS DISTINCT FROM old_func.acl THEN
            FOR permission IN SELECT DISTINCT grantee FROM pg_catalog.aclexplode(new_acl)
            LOOP
                grantee_sql := CASE WHEN permission.grantee = 0 THEN 'PUBLIC'
                    ELSE pg_catalog.quote_ident(pg_catalog.pg_get_userbyid(permission.grantee)) END;
                EXECUTE pg_catalog.format('REVOKE ALL ON FUNCTION %s FROM %s', signature, grantee_sql);
            END LOOP;
            FOR permission IN
                SELECT grantee, pg_catalog.bool_or(is_grantable) AS grantable
                FROM pg_catalog.aclexplode(old_func.acl)
                WHERE privilege_type = 'EXECUTE'
                GROUP BY grantee
            LOOP
                grantee_sql := CASE WHEN permission.grantee = 0 THEN 'PUBLIC'
                    ELSE pg_catalog.quote_ident(pg_catalog.pg_get_userbyid(permission.grantee)) END;
                EXECUTE pg_catalog.format('GRANT EXECUTE ON FUNCTION %s TO %s%s', signature,
                    grantee_sql, CASE WHEN permission.grantable THEN ' WITH GRANT OPTION' ELSE '' END);
            END LOOP;
        END IF;
    END LOOP;

    PERFORM pg_catalog.set_config('ivorysql.enable_case_switch', saved_case_switch, true);
END;
$upgrade$;

CREATE FUNCTION sys.regexp_instr(pg_catalog.text, pg_catalog.text)
RETURNS sys.number
AS 'MODULE_PATHNAME', 'ora_regexp_instr_number'
LANGUAGE C PARALLEL SAFE STABLE;
