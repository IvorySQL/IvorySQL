-- Test Oracle-compatible DBMS_AQADM package (#1024)
\pset format unaligned

-- 1. Create queue tables (single-consumer RAW and multi-consumer object type)
CREATE TYPE aqadm_event_t AS (topic varchar2(64), body varchar2(200));

CALL dbms_aqadm.create_queue_table(
	queue_table => 'orders_qt',
	queue_payload_type => 'RAW',
	sort_list => 'PRIORITY, ENQ_TIME',
	multiple_consumers => FALSE,
	comment => 'Single-consumer order queue table'
);

CALL dbms_aqadm.create_queue_table(
	queue_table => 'events_qt',
	queue_payload_type => 'aqadm_event_t',
	multiple_consumers => TRUE,
	message_grouping => 1,
	comment => 'Multi-consumer event queue table',
	secure => TRUE
);

SELECT queue_table, object_type, sort_order, recipients, message_grouping, user_comment, secure
FROM sys.user_queue_tables
ORDER BY queue_table;

-- 2. Create normal (with INFINITE = -1 retention) and exception queues
CALL dbms_aqadm.create_queue(
	queue_name => 'orders_q',
	queue_table => 'orders_qt',
	queue_type => 0,
	max_retries => 3,
	retry_delay => 10,
	retention_time => -1,
	comment => 'Main orders queue'
);

CALL dbms_aqadm.create_queue(
	queue_name => 'orders_exc_q',
	queue_table => 'orders_qt',
	queue_type => 1,
	comment => 'Exception queue'
);

CALL dbms_aqadm.create_queue(
	queue_name => 'events_q',
	queue_table => 'events_qt'
);

SELECT name, queue_table, queue_type, max_retries, retry_delay, enqueue_enabled, dequeue_enabled, retention, user_comment
FROM sys.user_queues
ORDER BY name;

-- 3. Start, alter (including INFINITE retention), and stop queues
CALL dbms_aqadm.start_queue(queue_name => 'orders_q');
CALL dbms_aqadm.start_queue(queue_name => 'orders_exc_q', enqueue => FALSE, dequeue => TRUE);
CALL dbms_aqadm.alter_queue(queue_name => 'orders_q', max_retries => 7, retention_time => -1, comment => 'Updated orders queue');

SELECT name, max_retries, enqueue_enabled, dequeue_enabled, retention, user_comment
FROM sys.user_queues
WHERE name IN ('ORDERS_Q', 'ORDERS_EXC_Q')
ORDER BY name;

-- 4. Multi-consumer subscriber management (both SYS.AQ$_AGENT and scalar overloads)
CALL dbms_aqadm.add_subscriber(
	queue_name => 'events_q',
	subscriber => ROW('billing_svc', 'billing.internal', 0)::sys.aq$_agent,
	rule => 'priority <= 3'
);
CALL dbms_aqadm.add_subscriber(queue_name => 'events_q', subscriber_name => 'audit_svc');

SELECT queue_name, subscriber_name, address, protocol, rule
FROM sys.user_queue_subscribers
ORDER BY queue_name, subscriber_name;

CALL dbms_aqadm.remove_subscriber(
	queue_name => 'events_q',
	subscriber => ROW('audit_svc', NULL, 0)::sys.aq$_agent
);

SELECT queue_name, subscriber_name, address, protocol, rule
FROM sys.user_queue_subscribers
ORDER BY queue_name, subscriber_name;

-- 5. Purge queue table
CALL dbms_aqadm.purge_queue_table(queue_table => 'orders_qt');

-- 6. Error handling checks (terse verbosity for deterministic output)
\set VERBOSITY terse

-- Duplicate queue table
CALL dbms_aqadm.create_queue_table(queue_table => 'orders_qt', queue_payload_type => 'RAW');

-- Non-existent payload type rejected
CALL dbms_aqadm.create_queue_table(queue_table => 'bad_type_qt', queue_payload_type => 'no_such_payload_type');

-- Exception queue cannot enable enqueue
CALL dbms_aqadm.start_queue(queue_name => 'orders_exc_q', enqueue => TRUE, dequeue => TRUE);

-- Running queue cannot be dropped before stopping
CALL dbms_aqadm.drop_queue(queue_name => 'orders_q');

-- Queue table with active queues cannot be dropped when force => FALSE
CALL dbms_aqadm.drop_queue_table(queue_table => 'orders_qt', force => FALSE);

-- Single-consumer queue rejects subscribers
CALL dbms_aqadm.add_subscriber(queue_name => 'orders_q', subscriber_name => 'invalid_sub');

-- Invalid negative retry count and retention < -1
CALL dbms_aqadm.alter_queue(queue_name => 'orders_q', max_retries => -1);
CALL dbms_aqadm.alter_queue(queue_name => 'orders_q', retention_time => -2);

\set VERBOSITY default

-- 7. Role isolation: ordinary user has isolated namespace and cannot alter another user's queues
CREATE USER regress_aqadm_user;
SET SESSION AUTHORIZATION regress_aqadm_user;

SELECT count(*) AS isolated_tables FROM sys.user_queue_tables;

\set VERBOSITY terse
CALL dbms_aqadm.stop_queue(queue_name => 'orders_q');
\set VERBOSITY default

CALL dbms_aqadm.create_queue_table(queue_table => 'user_qt', queue_payload_type => 'RAW');
CALL dbms_aqadm.create_queue(queue_name => 'user_q', queue_table => 'user_qt');
CALL dbms_aqadm.start_queue(queue_name => 'user_q');
SELECT name, enqueue_enabled, dequeue_enabled FROM sys.user_queues ORDER BY name;
CALL dbms_aqadm.stop_queue(queue_name => 'user_q');
CALL dbms_aqadm.drop_queue(queue_name => 'user_q');
CALL dbms_aqadm.drop_queue_table(queue_table => 'user_qt');

RESET SESSION AUTHORIZATION;
DROP USER regress_aqadm_user;

-- Confirm original owner's queue was untouched by cross-owner attempt
SELECT name, enqueue_enabled, dequeue_enabled FROM sys.user_queues WHERE name = 'ORDERS_Q';

-- 8. Clean teardown (stop + drop queue, and force drop queue table)
CALL dbms_aqadm.stop_queue(queue_name => 'orders_q');
CALL dbms_aqadm.drop_queue(queue_name => 'orders_q');
CALL dbms_aqadm.drop_queue_table(queue_table => 'orders_qt', force => TRUE);
CALL dbms_aqadm.drop_queue_table(queue_table => 'events_qt', force => TRUE);
DROP TYPE aqadm_event_t;

SELECT count(*) AS remaining_tables FROM sys.user_queue_tables;
SELECT count(*) AS remaining_queues FROM sys.user_queues;
SELECT count(*) AS remaining_subscribers FROM sys.user_queue_subscribers;
