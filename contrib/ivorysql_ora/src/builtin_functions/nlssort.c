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
 * nlssort.c
 *
 * Oracle-compatible NLSSORT(char [, 'nlsparam']) function.
 * Returns a RAW (bytea) collation sort key for the input character value.
 *
 * contrib/ivorysql_ora/src/builtin_functions/nlssort.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include <ctype.h>

#include "catalog/pg_collation.h"
#include "catalog/pg_conversion.h"
#include "catalog/pg_namespace.h"
#include "common/unicode_case.h"
#include "fmgr.h"
#include "lib/stringinfo.h"
#include "mb/pg_wchar.h"
#include "nodes/nodeFuncs.h"
#include "utils/builtins.h"
#include "utils/formatting.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/pg_locale.h"
#include "utils/syscache.h"
#include "varatt.h"

PG_FUNCTION_INFO_V1(ora_nlssort);
PG_FUNCTION_INFO_V1(ora_nlssort_param);

/*
 * Return a bytea copy of raw bytes [data, data + len).
 */
static bytea *
make_raw_sortkey(const char *data, size_t len)
{
	bytea	   *result = (bytea *) palloc(VARHDRSZ + len);

	SET_VARSIZE(result, VARHDRSZ + len);
	if (len > 0)
		memcpy(VARDATA(result), data, len);

	return result;
}

/*
 * Compute a binary sort key for the given collation OID.
 *
 * C/POSIX and builtin collations sort in raw server-encoding byte order.
 * Non-C collations use pg_strnxfrm() to generate linguistic sort keys and
 * never silently fall back to raw binary bytes.
 */
static bytea *
nlssort_with_collation(const char *src, size_t len, Oid collid)
{
	pg_locale_t locale;
	size_t		needed;
	size_t		actual;
	bytea	   *result;

	if (!OidIsValid(collid))
		collid = DEFAULT_COLLATION_OID;

	if (collid == C_COLLATION_OID)
		return make_raw_sortkey(src, len);

	locale = pg_newlocale_from_collation(collid);
	if (locale->collate_is_c)
		return make_raw_sortkey(src, len);

	/*
	 * PostgreSQL leaves pg_strxfrm_enabled() false for the libc provider
	 * unless TRUST_STRXFRM is defined (to avoid abbreviated-key mismatches
	 * with strcoll() in B-tree/sort internals).  For NLSSORT we call
	 * pg_strnxfrm() directly on POSIX libc locales (matching selfuncs.c),
	 * while rejecting platforms where libc strxfrm() is known broken or
	 * unsupported (Win32 UTF-8 and Cygwin) instead of silently returning raw
	 * binary keys.
	 */
#if defined(WIN32)
	if (!pg_strxfrm_enabled(locale) && GetDatabaseEncoding() == PG_UTF8)
	{
		char	   *collname = get_collation_name(collid);

		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("collation \"%s\" does not support sort key generation",
						collname ? collname : "unknown"),
				 errhint("Use an ICU collation or a C/POSIX/BINARY collation.")));
	}
#elif defined(__CYGWIN__)
	if (!pg_strxfrm_enabled(locale))
	{
		char	   *collname = get_collation_name(collid);

		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("collation \"%s\" does not support sort key generation",
						collname ? collname : "unknown"),
				 errhint("Use an ICU collation or a C/POSIX/BINARY collation.")));
	}
#endif

	if (len == 0)
		return make_raw_sortkey("", 0);

	needed = pg_strnxfrm(NULL, 0, src, len, locale);
	if (needed == (size_t) -1 ||
#ifdef WIN32
		needed == INT_MAX ||
#endif
		needed > MaxAllocSize - VARHDRSZ - 1)
	{
		char	   *collname = get_collation_name(collid);

		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("could not generate sort key for collation \"%s\"",
						collname ? collname : "unknown")));
	}

	result = (bytea *) palloc(VARHDRSZ + needed + 1);
	actual = pg_strnxfrm(VARDATA(result), needed + 1, src, len, locale);
	if (actual == (size_t) -1 ||
#ifdef WIN32
		actual == INT_MAX ||
#endif
		actual > MaxAllocSize - VARHDRSZ - 1)
	{
		char	   *collname = get_collation_name(collid);

		pfree(result);
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("could not generate sort key for collation \"%s\"",
						collname ? collname : "unknown")));
	}

	if (actual > needed)
	{
		size_t		retry;

		/* Retry once with the larger size reported by pg_strnxfrm */
		pfree(result);
		result = (bytea *) palloc(VARHDRSZ + actual + 1);
		retry = pg_strnxfrm(VARDATA(result), actual + 1, src, len, locale);
		if (retry == (size_t) -1 || retry > actual)
		{
			char	   *collname = get_collation_name(collid);

			pfree(result);
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("could not generate sort key for collation \"%s\"",
							collname ? collname : "unknown")));
		}
		actual = retry;
	}
	SET_VARSIZE(result, VARHDRSZ + actual);

	return result;
}

/*
 * Parse 'NLS_SORT = <sort_name>' from nlsparam.
 * Returns a palloc'd sort_name, or NULL if nlsparam is empty/whitespace-only.
 */
static char *
parse_nlssort_param(const char *param)
{
	const char *p = param;
	const char *end;
	size_t		len;
	char	   *sort_name;

	while (*p && isspace((unsigned char) *p))
		p++;

	if (*p == '\0')
		return NULL;

	if (pg_strncasecmp(p, "NLS_SORT", 8) != 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid NLS parameter \"%s\"", param),
				 errhint("Expected \"NLS_SORT = <sort_name>\".")));
	p += 8;

	while (*p && isspace((unsigned char) *p))
		p++;

	if (*p != '=')
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid NLS parameter \"%s\"", param),
				 errhint("Expected \"NLS_SORT = <sort_name>\".")));
	p++;

	while (*p && isspace((unsigned char) *p))
		p++;

	if (*p == '\0')
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("missing NLS_SORT value in \"%s\"", param)));

	end = p;
	while (*end && !isspace((unsigned char) *end))
		end++;

	len = (size_t) (end - p);

	/* Ensure nothing non-whitespace follows the sort name */
	while (*end && isspace((unsigned char) *end))
		end++;
	if (*end != '\0')
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid NLS parameter \"%s\"", param),
				 errhint("Expected a single \"NLS_SORT = <sort_name>\" specification.")));

	sort_name = palloc(len + 1);
	memcpy(sort_name, p, len);
	sort_name[len] = '\0';

	return sort_name;
}

/*
 * Compute case-insensitive, accent-sensitive binary sort key
 * (NLS_SORT = BINARY_CI).
 *
 * In UTF-8 databases, apply PostgreSQL's built-in Unicode simple case folding
 * directly so non-ASCII case pairs fold identically even when the database
 * LC_CTYPE is C/POSIX, while keeping accented and unaccented characters
 * distinct.
 *
 * In non-UTF-8 databases with built-in pg_catalog default conversions to and
 * from UTF-8, fold each character through Unicode and convert folded
 * codepoints back to the server encoding (retaining original server bytes for
 * caseless characters and for folded codepoints unrepresentable in the server
 * encoding, such as LATIN1 0xB5 -> U+03BC).  This preserves server-encoding
 * BINARY byte order for caseless characters while folding case pairs
 * representable in the database encoding.
 */
static bytea *
nlssort_binary_ci(const char *src, size_t len)
{
	int			enc = GetDatabaseEncoding();
	Oid			to_utf8 = InvalidOid;
	Oid			from_utf8 = InvalidOid;
	bytea	   *result;

	if (len == 0)
		return make_raw_sortkey("", 0);

	if (enc == PG_UTF8)
	{
		size_t		dstsize = len + 1;
		char	   *dst = palloc(dstsize);
		size_t		needed;

		needed = unicode_strfold(dst, dstsize, src, len, false);
		if (needed + 1 > dstsize)
		{
			if (needed > MaxAllocSize - VARHDRSZ - 1)
			{
				pfree(dst);
				ereport(ERROR,
						(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
						 errmsg("sort key length exceeds maximum allowed size")));
			}
			dstsize = needed + 1;
			dst = repalloc(dst, dstsize);
			needed = unicode_strfold(dst, dstsize, src, len, false);
			Assert(needed + 1 <= dstsize);
		}

		result = make_raw_sortkey(dst, needed);
		pfree(dst);
	}
	else if (enc != PG_SQL_ASCII &&
			 OidIsValid(to_utf8 = FindDefaultConversion(PG_CATALOG_NAMESPACE,
														enc, PG_UTF8)) &&
			 OidIsValid(from_utf8 = FindDefaultConversion(PG_CATALOG_NAMESPACE,
														  PG_UTF8, enc)))
	{
		StringInfoData buf;
		FmgrInfo	to_utf8_flinfo;
		FmgrInfo	from_utf8_flinfo;
		const char *p = src;
		const char *end = src + len;

		fmgr_info(to_utf8, &to_utf8_flinfo);
		fmgr_info(from_utf8, &from_utf8_flinfo);
		initStringInfo(&buf);

		while (p < end)
		{
			unsigned char ch = (unsigned char) *p;

			if (ch < 0x80)
			{
				appendStringInfoChar(&buf, (char) ((ch >= 'A' && ch <= 'Z') ?
												   (ch + ('a' - 'A')) : ch));
				p++;
			}
			else
			{
				int			clen;
				char		c_buf[MAX_MULTIBYTE_CHAR_LEN + 1];
				unsigned char u_buf[MAX_MULTIBYTE_CHAR_LEN * 4 + 1];
				char		f_buf[MAX_MULTIBYTE_CHAR_LEN * 4 + 1];
				unsigned char s_buf[MAX_MULTIBYTE_CHAR_LEN * 4 + 1];
				int			conv_src;
				size_t		u_len;
				size_t		f_len;

				clen = pg_encoding_mblen_or_incomplete(enc, p,
													   (size_t) (end - p));
				if (clen <= 0 || clen > (int) (end - p) ||
					clen > MAX_MULTIBYTE_CHAR_LEN)
					clen = 1;

				memcpy(c_buf, p, clen);
				c_buf[clen] = '\0';
				u_buf[0] = '\0';

				conv_src = DatumGetInt32(FunctionCall6(&to_utf8_flinfo,
													   Int32GetDatum(enc),
													   Int32GetDatum(PG_UTF8),
													   CStringGetDatum(c_buf),
													   CStringGetDatum((char *) u_buf),
													   Int32GetDatum(clen),
													   BoolGetDatum(true)));
				if (conv_src != clen)
				{
					appendBinaryStringInfo(&buf, p, clen);
					p += clen;
					continue;
				}

				u_len = strlen((char *) u_buf);
				f_len = unicode_strfold(f_buf, sizeof(f_buf),
										(char *) u_buf, u_len, false);

				if (f_len >= sizeof(f_buf) ||
					(f_len == u_len && memcmp(f_buf, u_buf, u_len) == 0))
				{
					appendBinaryStringInfo(&buf, p, clen);
				}
				else
				{
					int			back_src;

					s_buf[0] = '\0';
					back_src = DatumGetInt32(FunctionCall6(&from_utf8_flinfo,
														   Int32GetDatum(PG_UTF8),
														   Int32GetDatum(enc),
														   CStringGetDatum(f_buf),
														   CStringGetDatum((char *) s_buf),
														   Int32GetDatum((int) f_len),
														   BoolGetDatum(true)));
					if (back_src == (int) f_len)
						appendBinaryStringInfo(&buf, (char *) s_buf,
											   strlen((char *) s_buf));
					else
						appendBinaryStringInfo(&buf, p, clen);
				}

				p += clen;
			}
		}

		if ((size_t) buf.len > MaxAllocSize - VARHDRSZ)
		{
			pfree(buf.data);
			ereport(ERROR,
					(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
					 errmsg("sort key length exceeds maximum allowed size")));
		}

		result = make_raw_sortkey(buf.data, (size_t) buf.len);
		pfree(buf.data);
	}
	else
	{
		char	   *lowered = str_tolower(src, len, DEFAULT_COLLATION_OID);

		result = make_raw_sortkey(lowered, strlen(lowered));
		pfree(lowered);
	}

	return result;
}

/*
 * Lookup a named PostgreSQL collation in pg_catalog by exact name or
 * lowercased name.  Returns InvalidOid if not found.
 */
static Oid
lookup_nlssort_collation(const char *sort_name)
{
	int			enc = GetDatabaseEncoding();
	Oid			collid;
	char	   *lower_name;

	collid = GetSysCacheOid3(COLLNAMEENCNSP, Anum_pg_collation_oid,
							 CStringGetDatum(sort_name),
							 Int32GetDatum(enc),
							 ObjectIdGetDatum(PG_CATALOG_NAMESPACE));
	if (OidIsValid(collid))
		return collid;

	collid = GetSysCacheOid3(COLLNAMEENCNSP, Anum_pg_collation_oid,
							 CStringGetDatum(sort_name),
							 Int32GetDatum(-1),
							 ObjectIdGetDatum(PG_CATALOG_NAMESPACE));
	if (OidIsValid(collid))
		return collid;

	lower_name = asc_tolower(sort_name, strlen(sort_name));
	collid = GetSysCacheOid3(COLLNAMEENCNSP, Anum_pg_collation_oid,
							 CStringGetDatum(lower_name),
							 Int32GetDatum(enc),
							 ObjectIdGetDatum(PG_CATALOG_NAMESPACE));
	if (!OidIsValid(collid))
		collid = GetSysCacheOid3(COLLNAMEENCNSP, Anum_pg_collation_oid,
								 CStringGetDatum(lower_name),
								 Int32GetDatum(-1),
								 ObjectIdGetDatum(PG_CATALOG_NAMESPACE));
	pfree(lower_name);

	return collid;
}

/*
 * Obtain argument 0's collation from the call expression tree when available,
 * so that an explicit COLLATE clause on argument 1 (nlsparam) cannot override
 * argument 0's collation in NULL/whitespace fallback paths.
 */
static Oid
get_arg0_collation(FunctionCallInfo fcinfo)
{
	if (fcinfo->flinfo && fcinfo->flinfo->fn_expr &&
		IsA(fcinfo->flinfo->fn_expr, FuncExpr))
	{
		FuncExpr   *fexpr = (FuncExpr *) fcinfo->flinfo->fn_expr;

		if (list_length(fexpr->args) >= 1)
			return exprCollation((Node *) linitial(fexpr->args));
	}

	return PG_GET_COLLATION();
}

/*
 * ora_nlssort(text) -> bytea
 */
Datum
ora_nlssort(PG_FUNCTION_ARGS)
{
	text	   *txt = PG_GETARG_TEXT_PP(0);
	const char *src = VARDATA_ANY(txt);
	size_t		len = VARSIZE_ANY_EXHDR(txt);

	PG_RETURN_BYTEA_P(nlssort_with_collation(src, len, PG_GET_COLLATION()));
}

/*
 * ora_nlssort_param(text, text) -> bytea
 *
 * Non-strict so that a NULL nlsparam falls back to the input collation while
 * a NULL input string still returns NULL.
 */
Datum
ora_nlssort_param(PG_FUNCTION_ARGS)
{
	text	   *txt;
	const char *src;
	size_t		len;
	char	   *param_str;
	char	   *sort_name;
	bytea	   *result;

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	txt = PG_GETARG_TEXT_PP(0);
	src = VARDATA_ANY(txt);
	len = VARSIZE_ANY_EXHDR(txt);

	if (PG_ARGISNULL(1))
		PG_RETURN_BYTEA_P(nlssort_with_collation(src, len,
												 get_arg0_collation(fcinfo)));

	param_str = text_to_cstring(PG_GETARG_TEXT_PP(1));
	sort_name = parse_nlssort_param(param_str);
	pfree(param_str);

	if (sort_name == NULL)
		PG_RETURN_BYTEA_P(nlssort_with_collation(src, len,
												 get_arg0_collation(fcinfo)));

	if (pg_strcasecmp(sort_name, "BINARY") == 0 ||
		pg_strcasecmp(sort_name, "C") == 0 ||
		pg_strcasecmp(sort_name, "POSIX") == 0)
	{
		result = make_raw_sortkey(src, len);
	}
	else if (pg_strcasecmp(sort_name, "BINARY_CI") == 0)
	{
		result = nlssort_binary_ci(src, len);
	}
	else
	{
		Oid			collid = lookup_nlssort_collation(sort_name);

		if (!OidIsValid(collid))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("invalid NLS_SORT value \"%s\"", sort_name)));

		result = nlssort_with_collation(src, len, collid);
	}

	pfree(sort_name);
	PG_RETURN_BYTEA_P(result);
}
