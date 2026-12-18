/*
 * Do not drop the old OID or change its C return ABI: stored expressions
 * can still expect float8. New calls use NUMBER and retain the owner's
 * EXECUTE grant graph (including PUBLIC and delegated grantors).
 */
DO $upgrade$
DECLARE
    old_func record;
    new_acl pg_catalog.aclitem[];
    previous_acl pg_catalog.aclitem[];
    permission record;
    grantee_sql text;
    grantor_sql text;
    grants_added integer;
BEGIN
    SELECT proowner, COALESCE(proacl, pg_catalog.acldefault('f', proowner)) AS acl
      INTO STRICT old_func
      FROM pg_catalog.pg_proc
     WHERE oid = 'sys.months_between(sys.oradate,sys.oradate)'::pg_catalog.regprocedure;

    ALTER FUNCTION sys.months_between(sys.oradate,sys.oradate)
        RENAME TO _months_between_float8;
    CREATE FUNCTION sys.months_between(sys.oradate,sys.oradate)
        RETURNS sys.number AS 'MODULE_PATHNAME', 'months_between_number'
        LANGUAGE C STRICT PARALLEL SAFE IMMUTABLE;
    EXECUTE pg_catalog.format('ALTER FUNCTION sys.months_between(sys.oradate,sys.oradate) OWNER TO %I',
                              pg_catalog.pg_get_userbyid(old_func.proowner));

    SELECT COALESCE(proacl, pg_catalog.acldefault('f', proowner)) INTO STRICT new_acl
      FROM pg_catalog.pg_proc
     WHERE oid = 'sys.months_between(sys.oradate,sys.oradate)'::pg_catalog.regprocedure;

    IF new_acl IS DISTINCT FROM old_func.acl THEN
        -- Start with no visible grants, including altered default grants.
        FOR permission IN SELECT DISTINCT grantor, grantee FROM pg_catalog.aclexplode(new_acl)
        LOOP
            grantee_sql := CASE WHEN permission.grantee = 0 THEN 'PUBLIC'
                ELSE pg_catalog.quote_ident(pg_catalog.pg_get_userbyid(permission.grantee)) END;
            grantor_sql := pg_catalog.quote_ident(pg_catalog.pg_get_userbyid(permission.grantor));
            EXECUTE pg_catalog.format(
                'REVOKE ALL ON FUNCTION sys.months_between(sys.oradate,sys.oradate) FROM %s GRANTED BY %s CASCADE',
                grantee_sql, grantor_sql);
        END LOOP;

        -- Restore owner-originated grants first, then each delegated layer
        -- as its grantor's own grant option becomes available.
        LOOP
            SELECT COALESCE(proacl, pg_catalog.acldefault('f', proowner)) INTO STRICT new_acl
              FROM pg_catalog.pg_proc
             WHERE oid = 'sys.months_between(sys.oradate,sys.oradate)'::pg_catalog.regprocedure;

            EXIT WHEN NOT EXISTS (
                SELECT * FROM pg_catalog.aclexplode(old_func.acl)
                EXCEPT
                SELECT * FROM pg_catalog.aclexplode(new_acl));
            grants_added := 0;
            FOR permission IN
                WITH missing AS (
                    SELECT * FROM pg_catalog.aclexplode(old_func.acl)
                    EXCEPT
                    SELECT * FROM pg_catalog.aclexplode(new_acl))
                SELECT * FROM missing
                 WHERE privilege_type = 'EXECUTE'
                   AND (grantor = old_func.proowner OR EXISTS (
                        SELECT 1 FROM pg_catalog.aclexplode(new_acl) AS g
                         WHERE g.grantee = missing.grantor AND g.is_grantable))
            LOOP
                grantee_sql := CASE WHEN permission.grantee = 0 THEN 'PUBLIC'
                    ELSE pg_catalog.quote_ident(pg_catalog.pg_get_userbyid(permission.grantee)) END;
                grantor_sql := pg_catalog.quote_ident(pg_catalog.pg_get_userbyid(permission.grantor));
                EXECUTE pg_catalog.format(
                    'GRANT EXECUTE ON FUNCTION sys.months_between(sys.oradate,sys.oradate) TO %s%s GRANTED BY %s',
                    grantee_sql, CASE WHEN permission.is_grantable THEN ' WITH GRANT OPTION' ELSE '' END,
                    grantor_sql);
                grants_added := grants_added + 1;
            END LOOP;
            IF grants_added = 0 THEN
                RAISE EXCEPTION 'could not preserve delegated MONTHS_BETWEEN privileges';
            END IF;
        END LOOP;
        IF EXISTS (
            SELECT * FROM pg_catalog.aclexplode(new_acl)
            EXCEPT
            SELECT * FROM pg_catalog.aclexplode(old_func.acl))
        THEN
            RAISE EXCEPTION 'unexpected privileges after MONTHS_BETWEEN upgrade';
        END IF;
    END IF;
END;
$upgrade$;
