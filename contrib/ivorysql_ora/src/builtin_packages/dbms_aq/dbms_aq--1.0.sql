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
 * ENQUEUE, DEQUEUE, and PURGE_QUEUE with priority ordering, FIFO within
 * equal priority, visibility/transactional atomicity, delay/expiration,
 * correlation/consumer/msgid filtering, BROWSE / LOCKED / REMOVE /
 * REMOVE_NODATA dequeue modes, and FOR UPDATE SKIP LOCKED concurrency.
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_aq/dbms_aq--1.0.sql
 *
 *-------------------------------------------------------------------------
 */

/*
 * Runtime AQ message storage and result record type.
 *
 * Base table carries no PUBLIC write privileges; callers inspect their own
 * queued messages via USER_AQ_MESSAGES and enqueue/dequeue exclusively
 * through DBMS_AQ.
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
	enq_time		timestamptz NOT NULL DEFAULT now(),
	available_at	timestamptz NOT NULL DEFAULT now(),
	expires_at		timestamptz,
	deq_time		timestamptz
);

CREATE INDEX aq_messages_dequeue_idx
	ON sys.aq_messages (owner, queue_name, state, priority, enq_time, msg_seq);

CREATE TYPE sys.ora_dbms_aq_dequeue_result AS (
	msgid		text,
	payload		text
);

-- Read-only user-scoped view of queued messages
CREATE VIEW sys.user_aq_messages AS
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
		WHEN state = 0 AND expires_at IS NOT NULL AND expires_at <= now() THEN 'EXPIRED'
		WHEN state = 0 THEN 'READY'
		WHEN state = 1 THEN 'WAITING'
		WHEN state = 2 THEN 'PROCESSED'
		WHEN state = 3 THEN 'EXPIRED'
	END AS msg_state,
	enq_time,
	deq_time
FROM sys.aq_messages
WHERE owner = current_user;

GRANT SELECT ON sys.user_aq_messages TO PUBLIC;

-- Helper: normalize queue/consumer identifier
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

	RETURN upper(trimmed);
END;
$func$;

-- ENQUEUE implementation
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
	v_now timestamptz := now();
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
	v_msgid := upper(md5(v_owner || ':' || v_queue || ':' || v_seq::text || ':' || clock_timestamp()::text));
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

-- DEQUEUE implementation
CREATE FUNCTION sys.ora_dbms_aq_dequeue(
	p_queue_name text,
	p_dequeue_mode int,
	p_navigation int,
	p_correlation text,
	p_consumer_name text,
	p_target_msgid text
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
	v_nav int := COALESCE(p_navigation, 1);
	v_target_msgid text := NULL;
	v_now timestamptz := now();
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

	IF p_consumer_name IS NOT NULL AND length(btrim(p_consumer_name)) > 0 THEN
		v_consumer := sys.ora_dbms_aq_normalize_name(p_consumer_name, 'CONSUMER_NAME');
	END IF;

	IF p_target_msgid IS NOT NULL AND length(btrim(p_target_msgid)) > 0 THEN
		v_target_msgid := upper(btrim(p_target_msgid));
	END IF;

	-- Mark expired ready messages before dequeue selection
	UPDATE sys.aq_messages
	SET state = 3
	WHERE owner = v_owner
		AND queue_name = v_queue
		AND state = 0
		AND expires_at IS NOT NULL
		AND expires_at <= v_now;

	-- Select next eligible message (lower priority number = higher priority)
	SELECT m.msg_seq, m.msgid, m.payload
	INTO v_seq, v_res.msgid, v_res.payload
	FROM sys.aq_messages m
	WHERE m.owner = v_owner
		AND m.queue_name = v_queue
		AND m.state = 0
		AND m.available_at <= v_now
		AND (m.expires_at IS NULL OR m.expires_at > v_now)
		AND (p_correlation IS NULL OR m.correlation LIKE p_correlation)
		AND (v_consumer IS NULL OR m.consumer_name = v_consumer)
		AND (v_target_msgid IS NULL OR m.msgid = v_target_msgid)
	ORDER BY m.priority ASC, m.enq_time ASC, m.msg_seq ASC
	FOR UPDATE SKIP LOCKED
	LIMIT 1;

	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-25228: timeout or end-of-fetch during message dequeue from %',
			v_queue
			USING ERRCODE = '02000';
	END IF;

	IF v_mode = 3 THEN
		-- REMOVE: mark processed and return payload
		UPDATE sys.aq_messages
		SET state = 2, deq_time = v_now
		WHERE msg_seq = v_seq;
	ELSIF v_mode = 4 THEN
		-- REMOVE_NODATA: mark processed without returning payload
		UPDATE sys.aq_messages
		SET state = 2, deq_time = v_now
		WHERE msg_seq = v_seq;
		v_res.payload := NULL;
	END IF;
	-- BROWSE (1) and LOCKED (2) leave state = 0 (LOCKED retains the row lock until commit)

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
		navigation		IN INTEGER DEFAULT 1,
		correlation		IN VARCHAR2 DEFAULT NULL,
		consumer_name	IN VARCHAR2 DEFAULT NULL,
		target_msgid	IN VARCHAR2 DEFAULT NULL
	);

	PROCEDURE purge_queue(
		queue_name		IN VARCHAR2
	);

END dbms_aq;

CREATE OR REPLACE PACKAGE BODY dbms_aq IS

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
		navigation		IN INTEGER DEFAULT 1,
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
