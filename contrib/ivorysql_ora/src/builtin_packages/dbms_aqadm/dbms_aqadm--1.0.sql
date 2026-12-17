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
 * dbms_aqadm--1.0.sql
 *
 * Oracle-compatible DBMS_AQADM package (Advanced Queuing administration):
 * CREATE_QUEUE_TABLE, DROP_QUEUE_TABLE, CREATE_QUEUE, ALTER_QUEUE,
 * START_QUEUE, STOP_QUEUE, DROP_QUEUE, ADD_SUBSCRIBER, REMOVE_SUBSCRIBER,
 * and PURGE_QUEUE_TABLE, together with USER_QUEUE_TABLES, USER_QUEUES,
 * and USER_QUEUE_SUBSCRIBERS metadata views.
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_aqadm/dbms_aqadm--1.0.sql
 *
 *-------------------------------------------------------------------------
 */

/*
 * AQ administration metadata catalog tables.
 *
 * Object names are stored normalized (unquoted names folded to upper case)
 * and owners are role names.  Base tables carry no PUBLIC privileges; callers
 * inspect their own objects through USER_QUEUE_TABLES / USER_QUEUES /
 * USER_QUEUE_SUBSCRIBERS and mutate state exclusively through DBMS_AQADM.
 */

CREATE TABLE sys.aqadm_queue_tables (
	owner				name NOT NULL,
	queue_table			text COLLATE "c" NOT NULL,
	payload_type		text COLLATE "c" NOT NULL,
	storage_clause		text COLLATE "c",
	sort_list			text COLLATE "c" NOT NULL DEFAULT 'ENQ_TIME',
	multiple_consumers	boolean NOT NULL DEFAULT false,
	message_grouping	text COLLATE "c" NOT NULL DEFAULT 'NONE'
		CHECK (message_grouping IN ('NONE', 'TRANSACTIONAL')),
	user_comment		text COLLATE "c",
	compatible			text COLLATE "c" NOT NULL DEFAULT '10.0.0',
	secure				boolean NOT NULL DEFAULT false,
	last_purged_at		timestamptz,
	created_at			timestamptz NOT NULL DEFAULT now(),
	CONSTRAINT aqadm_queue_tables_pkey PRIMARY KEY (owner, queue_table)
);

CREATE TABLE sys.aqadm_queues (
	owner				name NOT NULL,
	queue_name			text COLLATE "c" NOT NULL,
	queue_table			text COLLATE "c" NOT NULL,
	queue_type			int NOT NULL DEFAULT 0
		CHECK (queue_type IN (0, 1, 2)),
	max_retries			int NOT NULL DEFAULT 5
		CHECK (max_retries >= 0),
	retry_delay			int NOT NULL DEFAULT 0
		CHECK (retry_delay >= 0),
	retention_time		int NOT NULL DEFAULT 0
		CHECK (retention_time >= -1),
	dependency_tracking	boolean NOT NULL DEFAULT false,
	enqueue_enabled		boolean NOT NULL DEFAULT false,
	dequeue_enabled		boolean NOT NULL DEFAULT false,
	user_comment		text COLLATE "c",
	created_at			timestamptz NOT NULL DEFAULT now(),
	CONSTRAINT aqadm_queues_pkey PRIMARY KEY (owner, queue_name),
	CONSTRAINT aqadm_queues_table_fk
		FOREIGN KEY (owner, queue_table)
		REFERENCES sys.aqadm_queue_tables (owner, queue_table)
		ON DELETE RESTRICT
);

CREATE TABLE sys.aqadm_subscribers (
	owner				name NOT NULL,
	queue_name			text COLLATE "c" NOT NULL,
	subscriber_name		text COLLATE "c" NOT NULL,
	address				text COLLATE "c",
	protocol			int NOT NULL DEFAULT 0,
	rule				text COLLATE "c",
	created_at			timestamptz NOT NULL DEFAULT now(),
	CONSTRAINT aqadm_subscribers_pkey PRIMARY KEY (owner, queue_name, subscriber_name),
	CONSTRAINT aqadm_subscribers_queue_fk
		FOREIGN KEY (owner, queue_name)
		REFERENCES sys.aqadm_queues (owner, queue_name)
		ON DELETE CASCADE
);

-- Register catalog tables so pg_dump preserves queue definitions across upgrades
SELECT pg_catalog.pg_extension_config_dump('sys.aqadm_queue_tables', '');
SELECT pg_catalog.pg_extension_config_dump('sys.aqadm_queues', '');
SELECT pg_catalog.pg_extension_config_dump('sys.aqadm_subscribers', '');

-- Oracle-compatible subscriber agent composite type
CREATE TYPE sys.aq$_agent AS (
	name		text,
	address		text,
	protocol	integer
);

-- Read-only user-scoped dictionary views (security_barrier + session_user parity)
CREATE VIEW sys.user_queue_tables WITH (security_barrier = true) AS
SELECT
	queue_table,
	payload_type AS object_type,
	sort_list AS sort_order,
	CASE WHEN multiple_consumers THEN 'MULTIPLE' ELSE 'SINGLE' END AS recipients,
	message_grouping,
	compatible,
	user_comment,
	CASE WHEN secure THEN 'YES' ELSE 'NO' END AS secure
FROM sys.aqadm_queue_tables
WHERE owner = session_user;

CREATE VIEW sys.user_queues WITH (security_barrier = true) AS
SELECT
	queue_name AS name,
	queue_table,
	CASE queue_type
		WHEN 0 THEN 'NORMAL_QUEUE'
		WHEN 1 THEN 'EXCEPTION_QUEUE'
		WHEN 2 THEN 'NON_PERSISTENT_QUEUE'
	END AS queue_type,
	max_retries,
	retry_delay,
	CASE WHEN enqueue_enabled THEN 'YES' ELSE 'NO' END AS enqueue_enabled,
	CASE WHEN dequeue_enabled THEN 'YES' ELSE 'NO' END AS dequeue_enabled,
	retention_time AS retention,
	user_comment
FROM sys.aqadm_queues
WHERE owner = session_user;

CREATE VIEW sys.user_queue_subscribers WITH (security_barrier = true) AS
SELECT
	queue_name,
	subscriber_name,
	address,
	protocol,
	rule
FROM sys.aqadm_subscribers
WHERE owner = session_user;

GRANT SELECT ON sys.user_queue_tables TO PUBLIC;
GRANT SELECT ON sys.user_queues TO PUBLIC;
GRANT SELECT ON sys.user_queue_subscribers TO PUBLIC;

-- Helper: normalize Oracle-style identifier (unquoted -> UPPER, quoted -> preserve)
CREATE FUNCTION sys.ora_dbms_aqadm_normalize_name(raw_name text, label text)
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
		RAISE EXCEPTION 'ORA-24000: invalid value NULL, % should be non-empty', label
			USING ERRCODE = '22023';
	END IF;

	trimmed := btrim(raw_name);
	IF length(trimmed) = 0 THEN
		RAISE EXCEPTION 'ORA-24000: invalid value "", % should be non-empty', label
			USING ERRCODE = '22023';
	END IF;

	IF left(trimmed, 1) = '"' AND right(trimmed, 1) = '"' AND length(trimmed) >= 2 THEN
		inner_name := substr(trimmed, 2, length(trimmed) - 2);
		IF length(btrim(inner_name)) = 0 THEN
			RAISE EXCEPTION 'ORA-24000: invalid quoted identifier for %', label
				USING ERRCODE = '22023';
		END IF;
		IF octet_length(inner_name) > 128 THEN
			RAISE EXCEPTION 'ORA-24000: identifier too long for %', label
				USING ERRCODE = '22023';
		END IF;
		RETURN inner_name;
	END IF;

	IF octet_length(trimmed) > 128 THEN
		RAISE EXCEPTION 'ORA-24000: identifier too long for %', label
			USING ERRCODE = '22023';
	END IF;

	RETURN pg_catalog.upper(trimmed COLLATE pg_catalog.U&"C");
END;
$func$;

-- CREATE_QUEUE_TABLE implementation
CREATE FUNCTION sys.ora_dbms_aqadm_create_queue_table(
	p_queue_table text,
	p_payload_type text,
	p_storage_clause text,
	p_sort_list text,
	p_multiple_consumers boolean,
	p_message_grouping int,
	p_comment text,
	p_compatible text,
	p_secure boolean
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_owner name := session_user;
	v_table text;
	v_payload text;
	v_sort text;
	v_grouping text;
	v_compat text;
BEGIN
	v_table := sys.ora_dbms_aqadm_normalize_name(p_queue_table, 'QUEUE_TABLE');
	v_payload := sys.ora_dbms_aqadm_normalize_name(p_payload_type, 'QUEUE_PAYLOAD_TYPE');

	-- Validate payload type: allow RAW or any resolvable database object/composite type
	IF v_payload <> 'RAW' THEN
		IF pg_catalog.to_regtype(btrim(p_payload_type)) IS NULL
			AND NOT EXISTS (
				SELECT 1
				FROM pg_catalog.pg_type t
				WHERE t.typname = pg_catalog.lower(v_payload COLLATE pg_catalog.U&"C")
					AND t.typtype IN ('c', 'b', 'd', 'e')
			) THEN
			RAISE EXCEPTION 'ORA-24000: invalid value %, QUEUE_PAYLOAD_TYPE does not exist',
				v_payload
				USING ERRCODE = '22023';
		END IF;
	END IF;

	IF p_sort_list IS NULL OR length(btrim(p_sort_list)) = 0 THEN
		v_sort := 'ENQ_TIME';
	ELSE
		v_sort := pg_catalog.upper(regexp_replace(btrim(p_sort_list), '\s+', '', 'g') COLLATE pg_catalog.U&"C");
		IF v_sort NOT IN ('ENQ_TIME', 'PRIORITY', 'PRIORITY,ENQ_TIME', 'ENQ_TIME,PRIORITY', 'COMMIT_TIME') THEN
			RAISE EXCEPTION 'ORA-24005: invalid SORT_LIST %', p_sort_list
				USING ERRCODE = '22023';
		END IF;
	END IF;

	IF COALESCE(p_message_grouping, 0) = 0 THEN
		v_grouping := 'NONE';
	ELSIF p_message_grouping = 1 THEN
		v_grouping := 'TRANSACTIONAL';
	ELSE
		RAISE EXCEPTION 'ORA-24000: invalid value %, MESSAGE_GROUPING should be NONE (0) or TRANSACTIONAL (1)',
			p_message_grouping
			USING ERRCODE = '22023';
	END IF;

	IF p_compatible IS NULL OR length(btrim(p_compatible)) = 0 THEN
		v_compat := '10.0.0';
	ELSE
		v_compat := btrim(p_compatible);
	END IF;

	IF EXISTS (
		SELECT 1 FROM sys.aqadm_queue_tables
		WHERE owner = v_owner AND queue_table = v_table
	) THEN
		RAISE EXCEPTION 'ORA-24001: cannot create QUEUE_TABLE, % already exists',
			v_table
			USING ERRCODE = '42P07';
	END IF;

	INSERT INTO sys.aqadm_queue_tables (
		owner, queue_table, payload_type, storage_clause, sort_list,
		multiple_consumers, message_grouping, user_comment, compatible, secure
	)
	VALUES (
		v_owner, v_table, v_payload, p_storage_clause, v_sort,
		COALESCE(p_multiple_consumers, false), v_grouping, p_comment, v_compat,
		COALESCE(p_secure, false)
	);
END;
$func$;

-- DROP_QUEUE_TABLE implementation
CREATE FUNCTION sys.ora_dbms_aqadm_drop_queue_table(
	p_queue_table text,
	p_force boolean
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_owner name := session_user;
	v_table text;
	v_queue_count bigint;
BEGIN
	v_table := sys.ora_dbms_aqadm_normalize_name(p_queue_table, 'QUEUE_TABLE');

	IF NOT EXISTS (
		SELECT 1 FROM sys.aqadm_queue_tables
		WHERE owner = v_owner AND queue_table = v_table
	) THEN
		RAISE EXCEPTION 'ORA-24002: QUEUE_TABLE % does not exist',
			v_table
			USING ERRCODE = '42P01';
	END IF;

	SELECT count(*) INTO v_queue_count
	FROM sys.aqadm_queues
	WHERE owner = v_owner AND queue_table = v_table;

	IF v_queue_count > 0 AND NOT COALESCE(p_force, false) THEN
		RAISE EXCEPTION 'ORA-24012: cannot drop QUEUE_TABLE, some queues in % have not been dropped',
			v_table
			USING ERRCODE = '2BP01';
	END IF;

	IF v_queue_count > 0 THEN
		DELETE FROM sys.aqadm_queues
		WHERE owner = v_owner AND queue_table = v_table;
	END IF;

	DELETE FROM sys.aqadm_queue_tables
	WHERE owner = v_owner AND queue_table = v_table;
END;
$func$;

-- CREATE_QUEUE implementation
CREATE FUNCTION sys.ora_dbms_aqadm_create_queue(
	p_queue_name text,
	p_queue_table text,
	p_queue_type int,
	p_max_retries int,
	p_retry_delay int,
	p_retention_time int,
	p_dependency_tracking boolean,
	p_comment text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_owner name := session_user;
	v_queue text;
	v_table text;
	v_qtype int := COALESCE(p_queue_type, 0);
	v_retries int := COALESCE(p_max_retries, 5);
	v_delay int := COALESCE(p_retry_delay, 0);
	v_retention int := COALESCE(p_retention_time, 0);
BEGIN
	v_queue := sys.ora_dbms_aqadm_normalize_name(p_queue_name, 'QUEUE_NAME');
	v_table := sys.ora_dbms_aqadm_normalize_name(p_queue_table, 'QUEUE_TABLE');

	IF v_qtype NOT IN (0, 1, 2) THEN
		RAISE EXCEPTION 'ORA-24000: invalid value %, QUEUE_TYPE should be NORMAL_QUEUE (0), EXCEPTION_QUEUE (1), or NON_PERSISTENT_QUEUE (2)',
			v_qtype
			USING ERRCODE = '22023';
	END IF;

	IF v_retries < 0 THEN
		RAISE EXCEPTION 'ORA-24000: invalid value %, MAX_RETRIES should be non-negative',
			v_retries
			USING ERRCODE = '22023';
	END IF;

	IF v_delay < 0 THEN
		RAISE EXCEPTION 'ORA-24000: invalid value %, RETRY_DELAY should be non-negative',
			v_delay
			USING ERRCODE = '22023';
	END IF;

	IF v_retention < -1 THEN
		RAISE EXCEPTION 'ORA-24000: invalid value %, RETENTION_TIME should be >= -1',
			v_retention
			USING ERRCODE = '22023';
	END IF;

	IF NOT EXISTS (
		SELECT 1 FROM sys.aqadm_queue_tables
		WHERE owner = v_owner AND queue_table = v_table
	) THEN
		RAISE EXCEPTION 'ORA-24002: QUEUE_TABLE % does not exist',
			v_table
			USING ERRCODE = '42P01';
	END IF;

	IF EXISTS (
		SELECT 1 FROM sys.aqadm_queues
		WHERE owner = v_owner AND queue_name = v_queue
	) THEN
		RAISE EXCEPTION 'ORA-24006: cannot create QUEUE, % already exists',
			v_queue
			USING ERRCODE = '42710';
	END IF;

	INSERT INTO sys.aqadm_queues (
		owner, queue_name, queue_table, queue_type, max_retries,
		retry_delay, retention_time, dependency_tracking, user_comment
	)
	VALUES (
		v_owner, v_queue, v_table, v_qtype, v_retries,
		v_delay, v_retention, COALESCE(p_dependency_tracking, false), p_comment
	);
END;
$func$;

-- START_QUEUE implementation
CREATE FUNCTION sys.ora_dbms_aqadm_start_queue(
	p_queue_name text,
	p_enqueue boolean,
	p_dequeue boolean
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_owner name := session_user;
	v_queue text;
	v_qtype int;
	v_enq boolean := COALESCE(p_enqueue, true);
	v_deq boolean := COALESCE(p_dequeue, true);
BEGIN
	v_queue := sys.ora_dbms_aqadm_normalize_name(p_queue_name, 'QUEUE_NAME');

	SELECT queue_type INTO v_qtype
	FROM sys.aqadm_queues
	WHERE owner = v_owner AND queue_name = v_queue
	FOR UPDATE;

	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-24010: QUEUE % does not exist',
			v_queue
			USING ERRCODE = '42704';
	END IF;

	IF v_qtype = 1 AND v_enq THEN
		RAISE EXCEPTION 'ORA-24016: cannot create or start ENQUEUE on exception queue %',
			v_queue
			USING ERRCODE = '22023';
	END IF;

	UPDATE sys.aqadm_queues
	SET enqueue_enabled = CASE WHEN v_enq THEN true ELSE enqueue_enabled END,
		dequeue_enabled = CASE WHEN v_deq THEN true ELSE dequeue_enabled END
	WHERE owner = v_owner AND queue_name = v_queue;
END;
$func$;

-- STOP_QUEUE implementation
CREATE FUNCTION sys.ora_dbms_aqadm_stop_queue(
	p_queue_name text,
	p_enqueue boolean,
	p_dequeue boolean
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_owner name := session_user;
	v_queue text;
	v_enq boolean := COALESCE(p_enqueue, true);
	v_deq boolean := COALESCE(p_dequeue, true);
BEGIN
	v_queue := sys.ora_dbms_aqadm_normalize_name(p_queue_name, 'QUEUE_NAME');

	UPDATE sys.aqadm_queues
	SET enqueue_enabled = CASE WHEN v_enq THEN false ELSE enqueue_enabled END,
		dequeue_enabled = CASE WHEN v_deq THEN false ELSE dequeue_enabled END
	WHERE owner = v_owner AND queue_name = v_queue;

	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-24010: QUEUE % does not exist',
			v_queue
			USING ERRCODE = '42704';
	END IF;
END;
$func$;

-- ALTER_QUEUE implementation
CREATE FUNCTION sys.ora_dbms_aqadm_alter_queue(
	p_queue_name text,
	p_max_retries int,
	p_retry_delay int,
	p_retention_time int,
	p_comment text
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
	v_queue := sys.ora_dbms_aqadm_normalize_name(p_queue_name, 'QUEUE_NAME');

	IF p_max_retries IS NOT NULL AND p_max_retries < 0 THEN
		RAISE EXCEPTION 'ORA-24000: invalid value %, MAX_RETRIES should be non-negative',
			p_max_retries
			USING ERRCODE = '22023';
	END IF;

	IF p_retry_delay IS NOT NULL AND p_retry_delay < 0 THEN
		RAISE EXCEPTION 'ORA-24000: invalid value %, RETRY_DELAY should be non-negative',
			p_retry_delay
			USING ERRCODE = '22023';
	END IF;

	IF p_retention_time IS NOT NULL AND p_retention_time < -1 THEN
		RAISE EXCEPTION 'ORA-24000: invalid value %, RETENTION_TIME should be >= -1',
			p_retention_time
			USING ERRCODE = '22023';
	END IF;

	UPDATE sys.aqadm_queues
	SET max_retries = COALESCE(p_max_retries, max_retries),
		retry_delay = COALESCE(p_retry_delay, retry_delay),
		retention_time = COALESCE(p_retention_time, retention_time),
		user_comment = COALESCE(p_comment, user_comment)
	WHERE owner = v_owner AND queue_name = v_queue;

	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-24010: QUEUE % does not exist',
			v_queue
			USING ERRCODE = '42704';
	END IF;
END;
$func$;

-- DROP_QUEUE implementation
CREATE FUNCTION sys.ora_dbms_aqadm_drop_queue(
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
	v_enq boolean;
	v_deq boolean;
BEGIN
	v_queue := sys.ora_dbms_aqadm_normalize_name(p_queue_name, 'QUEUE_NAME');

	SELECT enqueue_enabled, dequeue_enabled INTO v_enq, v_deq
	FROM sys.aqadm_queues
	WHERE owner = v_owner AND queue_name = v_queue
	FOR UPDATE;

	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-24010: QUEUE % does not exist',
			v_queue
			USING ERRCODE = '42704';
	END IF;

	IF v_enq OR v_deq THEN
		RAISE EXCEPTION 'ORA-24011: cannot drop QUEUE, % should be stopped first',
			v_queue
			USING ERRCODE = '55000';
	END IF;

	DELETE FROM sys.aqadm_queues
	WHERE owner = v_owner AND queue_name = v_queue;
END;
$func$;

-- ADD_SUBSCRIBER implementation
CREATE FUNCTION sys.ora_dbms_aqadm_add_subscriber(
	p_queue_name text,
	p_subscriber_name text,
	p_address text,
	p_protocol int,
	p_rule text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_owner name := session_user;
	v_queue text;
	v_sub text;
	v_multi boolean;
BEGIN
	v_queue := sys.ora_dbms_aqadm_normalize_name(p_queue_name, 'QUEUE_NAME');
	v_sub := sys.ora_dbms_aqadm_normalize_name(p_subscriber_name, 'SUBSCRIBER_NAME');

	SELECT qt.multiple_consumers INTO v_multi
	FROM sys.aqadm_queues q
	JOIN sys.aqadm_queue_tables qt
		ON qt.owner = q.owner AND qt.queue_table = q.queue_table
	WHERE q.owner = v_owner AND q.queue_name = v_queue;

	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-24010: QUEUE % does not exist',
			v_queue
			USING ERRCODE = '42704';
	END IF;

	IF NOT v_multi THEN
		RAISE EXCEPTION 'ORA-24031: invalid value, SUBSCRIBER cannot be added to single-consumer queue %',
			v_queue
			USING ERRCODE = '22023';
	END IF;

	IF EXISTS (
		SELECT 1 FROM sys.aqadm_subscribers
		WHERE owner = v_owner AND queue_name = v_queue AND subscriber_name = v_sub
	) THEN
		RAISE EXCEPTION 'ORA-24034: application % is already a subscriber for queue %',
			v_sub, v_queue
			USING ERRCODE = '23505';
	END IF;

	INSERT INTO sys.aqadm_subscribers (
		owner, queue_name, subscriber_name, address, protocol, rule
	)
	VALUES (
		v_owner, v_queue, v_sub, p_address, COALESCE(p_protocol, 0), p_rule
	);
END;
$func$;

-- REMOVE_SUBSCRIBER implementation
CREATE FUNCTION sys.ora_dbms_aqadm_remove_subscriber(
	p_queue_name text,
	p_subscriber_name text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_owner name := session_user;
	v_queue text;
	v_sub text;
BEGIN
	v_queue := sys.ora_dbms_aqadm_normalize_name(p_queue_name, 'QUEUE_NAME');
	v_sub := sys.ora_dbms_aqadm_normalize_name(p_subscriber_name, 'SUBSCRIBER_NAME');

	IF NOT EXISTS (
		SELECT 1 FROM sys.aqadm_queues
		WHERE owner = v_owner AND queue_name = v_queue
	) THEN
		RAISE EXCEPTION 'ORA-24010: QUEUE % does not exist',
			v_queue
			USING ERRCODE = '42704';
	END IF;

	DELETE FROM sys.aqadm_subscribers
	WHERE owner = v_owner AND queue_name = v_queue AND subscriber_name = v_sub;

	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-24035: agent % is not a subscriber for queue %',
			v_sub, v_queue
			USING ERRCODE = '42704';
	END IF;
END;
$func$;

-- PURGE_QUEUE_TABLE implementation
CREATE FUNCTION sys.ora_dbms_aqadm_purge_queue_table(
	p_queue_table text,
	p_purge_condition text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, sys
AS $func$
DECLARE
	v_owner name := session_user;
	v_table text;
BEGIN
	v_table := sys.ora_dbms_aqadm_normalize_name(p_queue_table, 'QUEUE_TABLE');

	UPDATE sys.aqadm_queue_tables
	SET last_purged_at = now()
	WHERE owner = v_owner AND queue_table = v_table;

	IF NOT FOUND THEN
		RAISE EXCEPTION 'ORA-24002: QUEUE_TABLE % does not exist',
			v_table
			USING ERRCODE = '42P01';
	END IF;
END;
$func$;

-- Create DBMS_AQADM package
CREATE OR REPLACE PACKAGE dbms_aqadm IS

	-- Queue types
	NORMAL_QUEUE			CONSTANT INTEGER := 0;
	EXCEPTION_QUEUE			CONSTANT INTEGER := 1;
	NON_PERSISTENT_QUEUE	CONSTANT INTEGER := 2;

	-- Message grouping options
	NONE					CONSTANT INTEGER := 0;
	TRANSACTIONAL			CONSTANT INTEGER := 1;

	-- Delivery mode constants
	PERSISTENT				CONSTANT INTEGER := 1;
	BUFFERED				CONSTANT INTEGER := 2;
	PERSISTENT_OR_BUFFERED	CONSTANT INTEGER := 3;

	-- Retention constant
	INFINITE				CONSTANT INTEGER := -1;

	PROCEDURE create_queue_table(
		queue_table			IN VARCHAR2,
		queue_payload_type	IN VARCHAR2,
		storage_clause		IN VARCHAR2 DEFAULT NULL,
		sort_list			IN VARCHAR2 DEFAULT 'ENQ_TIME',
		multiple_consumers	IN BOOLEAN DEFAULT FALSE,
		message_grouping	IN INTEGER DEFAULT 0,
		comment				IN VARCHAR2 DEFAULT NULL,
		auto_commit			IN BOOLEAN DEFAULT TRUE,
		primary_instance	IN INTEGER DEFAULT 0,
		secondary_instance	IN INTEGER DEFAULT 0,
		compatible			IN VARCHAR2 DEFAULT NULL,
		non_repudiation		IN INTEGER DEFAULT 0,
		secure				IN BOOLEAN DEFAULT FALSE
	);

	PROCEDURE drop_queue_table(
		queue_table			IN VARCHAR2,
		force				IN BOOLEAN DEFAULT FALSE,
		auto_commit			IN BOOLEAN DEFAULT TRUE
	);

	PROCEDURE create_queue(
		queue_name			IN VARCHAR2,
		queue_table			IN VARCHAR2,
		queue_type			IN INTEGER DEFAULT 0,
		max_retries			IN INTEGER DEFAULT 5,
		retry_delay			IN INTEGER DEFAULT 0,
		retention_time		IN INTEGER DEFAULT 0,
		dependency_tracking	IN BOOLEAN DEFAULT FALSE,
		comment				IN VARCHAR2 DEFAULT NULL,
		auto_commit			IN BOOLEAN DEFAULT TRUE
	);

	PROCEDURE alter_queue(
		queue_name			IN VARCHAR2,
		max_retries			IN INTEGER DEFAULT NULL,
		retry_delay			IN INTEGER DEFAULT NULL,
		retention_time		IN INTEGER DEFAULT NULL,
		auto_commit			IN BOOLEAN DEFAULT TRUE,
		comment				IN VARCHAR2 DEFAULT NULL
	);

	PROCEDURE start_queue(
		queue_name			IN VARCHAR2,
		enqueue				IN BOOLEAN DEFAULT TRUE,
		dequeue				IN BOOLEAN DEFAULT TRUE
	);

	PROCEDURE stop_queue(
		queue_name			IN VARCHAR2,
		enqueue				IN BOOLEAN DEFAULT TRUE,
		dequeue				IN BOOLEAN DEFAULT TRUE,
		wait				IN BOOLEAN DEFAULT TRUE
	);

	PROCEDURE drop_queue(
		queue_name			IN VARCHAR2,
		auto_commit			IN BOOLEAN DEFAULT TRUE
	);

	PROCEDURE add_subscriber(
		queue_name			IN VARCHAR2,
		subscriber			IN sys.aq$_agent,
		rule				IN VARCHAR2 DEFAULT NULL
	);

	PROCEDURE add_subscriber(
		queue_name			IN VARCHAR2,
		subscriber_name		IN VARCHAR2,
		rule				IN VARCHAR2 DEFAULT NULL
	);

	PROCEDURE remove_subscriber(
		queue_name			IN VARCHAR2,
		subscriber			IN sys.aq$_agent
	);

	PROCEDURE remove_subscriber(
		queue_name			IN VARCHAR2,
		subscriber_name		IN VARCHAR2
	);

	PROCEDURE purge_queue_table(
		queue_table			IN VARCHAR2,
		purge_condition		IN VARCHAR2 DEFAULT NULL
	);

END dbms_aqadm;

CREATE OR REPLACE PACKAGE BODY dbms_aqadm IS

	PROCEDURE create_queue_table(
		queue_table			IN VARCHAR2,
		queue_payload_type	IN VARCHAR2,
		storage_clause		IN VARCHAR2 DEFAULT NULL,
		sort_list			IN VARCHAR2 DEFAULT 'ENQ_TIME',
		multiple_consumers	IN BOOLEAN DEFAULT FALSE,
		message_grouping	IN INTEGER DEFAULT 0,
		comment				IN VARCHAR2 DEFAULT NULL,
		auto_commit			IN BOOLEAN DEFAULT TRUE,
		primary_instance	IN INTEGER DEFAULT 0,
		secondary_instance	IN INTEGER DEFAULT 0,
		compatible			IN VARCHAR2 DEFAULT NULL,
		non_repudiation		IN INTEGER DEFAULT 0,
		secure				IN BOOLEAN DEFAULT FALSE
	) IS
	BEGIN
		PERFORM sys.ora_dbms_aqadm_create_queue_table(
			queue_table, queue_payload_type, storage_clause, sort_list,
			multiple_consumers, message_grouping, comment, compatible, secure
		);
	END;

	PROCEDURE drop_queue_table(
		queue_table			IN VARCHAR2,
		force				IN BOOLEAN DEFAULT FALSE,
		auto_commit			IN BOOLEAN DEFAULT TRUE
	) IS
	BEGIN
		PERFORM sys.ora_dbms_aqadm_drop_queue_table(queue_table, force);
	END;

	PROCEDURE create_queue(
		queue_name			IN VARCHAR2,
		queue_table			IN VARCHAR2,
		queue_type			IN INTEGER DEFAULT 0,
		max_retries			IN INTEGER DEFAULT 5,
		retry_delay			IN INTEGER DEFAULT 0,
		retention_time		IN INTEGER DEFAULT 0,
		dependency_tracking	IN BOOLEAN DEFAULT FALSE,
		comment				IN VARCHAR2 DEFAULT NULL,
		auto_commit			IN BOOLEAN DEFAULT TRUE
	) IS
	BEGIN
		PERFORM sys.ora_dbms_aqadm_create_queue(
			queue_name, queue_table, queue_type, max_retries,
			retry_delay, retention_time, dependency_tracking, comment
		);
	END;

	PROCEDURE alter_queue(
		queue_name			IN VARCHAR2,
		max_retries			IN INTEGER DEFAULT NULL,
		retry_delay			IN INTEGER DEFAULT NULL,
		retention_time		IN INTEGER DEFAULT NULL,
		auto_commit			IN BOOLEAN DEFAULT TRUE,
		comment				IN VARCHAR2 DEFAULT NULL
	) IS
	BEGIN
		PERFORM sys.ora_dbms_aqadm_alter_queue(
			queue_name, max_retries, retry_delay, retention_time, comment
		);
	END;

	PROCEDURE start_queue(
		queue_name			IN VARCHAR2,
		enqueue				IN BOOLEAN DEFAULT TRUE,
		dequeue				IN BOOLEAN DEFAULT TRUE
	) IS
	BEGIN
		PERFORM sys.ora_dbms_aqadm_start_queue(queue_name, enqueue, dequeue);
	END;

	PROCEDURE stop_queue(
		queue_name			IN VARCHAR2,
		enqueue				IN BOOLEAN DEFAULT TRUE,
		dequeue				IN BOOLEAN DEFAULT TRUE,
		wait				IN BOOLEAN DEFAULT TRUE
	) IS
	BEGIN
		PERFORM sys.ora_dbms_aqadm_stop_queue(queue_name, enqueue, dequeue);
	END;

	PROCEDURE drop_queue(
		queue_name			IN VARCHAR2,
		auto_commit			IN BOOLEAN DEFAULT TRUE
	) IS
	BEGIN
		PERFORM sys.ora_dbms_aqadm_drop_queue(queue_name);
	END;

	PROCEDURE add_subscriber(
		queue_name			IN VARCHAR2,
		subscriber			IN sys.aq$_agent,
		rule				IN VARCHAR2 DEFAULT NULL
	) IS
	BEGIN
		PERFORM sys.ora_dbms_aqadm_add_subscriber(
			queue_name, subscriber.name, subscriber.address, subscriber.protocol, rule
		);
	END;

	PROCEDURE add_subscriber(
		queue_name			IN VARCHAR2,
		subscriber_name		IN VARCHAR2,
		rule				IN VARCHAR2 DEFAULT NULL
	) IS
	BEGIN
		PERFORM sys.ora_dbms_aqadm_add_subscriber(
			queue_name, subscriber_name, NULL, 0, rule
		);
	END;

	PROCEDURE remove_subscriber(
		queue_name			IN VARCHAR2,
		subscriber			IN sys.aq$_agent
	) IS
	BEGIN
		PERFORM sys.ora_dbms_aqadm_remove_subscriber(queue_name, subscriber.name);
	END;

	PROCEDURE remove_subscriber(
		queue_name			IN VARCHAR2,
		subscriber_name		IN VARCHAR2
	) IS
	BEGIN
		PERFORM sys.ora_dbms_aqadm_remove_subscriber(queue_name, subscriber_name);
	END;

	PROCEDURE purge_queue_table(
		queue_table			IN VARCHAR2,
		purge_condition		IN VARCHAR2 DEFAULT NULL
	) IS
	BEGIN
		PERFORM sys.ora_dbms_aqadm_purge_queue_table(queue_table, purge_condition);
	END;

END dbms_aqadm;

GRANT EXECUTE ON PACKAGE dbms_aqadm TO PUBLIC;
