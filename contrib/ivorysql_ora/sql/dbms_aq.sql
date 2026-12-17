-- Test Oracle-compatible DBMS_AQ package (#1023)
\pset format unaligned

-- 1. Enqueue with priority + equal-priority FIFO ordering, NEXT_MESSAGE browse, and REMOVE/REMOVE_NODATA
DECLARE
	id_low VARCHAR2(64);
	id_high1 VARCHAR2(64);
	id_high2 VARCHAR2(64);
	out_payload VARCHAR2(200);
	out_id VARCHAR2(64);
BEGIN
	dbms_aq.enqueue('orders_q', 'low-prio-order', id_low, priority => 10);
	dbms_aq.enqueue('orders_q', 'high-prio-first', id_high1, priority => 1);
	dbms_aq.enqueue('orders_q', 'high-prio-second', id_high2, priority => 1);

	RAISE NOTICE 'msgid_len_ok: %', (length(id_low) = 32 AND length(id_high1) = 32 AND id_low <> id_high1);

	-- BROWSE with FIRST_MESSAGE then NEXT_MESSAGE walks in strict (priority, FIFO) order
	dbms_aq.dequeue('orders_q', out_payload, out_id, dequeue_mode => 1, navigation => 1);
	RAISE NOTICE 'browse1: % match_id=%', out_payload, (out_id = id_high1);
	dbms_aq.dequeue('orders_q', out_payload, out_id, dequeue_mode => 1, navigation => 3);
	RAISE NOTICE 'browse2: % match_id=%', out_payload, (out_id = id_high2);

	-- LOCKED mode succeeds and selects from FIRST_MESSAGE
	dbms_aq.dequeue('orders_q', out_payload, out_id, dequeue_mode => 2, navigation => 1);
	RAISE NOTICE 'locked: % match_id=%', out_payload, (out_id = id_high1);

	-- REMOVE consumes in strict (priority, FIFO) order
	dbms_aq.dequeue('orders_q', out_payload, out_id, dequeue_mode => 3, navigation => 1);
	RAISE NOTICE 'remove1: %', out_payload;
	dbms_aq.dequeue('orders_q', out_payload, out_id, dequeue_mode => 3);
	RAISE NOTICE 'remove2: %', out_payload;

	-- REMOVE_NODATA consumes without returning payload
	dbms_aq.dequeue('orders_q', out_payload, out_id, dequeue_mode => 4);
	RAISE NOTICE 'remove_nodata_null: % match_id=%', (out_payload IS NULL), (out_id = id_low);
END;
/

-- 2. Standard Oracle record-option overloads + correlation/consumer/target_msgid filtering
DECLARE
	enq_opt sys.aq_enqueue_options_t;
	deq_opt sys.aq_dequeue_options_t;
	enq_props sys.aq_message_properties_t;
	deq_props sys.aq_message_properties_t;
	id1 VARCHAR2(64);
	id2 VARCHAR2(64);
	id3 VARCHAR2(64);
	out_payload VARCHAR2(200);
	out_id VARCHAR2(64);
BEGIN
	enq_props.priority := 2;
	enq_props.delay := 0;
	enq_props.expiration := -1;
	enq_props.correlation := 'BILLING_01';
	enq_props.consumer_name := 'billing_svc';
	dbms_aq.enqueue('events_q', enq_opt, enq_props, 'billing-msg', id1);

	dbms_aq.enqueue('events_q', 'audit-msg', id2, correlation => 'AUDIT_01', consumer_name => 'audit_svc');
	dbms_aq.enqueue('events_q', 'direct-msg', id3, correlation => 'DIRECT_01');

	deq_opt.dequeue_mode := 3;
	deq_opt.navigation := 1;
	deq_opt.correlation := 'AUDIT%';
	dbms_aq.dequeue('events_q', deq_opt, deq_props, out_payload, out_id);
	RAISE NOTICE 'by_corr: % prio=%', out_payload, deq_props.priority;

	dbms_aq.dequeue('events_q', out_payload, out_id, consumer_name => 'BILLING_SVC', navigation => 1);
	RAISE NOTICE 'by_consumer: %', out_payload;

	dbms_aq.dequeue('events_q', out_payload, out_id, target_msgid => id3);
	RAISE NOTICE 'by_msgid: % match=%', out_payload, (out_id = id3);
END;
/

-- 3. Delayed message reports WAITING in view and can be dequeued early by explicit target_msgid
DECLARE
	id_delay VARCHAR2(64);
	out_payload VARCHAR2(200);
	out_id VARCHAR2(64);
	v_state VARCHAR2(32);
BEGIN
	dbms_aq.enqueue('delay_q', 'future-msg', id_delay, delay => 3600);
	SELECT msg_state INTO v_state FROM sys.user_aq_messages WHERE msgid = id_delay;
	RAISE NOTICE 'delayed_state: %', v_state;

	dbms_aq.dequeue('delay_q', out_payload, out_id, target_msgid => id_delay);
	RAISE NOTICE 'explicit_override: % match=%', out_payload, (out_id = id_delay);
END;
/

-- 4. Transactional atomicity: rolled-back enqueue AND rolled-back REMOVE dequeue
BEGIN;
DECLARE
	id_rb VARCHAR2(64);
BEGIN
	dbms_aq.enqueue('tx_q', 'rolled-back-enq', id_rb);
END;
/
ROLLBACK;
SELECT count(*) AS tx_enq_remaining FROM sys.user_aq_messages WHERE queue_name = 'TX_Q';

DECLARE
	id_keep VARCHAR2(64);
BEGIN
	dbms_aq.enqueue('tx_q', 'kept-after-deq-rollback', id_keep);
END;
/

BEGIN;
DECLARE
	p VARCHAR2(200);
	m VARCHAR2(64);
BEGIN
	dbms_aq.dequeue('tx_q', p, m, dequeue_mode => 3, navigation => 1);
END;
/
ROLLBACK;

DECLARE
	p VARCHAR2(200);
	m VARCHAR2(64);
BEGIN
	dbms_aq.dequeue('tx_q', p, m, dequeue_mode => 3, navigation => 1);
	RAISE NOTICE 'after_deq_rollback: %', p;
END;
/

-- 5. Expired message (expiration => 0) is skipped and reported EXPIRED
DECLARE
	id_exp VARCHAR2(64);
BEGIN
	dbms_aq.enqueue('exp_q', 'immediately-expired', id_exp, expiration => 0);
END;
/

\set VERBOSITY terse

DECLARE
	out_payload VARCHAR2(200);
	out_id VARCHAR2(64);
BEGIN
	dbms_aq.dequeue('exp_q', out_payload, out_id);
END;
/

DECLARE
	id_bad VARCHAR2(64);
BEGIN
	dbms_aq.enqueue('orders_q', 'bad-delay', id_bad, delay => -5);
END;
/

DECLARE
	out_payload VARCHAR2(200);
	out_id VARCHAR2(64);
BEGIN
	dbms_aq.dequeue('orders_q', out_payload, out_id, dequeue_mode => 99);
END;
/

\set VERBOSITY default

SELECT queue_name, msg_state FROM sys.user_aq_messages WHERE queue_name = 'EXP_Q';

-- 6. Role isolation: ordinary user has isolated queue namespace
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

-- 6b. deq_condition filtering, unsupported condition rejection, and NEXT_MESSAGE snapshot isolation
DECLARE
	deq_opt sys.aq_dequeue_options_t;
	deq_props sys.aq_message_properties_t;
	id_a VARCHAR2(64);
	id_b VARCHAR2(64);
	id_c VARCHAR2(64);
	out_payload VARCHAR2(200);
	out_id VARCHAR2(64);
BEGIN
	dbms_aq.enqueue('cond_q', 'msg-prio-1', id_a, priority => 1);
	dbms_aq.enqueue('cond_q', 'msg-prio-3', id_b, priority => 3);

	-- FIRST_MESSAGE snapshots [A(1), B(3)]; inserting C(2) afterward must not cut ahead of B(3)
	dbms_aq.dequeue('cond_q', out_payload, out_id, dequeue_mode => 1, navigation => 1);
	RAISE NOTICE 'snap_first: %', out_payload;

	dbms_aq.enqueue('cond_q', 'msg-prio-2-late', id_c, priority => 2);

	dbms_aq.dequeue('cond_q', out_payload, out_id, dequeue_mode => 1, navigation => 3);
	RAISE NOTICE 'snap_next: %', out_payload;

	-- deq_condition selects only priority = 2 without consuming priority = 1
	deq_opt.dequeue_mode := 3;
	deq_opt.navigation := 1;
	deq_opt.wait := 0;
	deq_opt.deq_condition := 'priority = 2';
	dbms_aq.dequeue('cond_q', deq_opt, deq_props, out_payload, out_id);
	RAISE NOTICE 'cond_deq: % prio=%', out_payload, deq_props.priority;

	-- corrid <> 'billing' must NOT match messages with NULL correlation
	dbms_aq.enqueue('cond_q', 'msg-other-corr', id_c, priority => 5, correlation => 'other');
	deq_opt.deq_condition := 'corrid <> ''billing''';
	dbms_aq.dequeue('cond_q', deq_opt, deq_props, out_payload, out_id);
	RAISE NOTICE 'cond_neq_nonnull: % corr=%', out_payload, deq_props.correlation;
END;
/

-- 6c. Default REMOVE + NEXT_MESSAGE preserves initial snapshot across later higher-priority arrivals
DECLARE
	id_1 VARCHAR2(64);
	id_3 VARCHAR2(64);
	id_2 VARCHAR2(64);
	out_payload VARCHAR2(200);
	out_id VARCHAR2(64);
BEGIN
	dbms_aq.enqueue('snap_rm_q', 'rm-prio-1', id_1, priority => 1);
	dbms_aq.enqueue('snap_rm_q', 'rm-prio-3', id_3, priority => 3);

	dbms_aq.dequeue('snap_rm_q', out_payload, out_id);
	RAISE NOTICE 'rm_snap1: %', out_payload;

	dbms_aq.enqueue('snap_rm_q', 'rm-prio-2-late', id_2, priority => 2);

	dbms_aq.dequeue('snap_rm_q', out_payload, out_id);
	RAISE NOTICE 'rm_snap2: %', out_payload;

	dbms_aq.dequeue('snap_rm_q', out_payload, out_id);
	RAISE NOTICE 'rm_snap3: %', out_payload;
END;
/

\set VERBOSITY terse
DECLARE
	deq_opt sys.aq_dequeue_options_t;
	deq_props sys.aq_message_properties_t;
	out_payload VARCHAR2(200);
	out_id VARCHAR2(64);
BEGIN
	deq_opt.dequeue_mode := 3;
	deq_opt.navigation := 1;
	deq_opt.wait := 0;
	deq_opt.deq_condition := 'unsupported_expr(payload)';
	dbms_aq.dequeue('cond_q', deq_opt, deq_props, out_payload, out_id);
END;
/

DECLARE
	deq_opt sys.aq_dequeue_options_t;
	deq_props sys.aq_message_properties_t;
	out_payload VARCHAR2(200);
	out_id VARCHAR2(64);
BEGIN
	deq_opt.dequeue_mode := 3;
	deq_opt.navigation := 1;
	deq_opt.wait := -2;
	dbms_aq.dequeue('cond_q', deq_opt, deq_props, out_payload, out_id);
END;
/

DECLARE
	enq_opt sys.aq_enqueue_options_t;
	enq_props sys.aq_message_properties_t;
	out_id VARCHAR2(64);
BEGIN
	enq_opt.visibility := 99;
	dbms_aq.enqueue('cond_q', enq_opt, enq_props, 'bad-vis', out_id);
END;
/

DECLARE
	enq_opt sys.aq_enqueue_options_t;
	enq_props sys.aq_message_properties_t;
	out_id VARCHAR2(64);
BEGIN
	enq_opt.visibility := dbms_aq.IMMEDIATE;
	dbms_aq.enqueue('cond_q', enq_opt, enq_props, 'imm-vis', out_id);
END;
/

DECLARE
	deq_opt sys.aq_dequeue_options_t;
	deq_props sys.aq_message_properties_t;
	out_payload VARCHAR2(200);
	out_id VARCHAR2(64);
BEGIN
	deq_opt.visibility := dbms_aq.IMMEDIATE;
	deq_opt.wait := 0;
	dbms_aq.dequeue('cond_q', deq_opt, deq_props, out_payload, out_id);
END;
/
\set VERBOSITY default

-- Verify unsupported deq_condition did NOT consume any remaining READY messages (still 2: prio 1 & prio 3)
SELECT count(*) AS cond_q_ready_left FROM sys.user_aq_messages WHERE queue_name = 'COND_Q' AND msg_state = 'READY';

-- 7. Clean up queues
CALL dbms_aq.purge_queue('orders_q');
CALL dbms_aq.purge_queue('events_q');
CALL dbms_aq.purge_queue('delay_q');
CALL dbms_aq.purge_queue('tx_q');
CALL dbms_aq.purge_queue('exp_q');
CALL dbms_aq.purge_queue('cond_q');
CALL dbms_aq.purge_queue('snap_rm_q');
SELECT count(*) AS final_remaining FROM sys.user_aq_messages;
