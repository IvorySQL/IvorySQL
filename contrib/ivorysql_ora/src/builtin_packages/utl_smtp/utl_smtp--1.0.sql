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

-- Create UTL_SMTP package
CREATE OR REPLACE PACKAGE utl_smtp IS

	FUNCTION open_connection(
		host		IN VARCHAR2,
		port		IN INTEGER DEFAULT 25,
		tx_timeout	IN INTEGER DEFAULT NULL
	) RETURN sys.utl_smtp_connection;

	FUNCTION helo(
		c			IN sys.utl_smtp_connection,
		domain		IN VARCHAR2
	) RETURN sys.utl_smtp_reply;

	FUNCTION ehlo(
		c			IN sys.utl_smtp_connection,
		domain		IN VARCHAR2
	) RETURN sys.utl_smtp_reply;

	FUNCTION mail(
		c			IN sys.utl_smtp_connection,
		sender		IN VARCHAR2,
		parameters	IN VARCHAR2 DEFAULT NULL
	) RETURN sys.utl_smtp_reply;

	FUNCTION rcpt(
		c			IN sys.utl_smtp_connection,
		recipient	IN VARCHAR2,
		parameters	IN VARCHAR2 DEFAULT NULL
	) RETURN sys.utl_smtp_reply;

	FUNCTION open_data(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply;

	PROCEDURE write_data(
		c			IN sys.utl_smtp_connection,
		data		IN VARCHAR2
	);

	FUNCTION close_data(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply;

	FUNCTION rset(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply;

	FUNCTION noop(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply;

	FUNCTION quit(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply;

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

	FUNCTION ehlo(
		c			IN sys.utl_smtp_connection,
		domain		IN VARCHAR2
	) RETURN sys.utl_smtp_reply IS
	BEGIN
		RETURN sys.ora_utl_smtp_command(c.private_sd, 'EHLO', domain);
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

	FUNCTION open_data(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply IS
	BEGIN
		RETURN sys.ora_utl_smtp_open_data(c.private_sd);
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

	FUNCTION rset(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply IS
	BEGIN
		RETURN sys.ora_utl_smtp_command(c.private_sd, 'RSET', NULL);
	END;

	FUNCTION noop(
		c			IN sys.utl_smtp_connection
	) RETURN sys.utl_smtp_reply IS
	BEGIN
		RETURN sys.ora_utl_smtp_command(c.private_sd, 'NOOP', NULL);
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

	PROCEDURE close_connection(
		c			IN sys.utl_smtp_connection
	) IS
	BEGIN
		PERFORM sys.ora_utl_smtp_close_connection(c.private_sd);
	END;

END utl_smtp;

GRANT EXECUTE ON PACKAGE utl_smtp TO PUBLIC;
