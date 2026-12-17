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
 * utl_smtp.c
 *
 * Oracle-compatible UTL_SMTP package implementation (RFC 5321), including
 * OPEN_CONNECTION, HELO, EHLO, MAIL, RCPT, OPEN_DATA, WRITE_DATA,
 * CLOSE_DATA (#1058), RSET, NOOP, QUIT, and CLOSE_CONNECTION.
 *
 * Uses PostgreSQL's portable pgsocket / pg_getaddrinfo_all / closesocket
 * abstractions so the module builds cleanly on both POSIX and Windows.
 *
 * contrib/ivorysql_ora/src/builtin_packages/utl_smtp/utl_smtp.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include <ctype.h>

#include "access/htup_details.h"
#include "common/ip.h"
#include "fmgr.h"
#include "funcapi.h"
#include "lib/stringinfo.h"
#include "storage/ipc.h"
#include "utils/builtins.h"

#define UTL_SMTP_MAX_CONNS		32
#define UTL_SMTP_DEFAULT_PORT	25
#define UTL_SMTP_MAX_LINE		2048

typedef struct UtlSmtpSlot
{
	bool		in_use;
	pgsocket	sock;
	bool		in_data;
	bool		at_line_start;
	bool		last_was_cr;
} UtlSmtpSlot;

static UtlSmtpSlot smtp_slots[UTL_SMTP_MAX_CONNS];
static bool smtp_exit_registered = false;

PG_FUNCTION_INFO_V1(ora_utl_smtp_open_connection);
PG_FUNCTION_INFO_V1(ora_utl_smtp_command);
PG_FUNCTION_INFO_V1(ora_utl_smtp_open_data);
PG_FUNCTION_INFO_V1(ora_utl_smtp_write_data);
PG_FUNCTION_INFO_V1(ora_utl_smtp_close_data);
PG_FUNCTION_INFO_V1(ora_utl_smtp_close_connection);
PG_FUNCTION_INFO_V1(ora_utl_smtp_format_data_frame);

/*
 * Close all open SMTP sockets on backend exit to avoid descriptor leaks.
 */
static void
utl_smtp_on_proc_exit(int code, Datum arg)
{
	int			i;

	for (i = 0; i < UTL_SMTP_MAX_CONNS; i++)
	{
		if (smtp_slots[i].in_use)
		{
			if (smtp_slots[i].sock != PGINVALID_SOCKET)
				closesocket(smtp_slots[i].sock);
			smtp_slots[i].in_use = false;
			smtp_slots[i].sock = PGINVALID_SOCKET;
			smtp_slots[i].in_data = false;
		}
	}
}

static void
utl_smtp_ensure_exit_hook(void)
{
	if (!smtp_exit_registered)
	{
		on_proc_exit(utl_smtp_on_proc_exit, (Datum) 0);
		smtp_exit_registered = true;
	}
}

static void
utl_smtp_set_timeout(pgsocket fd, int timeout_sec)
{
	if (timeout_sec <= 0)
		return;

#ifdef WIN32
	{
		DWORD		ms = (DWORD) timeout_sec * 1000;

		(void) setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO,
						  (const char *) &ms, sizeof(ms));
		(void) setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO,
						  (const char *) &ms, sizeof(ms));
	}
#else
	{
		struct timeval tv;

		tv.tv_sec = timeout_sec;
		tv.tv_usec = 0;
		(void) setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO,
						  (const void *) &tv, sizeof(tv));
		(void) setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO,
						  (const void *) &tv, sizeof(tv));
	}
#endif
}

static UtlSmtpSlot *
utl_smtp_get_slot(int sd)
{
	if (sd < 1 || sd > UTL_SMTP_MAX_CONNS)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-29277: invalid SMTP operation")));

	if (!smtp_slots[sd - 1].in_use ||
		smtp_slots[sd - 1].sock == PGINVALID_SOCKET)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-29277: invalid SMTP operation")));

	return &smtp_slots[sd - 1];
}

static void
utl_smtp_send_all(pgsocket fd, const char *buf, size_t len)
{
	size_t		sent = 0;

	while (sent < len)
	{
		int			chunk = (len - sent > (size_t) INT_MAX) ? INT_MAX : (int) (len - sent);
		int			n = (int) send(fd, buf + sent, chunk, 0);

		if (n <= 0)
			ereport(ERROR,
					(errcode(ERRCODE_CONNECTION_FAILURE),
					 errmsg("ORA-29278: SMTP transient error: failed to send data")));

		sent += (size_t) n;
	}
}

/*
 * Read a single or multi-line SMTP reply from the server (RFC 5321 section 4.2).
 * Populates *code_out and appends the reply text to text_buf.
 */
static void
utl_smtp_read_reply(pgsocket fd, int *code_out, StringInfo text_buf)
{
	char		line[UTL_SMTP_MAX_LINE];
	int			reply_code = 0;

	for (;;)
	{
		size_t		pos = 0;
		bool		got_lf = false;

		while (pos + 1 < sizeof(line))
		{
			char		ch;
			int			n = (int) recv(fd, &ch, 1, 0);

			if (n <= 0)
				ereport(ERROR,
						(errcode(ERRCODE_CONNECTION_FAILURE),
						 errmsg("ORA-29278: SMTP transient error: connection closed while reading reply")));

			if (ch == '\n')
			{
				got_lf = true;
				break;
			}
			if (ch != '\r')
				line[pos++] = ch;
		}
		line[pos] = '\0';

		if (!got_lf && pos + 1 >= sizeof(line))
			ereport(ERROR,
					(errcode(ERRCODE_PROTOCOL_VIOLATION),
					 errmsg("ORA-29279: SMTP permanent error: reply line too long")));

		if (pos < 3 ||
			!isdigit((unsigned char) line[0]) ||
			!isdigit((unsigned char) line[1]) ||
			!isdigit((unsigned char) line[2]))
			ereport(ERROR,
					(errcode(ERRCODE_PROTOCOL_VIOLATION),
					 errmsg("ORA-29279: SMTP permanent error: malformed reply \"%s\"", line)));

		reply_code = (line[0] - '0') * 100 +
			(line[1] - '0') * 10 +
			(line[2] - '0');

		if (text_buf->len > 0)
			appendStringInfoChar(text_buf, '\n');

		if (pos > 4)
			appendStringInfoString(text_buf, line + 4);

		/* Multi-line reply continues when 4th character is '-' */
		if (pos >= 4 && line[3] == '-')
			continue;

		break;
	}

	*code_out = reply_code;
}

static void
utl_smtp_check_reply_status(int code, const char *text)
{
	if (code >= 400 && code < 500)
		ereport(ERROR,
				(errcode(ERRCODE_CONNECTION_FAILURE),
				 errmsg("ORA-29278: SMTP transient error: %d %s", code, text)));
	if (code >= 500)
		ereport(ERROR,
				(errcode(ERRCODE_EXTERNAL_ROUTINE_EXCEPTION),
				 errmsg("ORA-29279: SMTP permanent error: %d %s", code, text)));
}

static Datum
utl_smtp_build_reply_datum(FunctionCallInfo fcinfo, int code, const char *text)
{
	TupleDesc	tupdesc;
	Datum		values[2];
	bool		nulls[2] = {false, false};
	HeapTuple	tuple;

	if (get_call_result_type(fcinfo, NULL, &tupdesc) != TYPEFUNC_COMPOSITE)
		elog(ERROR, "return type must be a row type");

	values[0] = Int32GetDatum(code);
	values[1] = CStringGetTextDatum(text ? text : "");
	tuple = heap_form_tuple(tupdesc, values, nulls);
	return HeapTupleGetDatum(tuple);
}

/*
 * Format SMTP DATA payload with RFC 5321 section 4.5.2 dot-stuffing and CRLF
 * normalization, updating line-state flags across chunked WRITE_DATA calls.
 */
static void
utl_smtp_encode_data_chunk(const char *data, size_t len,
						   bool *at_line_start, bool *last_was_cr,
						   StringInfo out)
{
	size_t		i;

	for (i = 0; i < len; i++)
	{
		char		ch = data[i];

		if (ch == '\r')
		{
			appendStringInfoString(out, "\r\n");
			*at_line_start = true;
			*last_was_cr = true;
		}
		else if (ch == '\n')
		{
			if (!(*last_was_cr))
			{
				appendStringInfoString(out, "\r\n");
				*at_line_start = true;
			}
			*last_was_cr = false;
		}
		else
		{
			if (*at_line_start && ch == '.')
				appendStringInfoChar(out, '.');
			appendStringInfoChar(out, ch);
			*at_line_start = false;
			*last_was_cr = false;
		}
	}
}

/*
 * Append RFC 5321 DATA termination sequence (<CRLF>.<CRLF>).
 */
static void
utl_smtp_append_close_data_terminator(bool at_line_start, StringInfo out)
{
	if (!at_line_start)
		appendStringInfoString(out, "\r\n");
	appendStringInfoString(out, ".\r\n");
}

static void
utl_smtp_reject_crlf(const char *val, const char *param_name)
{
	const char *p;

	for (p = val; *p != '\0'; p++)
	{
		if (*p == '\r' || *p == '\n')
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("ORA-29277: invalid SMTP operation: %s must not contain CR or LF",
							param_name)));
	}
}

/*
 * ora_utl_smtp_open_connection(host text, port int4, tx_timeout int4) -> int4
 */
Datum
ora_utl_smtp_open_connection(PG_FUNCTION_ARGS)
{
	char	   *host;
	int32		port = UTL_SMTP_DEFAULT_PORT;
	int32		tx_timeout = 0;
	char		portstr[16];
	struct addrinfo hints;
	struct addrinfo *addrs = NULL;
	struct addrinfo *p;
	pgsocket	fd = PGINVALID_SOCKET;
	int			slot_idx = -1;
	int			ret;
	int			reply_code = 0;
	StringInfoData reply_text;
	int			i;

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-29278: SMTP transient error: host must not be NULL or empty")));

	host = text_to_cstring(PG_GETARG_TEXT_PP(0));
	if (host[0] == '\0')
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-29278: SMTP transient error: host must not be NULL or empty")));

	if (!PG_ARGISNULL(1))
		port = PG_GETARG_INT32(1);

	if (port < 1 || port > 65535)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-29277: invalid SMTP operation: invalid port %d", port)));

	if (!PG_ARGISNULL(2))
	{
		tx_timeout = PG_GETARG_INT32(2);
		if (tx_timeout < 0)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("ORA-29277: invalid SMTP operation: invalid tx_timeout %d",
							tx_timeout)));
	}

	for (i = 0; i < UTL_SMTP_MAX_CONNS; i++)
	{
		if (!smtp_slots[i].in_use)
		{
			slot_idx = i;
			break;
		}
	}

	if (slot_idx < 0)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("ORA-29278: SMTP transient error: maximum concurrent SMTP connections reached")));

	snprintf(portstr, sizeof(portstr), "%d", port);
	memset(&hints, 0, sizeof(hints));
	hints.ai_family = AF_UNSPEC;
	hints.ai_socktype = SOCK_STREAM;

	ret = pg_getaddrinfo_all(host, portstr, &hints, &addrs);
	if (ret != 0 || addrs == NULL)
	{
		if (addrs != NULL)
			pg_freeaddrinfo_all(hints.ai_family, addrs);
		ereport(ERROR,
				(errcode(ERRCODE_CONNECTION_FAILURE),
				 errmsg("ORA-29278: SMTP transient error: could not resolve host %s", host)));
	}

	for (p = addrs; p != NULL; p = p->ai_next)
	{
		fd = socket(p->ai_family, p->ai_socktype, p->ai_protocol);
		if (fd == PGINVALID_SOCKET)
			continue;

		utl_smtp_set_timeout(fd, tx_timeout);

		if (connect(fd, p->ai_addr, (int) p->ai_addrlen) == 0)
			break;

		closesocket(fd);
		fd = PGINVALID_SOCKET;
	}

	pg_freeaddrinfo_all(hints.ai_family, addrs);

	if (fd == PGINVALID_SOCKET)
		ereport(ERROR,
				(errcode(ERRCODE_CONNECTION_FAILURE),
				 errmsg("ORA-29278: SMTP transient error: could not connect to %s:%d",
						host, port)));

	initStringInfo(&reply_text);
	PG_TRY();
	{
		utl_smtp_read_reply(fd, &reply_code, &reply_text);
		utl_smtp_check_reply_status(reply_code, reply_text.data);
	}
	PG_CATCH();
	{
		closesocket(fd);
		PG_RE_THROW();
	}
	PG_END_TRY();

	utl_smtp_ensure_exit_hook();
	smtp_slots[slot_idx].in_use = true;
	smtp_slots[slot_idx].sock = fd;
	smtp_slots[slot_idx].in_data = false;
	smtp_slots[slot_idx].at_line_start = true;
	smtp_slots[slot_idx].last_was_cr = false;

	PG_RETURN_INT32(slot_idx + 1);
}

/*
 * ora_utl_smtp_command(sd int4, cmd text, arg text) -> sys.utl_smtp_reply
 */
Datum
ora_utl_smtp_command(PG_FUNCTION_ARGS)
{
	int32		sd;
	char	   *cmd;
	char	   *arg = NULL;
	UtlSmtpSlot *slot;
	StringInfoData wire;
	StringInfoData reply_text;
	int			reply_code = 0;

	if (PG_ARGISNULL(0) || PG_ARGISNULL(1))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-29277: invalid SMTP operation")));

	sd = PG_GETARG_INT32(0);
	cmd = text_to_cstring(PG_GETARG_TEXT_PP(1));
	if (!PG_ARGISNULL(2))
		arg = text_to_cstring(PG_GETARG_TEXT_PP(2));

	utl_smtp_reject_crlf(cmd, "command");
	if (arg != NULL)
		utl_smtp_reject_crlf(arg, "argument");

	slot = utl_smtp_get_slot(sd);
	if (slot->in_data)
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("ORA-29277: invalid SMTP operation")));

	initStringInfo(&wire);
	appendStringInfoString(&wire, cmd);
	if (arg != NULL && arg[0] != '\0')
	{
		appendStringInfoChar(&wire, ' ');
		appendStringInfoString(&wire, arg);
	}
	appendStringInfoString(&wire, "\r\n");

	utl_smtp_send_all(slot->sock, wire.data, (size_t) wire.len);

	initStringInfo(&reply_text);
	utl_smtp_read_reply(slot->sock, &reply_code, &reply_text);
	utl_smtp_check_reply_status(reply_code, reply_text.data);

	return utl_smtp_build_reply_datum(fcinfo, reply_code, reply_text.data);
}

/*
 * ora_utl_smtp_open_data(sd int4) -> sys.utl_smtp_reply
 */
Datum
ora_utl_smtp_open_data(PG_FUNCTION_ARGS)
{
	int32		sd;
	UtlSmtpSlot *slot;
	StringInfoData reply_text;
	int			reply_code = 0;

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-29277: invalid SMTP operation")));

	sd = PG_GETARG_INT32(0);
	slot = utl_smtp_get_slot(sd);

	if (slot->in_data)
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("ORA-29277: invalid SMTP operation")));

	utl_smtp_send_all(slot->sock, "DATA\r\n", 6);

	initStringInfo(&reply_text);
	utl_smtp_read_reply(slot->sock, &reply_code, &reply_text);
	utl_smtp_check_reply_status(reply_code, reply_text.data);

	if (reply_code != 354)
		ereport(ERROR,
				(errcode(ERRCODE_PROTOCOL_VIOLATION),
				 errmsg("ORA-29279: SMTP permanent error: %d %s",
						reply_code, reply_text.data)));

	slot->in_data = true;
	slot->at_line_start = true;
	slot->last_was_cr = false;

	return utl_smtp_build_reply_datum(fcinfo, reply_code, reply_text.data);
}

/*
 * ora_utl_smtp_write_data(sd int4, data text) -> void
 */
Datum
ora_utl_smtp_write_data(PG_FUNCTION_ARGS)
{
	int32		sd;
	UtlSmtpSlot *slot;
	text	   *data_txt;
	StringInfoData wire;

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-29277: invalid SMTP operation")));

	sd = PG_GETARG_INT32(0);
	slot = utl_smtp_get_slot(sd);

	if (!slot->in_data)
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("ORA-29277: invalid SMTP operation")));

	if (PG_ARGISNULL(1))
		PG_RETURN_VOID();

	data_txt = PG_GETARG_TEXT_PP(1);
	if (VARSIZE_ANY_EXHDR(data_txt) == 0)
		PG_RETURN_VOID();

	initStringInfo(&wire);
	utl_smtp_encode_data_chunk(VARDATA_ANY(data_txt),
							   (size_t) VARSIZE_ANY_EXHDR(data_txt),
							   &slot->at_line_start,
							   &slot->last_was_cr,
							   &wire);

	if (wire.len > 0)
		utl_smtp_send_all(slot->sock, wire.data, (size_t) wire.len);

	PG_RETURN_VOID();
}

/*
 * ora_utl_smtp_close_data(sd int4) -> sys.utl_smtp_reply
 *
 * Implements UTL_SMTP.CLOSE_DATA (#1058): terminates the SMTP DATA phase by
 * sending the RFC 5321 end-of-data marker (<CRLF>.<CRLF>), resets the session
 * data-transfer state, and reads the server's final response.
 */
Datum
ora_utl_smtp_close_data(PG_FUNCTION_ARGS)
{
	int32		sd;
	UtlSmtpSlot *slot;
	StringInfoData terminator;
	StringInfoData reply_text;
	int			reply_code = 0;

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-29277: invalid SMTP operation")));

	sd = PG_GETARG_INT32(0);
	slot = utl_smtp_get_slot(sd);

	if (!slot->in_data)
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("ORA-29277: invalid SMTP operation")));

	initStringInfo(&terminator);
	utl_smtp_append_close_data_terminator(slot->at_line_start, &terminator);
	utl_smtp_send_all(slot->sock, terminator.data, (size_t) terminator.len);

	slot->in_data = false;
	slot->at_line_start = true;
	slot->last_was_cr = false;

	initStringInfo(&reply_text);
	utl_smtp_read_reply(slot->sock, &reply_code, &reply_text);
	utl_smtp_check_reply_status(reply_code, reply_text.data);

	return utl_smtp_build_reply_datum(fcinfo, reply_code, reply_text.data);
}

/*
 * ora_utl_smtp_close_connection(sd int4) -> void
 */
Datum
ora_utl_smtp_close_connection(PG_FUNCTION_ARGS)
{
	int32		sd;
	UtlSmtpSlot *slot;

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-29277: invalid SMTP operation")));

	sd = PG_GETARG_INT32(0);
	slot = utl_smtp_get_slot(sd);

	if (slot->sock != PGINVALID_SOCKET)
		closesocket(slot->sock);

	slot->in_use = false;
	slot->sock = PGINVALID_SOCKET;
	slot->in_data = false;
	slot->at_line_start = true;
	slot->last_was_cr = false;

	PG_RETURN_VOID();
}

/*
 * ora_utl_smtp_format_data_frame(payload text, append_close_marker boolean) -> text
 *
 * Deterministic RFC 5321 dot-stuffing and CLOSE_DATA framing helper used both
 * internally and for offline regression verification without external network I/O.
 */
Datum
ora_utl_smtp_format_data_frame(PG_FUNCTION_ARGS)
{
	StringInfoData out;
	bool		at_line_start = true;
	bool		last_was_cr = false;
	bool		append_close = false;

	initStringInfo(&out);

	if (!PG_ARGISNULL(0))
	{
		text	   *payload = PG_GETARG_TEXT_PP(0);

		utl_smtp_encode_data_chunk(VARDATA_ANY(payload),
								   (size_t) VARSIZE_ANY_EXHDR(payload),
								   &at_line_start,
								   &last_was_cr,
								   &out);
	}

	if (!PG_ARGISNULL(1))
		append_close = PG_GETARG_BOOL(1);

	if (append_close)
		utl_smtp_append_close_data_terminator(at_line_start, &out);

	PG_RETURN_TEXT_P(cstring_to_text_with_len(out.data, out.len));
}
