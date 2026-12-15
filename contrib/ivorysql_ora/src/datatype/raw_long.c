/*-------------------------------------------------------------------------
 * Copyright 2025 IvorySQL Global Development Team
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
 * raw_long.c
 *
 * Auxiliary routine for compatible with Oracle's LONG RAW data type.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/datatype/raw_long.c
 *
 * add the file for Oracle's built-in data types
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "access/hash.h"
#include "access/detoast.h"
#include "libpq/pqformat.h"
#include "nodes/nodeFuncs.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/guc.h"
#include "utils/varlena.h"
#include "mb/pg_wchar.h"
#include "fmgr.h"

#include "../include/common_datatypes.h"

#define MaxCharSize 32767

PG_FUNCTION_INFO_V1(oralongtypmodin);	
PG_FUNCTION_INFO_V1(oralongtypmodout);
PG_FUNCTION_INFO_V1(orarawtypmodin);
PG_FUNCTION_INFO_V1(orarawtypmodout);
PG_FUNCTION_INFO_V1(orabytea_to_raw_with_typmod);
PG_FUNCTION_INFO_V1(orachar_to_long_with_typmod);
PG_FUNCTION_INFO_V1(ora_text_to_raw);
PG_FUNCTION_INFO_V1(ora_raw_to_text);
PG_FUNCTION_INFO_V1(ora_raw_with_typmod);

static int32 longraw_typmodin(ArrayType *ta, const char *typename);
static char* longraw_typmodout(int32 typmod);

/*
 * LONG
 */
Datum
oralongtypmodin(PG_FUNCTION_ARGS)
{
	ArrayType  *ta = PG_GETARG_ARRAYTYPE_P(0);

	PG_RETURN_INT32(longraw_typmodin(ta, "long"));
}

Datum
oralongtypmodout(PG_FUNCTION_ARGS)
{
	int32		typmod = PG_GETARG_INT32(0);

	PG_RETURN_CSTRING(longraw_typmodout(typmod));
}

/*
 * RAW
 */
Datum
orarawtypmodin(PG_FUNCTION_ARGS)
{
	ArrayType  *ta = PG_GETARG_ARRAYTYPE_P(0);

	PG_RETURN_INT32(longraw_typmodin(ta, "raw"));
}

Datum
orarawtypmodout(PG_FUNCTION_ARGS)
{
	int32		typmod = PG_GETARG_INT32(0);

	PG_RETURN_CSTRING(longraw_typmodout(typmod));
}

/* A copy of the anychar_typmodin function, modified to longraw_typmodin */
static int32
longraw_typmodin(ArrayType *ta, const char *typename)
{
	int32		typmod;
	int32	   *tl;
	int			n;

	tl = ArrayGetIntegerTypmods(ta, &n);

	if (n != 1)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid type modifier")));

	if (*tl < 1)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("length for type %s must be at least 1", typename)));

	if (*tl > MaxCharSize)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("length for type %s cannot exceed %d",
						typename, MaxCharSize)));

	/*
	 * For largely historical reasons, the typmod is VARHDRSZ plus the number
	 * of characters; there is enough client-side code that knows about that
	 * that we'd better not change it.
	 */
	typmod = VARHDRSZ + *tl;

	return typmod;
}

static char*
longraw_typmodout(int32 typmod)
{
	char *res = (char*)palloc(64);

	if (typmod > VARHDRSZ)
		snprintf(res, 64, "(%d)", (int)(typmod - VARHDRSZ));
	else
		*res = '\0';
	return res;
}

static int
raw_hex_nibble(unsigned char c)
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
 * Oracle interprets character data cast to RAW as hexadecimal text.  Odd
 * lengths are left-padded with a zero nibble, and every character must be a
 * hexadecimal digit.  The typmod is the RAW(n) limit, encoded in the usual
 * VARHDRSZ + n form.
 */
Datum
ora_text_to_raw(PG_FUNCTION_ARGS)
{
	text	   *source = PG_GETARG_TEXT_PP(0);
	int32		typmod = PG_GETARG_INT32(1);
	const unsigned char *src = (const unsigned char *) VARDATA_ANY(source);
	size_t		len = (size_t) VARSIZE_ANY_EXHDR(source);
	size_t		res_len = (len + 1) / 2;
	bytea	   *result;
	unsigned char *dst;
	size_t		i = 0;

	/* Oracle's empty string is SQL NULL. */
	if (len == 0)
		PG_RETURN_NULL();

	if (typmod >= (int32) VARHDRSZ &&
		res_len > (size_t) (typmod - VARHDRSZ))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("Data value out of range")));

	result = (bytea *) palloc(VARHDRSZ + res_len);
	SET_VARSIZE(result, VARHDRSZ + res_len);
	dst = (unsigned char *) VARDATA(result);

	if (len % 2 == 1)
	{
		int			lo = raw_hex_nibble(src[0]);

		if (lo < 0)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("invalid hex number")));
		*dst++ = (unsigned char) lo;
		i = 1;
	}

	while (i < len)
	{
		int			hi = raw_hex_nibble(src[i]);
		int			lo = raw_hex_nibble(src[i + 1]);

		if (hi < 0 || lo < 0)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("invalid hex number")));
		*dst++ = (unsigned char) ((hi << 4) | lo);
		i += 2;
	}

	PG_RETURN_BYTEA_P(result);
}

/*
 * A RAW-to-RAW cast may only relabel the value when the target is large
 * enough.  The generic bytea typmod coercion truncates explicit casts, which
 * is not Oracle's behavior.
 */
Datum
ora_raw_with_typmod(PG_FUNCTION_ARGS)
{
	bytea	   *source = PG_GETARG_BYTEA_PP(0);
	int32		typmod = PG_GETARG_INT32(1);
	size_t		len = (size_t) VARSIZE_ANY_EXHDR(source);

	if (typmod >= (int32) VARHDRSZ &&
		len > (size_t) (typmod - VARHDRSZ))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("Data value out of range")));

	PG_RETURN_BYTEA_P(source);
}

/*
 * RAW cast to character data is its uppercase hexadecimal representation,
 * without PostgreSQL bytea's "\x" prefix.  A character typmod limits the
 * number of hexadecimal digits; Oracle reports ORA-25137 instead of
 * silently truncating an explicit cast.
 */
Datum
ora_raw_to_text(PG_FUNCTION_ARGS)
{
	bytea	   *source = PG_GETARG_BYTEA_PP(0);
	int32		typmod = PG_GETARG_INT32(1);
	const unsigned char *src = (const unsigned char *) VARDATA_ANY(source);
	size_t		len = (size_t) VARSIZE_ANY_EXHDR(source);
	size_t		text_len;
	text	   *result;
	char	   *dst;
	size_t		i;

	if (len == 0)
		PG_RETURN_NULL();

	if (typmod >= (int32) VARHDRSZ &&
		len > (size_t) (typmod - VARHDRSZ) / 2)
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("Data value out of range")));

	text_len = len * 2;
	result = (text *) palloc(VARHDRSZ + text_len);
	SET_VARSIZE(result, VARHDRSZ + text_len);
	dst = VARDATA(result);

	for (i = 0; i < len; i++)
	{
		static const char hex_digits[] = "0123456789ABCDEF";

		dst[i * 2] = hex_digits[src[i] >> 4];
		dst[i * 2 + 1] = hex_digits[src[i] & 0x0F];
	}

	PG_RETURN_TEXT_P(result);
}

Datum
orabytea_to_raw_with_typmod(PG_FUNCTION_ARGS)
{
	bytea	   *source = PG_GETARG_BYTEA_P(0);
	int32		maxlen = PG_GETARG_INT32(1);
	bool		isExplicit = PG_GETARG_BOOL(2);
	BpChar	   *result;
	int32		len;
	char	   *r;
	char	   *s;

	/* No work if typmod is invalid */
	if (maxlen < (int32) VARHDRSZ)
		PG_RETURN_BYTEA_P(source);

	maxlen -= VARHDRSZ;

	len = VARSIZE_ANY_EXHDR(source);
	s = VARDATA_ANY(source);

	/* No work if supplied data matches typmod already */
	if (len == maxlen)
		PG_RETURN_BYTEA_P(source);

	/*
	 * Report error for implicit conversion
	 * Truncate string for explicit conversion
	 */
	if (len > maxlen)
	{
		if (!isExplicit)
			ereport(ERROR,
					(errcode(ERRCODE_STRING_DATA_RIGHT_TRUNCATION),
					 errmsg("value too long for type raw(%d)",
							maxlen)));
		len = maxlen;	
	}

	Assert(maxlen >= len);

	result = palloc(len + VARHDRSZ);
	SET_VARSIZE(result, len + VARHDRSZ);
	r = VARDATA(result);

	memcpy(r, s, len);

	PG_RETURN_BYTEA_P(result);
}

Datum
orachar_to_long_with_typmod(PG_FUNCTION_ARGS)
{
	text	   *source = PG_GETARG_TEXT_P(0);
	int32		maxlen = PG_GETARG_INT32(1);
	bool		isExplicit = PG_GETARG_BOOL(2);
	BpChar	   *result;
	int32		len;
	char	   *r;
	char	   *s;

	/* No work if typmod is invalid */
	if (maxlen < (int32) VARHDRSZ)
		PG_RETURN_TEXT_P(source);

	maxlen -= VARHDRSZ;

	len = VARSIZE_ANY_EXHDR(source);
	s = VARDATA_ANY(source);

	/* No work if supplied data matches typmod already */
	if (len == maxlen)
		PG_RETURN_TEXT_P(source);

	/*
	 * Report error for implicit conversion 
	 * Truncate string for explicit conversion 
	 */
	if (len > maxlen)
	{
		if (!isExplicit)
			ereport(ERROR,
					(errcode(ERRCODE_STRING_DATA_RIGHT_TRUNCATION),
					 errmsg("value too long for type long(%d)",
							maxlen)));
		len = maxlen;	
	}

	Assert(maxlen >= len);

	result = palloc(len + VARHDRSZ);
	SET_VARSIZE(result, len + VARHDRSZ);
	r = VARDATA(result);

	memcpy(r, s, len);

	PG_RETURN_TEXT_P(result);
}
