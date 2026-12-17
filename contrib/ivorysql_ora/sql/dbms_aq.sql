-- Test Oracle-compatible DBMS_AQ package (#1023)
\pset format unaligned

-- 1. Enqueue with priority ordering (lower priority number = higher priority)
DECLARE
	id_low VARCHAR2(64);
	id_high VARCHAR2(64);
	id_mid VARCHAR2(64);
	out_payload VARCHAR2(200);
	out_id VARCHAR2(64);
BEGIN
	dbms_aq.enqueue('orders_q', 'low-prio-order', id_low, priority => 10);
	dbms_aq.enqueue('orders_q', 'high-prio-order', id_high, priority => 1);
	dbms_aq.enqueue('orders_q', 'mid-prio-order', id_mid, priority => 5);

	RAISE NOTICE 'msgid_len_ok: %', (length(id_low) = 32 AND length(id_high) = 32 AND id_low <> id_high);

	-- BROWSE peeks highest priority without removing
	dbms_aq.dequeue('orders_q', out_payload, out_id, dequeue_mode => 1);
	RAISE NOTICE 'browse: % match_id=%', out_payload, (out_id = id_high);

	-- REMOVE consumes in strict priority order: 1 -> 5 -> 10
	dbms_aq.dequeue('orders_q', out_payload, out_id, dequeue_mode => 3);
	RAISE NOTICE 'remove1: %', out_payload;
	dbms_aq.dequeue('orders_q', out_payload, out_id, dequeue_mode => 3);
	RAISE NOTICE 'remove2: %', out_payload;

	-- REMOVE_NODATA consumes without returning payload
	dbms_aq.dequeue('orders_q', out_payload, out_id, dequeue_mode => 4);
	RAISE NOTICE 'remove_nodata_null: % match_id=%', (out_payload IS NULL), (out_id = id_low);
END;
/

-- 2. Correlation, consumer, and target_msgid filtering
DECLARE
	id1 VARCHAR2(64);
	id2 VARCHAR2(64);
	id3 VARCHAR2(64);
	out_payload VARCHAR2(200);
	out_id VARCHAR2(64);
BEGIN
	dbms_aq.enqueue('events_q', 'billing-msg', id1, correlation => 'BILLING_01', consumer_name => 'billing_svc');
	dbms_aq.enqueue('events_q', 'audit-msg', id2, correlation => 'AUDIT_01', consumer_name => 'audit_svc');
	dbms_aq.enqueue('events_q', 'direct-msg', id3, correlation => 'DIRECT_01');

	dbms_aq.dequeue('events_q', out_payload, out_id, correlation => 'AUDIT%');
	RAISE NOTICE 'by_corr: %', out_payload;

	dbms_aq.dequeue('events_q', out_payload, out_id, consumer_name => 'BILLING_SVC');
	RAISE NOTICE 'by_consumer: %', out_payload;

	dbms_aq.dequeue('events_q', out_payload, out_id, target_msgid => id3);
	RAISE NOTICE 'by_msgid: % match=%', out_payload, (out_id = id3);
END;
/

-- 3. Transactional atomicity: rolled-back enqueue does not persist
BEGIN;
DECLARE
	id_rb VARCHAR2(64);
BEGIN
	dbms_aq.enqueue('tx_q', 'rolled-back-msg', id_rb);
END;
/
ROLLBACK;

SELECT count(*) AS tx_q_remaining FROM sys.user_aq_messages WHERE queue_name = 'TX_Q';

-- 4. Expired message (expiration => 0) is skipped and marked EXPIRED
DECLARE
	id_exp VARCHAR2(64);
BEGIN
	dbms_aq.enqueue('exp_q', 'immediately-expired', id_exp, expiration => 0);
END;
/

\set VERBOSITY terse

-- Dequeue from expired-only queue raises ORA-25228
DECLARE
	out_payload VARCHAR2(200);
	out_id VARCHAR2(64);
BEGIN
	dbms_aq.dequeue('exp_q', out_payload, out_id);
END;
/

-- Invalid delay raises ORA-25205
DECLARE
	id_bad VARCHAR2(64);
BEGIN
	dbms_aq.enqueue('orders_q', 'bad-delay', id_bad, delay => -5);
END;
/

-- Invalid dequeue mode raises ORA-25232
DECLARE
	out_payload VARCHAR2(200);
	out_id VARCHAR2(64);
BEGIN
	dbms_aq.dequeue('orders_q', out_payload, out_id, dequeue_mode => 99);
END;
/

\set VERBOSITY default

SELECT queue_name, msg_state FROM sys.user_aq_messages WHERE queue_name = 'EXP_Q';

-- 5. Role isolation: ordinary user has isolated queue namespace
CREATE USER regress_aq_user;
SET SESSION AUTHORIZATION regress_aq_user;

SELECT count(*) AS isolated_msgs FROM sys.user_aq_messages;
DECLARE
	u_id VARCHAR2(64);
	u_payload VARCHAR2(200);
	u_out_id VARCHAR2(64);
BEGIN
	dbms_aq.enqueue('user_q', 'hello-aq', u_id);
	dbms_aq.dequeue('user_q', u_payload, u_out_id);
	RAISE NOTICE 'user_deq: % match=%', u_payload, (u_out_id = u_id);
END;
/
CALL dbms_aq.purge_queue('user_q');

RESET SESSION AUTHORIZATION;
DROP USER regress_aq_user;

-- 6. Clean up queues
CALL dbms_aq.purge_queue('orders_q');
CALL dbms_aq.purge_queue('events_q');
CALL dbms_aq.purge_queue('exp_q');
SELECT count(*) AS final_remaining FROM sys.user_aq_messages;
