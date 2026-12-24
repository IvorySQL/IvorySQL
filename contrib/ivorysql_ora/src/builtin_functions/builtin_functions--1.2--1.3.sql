/*
 * SYS_CONTEXT: look up the session and current user by role name.  Casting
 * the name to regrole re-parses it as an identifier, so it fails for role
 * names that are numeric ("12345" is read as an OID), mixed case, or not
 * valid identifiers ("app-user").
 */
DO $do$
DECLARE
	arg_a text;
	arg_b text;
	result_type text;
BEGIN
	/* Match the installed extension member, not a user-defined overload. */
	SELECT pg_catalog.format('sys.%I', a.typname),
		   pg_catalog.format('sys.%I', b.typname),
		   pg_catalog.format('%I.%I', n.nspname, r.typname)
	INTO STRICT arg_a, arg_b, result_type
	FROM pg_catalog.pg_proc p
	JOIN pg_catalog.pg_depend d ON d.classid = 'pg_catalog.pg_proc'::pg_catalog.regclass
		AND d.objid = p.oid AND d.deptype = 'e'
		AND d.refclassid = 'pg_catalog.pg_extension'::pg_catalog.regclass
	JOIN pg_catalog.pg_extension e ON e.oid = d.refobjid
	JOIN pg_catalog.pg_type a ON a.oid = p.proargtypes[0]
	JOIN pg_catalog.pg_type b ON b.oid = p.proargtypes[1]
	JOIN pg_catalog.pg_type r ON r.oid = p.prorettype
	JOIN pg_catalog.pg_namespace n ON n.oid = r.typnamespace
	WHERE e.extname = 'ivorysql_ora'
	  AND p.pronamespace = 'sys'::pg_catalog.regnamespace
	  AND p.proname = 'sys_context' AND p.pronargs = 2
	  AND a.typnamespace = p.pronamespace AND b.typnamespace = p.pronamespace
	  AND a.typname IN ('oravarcharbyte', 'oravarcharchar')
	  AND b.typname IN ('oravarcharbyte', 'oravarcharchar');

	EXECUTE pg_catalog.format($fn$
CREATE OR REPLACE FUNCTION sys.sys_context(a %1$s, b %2$s)
RETURNS %3$s AS $$
DECLARE
	res %3$s;
BEGIN
	IF upper(a) = 'USERENV' THEN
	  CASE upper(b)
		  WHEN 'CURRENT_SCHEMA' THEN
			SELECT current_schema() INTO res;
		  WHEN 'CURRENT_SCHEMAID' THEN
			SELECT current_schema()::regnamespace::oid INTO res;
		  WHEN 'SESSION_USER' THEN
			SELECT session_user INTO res;
		  WHEN 'SESSION_USERID' THEN
			SELECT oid INTO res FROM pg_catalog.pg_roles WHERE rolname = session_user;
		  WHEN 'PROXY_USER' THEN
			SELECT session_user INTO res;
		  WHEN 'PROXY_USERID' THEN
			SELECT oid INTO res FROM pg_catalog.pg_roles WHERE rolname = session_user;
		  WHEN 'CURRENT_USER' THEN
		    SELECT current_user INTO res;
		  WHEN 'CURRENT_USERID' THEN
			SELECT oid INTO res FROM pg_catalog.pg_roles WHERE rolname = current_user;
		  WHEN 'CURRENT_EDITION_NAME' THEN
			SELECT version() INTO res;
		  WHEN 'CLIENT_PROGRAM_NAME' THEN
			SELECT application_name INTO res FROM pg_stat_activity WHERE pid = pg_backend_pid();
		  WHEN 'IP_ADDRESS' THEN
		    SELECT client_addr INTO res FROM pg_stat_activity WHERE pid = pg_backend_pid();
		  WHEN 'HOST' THEN
			SELECT client_hostname INTO res FROM pg_stat_activity WHERE pid = pg_backend_pid();
		  WHEN 'ISDBA' THEN
			SELECT sys.get_isdba() INTO res;
		  WHEN 'LANGUAGE' THEN
			SELECT sys.get_language() INTO res;
		  WHEN 'LANG' THEN
			SELECT sys.get_lang() INTO res;
		  WHEN 'NLS_CURRENCY' THEN
			SELECT null INTO res;
		  WHEN 'NLS_DATE_FORMAT' THEN
			SELECT current_setting('nls_date_format') INTO res;
		  WHEN 'NLS_DATE_LANGUAGE' THEN
			SELECT null INTO res;
		  WHEN 'NLS_SORT' THEN
			SELECT null INTO res;
		  WHEN 'NLS_TERRITORY' THEN
			SELECT null INTO res;
		  WHEN 'ORACLE_HOME' THEN
			SELECT current_setting('data_directory') INTO res;
		  WHEN 'PLATFORM_SLASH' THEN
			SELECT
				CASE
					WHEN substring((SELECT setting FROM pg_settings WHERE name = 'data_directory') FROM 1 for 1) = '/' THEN 'LINUX'
					ELSE 'WINDOWS'
				END INTO res;
		  WHEN 'DB_NAME' THEN
			SELECT current_database() INTO res;
		  WHEN 'SESSION_DEFAULT_COLLATION' THEN
			SELECT null INTO res;
		  WHEN 'SID' THEN
			SELECT sys.get_sid() INTO res;
		  WHEN 'ACTION' THEN SELECT NULL INTO res;
		  WHEN 'IS_APPLICATION_ROOT' THEN SELECT NULL INTO res;
		  WHEN 'IS_APPLICATION_PDB' THEN SELECT NULL INTO res;
		  WHEN 'AUDITED_CURSORID' THEN SELECT NULL INTO res;
		  WHEN 'AUTHENTICATED_IDENTITY' THEN SELECT NULL INTO res;
		  WHEN 'AUTHENTICATION_DATA' THEN SELECT NULL INTO res;
		  WHEN 'AUTHENTICATION_METHOD' THEN SELECT NULL INTO res;
		  WHEN 'BG_JOB_ID' THEN
			SELECT sys.get_bg_job_id() INTO res;
		  WHEN 'CDB_DOMAIN' THEN SELECT NULL INTO res;
		  WHEN 'CDB_NAME' THEN SELECT NULL INTO res;
		  WHEN 'CLIENT_IDENTIFIER' THEN SELECT NULL INTO res;
		  WHEN 'CLIENT_INFO' THEN
			SELECT sys.get_client_info() INTO res;
		  WHEN 'CON_ID' THEN SELECT NULL INTO res;
		  WHEN 'CON_NAME' THEN SELECT NULL INTO res;
		  WHEN 'CURRENT_BIND' THEN SELECT NULL INTO res;
		  WHEN 'CURRENT_EDITION_ID' THEN SELECT NULL INTO res;
		  WHEN 'CURRENT_SQL' THEN SELECT NULL INTO res;
		  WHEN 'CURRENT_SQL1' THEN SELECT NULL INTO res;
		  WHEN 'CURRENT_SQL2' THEN SELECT NULL INTO res;
		  WHEN 'CURRENT_SQL3' THEN SELECT NULL INTO res;
		  WHEN 'CURRENT_SQL4' THEN SELECT NULL INTO res;
		  WHEN 'CURRENT_SQL5' THEN SELECT NULL INTO res;
		  WHEN 'CURRENT_SQL6' THEN SELECT NULL INTO res;
		  WHEN 'CURRENT_SQL7' THEN SELECT NULL INTO res;
		  WHEN 'CURRENT_SQL_LENGTH' THEN SELECT NULL INTO res;
		  WHEN 'DATABASE_ROLE' THEN SELECT NULL INTO res;
		  WHEN 'DB_DOMAIN' THEN SELECT NULL INTO res;
		  WHEN 'DB_SUPPLEMENTAL_LOG_LEVEL' THEN SELECT NULL INTO res;
		  WHEN 'DB_UNIQUE_NAME' THEN SELECT NULL INTO res;
		  WHEN 'DBLINK_INFO' THEN SELECT NULL INTO res;
		  WHEN 'DRAIN_STATUS' THEN SELECT NULL INTO res;
		  WHEN 'ENTRYID' THEN
			SELECT sys.get_entryid() INTO res;
		  WHEN 'ENTERPRISE_IDENTITY' THEN SELECT NULL INTO res;
		  WHEN 'FG_JOB_ID' THEN
			SELECT sys.get_fg_job_id() INTO res;
		  WHEN 'GLOBAL_CONTEXT_MEMORY' THEN SELECT NULL INTO res;
		  WHEN 'GLOBAL_UID' THEN SELECT NULL INTO res;
		  WHEN 'IDENTIFICATION_TYPE' THEN SELECT NULL INTO res;
		  WHEN 'INSTANCE' THEN SELECT NULL INTO res;
		  WHEN 'INSTANCE_NAME' THEN SELECT NULL INTO res;
		  WHEN 'IS_APPLY_SERVER' THEN SELECT 'FALSE' INTO res;
		  WHEN 'IS_DG_ROLLING_UPGRADE' THEN SELECT 'FALSE' INTO res;
		  WHEN 'LDAP_SERVER_TYPE' THEN SELECT NULL INTO res;
		  WHEN 'MODULE' THEN SELECT NULL INTO res;
		  WHEN 'NETWORK_PROTOCOL' THEN SELECT NULL INTO res;
		  WHEN 'NLS_CALENDAR' THEN SELECT NULL INTO res;
		  WHEN 'OS_USER' THEN SELECT NULL INTO res;
		  WHEN 'POLICY_INVOKER' THEN SELECT NULL INTO res;
		  WHEN 'PROXY_ENTERPRISE_IDENTITY' THEN SELECT NULL INTO res;
		  WHEN 'SCHEDULER_JOB' THEN
			SELECT sys.get_scheduler_job() INTO res;
		  WHEN 'SERVER_HOST' THEN SELECT NULL INTO res;
		  WHEN 'SERVICE_NAME' THEN SELECT NULL INTO res;
		  WHEN 'SESSION_EDITION_ID' THEN SELECT NULL INTO res;
		  WHEN 'SESSION_EDITION_NAME' THEN SELECT NULL INTO res;
		  WHEN 'SESSIONID' THEN
			SELECT sys.get_sessionid() INTO res;
		  WHEN 'STATEMENTID' THEN SELECT NULL INTO res;
		  WHEN 'TERMINAL' THEN
			SELECT sys.get_terminal() INTO res;
		  WHEN 'UNIFIED_AUDIT_SESSIONID' THEN SELECT NULL INTO res;
		  ELSE
			RAISE EXCEPTION 'invalid USERENV parameter: %%', b;
	  END CASE;
	ELSIF upper(a) = 'SYS_SESSION_ROLES' THEN
		CASE upper(b)
			WHEN 'DBA' THEN
				SELECT sys.get_isdba() INTO res;
			WHEN 'LOGIN' THEN
				SELECT CASE WHEN rolcanlogin = 't' THEN 'TRUE' ELSE 'FALSE' END INTO res FROM pg_catalog.pg_roles WHERE rolname = current_user;
			WHEN 'CREATEROLE' THEN
				SELECT CASE WHEN rolcreaterole = 't' THEN 'TRUE' ELSE 'FALSE' END INTO res FROM pg_catalog.pg_roles WHERE rolname = current_user;
			WHEN 'CREATEDB' THEN
				SELECT CASE WHEN rolcreatedb = 't' THEN 'TRUE' ELSE 'FALSE' END INTO res FROM pg_catalog.pg_roles WHERE rolname = current_user;
			ELSE
				RAISE EXCEPTION 'invalid SYS_SESSION_ROLES parameter: %%', b;
		END CASE;
	ELSE
	  /* Custom namespace: read DBMS_SESSION application context first,
	   * then fall back to a GUC named <namespace>.<attribute>. */
	  SELECT sys.ora_dbms_session_get_context(a, b) INTO res;
	  IF res IS NULL THEN
	    SELECT current_setting(a||'.'||b, true) INTO res;
	  END IF;
	END IF;
	RETURN res;
END;
$$ LANGUAGE plisql SECURITY INVOKER
	$fn$, arg_a, arg_b, result_type);
END
$do$ LANGUAGE plpgsql;
