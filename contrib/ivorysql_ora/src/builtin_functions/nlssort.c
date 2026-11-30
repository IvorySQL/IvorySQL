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
#include "catalog/pg_namespace.h"
#include "fmgr.h"
#include "mb/pg_wchar.h"
#include "utils/builtins.h"
#include "utils/formatting.h"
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
 * Compute a binary sort key using pg_strnxfrm() when supported by the
 * collation, or fall back to raw server-encoding bytes for C/POSIX or
 * non-strxfrm collations.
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
	if (locale->collate_is_c || !pg_strxfrm_enabled(locale))
		return make_raw_sortkey(src, len);

	if (len == 0)
		return make_raw_sortkey("", 0);

	needed = pg_strnxfrm(NULL, 0, src, len, locale);
	result = (bytea *) palloc(VARHDRSZ + needed + 1);
	actual = pg_strnxfrm(VARDATA(result), needed + 1, src, len, locale);
	if (actual > needed)
	{
		/* Retry once with the larger size reported by strxfrm */
		pfree(result);
		result = (bytea *) palloc(VARHDRSZ + actual + 1);
		actual = pg_strnxfrm(VARDATA(result), actual + 1, src, len, locale);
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
 * Compute case-insensitive binary sort key (NLS_SORT = BINARY_CI).
 */
static bytea *
nlssort_binary_ci(const char *src, size_t len)
{
	char	   *lowered;
	bytea	   *result;

	if (len == 0)
		return make_raw_sortkey("", 0);

	lowered = str_tolower(src, len, DEFAULT_COLLATION_OID);
	result = make_raw_sortkey(lowered, strlen(lowered));
	pfree(lowered);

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
		PG_RETURN_BYTEA_P(nlssort_with_collation(src, len, PG_GET_COLLATION()));

	param_str = text_to_cstring(PG_GETARG_TEXT_PP(1));
	sort_name = parse_nlssort_param(param_str);
	pfree(param_str);

	if (sort_name == NULL)
		PG_RETURN_BYTEA_P(nlssort_with_collation(src, len, PG_GET_COLLATION()));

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
