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
 * utl_smtp--1.0.sql
 *
 * Oracle-compatible UTL_SMTP package (RFC 5321):
 * OPEN_CONNECTION, HELO, EHLO, MAIL, RCPT, OPEN_DATA, WRITE_DATA,
 * CLOSE_DATA (#1058), RSET, NOOP, QUIT, and CLOSE_CONNECTION.
 * Both FUNCTION forms (returning full server replies including 4xx/5xx)
 * and PROCEDURE forms (raising ORA-29278 / ORA-29279 on 4xx/5xx) are
 * provided to match Oracle 19c UTL_SMTP signatures.
 *
 * contrib/ivorysql_ora/src/builtin_packages/utl_smtp/utl_smtp--1.0.sql
 *
 *-------------------------------------------------------------------------
 */

-- Composite types matching Oracle UTL_SMTP.CONNECTION and UTL_SMTP.REPLY
CREATE TYPE sys.utl_smtp_connection AS (
	host		text,
	port		integer,
	tx_timeout	integer,
	private_sd	integer
);

CREATE TYPE sys.utl_smtp_reply AS (
	code		integer,
	text		text
);

-- C entry points registered in sys schema
CREATE FUNCTION sys.ora_utl_smtp_open_connection(host text, port integer, tx_timeout integer)
RETURNS integer
AS 'MODULE_PATHNAME', 'ora_utl_smtp_open_connection'
LANGUAGE C VOLATILE;

CREATE FUNCTION sys.ora_utl_smtp_command(sd integer, cmd text, arg text)
RETURNS sys.utl_smtp_reply
AS 'MODULE_PATHNAME', 'ora_utl_smtp_command'
LANGUAGE C VOLATILE;

CREATE FUNCTION sys.ora_utl_smtp_open_data(sd integer)
RETURNS sys.utl_smtp_reply
AS 'MODULE_PATHNAME', 'ora_utl_smtp_open_data'
LANGUAGE C VOLATILE;

CREATE FUNCTION sys.ora_utl_smtp_write_data(sd integer, data text)
RETURNS void
AS 'MODULE_PATHNAME', 'ora_utl_smtp_write_data'
LANGUAGE C VOLATILE;

CREATE FUNCTION sys.ora_utl_smtp_close_data(sd integer)
RETURNS sys.utl_smtp_reply
AS 'MODULE_PATHNAME', 'ora_utl_smtp_close_data'
LANGUAGE C VOLATILE;

CREATE FUNCTION sys.ora_utl_smtp_close_connection(sd integer)
RETURNS void
AS 'MODULE_PATHNAME', 'ora_utl_smtp_close_connection'
LANGUAGE C VOLATILE;

CREATE FUNCTION sys.ora_utl_smtp_format_data_frame(payload text, append_close_marker boolean DEFAULT true)
RETURNS text
AS 'MODULE_PATHNAME', 'ora_utl_smtp_format_data_frame'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

-- Helper used by procedure overloads to raise ORA-29278 / ORA-29279 on 4xx / 5xx replies
CREATE FUNCTION sys.ora_utl_smtp_check_reply(r sys.utl_smtp_reply)
RETURNS void
LANGUAGE plpgsql
IMMUTABLE
SET search_path = pg_catalog, sys
AS $func$
BEGIN
	IF r.code >= 400 AND r.code < 500 THEN
		RAISE EXCEPTION 'ORA-29278: SMTP transient error: % %', r.code, COALESCE(r.text, '')
			USING ERRCODE = '08006';
	ELSIF r.code >= 500 THEN
		RAISE EXCEPTION 'ORA-29279: SMTP permanent error: % %', r.code, COALESCE(r.text, '')
			USING ERRCODE = '38000';
	END IF;
END;
$func$;

-- Create UTL_SMTP package (both FUNCTION and PROCEDURE overloads; AUTHID CURRENT_USER)
CREATE OR REPLACE PACKAGE utl_smtp AUTHID CURRENT_USER IS

	FUNCTION open_connection(
		host		IN VARCHAR2,
		port		IN INTEGER DEFAULT 25,
		tx_timeout	IN INTEGER DEFAULT NULL
	) RETURN sys.utl_smtp_connection;

	FUNCTION helo(
		c			IN sys.utl_smtp_connection,
		domain		IN VARCHAR2
	) RETURN sys.utl_smtp_reply;

	PROCEDURE helo(
		c			IN sys.utl_smtp_connection,
		domain		IN VARCHAR2
	);

	FUNCTION ehlo(
		c			IN sys.utl_smtp_connection,
		domain		IN VARCHAR2
	) RETURN sys.utl_smtp_reply;

	PROCEDURE ehlo(
		c			IN sys.utl_smtp_connection,
		domain		IN VARCHAR2
	);

	FUNCTION mail(
		c			IN sys.utl_smtp_connection,
		sender		IN VARCHAR2,
		parameters	IN VARCHAR2 DEFAULT NULL
	) RETURN sys.utl_smtp_reply;

	PROCEDURE mail(
		c			IN sys.utl_smtp_connection,
		sender		IN VARCHAR2,
		parameters	IN VARCHAR2 DEFAULT NULL
	);

	FUNCTION rcpt(
		c			IN sys.utl_smtp_connection,
		recipient	IN VARCHAR2,
		parameters	IN VARCHAR2 DEFAULT NULL
	) RETURN sys.utl_smtp_reply;

	PROCEDURE rcpt(
		c			IN sys.utl_smtp_connection,
		recipient	IN VARCHAR2,
		parameters	IN VARCHAR2 DEFAULT NULL
	);

	FUNCTION open_data(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply;

	PROCEDURE open_data(
		c			IN sys.utl_smtp_connection
	);

	PROCEDURE write_data(
		c			IN sys.utl_smtp_connection,
		data		IN VARCHAR2
	);

	FUNCTION close_data(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply;

	PROCEDURE close_data(
		c			IN sys.utl_smtp_connection
	);

	FUNCTION rset(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply;

	PROCEDURE rset(
		c			IN sys.utl_smtp_connection
	);

	FUNCTION noop(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply;

	PROCEDURE noop(
		c			IN sys.utl_smtp_connection
	);

	FUNCTION quit(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply;

	PROCEDURE quit(
		c			IN sys.utl_smtp_connection
	);

	PROCEDURE close_connection(
		c			IN sys.utl_smtp_connection
	);

END utl_smtp;

CREATE OR REPLACE PACKAGE BODY utl_smtp IS

	FUNCTION open_connection(
		host		IN VARCHAR2,
		port		IN INTEGER DEFAULT 25,
		tx_timeout	IN INTEGER DEFAULT NULL
	) RETURN sys.utl_smtp_connection IS
		v_conn sys.utl_smtp_connection;
	BEGIN
		v_conn.host := host;
		v_conn.port := COALESCE(port, 25);
		v_conn.tx_timeout := tx_timeout;
		v_conn.private_sd := sys.ora_utl_smtp_open_connection(host, v_conn.port, tx_timeout);
		RETURN v_conn;
	END;

	FUNCTION helo(
		c			IN sys.utl_smtp_connection,
		domain		IN VARCHAR2
	) RETURN sys.utl_smtp_reply IS
	BEGIN
		RETURN sys.ora_utl_smtp_command(c.private_sd, 'HELO', domain);
	END;

	PROCEDURE helo(
		c			IN sys.utl_smtp_connection,
		domain		IN VARCHAR2
	) IS
		v_reply sys.utl_smtp_reply;
	BEGIN
		v_reply := sys.ora_utl_smtp_command(c.private_sd, 'HELO', domain);
		PERFORM sys.ora_utl_smtp_check_reply(v_reply);
	END;

	FUNCTION ehlo(
		c			IN sys.utl_smtp_connection,
		domain		IN VARCHAR2
	) RETURN sys.utl_smtp_reply IS
	BEGIN
		RETURN sys.ora_utl_smtp_command(c.private_sd, 'EHLO', domain);
	END;

	PROCEDURE ehlo(
		c			IN sys.utl_smtp_connection,
		domain		IN VARCHAR2
	) IS
		v_reply sys.utl_smtp_reply;
	BEGIN
		v_reply := sys.ora_utl_smtp_command(c.private_sd, 'EHLO', domain);
		PERFORM sys.ora_utl_smtp_check_reply(v_reply);
	END;

	FUNCTION mail(
		c			IN sys.utl_smtp_connection,
		sender		IN VARCHAR2,
		parameters	IN VARCHAR2 DEFAULT NULL
	) RETURN sys.utl_smtp_reply IS
		v_arg VARCHAR2(4000);
	BEGIN
		v_arg := 'FROM:<' || COALESCE(sender, '') || '>';
		IF parameters IS NOT NULL AND length(parameters) > 0 THEN
			v_arg := v_arg || ' ' || parameters;
		END IF;
		RETURN sys.ora_utl_smtp_command(c.private_sd, 'MAIL', v_arg);
	END;

	PROCEDURE mail(
		c			IN sys.utl_smtp_connection,
		sender		IN VARCHAR2,
		parameters	IN VARCHAR2 DEFAULT NULL
	) IS
		v_reply sys.utl_smtp_reply;
	BEGIN
		v_reply := mail(c, sender, parameters);
		PERFORM sys.ora_utl_smtp_check_reply(v_reply);
	END;

	FUNCTION rcpt(
		c			IN sys.utl_smtp_connection,
		recipient	IN VARCHAR2,
		parameters	IN VARCHAR2 DEFAULT NULL
	) RETURN sys.utl_smtp_reply IS
		v_arg VARCHAR2(4000);
	BEGIN
		v_arg := 'TO:<' || COALESCE(recipient, '') || '>';
		IF parameters IS NOT NULL AND length(parameters) > 0 THEN
			v_arg := v_arg || ' ' || parameters;
		END IF;
		RETURN sys.ora_utl_smtp_command(c.private_sd, 'RCPT', v_arg);
	END;

	PROCEDURE rcpt(
		c			IN sys.utl_smtp_connection,
		recipient	IN VARCHAR2,
		parameters	IN VARCHAR2 DEFAULT NULL
	) IS
		v_reply sys.utl_smtp_reply;
	BEGIN
		v_reply := rcpt(c, recipient, parameters);
		PERFORM sys.ora_utl_smtp_check_reply(v_reply);
	END;

	FUNCTION open_data(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply IS
	BEGIN
		RETURN sys.ora_utl_smtp_open_data(c.private_sd);
	END;

	PROCEDURE open_data(
		c			IN sys.utl_smtp_connection
	) IS
		v_reply sys.utl_smtp_reply;
	BEGIN
		v_reply := sys.ora_utl_smtp_open_data(c.private_sd);
		PERFORM sys.ora_utl_smtp_check_reply(v_reply);
	END;

	PROCEDURE write_data(
		c			IN sys.utl_smtp_connection,
		data		IN VARCHAR2
	) IS
	BEGIN
		PERFORM sys.ora_utl_smtp_write_data(c.private_sd, data);
	END;

	FUNCTION close_data(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply IS
	BEGIN
		RETURN sys.ora_utl_smtp_close_data(c.private_sd);
	END;

	PROCEDURE close_data(
		c			IN sys.utl_smtp_connection
	) IS
		v_reply sys.utl_smtp_reply;
	BEGIN
		v_reply := sys.ora_utl_smtp_close_data(c.private_sd);
		PERFORM sys.ora_utl_smtp_check_reply(v_reply);
	END;

	FUNCTION rset(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply IS
	BEGIN
		RETURN sys.ora_utl_smtp_command(c.private_sd, 'RSET', NULL);
	END;

	PROCEDURE rset(
		c			IN sys.utl_smtp_connection
	) IS
		v_reply sys.utl_smtp_reply;
	BEGIN
		v_reply := sys.ora_utl_smtp_command(c.private_sd, 'RSET', NULL);
		PERFORM sys.ora_utl_smtp_check_reply(v_reply);
	END;

	FUNCTION noop(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply IS
	BEGIN
		RETURN sys.ora_utl_smtp_command(c.private_sd, 'NOOP', NULL);
	END;

	PROCEDURE noop(
		c			IN sys.utl_smtp_connection
	) IS
		v_reply sys.utl_smtp_reply;
	BEGIN
		v_reply := sys.ora_utl_smtp_command(c.private_sd, 'NOOP', NULL);
		PERFORM sys.ora_utl_smtp_check_reply(v_reply);
	END;

	FUNCTION quit(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply IS
		v_reply sys.utl_smtp_reply;
	BEGIN
		v_reply := sys.ora_utl_smtp_command(c.private_sd, 'QUIT', NULL);
		PERFORM sys.ora_utl_smtp_close_connection(c.private_sd);
		RETURN v_reply;
	END;

	PROCEDURE quit(
		c			IN sys.utl_smtp_connection
	) IS
		v_reply sys.utl_smtp_reply;
	BEGIN
		v_reply := quit(c);
		PERFORM sys.ora_utl_smtp_check_reply(v_reply);
	END;

	PROCEDURE close_connection(
		c			IN sys.utl_smtp_connection
	) IS
	BEGIN
		PERFORM sys.ora_utl_smtp_close_connection(c.private_sd);
	END;

END utl_smtp;

-- Restrict outbound SMTP access by default to prevent SSRF by unprivileged roles
REVOKE ALL ON PACKAGE utl_smtp FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_utl_smtp_open_connection(text, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_utl_smtp_command(integer, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_utl_smtp_open_data(integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_utl_smtp_write_data(integer, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_utl_smtp_close_data(integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION sys.ora_utl_smtp_close_connection(integer) FROM PUBLIC;
