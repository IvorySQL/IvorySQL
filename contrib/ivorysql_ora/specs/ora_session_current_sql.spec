# An idle pooled connection retains its last query in pg_stat_activity.
session client
setup
{
  SET application_name = 'session_current_sql_client';
  SET compute_query_id = on;
}
step finished { SELECT 1 AS result; }
step begin_tx { BEGIN; }
step end_tx { ROLLBACK; }

session monitor
setup { SET compute_query_id = on; }
step observe_client
{
  SELECT a.state, a.query_id IS NOT NULL AS last_id,
         v.sql_id IS NULL AS no_current_id,
         v.sql_exec_start IS NULL AS no_current_start
  FROM sys.v$session v JOIN pg_catalog.pg_stat_activity a ON v.sid = a.pid
  WHERE a.application_name = 'session_current_sql_client';
}
step observe_self
{
  SELECT sql_id IS NOT NULL AS has_id, sql_exec_start IS NOT NULL AS has_start
  FROM sys.v$session WHERE sid = pg_backend_pid();
}
step disable_id { SET compute_query_id = off; }

permutation finished observe_client begin_tx finished observe_client end_tx observe_self disable_id observe_self
