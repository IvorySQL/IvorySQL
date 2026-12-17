/*-------------------------------------------------------------------------
 * Copyright 2026 IvorySQL Global Development Team
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 *
 * dbms_aq--1.0.sql
 *
 * Oracle-compatible DBMS_AQ package (Advanced Queuing runtime operations):
 * ENQUEUE, DEQUEUE, and PURGE_QUEUE with both standard Oracle record-option
 * overloads (aq_enqueue_options_t / aq_dequeue_options_t /
 * aq_message_properties_t) and scalar convenience overloads, priority + FIFO
 * ordering, lock-free BROWSE, FOR UPDATE SKIP LOCKED claiming, NEXT_MESSAGE
 * cursor navigation, clock_timestamp() operation-time delay/expiration,
 * and security-barrier user-scoped visibility.
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_aq/dbms_aq--1.0.sql
 *
 *-------------------------------------------------------------------------
 */

CREATE SEQUENCE sys.aq_msg_seq;

CREATE TABLE sys.aq_messages (
	msg_seq			bigint NOT NULL DEFAULT nextval('sys.aq_msg_seq') PRIMARY KEY,
	msgid			text COLLATE "c" NOT NULL UNIQUE,
	owner			name NOT NULL,
	queue_name		text COLLATE "c" NOT NULL,
	payload			text COLLATE "c",
	priority		int NOT NULL DEFAULT 1,
	delay			int NOT NULL DEFAULT 0 CHECK (delay >= 0),
	expiration		int NOT NULL DEFAULT -1 CHECK (expiration >= -1),
	correlation		text COLLATE "c",
	consumer_name	text COLLATE "c",
	state			int NOT NULL DEFAULT 0 CHECK (state IN (0, 1, 2, 3)),
	enq_time		timestamptz NOT NULL DEFAULT clock_timestamp(),
	available_at	timestamptz NOT NULL DEFAULT clock_timestamp(),
	expires_at		timestamptz,
	deq_time		timestamptz
);

CREATE INDEX aq_messages_dequeue_idx
	ON sys.aq_messages (owner, queue_name, state, priority, msg_seq);

-- Register storage catalog and sequence for pg_dump preservation
SELECT pg_catalog.pg_extension_config_dump('sys.aq_messages', '');
SELECT pg_catalog.pg_extension_config_dump('sys.aq_msg_seq', '');

-- Oracle-compatible AQ option and property record types
CREATE TYPE sys.aq_enqueue_options_t AS (
	visibility			integer,
	relative_msgid		text,
	sequence_deviation	integer,
	transformation		text,
	delivery_mode		integer
);

CREATE TYPE sys.aq_dequeue_options_t AS (
	consumer_name		text,
	dequeue_mode		integer,
	navigation			integer,
	visibility			integer,
	wait				integer,
	msgid				text,
	correlation			text,
	deq_condition		text,
	transformation		text,
	delivery_mode		integer
);

CREATE TYPE sys.aq_message_properties_t AS (
	priority			integer,
	delay				integer,
	expiration			integer,
	correlation			text,
	attempts			integer,
	exception_queue		text,
	enqueue_time		timestamptz,
	state				integer,
	consumer_name		text
);

CREATE TYPE sys.ora_dbms_aq_dequeue_result AS (
	msgid				text,
	payload				text,
	priority			integer,
	delay				integer,
	expiration			integer,
	correlation			text,
	enqueue_time		timestamptz,
	state				integer,
	consumer_name		text
);

-- Read-only security-barrier view scoped to session_user (matches mutation helpers)
CREATE VIEW sys.user_aq_messages WITH (security_barrier = true) AS
SELECT
	msgid,
	queue_name,
	payload,
	priority,
	delay,
	expiration,
	correlation,
	consumer_name,
	CASE
		WHEN state = 0 AND expires_at IS NOT NULL AND expires_at <= clock_timestamp() THEN 'EXPIRED'
		WHEN state = 0 AND available_at > clock_timestamp() THEN 'WAITING'
		WHEN state = 0 THEN 'READY'
		WHEN state = 1 THEN 'WAITING'
		WHEN state = 2 THEN 'PROCESSED'
		WHEN state = 3 THEN 'EXPIRED'
	END AS msg_state,
	enq_time,
	deq_time
FROM sys.aq_messages
WHERE owner = session_user;

GRANT SELECT ON sys.user_aq_messages TO PUBLIC;

-- Helper: normalize queue/consumer identifier with explicit C collation
CREATE FUNCTION sys.ora_dbms_aq_normalize_name(raw_name text, label text)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	trimmed text;
	inner_name text;
BEGIN
	IF raw_name IS NULL THEN
		RAISE EXCEPTION 'ORA-25200: invalid value NULL, % should be non-empty', label
			USING ERRCODE = '22023';
	END IF;

	trimmed := btrim(raw_name);
	IF length(trimmed) = 0 THEN
		RAISE EXCEPTION 'ORA-25200: invalid value "", % should be non-empty', label
			USING ERRCODE = '22023';
	END IF;

	IF left(trimmed, 1) = '"' AND right(trimmed, 1) = '"' AND length(trimmed) >= 2 THEN
		inner_name := substr(trimmed, 2, length(trimmed) - 2);
		IF length(btrim(inner_name)) = 0 THEN
			RAISE EXCEPTION 'ORA-25200: invalid quoted identifier for %', label
				USING ERRCODE = '22023';
		END IF;
		IF octet_length(inner_name) > 128 THEN
			RAISE EXCEPTION 'ORA-25200: identifier too long for %', label
				USING ERRCODE = '22023';
		END IF;
		RETURN inner_name;
	END IF;

	IF octet_length(trimmed) > 128 THEN
		RAISE EXCEPTION 'ORA-25200: identifier too long for %', label
			USING ERRCODE = '22023';
	END IF;

	RETURN pg_catalog.upper(trimmed COLLATE pg_catalog.U&"C");
END;
$func$;

-- ENQUEUE implementation (operation-time clock_timestamp())
CREATE FUNCTION sys.ora_dbms_aq_enqueue(
	p_queue_name text,
	p_payload text,
	p_priority int,
	p_delay int,
	p_expiration int,
	p_correlation text,
	p_consumer_name text
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_owner name := session_user;
	v_queue text;
	v_consumer text := NULL;
	v_priority int := COALESCE(p_priority, 1);
	v_delay int := COALESCE(p_delay, 0);
	v_expiration int := COALESCE(p_expiration, -1);
	v_seq bigint;
	v_msgid text;
	v_now timestamptz := clock_timestamp();
	v_avail timestamptz;
	v_exp timestamptz := NULL;
BEGIN
	v_queue := sys.ora_dbms_aq_normalize_name(p_queue_name, 'QUEUE_NAME');

	IF v_delay < 0 THEN
		RAISE EXCEPTION 'ORA-25205: invalid delay value %, must be non-negative', v_delay
			USING ERRCODE = '22023';
	END IF;

	IF v_expiration < -1 THEN
		RAISE EXCEPTION 'ORA-25205: invalid expiration value %, must be >= -1', v_expiration
			USING ERRCODE = '22023';
	END IF;

	IF p_consumer_name IS NOT NULL AND length(btrim(p_consumer_name)) > 0 THEN
		v_consumer := sys.ora_dbms_aq_normalize_name(p_consumer_name, 'CONSUMER_NAME');
	END IF;

	v_seq := nextval('sys.aq_msg_seq');
	v_msgid := pg_catalog.upper(md5(v_owner || ':' || v_queue || ':' || v_seq::text || ':' || v_now::text) COLLATE pg_catalog.U&"C");
	v_avail := v_now + make_interval(secs => v_delay);
	IF v_expiration >= 0 THEN
		v_exp := v_avail + make_interval(secs => v_expiration);
	END IF;

	INSERT INTO sys.aq_messages (
		msg_seq, msgid, owner, queue_name, payload, priority,
		delay, expiration, correlation, consumer_name, state,
		enq_time, available_at, expires_at
	)
	VALUES (
		v_seq, v_msgid, v_owner, v_queue, p_payload, v_priority,
		v_delay, v_expiration, p_correlation, v_consumer, 0,
		v_now, v_avail, v_exp
	);

	RETURN v_msgid;
END;
$func$;

-- DEQUEUE implementation:
--   - Uses clock_timestamp() for operation-time delay & expiry checks
--   - Never runs blocking UPDATE before selection
--   - Lock-free query in BROWSE mode; FOR UPDATE SKIP LOCKED in claim modes
--   - Explicit target_msgid overrides delay (matching Oracle)
--   - Tracks per-session (priority, msg_seq) cursor + initial snapshot membership
--     for NEXT_MESSAGE navigation so later arrivals do not cut ahead
--   - Supports wait (NO_WAIT / numeric seconds / FOREVER) and safe deq_condition
CREATE FUNCTION sys.ora_dbms_aq_dequeue(
	p_queue_name text,
	p_dequeue_mode int,
	p_navigation int,
	p_correlation text,
	p_consumer_name text,
	p_target_msgid text,
	p_wait int DEFAULT 0,
	p_deq_condition text DEFAULT NULL
)
RETURNS sys.ora_dbms_aq_dequeue_result
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_owner name := session_user;
	v_queue text;
	v_consumer text := NULL;
	v_mode int := COALESCE(p_dequeue_mode, 3);
	v_nav int := COALESCE(p_navigation, 3);
	v_wait int := COALESCE(p_wait, 0);
	v_target_msgid text := NULL;
	v_cond text := NULL;
	v_cond_match text[];
	v_cond_field text := NULL;
	v_cond_op text := NULL;
	v_cond_int int := NULL;
	v_cond_str text := NULL;
	v_now timestamptz := clock_timestamp();
	v_deadline timestamptz := NULL;
	v_cursor_key text;
	v_cursor_val text;
	v_snap_key text;
	v_snap_val text;
	v_snap_ids bigint[] := NULL;
	v_has_cursor boolean := false;
	v_last_prio int := 0;
	v_last_seq bigint := 0;
	v_seq bigint;
	v_res sys.ora_dbms_aq_dequeue_result;
BEGIN
	v_queue := sys.ora_dbms_aq_normalize_name(p_queue_name, 'QUEUE_NAME');

	IF v_mode NOT IN (1, 2, 3, 4) THEN
		RAISE EXCEPTION 'ORA-25232: invalid dequeue mode %', v_mode
			USING ERRCODE = '22023';
	END IF;

	IF v_nav NOT IN (1, 3) THEN
		RAISE EXCEPTION 'ORA-25233: invalid navigation mode %', v_nav
			USING ERRCODE = '22023';
	END IF;

	IF v_wait < -1 THEN
		RAISE EXCEPTION 'ORA-25205: invalid wait value %, must be >= -1', v_wait
			USING ERRCODE = '22023';
	END IF;

	IF p_deq_condition IS NOT NULL AND length(btrim(p_deq_condition)) > 0 THEN
		v_cond := btrim(p_deq_condition);
		v_cond_match := regexp_match(
			v_cond,
			'^(?:tab\.)?priority\s*(=|<>|!=|<=|>=|<|>)\s*(-?[0-9]+)$',
			'i'
		);
		IF v_cond_match IS NOT NULL THEN
			v_cond_field := 'priority';
			v_cond_op := v_cond_match[1];
			v_cond_int := v_cond_match[2]::int;
		ELSE
			v_cond_match := regexp_match(
				v_cond,
				'^(?:tab\.)?(?:corrid|correlation)\s*(=|<>|!=)\s*''([^'']*)''$',
				'i'
			);
			IF v_cond_match IS NOT NULL THEN
				v_cond_field := 'corrid';
				v_cond_op := v_cond_match[1];
				v_cond_str := v_cond_match[2];
			ELSE
				RAISE EXCEPTION 'ORA-25243: unsupported deq_condition: %', v_cond
					USING ERRCODE = '0A000';
			END IF;
		END IF;
	END IF;

	IF p_consumer_name IS NOT NULL AND length(btrim(p_consumer_name)) > 0 THEN
		v_consumer := sys.ora_dbms_aq_normalize_name(p_consumer_name, 'CONSUMER_NAME');
	END IF;

	IF p_target_msgid IS NOT NULL AND length(btrim(p_target_msgid)) > 0 THEN
		v_target_msgid := pg_catalog.upper(btrim(p_target_msgid) COLLATE pg_catalog.U&"C");
	END IF;

	v_cursor_key := 'ivorysql_ora.aq_cur_' || md5(v_owner || ':' || v_queue);
	v_snap_key := 'ivorysql_ora.aq_snap_' || md5(v_owner || ':' || v_queue);
	IF v_nav = 1 OR v_target_msgid IS NOT NULL THEN
		PERFORM set_config(v_cursor_key, '', false);
		PERFORM set_config(v_snap_key, '', false);
	ELSE
		v_cursor_val := current_setting(v_cursor_key, true);
		IF v_cursor_val IS NOT NULL AND position(':' IN v_cursor_val) > 0 THEN
			v_last_prio := split_part(v_cursor_val, ':', 1)::int;
			v_last_seq := split_part(v_cursor_val, ':', 2)::bigint;
			v_has_cursor := true;
			v_snap_val := current_setting(v_snap_key, true);
			IF v_snap_val IS NOT NULL AND length(v_snap_val) > 0 THEN
				v_snap_ids := string_to_array(v_snap_val, ',')::bigint[];
			END IF;
		END IF;
	END IF;

	IF v_wait > 0 THEN
		v_deadline := v_now + make_interval(secs => v_wait);
	END IF;

	LOOP
		v_now := clock_timestamp();

		IF v_nav = 1 AND v_target_msgid IS NULL AND v_mode IN (1, 2) THEN
			SELECT array_agg(m.msg_seq)
			INTO v_snap_ids
			FROM sys.aq_messages m
			WHERE m.owner = v_owner
				AND m.queue_name = v_queue
				AND m.state = 0
				AND m.available_at <= v_now
				AND (m.expires_at IS NULL OR m.expires_at > v_now)
				AND (p_correlation IS NULL OR m.correlation LIKE p_correlation)
				AND (v_consumer IS NULL OR m.consumer_name = v_consumer)
				AND (v_cond_field IS NULL
					OR (v_cond_field = 'priority' AND (
						(v_cond_op = '=' AND m.priority = v_cond_int) OR
						(v_cond_op IN ('<>', '!=') AND m.priority <> v_cond_int) OR
						(v_cond_op = '<' AND m.priority < v_cond_int) OR
						(v_cond_op = '<=' AND m.priority <= v_cond_int) OR
						(v_cond_op = '>' AND m.priority > v_cond_int) OR
						(v_cond_op = '>=' AND m.priority >= v_cond_int)))
					OR (v_cond_field = 'corrid' AND (
						(v_cond_op = '=' AND m.correlation = v_cond_str) OR
						(v_cond_op IN ('<>', '!=') AND m.correlation IS DISTINCT FROM v_cond_str))));
		END IF;

		IF v_mode = 1 THEN
			-- BROWSE: lock-free selection so other consumers are never blocked
			SELECT m.msg_seq, m.msgid, m.payload, m.priority, m.delay,
				   m.expiration, m.correlation, m.enq_time, m.state, m.consumer_name
			INTO v_seq, v_res.msgid, v_res.payload, v_res.priority, v_res.delay,
				 v_res.expiration, v_res.correlation, v_res.enqueue_time, v_res.state, v_res.consumer_name
			FROM sys.aq_messages m
			WHERE m.owner = v_owner
				AND m.queue_name = v_queue
				AND m.state = 0
				AND (v_target_msgid IS NOT NULL OR m.available_at <= v_now)
				AND (m.expires_at IS NULL OR m.expires_at > v_now)
				AND (p_correlation IS NULL OR m.correlation LIKE p_correlation)
				AND (v_consumer IS NULL OR m.consumer_name = v_consumer)
				AND (v_target_msgid IS NULL OR m.msgid = v_target_msgid)
				AND (v_snap_ids IS NULL OR m.msg_seq = ANY(v_snap_ids))
				AND (v_cond_field IS NULL
					OR (v_cond_field = 'priority' AND (
						(v_cond_op = '=' AND m.priority = v_cond_int) OR
						(v_cond_op IN ('<>', '!=') AND m.priority <> v_cond_int) OR
						(v_cond_op = '<' AND m.priority < v_cond_int) OR
						(v_cond_op = '<=' AND m.priority <= v_cond_int) OR
						(v_cond_op = '>' AND m.priority > v_cond_int) OR
						(v_cond_op = '>=' AND m.priority >= v_cond_int)))
					OR (v_cond_field = 'corrid' AND (
						(v_cond_op = '=' AND m.correlation = v_cond_str) OR
						(v_cond_op IN ('<>', '!=') AND m.correlation IS DISTINCT FROM v_cond_str))))
				AND (NOT v_has_cursor OR m.priority > v_last_prio
					 OR (m.priority = v_last_prio AND m.msg_seq > v_last_seq))
			ORDER BY m.priority ASC, m.msg_seq ASC
			LIMIT 1;
		ELSE
			-- LOCKED / REMOVE / REMOVE_NODATA: claim via FOR UPDATE SKIP LOCKED
			SELECT m.msg_seq, m.msgid, m.payload, m.priority, m.delay,
				   m.expiration, m.correlation, m.enq_time, m.state, m.consumer_name
			INTO v_seq, v_res.msgid, v_res.payload, v_res.priority, v_res.delay,
				 v_res.expiration, v_res.correlation, v_res.enqueue_time, v_res.state, v_res.consumer_name
			FROM sys.aq_messages m
			WHERE m.owner = v_owner
				AND m.queue_name = v_queue
				AND m.state = 0
				AND (v_target_msgid IS NOT NULL OR m.available_at <= v_now)
				AND (m.expires_at IS NULL OR m.expires_at > v_now)
				AND (p_correlation IS NULL OR m.correlation LIKE p_correlation)
				AND (v_consumer IS NULL OR m.consumer_name = v_consumer)
				AND (v_target_msgid IS NULL OR m.msgid = v_target_msgid)
				AND (v_snap_ids IS NULL OR m.msg_seq = ANY(v_snap_ids))
				AND (v_cond_field IS NULL
					OR (v_cond_field = 'priority' AND (
						(v_cond_op = '=' AND m.priority = v_cond_int) OR
						(v_cond_op IN ('<>', '!=') AND m.priority <> v_cond_int) OR
						(v_cond_op = '<' AND m.priority < v_cond_int) OR
						(v_cond_op = '<=' AND m.priority <= v_cond_int) OR
						(v_cond_op = '>' AND m.priority > v_cond_int) OR
						(v_cond_op = '>=' AND m.priority >= v_cond_int)))
					OR (v_cond_field = 'corrid' AND (
						(v_cond_op = '=' AND m.correlation = v_cond_str) OR
						(v_cond_op IN ('<>', '!=') AND m.correlation IS DISTINCT FROM v_cond_str))))
				AND (NOT v_has_cursor OR m.priority > v_last_prio
					 OR (m.priority = v_last_prio AND m.msg_seq > v_last_seq))
			ORDER BY m.priority ASC, m.msg_seq ASC
			FOR UPDATE SKIP LOCKED
			LIMIT 1;
		END IF;

		EXIT WHEN FOUND;

		IF v_wait = 0 OR (v_wait > 0 AND clock_timestamp() >= v_deadline) THEN
			RAISE EXCEPTION 'ORA-25228: timeout or end-of-fetch during message dequeue from %',
				v_queue
				USING ERRCODE = '02000';
		END IF;

		PERFORM pg_sleep(
			CASE
				WHEN v_wait = -1 THEN 0.1
				ELSE LEAST(0.1, GREATEST(0.01, EXTRACT(EPOCH FROM (v_deadline - clock_timestamp()))))
			END
		);
	END LOOP;

	IF v_mode = 3 THEN
		UPDATE sys.aq_messages
		SET state = 2, deq_time = v_now
		WHERE msg_seq = v_seq;
		v_res.state := 2;
		PERFORM set_config(v_cursor_key, '', false);
		PERFORM set_config(v_snap_key, '', false);
	ELSIF v_mode = 4 THEN
		UPDATE sys.aq_messages
		SET state = 2, deq_time = v_now
		WHERE msg_seq = v_seq;
		v_res.state := 2;
		v_res.payload := NULL;
		PERFORM set_config(v_cursor_key, '', false);
		PERFORM set_config(v_snap_key, '', false);
	ELSE
		-- Advance browse/locked cursor and preserve snapshot membership for NEXT_MESSAGE
		PERFORM set_config(v_cursor_key, v_res.priority::text || ':' || v_seq::text, false);
		IF v_nav = 1 AND v_snap_ids IS NOT NULL THEN
			PERFORM set_config(v_snap_key, array_to_string(v_snap_ids, ','), false);
		END IF;
	END IF;

	RETURN v_res;
END;
$func$;

-- PURGE_QUEUE implementation
CREATE FUNCTION sys.ora_dbms_aq_purge_queue(
	p_queue_name text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_owner name := session_user;
	v_queue text;
BEGIN
	v_queue := sys.ora_dbms_aq_normalize_name(p_queue_name, 'QUEUE_NAME');

	DELETE FROM sys.aq_messages
	WHERE owner = v_owner AND queue_name = v_queue;

	PERFORM set_config('ivorysql_ora.aq_cur_' || md5(v_owner || ':' || v_queue), '', false);
	PERFORM set_config('ivorysql_ora.aq_snap_' || md5(v_owner || ':' || v_queue), '', false);
END;
$func$;

-- Create DBMS_AQ package
CREATE OR REPLACE PACKAGE dbms_aq IS

	-- Dequeue navigation constants
	FIRST_MESSAGE		CONSTANT INTEGER := 1;
	NEXT_MESSAGE		CONSTANT INTEGER := 3;

	-- Dequeue mode constants
	BROWSE				CONSTANT INTEGER := 1;
	LOCKED				CONSTANT INTEGER := 2;
	REMOVE				CONSTANT INTEGER := 3;
	REMOVE_NODATA		CONSTANT INTEGER := 4;

	-- Visibility constants
	IMMEDIATE			CONSTANT INTEGER := 1;
	ON_COMMIT			CONSTANT INTEGER := 2;

	-- Wait / delay / expiration constants
	FOREVER				CONSTANT INTEGER := -1;
	NO_WAIT				CONSTANT INTEGER := 0;
	NO_DELAY			CONSTANT INTEGER := 0;
	NEVER				CONSTANT INTEGER := -1;

	-- Enqueue position constants
	TOP					CONSTANT INTEGER := 1;
	BEFORE				CONSTANT INTEGER := 2;

	-- Message state constants
	READY				CONSTANT INTEGER := 0;
	WAITING				CONSTANT INTEGER := 1;
	PROCESSED			CONSTANT INTEGER := 2;
	EXPIRED				CONSTANT INTEGER := 3;

	-- Standard Oracle record-option overloads
	PROCEDURE enqueue(
		queue_name			IN VARCHAR2,
		enqueue_options		IN sys.aq_enqueue_options_t,
		message_properties	IN sys.aq_message_properties_t,
		payload				IN VARCHAR2,
		msgid				OUT VARCHAR2
	);

	PROCEDURE dequeue(
		queue_name			IN VARCHAR2,
		dequeue_options		IN sys.aq_dequeue_options_t,
		message_properties	OUT sys.aq_message_properties_t,
		payload				OUT VARCHAR2,
		msgid				OUT VARCHAR2
	);

	-- Scalar convenience overloads
	PROCEDURE enqueue(
		queue_name		IN VARCHAR2,
		payload			IN VARCHAR2,
		msgid			OUT VARCHAR2,
		priority		IN INTEGER DEFAULT 1,
		delay			IN INTEGER DEFAULT 0,
		expiration		IN INTEGER DEFAULT -1,
		correlation		IN VARCHAR2 DEFAULT NULL,
		consumer_name	IN VARCHAR2 DEFAULT NULL
	);

	PROCEDURE dequeue(
		queue_name		IN VARCHAR2,
		payload			OUT VARCHAR2,
		msgid			OUT VARCHAR2,
		dequeue_mode	IN INTEGER DEFAULT 3,
		navigation		IN INTEGER DEFAULT 3,
		correlation		IN VARCHAR2 DEFAULT NULL,
		consumer_name	IN VARCHAR2 DEFAULT NULL,
		target_msgid	IN VARCHAR2 DEFAULT NULL
	);

	PROCEDURE purge_queue(
		queue_name		IN VARCHAR2
	);

END dbms_aq;

CREATE OR REPLACE PACKAGE BODY dbms_aq IS

	FUNCTION enqueue_immediate(
		p_queue_name	IN VARCHAR2,
		p_payload		IN VARCHAR2,
		p_priority		IN INTEGER,
		p_delay			IN INTEGER,
		p_expiration	IN INTEGER,
		p_correlation	IN VARCHAR2,
		p_consumer_name	IN VARCHAR2
	) RETURN VARCHAR2 IS
		PRAGMA AUTONOMOUS_TRANSACTION;
	BEGIN
		RETURN sys.ora_dbms_aq_enqueue(
			p_queue_name, p_payload, p_priority, p_delay,
			p_expiration, p_correlation, p_consumer_name
		);
	END;

	FUNCTION dequeue_immediate(
		p_queue_name	IN VARCHAR2,
		p_dequeue_mode	IN INTEGER,
		p_navigation	IN INTEGER,
		p_correlation	IN VARCHAR2,
		p_consumer_name	IN VARCHAR2,
		p_target_msgid	IN VARCHAR2,
		p_wait			IN INTEGER,
		p_deq_condition	IN VARCHAR2
	) RETURN sys.ora_dbms_aq_dequeue_result IS
		PRAGMA AUTONOMOUS_TRANSACTION;
	BEGIN
		RETURN sys.ora_dbms_aq_dequeue(
			p_queue_name, p_dequeue_mode, p_navigation,
			p_correlation, p_consumer_name, p_target_msgid,
			p_wait, p_deq_condition
		);
	END;

	PROCEDURE enqueue(
		queue_name			IN VARCHAR2,
		enqueue_options		IN sys.aq_enqueue_options_t,
		message_properties	IN sys.aq_message_properties_t,
		payload				IN VARCHAR2,
		msgid				OUT VARCHAR2
	) IS
		v_visibility INTEGER := COALESCE(enqueue_options.visibility, ON_COMMIT);
	BEGIN
		IF v_visibility NOT IN (IMMEDIATE, ON_COMMIT) THEN
			RAISE EXCEPTION 'ORA-25205: invalid visibility value %', v_visibility
				USING ERRCODE = '22023';
		END IF;

		IF v_visibility = IMMEDIATE THEN
			msgid := enqueue_immediate(
				queue_name,
				payload,
				message_properties.priority,
				message_properties.delay,
				message_properties.expiration,
				message_properties.correlation,
				message_properties.consumer_name
			);
		ELSE
			msgid := sys.ora_dbms_aq_enqueue(
				queue_name,
				payload,
				message_properties.priority,
				message_properties.delay,
				message_properties.expiration,
				message_properties.correlation,
				message_properties.consumer_name
			);
		END IF;
	END;

	PROCEDURE dequeue(
		queue_name			IN VARCHAR2,
		dequeue_options		IN sys.aq_dequeue_options_t,
		message_properties	OUT sys.aq_message_properties_t,
		payload				OUT VARCHAR2,
		msgid				OUT VARCHAR2
	) IS
		v_visibility INTEGER := COALESCE(dequeue_options.visibility, ON_COMMIT);
		v_wait INTEGER := COALESCE(dequeue_options.wait, FOREVER);
		v_res sys.ora_dbms_aq_dequeue_result;
	BEGIN
		IF v_visibility NOT IN (IMMEDIATE, ON_COMMIT) THEN
			RAISE EXCEPTION 'ORA-25205: invalid visibility value %', v_visibility
				USING ERRCODE = '22023';
		END IF;

		IF v_visibility = IMMEDIATE THEN
			v_res := dequeue_immediate(
				queue_name,
				dequeue_options.dequeue_mode,
				dequeue_options.navigation,
				dequeue_options.correlation,
				dequeue_options.consumer_name,
				dequeue_options.msgid,
				v_wait,
				dequeue_options.deq_condition
			);
		ELSE
			v_res := sys.ora_dbms_aq_dequeue(
				queue_name,
				dequeue_options.dequeue_mode,
				dequeue_options.navigation,
				dequeue_options.correlation,
				dequeue_options.consumer_name,
				dequeue_options.msgid,
				v_wait,
				dequeue_options.deq_condition
			);
		END IF;
		msgid := v_res.msgid;
		payload := v_res.payload;
		message_properties.priority := v_res.priority;
		message_properties.delay := v_res.delay;
		message_properties.expiration := v_res.expiration;
		message_properties.correlation := v_res.correlation;
		message_properties.attempts := 0;
		message_properties.exception_queue := NULL;
		message_properties.enqueue_time := v_res.enqueue_time;
		message_properties.state := v_res.state;
		message_properties.consumer_name := v_res.consumer_name;
	END;

	PROCEDURE enqueue(
		queue_name		IN VARCHAR2,
		payload			IN VARCHAR2,
		msgid			OUT VARCHAR2,
		priority		IN INTEGER DEFAULT 1,
		delay			IN INTEGER DEFAULT 0,
		expiration		IN INTEGER DEFAULT -1,
		correlation		IN VARCHAR2 DEFAULT NULL,
		consumer_name	IN VARCHAR2 DEFAULT NULL
	) IS
	BEGIN
		msgid := sys.ora_dbms_aq_enqueue(
			queue_name, payload, priority, delay,
			expiration, correlation, consumer_name
		);
	END;

	PROCEDURE dequeue(
		queue_name		IN VARCHAR2,
		payload			OUT VARCHAR2,
		msgid			OUT VARCHAR2,
		dequeue_mode	IN INTEGER DEFAULT 3,
		navigation		IN INTEGER DEFAULT 3,
		correlation		IN VARCHAR2 DEFAULT NULL,
		consumer_name	IN VARCHAR2 DEFAULT NULL,
		target_msgid	IN VARCHAR2 DEFAULT NULL
	) IS
		v_res sys.ora_dbms_aq_dequeue_result;
	BEGIN
		v_res := sys.ora_dbms_aq_dequeue(
			queue_name, dequeue_mode, navigation,
			correlation, consumer_name, target_msgid
		);
		msgid := v_res.msgid;
		payload := v_res.payload;
	END;

	PROCEDURE purge_queue(
		queue_name		IN VARCHAR2
	) IS
	BEGIN
		PERFORM sys.ora_dbms_aq_purge_queue(queue_name);
	END;

END dbms_aq;

GRANT EXECUTE ON PACKAGE dbms_aq TO PUBLIC;
