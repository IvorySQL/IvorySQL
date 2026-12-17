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
 * btree_orachar.c
 *
 * GiST operator class support for Oracle CHAR types (sys.oracharchar and
 * sys.oracharbyte), using blank-padded (bpchar) comparison semantics across
 * all tree operations (consistent, union, picksplit, penalty, same, and
 * sortsupport).
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * contrib/ora_btree_gist/btree_orachar.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "btree_gist.h"
#include "btree_utils_var.h"
#include "utils/builtins.h"
#include "utils/fmgrprotos.h"
#include "utils/pg_locale.h"
#include "utils/rel.h"
#include "utils/sortsupport.h"

PG_FUNCTION_INFO_V1(gbt_orachar_compress);
PG_FUNCTION_INFO_V1(gbt_orachar_consistent);
PG_FUNCTION_INFO_V1(gbt_orachar_union);
PG_FUNCTION_INFO_V1(gbt_orachar_picksplit);
PG_FUNCTION_INFO_V1(gbt_orachar_penalty);
PG_FUNCTION_INFO_V1(gbt_orachar_same);
PG_FUNCTION_INFO_V1(gbt_orachar_sortsupport);

/* Blank-padded comparison callbacks matching oracharchar/oracharbyte */

static bool
gbt_orachargt(const void *a, const void *b, Oid collation, FmgrInfo *flinfo)
{
	(void) flinfo;
	return DatumGetBool(DirectFunctionCall2Coll(bpchargt,
												collation,
												PointerGetDatum(a),
												PointerGetDatum(b)));
}

static bool
gbt_oracharge(const void *a, const void *b, Oid collation, FmgrInfo *flinfo)
{
	(void) flinfo;
	return DatumGetBool(DirectFunctionCall2Coll(bpcharge,
												collation,
												PointerGetDatum(a),
												PointerGetDatum(b)));
}

static bool
gbt_orachareq(const void *a, const void *b, Oid collation, FmgrInfo *flinfo)
{
	BpChar	   *arg1 = (BpChar *) a;
	BpChar	   *arg2 = (BpChar *) b;
	int			len1;
	int			len2;

	(void) collation;
	(void) flinfo;

	/*
	 * Match IvorySQL's registered oracharchareq/oracharbyteeq semantics:
	 * compare bytes after stripping trailing ASCII spaces, regardless of
	 * collation.
	 */
	len1 = bpchartruelen(VARDATA_ANY(arg1), VARSIZE_ANY_EXHDR(arg1));
	len2 = bpchartruelen(VARDATA_ANY(arg2), VARSIZE_ANY_EXHDR(arg2));

	if (len1 != len2)
		return false;

	return (memcmp(VARDATA_ANY(arg1), VARDATA_ANY(arg2), len1) == 0);
}

static bool
gbt_oracharle(const void *a, const void *b, Oid collation, FmgrInfo *flinfo)
{
	(void) flinfo;
	return DatumGetBool(DirectFunctionCall2Coll(bpcharle,
												collation,
												PointerGetDatum(a),
												PointerGetDatum(b)));
}

static bool
gbt_oracharlt(const void *a, const void *b, Oid collation, FmgrInfo *flinfo)
{
	(void) flinfo;
	return DatumGetBool(DirectFunctionCall2Coll(bpcharlt,
												collation,
												PointerGetDatum(a),
												PointerGetDatum(b)));
}

static int32
gbt_oracharcmp(const void *a, const void *b, Oid collation, FmgrInfo *flinfo)
{
	(void) flinfo;
	return DatumGetInt32(DirectFunctionCall2Coll(bpcharcmp,
												 collation,
												 PointerGetDatum(a),
												 PointerGetDatum(b)));
}

/*
 * Keep trnc = false and eml = 0: keys are never prefix-truncated, and
 * byte-wise common prefix length in gbt_var_penalty stays bounded and safe
 * for multibyte strings.
 */
static const gbtree_vinfo orachar_tinfo =
{
	gbt_t_bpchar,
	0,
	false,
	gbt_orachargt,
	gbt_oracharge,
	gbt_orachareq,
	gbt_oracharle,
	gbt_oracharlt,
	gbt_oracharcmp,
	NULL
};

Datum
gbt_orachar_compress(PG_FUNCTION_ARGS)
{
	GISTENTRY  *entry = (GISTENTRY *) PG_GETARG_POINTER(0);

	PG_RETURN_POINTER(gbt_var_compress(entry, &orachar_tinfo));
}

Datum
gbt_orachar_consistent(PG_FUNCTION_ARGS)
{
	GISTENTRY  *entry = (GISTENTRY *) PG_GETARG_POINTER(0);
	BpChar	   *query = PG_GETARG_BPCHAR_P(1);
	StrategyNumber strategy = (StrategyNumber) PG_GETARG_UINT16(2);
	bool	   *recheck = (bool *) PG_GETARG_POINTER(4);
	Oid			collation = PG_GET_COLLATION();
	bool		is_leaf = GIST_LEAF(entry);
	bool		retval;
	GBT_VARKEY *key = (GBT_VARKEY *) DatumGetPointer(entry->key);
	GBT_VARKEY_R r = gbt_var_key_readable(key);

	/* All cases served by this function are exact */
	*recheck = false;

	/*
	 * For internal nodes on Strategy 6 (<>), gbt_var_consistent() prunes a
	 * subtree whenever query == lower && query == upper.  Under a
	 * nondeterministic collation (e.g. case-insensitive ICU), an internal
	 * bounding range [lower, upper] whose endpoints are collation-equal to
	 * query can still contain byte-distinct leaf values (e.g. 'A' inside
	 * ['a', 'a']) that satisfy Oracle's byte inequality operator (<>).
	 * Conservatively descend on internal nodes when the collation is
	 * nondeterministic; exact trimmed-byte inequality is checked at leaves.
	 */
	if (strategy == BtreeGistNotEqualStrategyNumber && !is_leaf)
	{
		pg_locale_t locale;

		if (!OidIsValid(collation))
			ereport(ERROR,
					(errcode(ERRCODE_INDETERMINATE_COLLATION),
					 errmsg("could not determine which collation to use for string comparison"),
					 errhint("Use the COLLATE clause to set the collation explicitly.")));

		locale = pg_newlocale_from_collation(collation);
		if (!locale->deterministic)
		{
			PG_FREE_IF_COPY(query, 1);
			PG_RETURN_BOOL(true);
		}
	}

	retval = gbt_var_consistent(&r, (void *) query, strategy,
								collation, is_leaf,
								&orachar_tinfo, fcinfo->flinfo);

	PG_FREE_IF_COPY(query, 1);

	PG_RETURN_BOOL(retval);
}

Datum
gbt_orachar_union(PG_FUNCTION_ARGS)
{
	GistEntryVector *entryvec = (GistEntryVector *) PG_GETARG_POINTER(0);
	int32	   *size = (int *) PG_GETARG_POINTER(1);

	PG_RETURN_POINTER(gbt_var_union(entryvec, size, PG_GET_COLLATION(),
									&orachar_tinfo, fcinfo->flinfo));
}

Datum
gbt_orachar_picksplit(PG_FUNCTION_ARGS)
{
	GistEntryVector *entryvec = (GistEntryVector *) PG_GETARG_POINTER(0);
	GIST_SPLITVEC *v = (GIST_SPLITVEC *) PG_GETARG_POINTER(1);

	gbt_var_picksplit(entryvec, v, PG_GET_COLLATION(),
					  &orachar_tinfo, fcinfo->flinfo);
	PG_RETURN_POINTER(v);
}

Datum
gbt_orachar_same(PG_FUNCTION_ARGS)
{
	Datum		d1 = PG_GETARG_DATUM(0);
	Datum		d2 = PG_GETARG_DATUM(1);
	bool	   *result = (bool *) PG_GETARG_POINTER(2);

	*result = gbt_var_same(d1, d2, PG_GET_COLLATION(),
						   &orachar_tinfo, fcinfo->flinfo);
	PG_RETURN_POINTER(result);
}

Datum
gbt_orachar_penalty(PG_FUNCTION_ARGS)
{
	GISTENTRY  *o = (GISTENTRY *) PG_GETARG_POINTER(0);
	GISTENTRY  *n = (GISTENTRY *) PG_GETARG_POINTER(1);
	float	   *result = (float *) PG_GETARG_POINTER(2);

	PG_RETURN_POINTER(gbt_var_penalty(result, o, n, PG_GET_COLLATION(),
									  &orachar_tinfo, fcinfo->flinfo));
}

static int
gbt_orachar_ssup_cmp(Datum x, Datum y, SortSupport ssup)
{
	GBT_VARKEY *key1 = (GBT_VARKEY *) PG_DETOAST_DATUM(x);
	GBT_VARKEY *key2 = (GBT_VARKEY *) PG_DETOAST_DATUM(y);
	GBT_VARKEY_R arg1 = gbt_var_key_readable(key1);
	GBT_VARKEY_R arg2 = gbt_var_key_readable(key2);
	int32		result;

	/* For leaf items lower == upper, so compare lower */
	result = DatumGetInt32(DirectFunctionCall2Coll(bpcharcmp,
												   ssup->ssup_collation,
												   PointerGetDatum(arg1.lower),
												   PointerGetDatum(arg2.lower)));

	if ((Pointer) key1 != DatumGetPointer(x))
		pfree(key1);
	if ((Pointer) key2 != DatumGetPointer(y))
		pfree(key2);

	return result;
}

Datum
gbt_orachar_sortsupport(PG_FUNCTION_ARGS)
{
	SortSupport ssup = (SortSupport) PG_GETARG_POINTER(0);

	ssup->comparator = gbt_orachar_ssup_cmp;
	ssup->ssup_extra = NULL;

	PG_RETURN_VOID();
}
