-- Test Oracle-compatible UTL_SMTP package and CLOSE_DATA (#1058)
\pset format unaligned

-- 1. RFC 5321 dot-stuffing and CLOSE_DATA (<CRLF>.<CRLF>) framing verification
SELECT encode(convert_to(sys.ora_utl_smtp_format_data_frame('Hello SMTP', true), 'UTF8'), 'hex') AS frame_simple_no_trailing_crlf;
SELECT encode(convert_to(sys.ora_utl_smtp_format_data_frame(E'Hello\r\n.dotline\nplain\r\n', true), 'UTF8'), 'hex') AS frame_dot_stuffed;
SELECT encode(convert_to(sys.ora_utl_smtp_format_data_frame(NULL, true), 'UTF8'), 'hex') AS frame_empty_close;

-- 2. Validation and invalid-handle state-machine checks (both FUNCTION and PROCEDURE forms)
\set VERBOSITY terse

-- NULL / empty host rejected
SELECT utl_smtp.open_connection(NULL, 25);
SELECT utl_smtp.open_connection('', 25);

-- Out-of-range port and negative timeout rejected
SELECT utl_smtp.open_connection('127.0.0.1', 0);
SELECT utl_smtp.open_connection('127.0.0.1', 70000);
SELECT utl_smtp.open_connection('127.0.0.1', 25, -1);

-- Unresolvable host raises ORA-29278
SELECT utl_smtp.open_connection('invalid.smtp.ivorysql.invalid', 25, 1);

-- Calling CLOSE_DATA / WRITE_DATA / OPEN_DATA / HELO / QUIT on invalid handle raises ORA-29277
SELECT utl_smtp.close_data(ROW('127.0.0.1', 25, 1, 99)::sys.utl_smtp_connection);
CALL utl_smtp.close_data(ROW('127.0.0.1', 25, 1, 99)::sys.utl_smtp_connection);
CALL utl_smtp.write_data(ROW('127.0.0.1', 25, 1, 99)::sys.utl_smtp_connection, 'body');
SELECT utl_smtp.open_data(ROW('127.0.0.1', 25, 1, 99)::sys.utl_smtp_connection);
CALL utl_smtp.open_data(ROW('127.0.0.1', 25, 1, 99)::sys.utl_smtp_connection);
SELECT utl_smtp.helo(ROW('127.0.0.1', 25, 1, 99)::sys.utl_smtp_connection, 'example.com');
CALL utl_smtp.helo(ROW('127.0.0.1', 25, 1, 99)::sys.utl_smtp_connection, 'example.com');
SELECT utl_smtp.quit(ROW('127.0.0.1', 25, 1, 99)::sys.utl_smtp_connection);
CALL utl_smtp.close_connection(ROW('127.0.0.1', 25, 1, 99)::sys.utl_smtp_connection);

-- CRLF injection in SMTP command argument rejected with ORA-29277
SELECT utl_smtp.helo(ROW('127.0.0.1', 25, 1, 99)::sys.utl_smtp_connection, E'evil.com\r\nQUIT');

-- Procedure error-reply checker raises ORA-29278 (4xx) and ORA-29279 (5xx)
SELECT sys.ora_utl_smtp_check_reply(ROW(450, 'Mailbox busy')::sys.utl_smtp_reply);
SELECT sys.ora_utl_smtp_check_reply(ROW(550, 'User unknown')::sys.utl_smtp_reply);

\set VERBOSITY default

-- 3. Non-superuser role is denied outbound SMTP access by default (SSRF protection)
CREATE USER regress_utl_smtp_user;
SET SESSION AUTHORIZATION regress_utl_smtp_user;

\set VERBOSITY terse
SELECT utl_smtp.open_connection('127.0.0.1', 25);
SELECT sys.ora_utl_smtp_open_connection('127.0.0.1', 25, 1);
\set VERBOSITY default

RESET SESSION AUTHORIZATION;
DROP USER regress_utl_smtp_user;
