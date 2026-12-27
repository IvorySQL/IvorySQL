DO $$
DECLARE
	varchar2_type text;
	view_options text;
BEGIN
	/*
	 * ALTER VIEW SET/RESET takes AccessExclusiveLock.  Wait before reading
	 * the options without blocking readers of pg_stat_activity.
	 */
	LOCK TABLE sys.v$session IN ACCESS SHARE MODE;

	/* Replace the view in place, preserving its original BYTE/CHAR types. */
	SELECT pg_catalog.format('%I.%I', n.nspname, t.typname) INTO STRICT varchar2_type
	FROM pg_catalog.pg_attribute a
	JOIN pg_catalog.pg_type t ON t.oid = a.atttypid
	JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace
	WHERE a.attrelid = 'sys.v$session'::pg_catalog.regclass
	  AND a.attname = 'sql_id';

	/*
	 * CREATE OR REPLACE clears omitted options, including security_invoker.
	 * FOR SHARE rejects a stale catalog row under a fixed snapshot.
	 */
	SELECT pg_catalog.string_agg(
			pg_catalog.format('%I = %L', o.option_name, o.option_value), ', ')
	INTO view_options
	FROM (SELECT reloptions
		  FROM pg_catalog.pg_class
		  WHERE oid = 'sys.v$session'::pg_catalog.regclass
		  FOR SHARE) c
	CROSS JOIN LATERAL pg_catalog.pg_options_to_table(c.reloptions) o;

	IF view_options IS NOT NULL THEN
		view_options := ' WITH (' || view_options || ')';
	END IF;

	EXECUTE pg_catalog.format($view$
CREATE OR REPLACE VIEW sys.v$session%2$s AS
SELECT
	pid::sys.number AS sid,
	usename::%1$s(128) AS username,
	(CASE WHEN state IN ('active', 'fastpath function call') THEN 'ACTIVE'
	      ELSE 'INACTIVE' END)::%1$s(40) AS status,
	COALESCE(client_hostname, pg_catalog.host(client_addr), client_addr::text)::%1$s(128) AS machine,
	application_name::%1$s(256) AS program,
	(CASE WHEN backend_type = 'client backend' THEN 'USER'
	      ELSE 'BACKGROUND' END)::%1$s(30) AS type,
	backend_start AS logon_time,
	/* In other states pg_stat_activity describes the last statement. */
	CASE WHEN state = 'active' AND query_id IS NOT NULL THEN query_start END AS sql_exec_start,
	(CASE WHEN state = 'active' THEN query_id END)::%1$s(19) AS sql_id,
	query::%1$s(4000) AS sql_text,
	(pg_catalog.pg_blocking_pids(pid))[1]::sys.number AS blocking_session,
	wait_event::%1$s(64) AS event,
	wait_event_type::%1$s(64) AS wait_class,
	xact_start AS transaction_start,
	client_port::sys.number AS port
FROM pg_catalog.pg_stat_activity
	$view$, varchar2_type, view_options);
END
$$ LANGUAGE plpgsql;
