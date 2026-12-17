DO $$
DECLARE
	varchar2_type text;
BEGIN
	/* Replace the view in place, preserving its original BYTE/CHAR types. */
	SELECT pg_catalog.format('%I.%I', n.nspname, t.typname) INTO STRICT varchar2_type
	FROM pg_catalog.pg_attribute a
	JOIN pg_catalog.pg_type t ON t.oid = a.atttypid
	JOIN pg_catalog.pg_namespace n ON n.oid = t.typnamespace
	WHERE a.attrelid = 'sys.v$session'::pg_catalog.regclass
	  AND a.attname = 'sql_id';

	EXECUTE pg_catalog.format($view$
CREATE OR REPLACE VIEW sys.v$session AS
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
	$view$, varchar2_type);
END
$$ LANGUAGE plpgsql;
