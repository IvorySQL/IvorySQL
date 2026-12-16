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
 * Implementation of Oracle's UTL_URL package.
 * This module is part of ivorysql_ora extension.
 *
 * Provides the URL escape/unescape mechanism described by RFC 2396 (which is
 * what Oracle's UTL_URL implements).  Note that this is NOT the
 * x-www-form-urlencoded scheme: a space becomes "%20", never "+".
 *
 * Portions Copyright (c) 2025-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_packages/utl_url/utl_url.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "fmgr.h"
#include "lib/stringinfo.h"
#include "mb/pg_wchar.h"
#include "utils/builtins.h"

/*
 * RFC 2396 / Oracle UTL_URL character classes.
 *
 * "Unreserved" characters are always passed through unescaped:
 *		A-Z  a-z  0-9  -  _  .  !  ~  *  '  (  )
 *
 * "Reserved" characters are URL delimiters.  They are passed through when
 * escape_reserved_chars is FALSE (the Oracle default) and escaped when it is
 * TRUE:
 *		;  /  ?  :  @  &  =  +  $  ,
 *
 * Everything else (space, control characters, "<", ">", quotes, braces,
 * brackets, backslash, every non-ASCII byte, and literal "%" and "#"
 * characters) is an "illegal" URL character and is always escaped.  Escaping
 * "%" unconditionally means already-escaped input is double-escaped
 * ("a%20b" becomes "a%2520b"), matching Oracle's observed behaviour.
 */
#define UTL_URL_UNRESERVED_CHARS	"-_.!~*'()"
#define UTL_URL_RESERVED_CHARS		";/?:@&=+$,"

static bool utl_url_is_unreserved(unsigned char c);
static bool utl_url_is_reserved(unsigned char c);
static int	utl_url_hexval(unsigned char c);
static int	utl_url_charset_to_encoding(text *charset);
static void utl_url_append_pending(char **pending, int *pending_len,
								   int *pending_alloc, char byte);
static bool utl_url_pending_incomplete(int encoding, const char *pending,
									   int pending_len, int *char_start);

/*
 * utl_url_is_unreserved - is c an RFC 2396 unreserved character?
 *
 * Only plain ASCII alphanumerics qualify, so we deliberately avoid the
 * locale-dependent isalnum() here.
 */
static bool
utl_url_is_unreserved(unsigned char c)
{
	if ((c >= 'A' && c <= 'Z') ||
		(c >= 'a' && c <= 'z') ||
		(c >= '0' && c <= '9'))
		return true;

	return (c != '\0' && strchr(UTL_URL_UNRESERVED_CHARS, c) != NULL);
}

/*
 * utl_url_is_reserved - is c an RFC 2396 reserved (delimiter) character?
 */
static bool
utl_url_is_reserved(unsigned char c)
{
	return (c != '\0' && strchr(UTL_URL_RESERVED_CHARS, c) != NULL);
}

/*
 * utl_url_hexval - value of a single hex digit, or -1 if c is not one.
 *
 * Both upper and lower case digits are accepted on input; ESCAPE always
 * produces upper case, matching Oracle.
 */
static int
utl_url_hexval(unsigned char c)
{
	if (c >= '0' && c <= '9')
		return c - '0';
	if (c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	if (c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	return -1;
}

/*
 * utl_url_charset_to_encoding - resolve a url_charset argument.
 *
 * Accepts both IANA names ("ISO-8859-1", "UTF-8") and PostgreSQL names
 * ("LATIN1", "UTF8"); pg_char_to_encoding() normalises case, dashes and
 * underscores for us.
 *
 * Oracle raises BAD_FIXED_WIDTH_CHARSET (ORA-29274) for fixed-width multibyte
 * character sets.  PostgreSQL has no such encoding in its catalog at all
 * (UTF-16/UTF-32 are not supported), so that condition is unreachable here and
 * every rejected name lands in the "unrecognized" branch below; Oracle
 * reports those as ORA-01482 (unsupported character set).
 */
static int
utl_url_charset_to_encoding(text *charset)
{
	char	   *name = text_to_cstring(charset);
	int			encoding = pg_char_to_encoding(name);

	if (encoding < 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("UTL_URL: unrecognized URL character set \"%s\"", name)));

	pfree(name);

	return encoding;
}

/*
 * utl_url_append_pending - append one url_charset byte to the pending buffer.
 */
static void
utl_url_append_pending(char **pending, int *pending_len, int *pending_alloc,
					   char byte)
{
	if (*pending_len >= *pending_alloc)
	{
		*pending_alloc *= 2;
		*pending = repalloc(*pending, *pending_alloc + 1);
	}
	(*pending)[(*pending_len)++] = byte;
}

/*
 * utl_url_pending_incomplete - does pending[] end inside an incomplete
 * multibyte character in `encoding`?
 *
 * Advances *char_start past any complete characters so repeated checks
 * across the pending buffer take amortized O(1) time.
 */
static bool
utl_url_pending_incomplete(int encoding, const char *pending,
						   int pending_len, int *char_start)
{
	while (*char_start < pending_len)
	{
		int			rem = pending_len - *char_start;
		int			clen = pg_encoding_mblen_or_incomplete(encoding,
														   pending + *char_start,
														   rem);

		if (clen > rem)
			return true;
		*char_start += clen;
	}
	return false;
}

/*
 * ivorysql_utl_url_escape
 *
 * Oracle-compatible ESCAPE implementation:
 *   - Escapes illegal URL characters as %XX (upper-case hex)
 *   - Escapes the reserved delimiters as well when escape_reserved_chars is
 *     TRUE; passes them through when it is FALSE (Oracle's default)
 *   - Multibyte characters are first converted to url_charset and then each
 *     resulting byte is escaped separately, so a UTF-8 CJK character yields
 *     three %XX groups
 *   - A NULL url returns NULL
 *   - A NULL url_charset means "use the database encoding, do not convert",
 *     which is Oracle's documented behaviour for a NULL url_charset
 *
 * Oracle signature:
 *   UTL_URL.ESCAPE(url IN VARCHAR2,
 *                  escape_reserved_chars IN BOOLEAN DEFAULT FALSE,
 *                  url_charset IN VARCHAR2 DEFAULT utl_http.body_charset)
 *   RETURN VARCHAR2
 * Maps to: (text, bool, text) -> text
 *
 * Not declared STRICT: url_charset is legitimately NULL in the default case,
 * and a STRICT function would then wrongly return NULL for every call.
 */
PG_FUNCTION_INFO_V1(ivorysql_utl_url_escape);
Datum
ivorysql_utl_url_escape(PG_FUNCTION_ARGS)
{
	text	   *url;
	bool		escape_reserved;
	int			target_encoding;
	char	   *src;
	char	   *converted;
	int			len;
	int			i;
	StringInfoData buf;

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	url = PG_GETARG_TEXT_PP(0);

	/* A NULL boolean is treated like the default, FALSE */
	escape_reserved = PG_ARGISNULL(1) ? false : PG_GETARG_BOOL(1);

	target_encoding = PG_ARGISNULL(2) ? GetDatabaseEncoding() :
		utl_url_charset_to_encoding(PG_GETARG_TEXT_PP(2));

	/*
	 * Work on a NUL-terminated copy: pg_server_to_any() may hand the input
	 * pointer straight back, and the conversion helpers expect C strings.
	 */
	src = text_to_cstring(url);
	converted = pg_server_to_any(src, strlen(src), target_encoding);
	len = strlen(converted);

	initStringInfo(&buf);
	for (i = 0; i < len; i++)
	{
		unsigned char c = (unsigned char) converted[i];

		if (utl_url_is_unreserved(c) ||
			(!escape_reserved && utl_url_is_reserved(c)))
			appendStringInfoChar(&buf, (char) c);
		else
			appendStringInfo(&buf, "%%%02X", c);
	}

	/* The result is pure ASCII, hence valid in every server encoding */
	PG_RETURN_TEXT_P(cstring_to_text_with_len(buf.data, buf.len));
}

/*
 * ivorysql_utl_url_unescape
 *
 * Oracle-compatible UNESCAPE implementation:
 *   - Converts every %XX sequence back to the byte it encodes; all other
 *     characters are copied verbatim
 *   - Literal characters are already in the database encoding and are kept
 *     as they are; only the %XX-decoded bytes are interpreted in
 *     url_charset and converted to the database encoding, so a %E4%B8%AD
 *     group becomes one UTF-8 character
 *   - A NULL url returns NULL
 *   - A NULL url_charset means "the bytes are already in the database
 *     encoding, do not convert"
 *   - A "%" that is not followed by two hexadecimal digits raises an error.
 *     Oracle raises UTL_URL.BAD_URL (ORA-29262) here
 *   - %00 is rejected: PostgreSQL text values cannot contain a NUL byte
 *
 * Oracle signature:
 *   UTL_URL.UNESCAPE(url IN VARCHAR2,
 *                    url_charset IN VARCHAR2 DEFAULT utl_http.body_charset)
 *   RETURN VARCHAR2
 * Maps to: (text, text) -> text
 */
PG_FUNCTION_INFO_V1(ivorysql_utl_url_unescape);
Datum
ivorysql_utl_url_unescape(PG_FUNCTION_ARGS)
{
	text	   *url;
	int			source_encoding;
	char	   *src;
	int			src_len;
	StringInfoData out;		/* output, in database encoding */
	char	   *pending;	/* accumulated %XX bytes, in url_charset */
	int			pending_len;
	int			pending_alloc;
	int			pending_char_start;
	int			i;

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	url = PG_GETARG_TEXT_PP(0);

	source_encoding = PG_ARGISNULL(1) ? GetDatabaseEncoding() :
		utl_url_charset_to_encoding(PG_GETARG_TEXT_PP(1));

	src = text_to_cstring(url);
	src_len = strlen(src);

	/*
	 * Walk the URL byte by byte.  Literal characters are already in the
	 * database encoding and are appended to the output directly; %XX
	 * decoded bytes are accumulated in a separate buffer and flushed
	 * (converted from url_charset to the database encoding) whenever a
	 * literal character or the end of the string is encountered.  Keeping
	 * the two encoding domains separate matters when url_charset differs
	 * from the database encoding: mixing them into one buffer would
	 * misinterpret database-encoded literal bytes as url_charset bytes
	 * (a UTF-8 literal in a LATIN1 url_charset would come back mangled).
	 */
	initStringInfo(&out);
	pending_alloc = 64;
	pending = palloc(pending_alloc + 1);
	pending_len = 0;
	pending_char_start = 0;
	i = 0;

	while (i < src_len)
	{
		if (src[i] == '%')
		{
			int			hi;
			int			lo;

			if (i + 2 >= src_len)
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						 errmsg("UTL_URL.UNESCAPE: truncated escape code sequence in URL"),
						 errdetail("A \"%%\" at position %d is not followed by two hexadecimal digits.",
								   i + 1)));

			hi = utl_url_hexval((unsigned char) src[i + 1]);
			lo = utl_url_hexval((unsigned char) src[i + 2]);

			if (hi < 0 || lo < 0)
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						 errmsg("UTL_URL.UNESCAPE: badly formed escape code sequence in URL"),
						 errdetail("The escape code sequence at position %d is not \"%%\" followed by two hexadecimal digits.",
								   i + 1)));

			if (hi == 0 && lo == 0)
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						 errmsg("UTL_URL.UNESCAPE: escaped NUL character (%%00) is not supported")));

			utl_url_append_pending(&pending, &pending_len, &pending_alloc,
								   (char) ((hi << 4) | lo));
			i += 3;
		}
		else if (pending_len > 0 &&
				 !IS_HIGHBIT_SET(src[i]) &&
				 utl_url_pending_incomplete(source_encoding, pending,
											pending_len, &pending_char_start))
		{
			/*
			 * Multibyte encodings such as SJIS, GBK, BIG5, UHC and GB18030
			 * permit ASCII-range trailing bytes (0x30-0x7E).  Keep an
			 * unescaped ASCII literal byte in `pending` while a preceding
			 * %XX sequence has started an incomplete character so the whole
			 * multibyte sequence is converted as a unit.
			 */
			utl_url_append_pending(&pending, &pending_len, &pending_alloc,
								   src[i]);
			i++;
		}
		else
		{
			/*
			 * Literal character: flush any accumulated %XX bytes (which
			 * are in url_charset) through the charset conversion before
			 * appending this byte, which is already in the database
			 * encoding.
			 */
			if (pending_len > 0)
			{
				char	   *converted;
				int			converted_len;

				/*
				 * pg_any_to_server() may return the input pointer
				 * unchanged, so terminate the buffer for strlen().
				 */
				pending[pending_len] = '\0';

				/*
				 * pg_any_to_server() validates the byte string even when
				 * no conversion is required, so a %XX group that does not
				 * form a valid character in url_charset is reported rather
				 * than silently stored.
				 */
				converted = pg_any_to_server(pending, pending_len,
											 source_encoding);
				converted_len = strlen(converted);
				appendBinaryStringInfo(&out, converted, converted_len);
				pending_len = 0;
				pending_char_start = 0;
			}
			appendStringInfoChar(&out, src[i]);
			i++;
		}
	}

	/* Flush any trailing %XX bytes */
	if (pending_len > 0)
	{
		char	   *converted;
		int			converted_len;

		pending[pending_len] = '\0';
		converted = pg_any_to_server(pending, pending_len,
									 source_encoding);
		converted_len = strlen(converted);
		appendBinaryStringInfo(&out, converted, converted_len);
	}

	PG_RETURN_TEXT_P(cstring_to_text_with_len(out.data, out.len));
}
