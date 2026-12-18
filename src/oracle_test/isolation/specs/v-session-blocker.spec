# Check that the Oracle-compatible activity view identifies a live waiter's
# blocker and clears it after the awaited lock is granted.
setup { CREATE TABLE session_lock (i integer); }
teardown { DROP TABLE session_lock; }

session holder
setup { SET application_name = 'v_session_holder'; BEGIN; }
step hold { LOCK TABLE session_lock IN ACCESS EXCLUSIVE MODE; }
step release { COMMIT; }

session waiter
setup { SET application_name = 'v_session_waiter'; }
step wait_for_table { SELECT count(*) FROM session_lock; }

session observer
step blocked {
  SELECT w.blocking_session = h.sid AS correct_blocker, w.wait_class = 'Lock' AS lock_wait
  FROM sys.v$session w, sys.v$session h
  WHERE w.program = 'v_session_waiter' AND h.program = 'v_session_holder';
}
step released {
  SELECT blocking_session IS NULL AS no_blocker FROM sys.v$session
  WHERE program = 'v_session_waiter';
}

permutation hold wait_for_table blocked release released
