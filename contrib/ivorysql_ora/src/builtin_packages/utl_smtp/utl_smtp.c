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
 * Uses PostgreSQL's non-blocking pgsocket + WaitLatchOrSocket +
 * CHECK_FOR_INTERRUPTS() loop so timeouts, explicit zero-timeout probes,
 * query cancellation, and POSIX/Windows socket waits all behave uniformly.
 *
 * contrib/ivorysql_ora/src/builtin_packages/utl_smtp/utl_smtp.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include <ctype.h>
#include <errno.h>

#include "access/htup_details.h"
#include "common/ip.h"
#include "fmgr.h"
#include "funcapi.h"
#include "lib/stringinfo.h"
#include "miscadmin.h"
#include "storage/ipc.h"
#include "storage/latch.h"
#include "utils/builtins.h"
#include "utils/timestamp.h"
#include "utils/wait_classes.h"

#define UTL_SMTP_MAX_CONNS		32
#define UTL_SMTP_DEFAULT_PORT	25
#define UTL_SMTP_MAX_LINE		2048
#define UTL_SMTP_SLOT_MASK		0x3F
#define UTL_SMTP_GEN_SHIFT		6

typedef struct UtlSmtpSlot
{
	bool		in_use;
	int32		generation;
	Oid			owner_role;
	pgsocket	sock;
	bool		has_timeout;
	int32		tx_timeout;
	bool		in_data;
	bool		at_line_start;
	bool		last_was_cr;
} UtlSmtpSlot;

static UtlSmtpSlot smtp_slots[UTL_SMTP_MAX_CONNS];
static int32 smtp_next_generation = 1;
static bool smtp_exit_registered = false;

PG_FUNCTION_INFO_V1(ora_utl_smtp_open_connection);
PG_FUNCTION_INFO_V1(ora_utl_smtp_command);
PG_FUNCTION_INFO_V1(ora_utl_smtp_open_data);
PG_FUNCTION_INFO_V1(ora_utl_smtp_write_data);
PG_FUNCTION_INFO_V1(ora_utl_smtp_close_data);
PG_FUNCTION_INFO_V1(ora_utl_smtp_close_connection);
PG_FUNCTION_INFO_V1(ora_utl_smtp_format_data_frame);

static void
utl_smtp_invalidate_slot(UtlSmtpSlot *slot)
{
	if (slot == NULL)
		return;
	if (slot->sock != PGINVALID_SOCKET)
		closesocket(slot->sock);
	slot->in_use = false;
	slot->generation = 0;
	slot->owner_role = InvalidOid;
	slot->sock = PGINVALID_SOCKET;
	slot->has_timeout = false;
	slot->tx_timeout = 0;
	slot->in_data = false;
	slot->at_line_start = true;
	slot->last_was_cr = false;
}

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
			utl_smtp_invalidate_slot(&smtp_slots[i]);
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

static bool
utl_smtp_is_wouldblock(void)
{
#ifdef WIN32
	int			err = WSAGetLastError();

	return (err == WSAEWOULDBLOCK || err == WSAEINPROGRESS || err == WSAEINTR);
#else
	return (errno == EAGAIN || errno == EWOULDBLOCK ||
			errno == EINPROGRESS || errno == EINTR);
#endif
}

/*
 * Interruptible socket wait compatible with both POSIX and Windows.
 *
 * - has_timeout == false (NULL tx_timeout): waits indefinitely while still
 *   honoring query cancellation and postmaster death.
 * - has_timeout == true && timeout_sec == 0: performs an immediate non-blocking
 *   readiness probe (0ms) and fails with ORA-29278 if not immediately ready.
 * - has_timeout == true && timeout_sec > 0: waits up to the remaining deadline.
 */
static bool
utl_smtp_wait_socket(pgsocket fd, int io_flag, bool has_timeout,
					 TimestampTz deadline)
{
	for (;;)
	{
		int			events = WL_LATCH_SET | WL_EXIT_ON_PM_DEATH | io_flag;
		long		wait_ms = -1L;
		int			rc;

		CHECK_FOR_INTERRUPTS();

		if (has_timeout)
		{
			TimestampTz now = GetCurrentTimestamp();
			int64		rem_us = deadline - now;

			if (rem_us <= 0)
				wait_ms = 0L;
			else
			{
				int64		rem_ms = (rem_us + 999) / 1000;

				wait_ms = (rem_ms > (int64) INT_MAX) ? (long) INT_MAX : (long) rem_ms;
			}
			events |= WL_TIMEOUT;
		}

		rc = WaitLatchOrSocket(MyLatch, events, fd, wait_ms, PG_WAIT_EXTENSION);

		if (rc & WL_LATCH_SET)
		{
			ResetLatch(MyLatch);
			CHECK_FOR_INTERRUPTS();
		}

		if (rc & io_flag)
			return true;

		if (has_timeout && (rc & WL_TIMEOUT))
			return false;
	}
}

static TimestampTz
utl_smtp_make_deadline(bool has_timeout, int32 timeout_sec)
{
	if (!has_timeout)
		return 0;
	if (timeout_sec <= 0)
		return GetCurrentTimestamp();
	return TimestampTzPlusMilliseconds(GetCurrentTimestamp(),
									   (int64) timeout_sec * 1000);
}

static UtlSmtpSlot *
utl_smtp_get_slot(int32 handle)
{
	int			slot_idx;
	int32		gen;
	UtlSmtpSlot *slot;

	if (handle <= 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-29277: invalid SMTP operation")));

	slot_idx = (handle & UTL_SMTP_SLOT_MASK) - 1;
	gen = handle >> UTL_SMTP_GEN_SHIFT;

	if (slot_idx < 0 || slot_idx >= UTL_SMTP_MAX_CONNS || gen <= 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-29277: invalid SMTP operation")));

	slot = &smtp_slots[slot_idx];
	if (!slot->in_use ||
		slot->sock == PGINVALID_SOCKET ||
		slot->generation != gen ||
		slot->owner_role != GetUserId())
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("ORA-29277: invalid SMTP operation")));

	return slot;
}

/*
 * Send all bytes over a non-blocking socket with interruptible timeout handling.
 * On uncertain transport failure, invalidates the slot so subsequent calls
 * cannot reuse a desynchronized stream.
 */
static void
utl_smtp_send_all(UtlSmtpSlot *slot, const char *buf, size_t len)
{
	size_t		sent = 0;
	TimestampTz deadline = utl_smtp_make_deadline(slot->has_timeout,
												  slot->tx_timeout);

	while (sent < len)
	{
		int			chunk = (len - sent > (size_t) INT_MAX) ? INT_MAX : (int) (len - sent);
		int			n;

		CHECK_FOR_INTERRUPTS();
		n = (int) send(slot->sock, buf + sent, chunk, 0);

		if (n > 0)
		{
			sent += (size_t) n;
			continue;
		}

		if (n < 0 && utl_smtp_is_wouldblock())
		{
			if (!utl_smtp_wait_socket(slot->sock, WL_SOCKET_WRITEABLE,
									  slot->has_timeout, deadline))
			{
				utl_smtp_invalidate_slot(slot);
				ereport(ERROR,
						(errcode(ERRCODE_CONNECTION_FAILURE),
						 errmsg("ORA-29278: SMTP transient error: timed out sending data")));
			}
			continue;
		}

		utl_smtp_invalidate_slot(slot);
		ereport(ERROR,
				(errcode(ERRCODE_CONNECTION_FAILURE),
				 errmsg("ORA-29278: SMTP transient error: failed to send data")));
	}
}

/*
 * Read a single or multi-line SMTP reply from the server (RFC 5321 section 4.2)
 * using interruptible non-blocking waits. Invalidates the slot on transport
 * or framing failure so partial/delayed responses cannot bleed into future commands.
 */
static void
utl_smtp_read_reply_fd(pgsocket fd, UtlSmtpSlot *slot, bool has_timeout,
					   int32 timeout_sec, int *code_out, StringInfo text_buf)
{
	char		line[UTL_SMTP_MAX_LINE];
	int			reply_code = 0;
	TimestampTz deadline = utl_smtp_make_deadline(has_timeout, timeout_sec);

	for (;;)
	{
		size_t		pos = 0;
		bool		got_lf = false;

		while (pos + 1 < sizeof(line))
		{
			char		ch;
			int			n;

			CHECK_FOR_INTERRUPTS();
			n = (int) recv(fd, &ch, 1, 0);

			if (n > 0)
			{
				if (ch == '\n')
				{
					got_lf = true;
					break;
				}
				if (ch != '\r')
					line[pos++] = ch;
				continue;
			}

			if (n < 0 && utl_smtp_is_wouldblock())
			{
				if (!utl_smtp_wait_socket(fd, WL_SOCKET_READABLE,
										  has_timeout, deadline))
				{
					utl_smtp_invalidate_slot(slot);
					ereport(ERROR,
							(errcode(ERRCODE_CONNECTION_FAILURE),
							 errmsg("ORA-29278: SMTP transient error: timed out reading reply")));
				}
				continue;
			}

			utl_smtp_invalidate_slot(slot);
			ereport(ERROR,
					(errcode(ERRCODE_CONNECTION_FAILURE),
					 errmsg("ORA-29278: SMTP transient error: connection closed while reading reply")));
		}
		line[pos] = '\0';

		if (!got_lf && pos + 1 >= sizeof(line))
		{
			utl_smtp_invalidate_slot(slot);
			ereport(ERROR,
					(errcode(ERRCODE_PROTOCOL_VIOLATION),
					 errmsg("ORA-29279: SMTP permanent error: reply line too long")));
		}

		if (pos < 3 ||
			!isdigit((unsigned char) line[0]) ||
			!isdigit((unsigned char) line[1]) ||
			!isdigit((unsigned char) line[2]))
		{
			utl_smtp_invalidate_slot(slot);
			ereport(ERROR,
					(errcode(ERRCODE_PROTOCOL_VIOLATION),
					 errmsg("ORA-29279: SMTP permanent error: malformed reply \"%s\"", line)));
		}

		reply_code = (line[0] - '0') * 100 +
			(line[1] - '0') * 10 +
			(line[2] - '0');

		if (text_buf->len > 0)
			appendStringInfoChar(text_buf, '\n');

		if (pos > 4)
			appendStringInfoString(text_buf, line + 4);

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
 * Non-blocking connect with interruptible WaitLatchOrSocket and SO_ERROR check.
 */
static bool
utl_smtp_connect_nonblock(pgsocket fd, const struct sockaddr *addr,
						  socklen_t addrlen, bool has_timeout,
						  int32 timeout_sec)
{
	int			ret;
	int			so_err = 0;
	socklen_t	so_len = sizeof(so_err);
	TimestampTz deadline = utl_smtp_make_deadline(has_timeout, timeout_sec);
#ifdef WIN32
	int			conn_flag = WL_SOCKET_CONNECTED;
#else
	int			conn_flag = WL_SOCKET_WRITEABLE;
#endif

	if (!pg_set_noblock(fd))
		return false;

	ret = connect(fd, addr, addrlen);
	if (ret == 0)
		return true;

	if (!utl_smtp_is_wouldblock())
		return false;

	if (!utl_smtp_wait_socket(fd, conn_flag, has_timeout, deadline))
		return false;

	if (getsockopt(fd, SOL_SOCKET, SO_ERROR, (char *) &so_err, &so_len) != 0 ||
		so_err != 0)
		return false;

	return true;
}

/*
 * ora_utl_smtp_open_connection(host text, port int4, tx_timeout int4) -> int4
 */
Datum
ora_utl_smtp_open_connection(PG_FUNCTION_ARGS)
{
	char	   *host;
	int32		port = UTL_SMTP_DEFAULT_PORT;
	bool		has_timeout = false;
	int32		tx_timeout = 0;
	char		portstr[16];
	struct addrinfo hints;
	struct addrinfo *addrs = NULL;
	struct addrinfo *p;
	volatile pgsocket fd = PGINVALID_SOCKET;
	int			slot_idx = -1;
	int			ret;
	int			reply_code = 0;
	StringInfoData reply_text;
	int			i;
	int32		gen;

	if (!superuser())
		ereport(ERROR,
				(errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
				 errmsg("permission denied for UTL_SMTP"),
				 errdetail("Only superusers may open outbound SMTP connections.")));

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
		has_timeout = true;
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

	PG_TRY();
	{
		for (p = addrs; p != NULL; p = p->ai_next)
		{
			fd = socket(p->ai_family, p->ai_socktype, p->ai_protocol);
			if (fd == PGINVALID_SOCKET)
				continue;

			if (utl_smtp_connect_nonblock(fd, p->ai_addr, (socklen_t) p->ai_addrlen,
										  has_timeout, tx_timeout))
				break;

			closesocket(fd);
			fd = PGINVALID_SOCKET;
		}
	}
	PG_CATCH();
	{
		if (fd != PGINVALID_SOCKET)
		{
			closesocket(fd);
			fd = PGINVALID_SOCKET;
		}
		pg_freeaddrinfo_all(hints.ai_family, addrs);
		PG_RE_THROW();
	}
	PG_END_TRY();

	pg_freeaddrinfo_all(hints.ai_family, addrs);

	if (fd == PGINVALID_SOCKET)
		ereport(ERROR,
				(errcode(ERRCODE_CONNECTION_FAILURE),
				 errmsg("ORA-29278: SMTP transient error: could not connect to %s:%d",
						host, port)));

	initStringInfo(&reply_text);
	PG_TRY();
	{
		utl_smtp_read_reply_fd(fd, NULL, has_timeout, tx_timeout,
							   &reply_code, &reply_text);
		utl_smtp_check_reply_status(reply_code, reply_text.data);
	}
	PG_CATCH();
	{
		closesocket(fd);
		PG_RE_THROW();
	}
	PG_END_TRY();

	utl_smtp_ensure_exit_hook();
	gen = smtp_next_generation++;
	if (smtp_next_generation <= 0 || smtp_next_generation > 0x01FFFFFF)
		smtp_next_generation = 1;

	smtp_slots[slot_idx].in_use = true;
	smtp_slots[slot_idx].generation = gen;
	smtp_slots[slot_idx].owner_role = GetUserId();
	smtp_slots[slot_idx].sock = fd;
	smtp_slots[slot_idx].has_timeout = has_timeout;
	smtp_slots[slot_idx].tx_timeout = tx_timeout;
	smtp_slots[slot_idx].in_data = false;
	smtp_slots[slot_idx].at_line_start = true;
	smtp_slots[slot_idx].last_was_cr = false;

	PG_RETURN_INT32((gen << UTL_SMTP_GEN_SHIFT) | (slot_idx + 1));
}

/*
 * ora_utl_smtp_command(sd int4, cmd text, arg text) -> sys.utl_smtp_reply
 *
 * Returns the full server reply (including 4xx/5xx) so function overloads let
 * callers inspect reply.code; procedure overloads raise ORA-29278/ORA-29279.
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

	initStringInfo(&reply_text);
	PG_TRY();
	{
		utl_smtp_send_all(slot, wire.data, (size_t) wire.len);
		utl_smtp_read_reply_fd(slot->sock, slot, slot->has_timeout,
							   slot->tx_timeout, &reply_code, &reply_text);
	}
	PG_CATCH();
	{
		utl_smtp_invalidate_slot(slot);
		PG_RE_THROW();
	}
	PG_END_TRY();

	if (reply_code == 354 && pg_strcasecmp(cmd, "DATA") == 0)
	{
		slot->in_data = true;
		slot->at_line_start = true;
		slot->last_was_cr = false;
	}

	return utl_smtp_build_reply_datum(fcinfo, reply_code, reply_text.data);
}

/*
 * ora_utl_smtp_open_data(sd int4) -> sys.utl_smtp_reply
 *
 * Transitions into DATA state only when the server replies with 354.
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

	initStringInfo(&reply_text);
	PG_TRY();
	{
		utl_smtp_send_all(slot, "DATA\r\n", 6);
		utl_smtp_read_reply_fd(slot->sock, slot, slot->has_timeout,
							   slot->tx_timeout, &reply_code, &reply_text);
	}
	PG_CATCH();
	{
		utl_smtp_invalidate_slot(slot);
		PG_RE_THROW();
	}
	PG_END_TRY();

	if (reply_code == 354)
	{
		slot->in_data = true;
		slot->at_line_start = true;
		slot->last_was_cr = false;
	}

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
	{
		PG_TRY();
		{
			utl_smtp_send_all(slot, wire.data, (size_t) wire.len);
		}
		PG_CATCH();
		{
			utl_smtp_invalidate_slot(slot);
			PG_RE_THROW();
		}
		PG_END_TRY();
	}

	PG_RETURN_VOID();
}

/*
 * ora_utl_smtp_close_data(sd int4) -> sys.utl_smtp_reply
 *
 * Implements UTL_SMTP.CLOSE_DATA (#1058): terminates the SMTP DATA phase by
 * sending the RFC 5321 end-of-data marker (<CRLF>.<CRLF>), resets the session
 * data-transfer state, and returns the server's final reply.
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

	initStringInfo(&reply_text);
	PG_TRY();
	{
		utl_smtp_send_all(slot, terminator.data, (size_t) terminator.len);

		slot->in_data = false;
		slot->at_line_start = true;
		slot->last_was_cr = false;

		utl_smtp_read_reply_fd(slot->sock, slot, slot->has_timeout,
							   slot->tx_timeout, &reply_code, &reply_text);
	}
	PG_CATCH();
	{
		utl_smtp_invalidate_slot(slot);
		PG_RE_THROW();
	}
	PG_END_TRY();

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
	utl_smtp_invalidate_slot(slot);

	PG_RETURN_VOID();
}

/*
 * ora_utl_smtp_format_data_frame(payload text, append_close_marker boolean) -> text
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
