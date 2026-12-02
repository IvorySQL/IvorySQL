/*
 * contrib/ora_btree_gist/btree_number.c
 */
#include "postgres.h"

#include <math.h>
#include <float.h>

#include "btree_gist.h"
#include "btree_utils_var.h"
#include "utils/builtins.h"
#include "utils/numeric.h"
#include "utils/rel.h"


/*
 * Bytea ops
 */
PG_FUNCTION_INFO_V1(gbt_number_compress);
PG_FUNCTION_INFO_V1(gbt_number_union);
PG_FUNCTION_INFO_V1(gbt_number_picksplit);
PG_FUNCTION_INFO_V1(gbt_number_consistent);
PG_FUNCTION_INFO_V1(gbt_number_penalty);
PG_FUNCTION_INFO_V1(gbt_number_same);



/* define for comparison */

static bool
gbt_number_gt(const void *a, const void *b, Oid collation, FmgrInfo *flinfo)
{
	(void) collation;			/* not used */
	(void) flinfo;				/* not used */
	return DatumGetBool(DirectFunctionCall2(numeric_gt,
											PointerGetDatum(a),
											PointerGetDatum(b)));
}

static bool
gbt_number_ge(const void *a, const void *b, Oid collation, FmgrInfo *flinfo)
{
	(void) collation;			/* not used */
	(void) flinfo;				/* not used */
	return DatumGetBool(DirectFunctionCall2(numeric_ge,
											PointerGetDatum(a),
											PointerGetDatum(b)));
}

static bool
gbt_number_eq(const void *a, const void *b, Oid collation, FmgrInfo *flinfo)
{
	(void) collation;			/* not used */
	(void) flinfo;				/* not used */
	return DatumGetBool(DirectFunctionCall2(numeric_eq,
											PointerGetDatum(a),
											PointerGetDatum(b)));
}

static bool
gbt_number_le(const void *a, const void *b, Oid collation, FmgrInfo *flinfo)
{
	(void) collation;			/* not used */
	(void) flinfo;				/* not used */
	return DatumGetBool(DirectFunctionCall2(numeric_le,
											PointerGetDatum(a),
											PointerGetDatum(b)));
}

static bool
gbt_number_lt(const void *a, const void *b, Oid collation, FmgrInfo *flinfo)
{
	(void) collation;			/* not used */
	(void) flinfo;				/* not used */
	return DatumGetBool(DirectFunctionCall2(numeric_lt,
											PointerGetDatum(a),
											PointerGetDatum(b)));
}

static int32
gbt_number_cmp(const void *a, const void *b, Oid collation, FmgrInfo *flinfo)
{
	(void) collation;			/* not used */
	(void) flinfo;				/* not used */
	return DatumGetInt32(DirectFunctionCall2(numeric_cmp,
											 PointerGetDatum(a),
											 PointerGetDatum(b)));
}


static const gbtree_vinfo tinfo =
{
	gbt_t_numeric,
	0,
	false,
	gbt_number_gt,
	gbt_number_ge,
	gbt_number_eq,
	gbt_number_le,
	gbt_number_lt,
	gbt_number_cmp,
	NULL
};

Datum
gbt_number_compress(PG_FUNCTION_ARGS)
{
	GISTENTRY  *entry = (GISTENTRY *) PG_GETARG_POINTER(0);

	PG_RETURN_POINTER(gbt_var_compress(entry, &tinfo));
}

Datum
gbt_number_consistent(PG_FUNCTION_ARGS)
{
	GISTENTRY  *entry = (GISTENTRY *) PG_GETARG_POINTER(0);
	Numeric		query = PG_GETARG_NUMERIC(1);
	StrategyNumber strategy = (StrategyNumber) PG_GETARG_UINT16(2);

	/* Oid		subtype = PG_GETARG_OID(3); */
	bool	   *recheck = (bool *) PG_GETARG_POINTER(4);
	bool		retval;
	GBT_VARKEY *key = (GBT_VARKEY *) DatumGetPointer(entry->key);
	GBT_VARKEY_R r = gbt_var_key_readable(key);

	/* All cases served by this function are exact */
	*recheck = false;

	retval = gbt_var_consistent(&r, (void *) query, strategy, PG_GET_COLLATION(),
								GIST_LEAF(entry), &tinfo, fcinfo->flinfo);
	PG_FREE_IF_COPY(query, 1);
	PG_RETURN_BOOL(retval);
}

Datum
gbt_number_union(PG_FUNCTION_ARGS)
{
	GistEntryVector *entryvec = (GistEntryVector *) PG_GETARG_POINTER(0);
	int32	   *size = (int *) PG_GETARG_POINTER(1);

	PG_RETURN_POINTER(gbt_var_union(entryvec, size, PG_GET_COLLATION(),
									&tinfo, fcinfo->flinfo));
}

Datum
gbt_number_same(PG_FUNCTION_ARGS)
{
	Datum		d1 = PG_GETARG_DATUM(0);
	Datum		d2 = PG_GETARG_DATUM(1);
	bool	   *result = (bool *) PG_GETARG_POINTER(2);

	*result = gbt_var_same(d1, d2, PG_GET_COLLATION(), &tinfo, fcinfo->flinfo);
	PG_RETURN_POINTER(result);
}

typedef enum GbtNumberKind
{
	GBT_NUM_NEGINF = 0,
	GBT_NUM_FINITE = 1,
	GBT_NUM_POSINF = 2,
	GBT_NUM_NAN = 3
} GbtNumberKind;

static GbtNumberKind
gbt_number_kind(Numeric num, Numeric zero)
{
	if (numeric_is_nan(num))
		return GBT_NUM_NAN;
	if (numeric_is_inf(num))
	{
		if (DatumGetInt32(DirectFunctionCall2(numeric_cmp,
											  NumericGetDatum(num),
											  NumericGetDatum(zero))) < 0)
			return GBT_NUM_NEGINF;
		return GBT_NUM_POSINF;
	}
	return GBT_NUM_FINITE;
}

Datum
gbt_number_penalty(PG_FUNCTION_ARGS)
{
	GISTENTRY  *o = (GISTENTRY *) PG_GETARG_POINTER(0);
	GISTENTRY  *n = (GISTENTRY *) PG_GETARG_POINTER(1);
	float	   *result = (float *) PG_GETARG_POINTER(2);
	GBT_VARKEY *org = (GBT_VARKEY *) DatumGetPointer(o->key);
	GBT_VARKEY *newe = (GBT_VARKEY *) DatumGetPointer(n->key);
	Datum		uni;
	void	   *orig_uni;
	GBT_VARKEY_R rk,
				ok,
				uk;
	Numeric		ok_lo,
				ok_hi,
				uk_lo,
				uk_hi;
	bool		lo_changed,
				hi_changed;

	rk = gbt_var_key_readable(org);
	orig_uni = gbt_var_key_copy(&rk);
	uni = PointerGetDatum(orig_uni);
	gbt_var_bin_union(&uni, newe, PG_GET_COLLATION(), &tinfo, fcinfo->flinfo);
	ok = gbt_var_key_readable(org);
	uk = gbt_var_key_readable((GBT_VARKEY *) DatumGetPointer(uni));

	ok_lo = (Numeric) ok.lower;
	ok_hi = (Numeric) ok.upper;
	uk_lo = (Numeric) uk.lower;
	uk_hi = (Numeric) uk.upper;

	lo_changed = (DatumGetInt32(DirectFunctionCall2(numeric_cmp,
													NumericGetDatum(uk_lo),
													NumericGetDatum(ok_lo))) != 0);
	hi_changed = (DatumGetInt32(DirectFunctionCall2(numeric_cmp,
													NumericGetDatum(uk_hi),
													NumericGetDatum(ok_hi))) != 0);

	*result = 0.0;

	if (lo_changed || hi_changed)
	{
		Numeric		zero = int64_to_numeric(0);
		GbtNumberKind ok_lo_kind = gbt_number_kind(ok_lo, zero);
		GbtNumberKind ok_hi_kind = gbt_number_kind(ok_hi, zero);
		GbtNumberKind uk_lo_kind = gbt_number_kind(uk_lo, zero);
		GbtNumberKind uk_hi_kind = gbt_number_kind(uk_hi, zero);

		if (ok_lo_kind == GBT_NUM_FINITE && ok_hi_kind == GBT_NUM_FINITE &&
			uk_lo_kind == GBT_NUM_FINITE && uk_hi_kind == GBT_NUM_FINITE)
		{
			Numeric		us;
			Numeric		os;
			Numeric		ds;

			us = DatumGetNumeric(DirectFunctionCall2(numeric_sub,
													 NumericGetDatum(uk_hi),
													 NumericGetDatum(uk_lo)));
			os = DatumGetNumeric(DirectFunctionCall2(numeric_sub,
													 NumericGetDatum(ok_hi),
													 NumericGetDatum(ok_lo)));
			ds = DatumGetNumeric(DirectFunctionCall2(numeric_sub,
													 NumericGetDatum(us),
													 NumericGetDatum(os)));

			if (DatumGetBool(DirectFunctionCall2(numeric_gt,
												 NumericGetDatum(ds),
												 NumericGetDatum(zero))))
			{
				Numeric		ratio;
				float8		rval;

				ratio = DatumGetNumeric(DirectFunctionCall2(numeric_div,
															NumericGetDatum(ds),
															NumericGetDatum(us)));
				rval = DatumGetFloat8(DirectFunctionCall1(numeric_float8_no_overflow,
														  NumericGetDatum(ratio)));
				if (isnan(rval) || rval < 0.0)
					rval = 0.0;
				else if (rval > 1.0)
					rval = 1.0;

				*result = FLT_MIN + (float4) rval;
				pfree(ratio);
			}

			pfree(us);
			pfree(os);
			pfree(ds);
		}
		else if (uk_lo_kind != ok_lo_kind || uk_hi_kind != ok_hi_kind)
		{
			/*
			 * Expanding across special-value boundaries (-Infinity, finite,
			 * +Infinity, NaN) incurs maximal unit penalty so special values
			 * stay isolated from finite ranges whenever possible.
			 */
			*result = 1.0;
		}
		else
		{
			/*
			 * One bound is fixed at a non-finite boundary (-Infinity,
			 * +Infinity, or NaN) while the opposite finite bound expanded.
			 * Use a bounded monotonic penalty delta / (1 + delta) in (0, 1)
			 * so GiST prefers tighter half-bounded subtrees without NaN/Inf.
			 */
			Numeric		delta = NULL;

			if (hi_changed && uk_hi_kind == GBT_NUM_FINITE &&
				ok_hi_kind == GBT_NUM_FINITE)
				delta = DatumGetNumeric(DirectFunctionCall2(numeric_sub,
															NumericGetDatum(uk_hi),
															NumericGetDatum(ok_hi)));
			else if (lo_changed && uk_lo_kind == GBT_NUM_FINITE &&
					 ok_lo_kind == GBT_NUM_FINITE)
				delta = DatumGetNumeric(DirectFunctionCall2(numeric_sub,
															NumericGetDatum(ok_lo),
															NumericGetDatum(uk_lo)));

			if (delta != NULL &&
				DatumGetBool(DirectFunctionCall2(numeric_gt,
												 NumericGetDatum(delta),
												 NumericGetDatum(zero))))
			{
				Numeric		one = int64_to_numeric(1);
				Numeric		denom;
				Numeric		ratio;
				float8		rval;

				denom = DatumGetNumeric(DirectFunctionCall2(numeric_add,
															NumericGetDatum(delta),
															NumericGetDatum(one)));
				ratio = DatumGetNumeric(DirectFunctionCall2(numeric_div,
															NumericGetDatum(delta),
															NumericGetDatum(denom)));
				rval = DatumGetFloat8(DirectFunctionCall1(numeric_float8_no_overflow,
														  NumericGetDatum(ratio)));
				if (isnan(rval) || rval < 0.0)
					rval = 0.0;
				else if (rval > 1.0)
					rval = 1.0;

				*result = FLT_MIN + (float4) rval;
				if (*result >= 1.0f)
					*result = nextafterf(1.0f, 0.0f);
				pfree(one);
				pfree(denom);
				pfree(ratio);
			}
			else
				*result = 1.0;

			if (delta != NULL)
				pfree(delta);
		}

		pfree(zero);
	}

	if (DatumGetPointer(uni) != orig_uni)
		pfree(DatumGetPointer(uni));
	pfree(orig_uni);

	if (*result > 0)
		*result *= (FLT_MAX / (o->rel->rd_att->natts + 1));

	PG_RETURN_POINTER(result);
}

Datum
gbt_number_picksplit(PG_FUNCTION_ARGS)
{
	GistEntryVector *entryvec = (GistEntryVector *) PG_GETARG_POINTER(0);
	GIST_SPLITVEC *v = (GIST_SPLITVEC *) PG_GETARG_POINTER(1);

	gbt_var_picksplit(entryvec, v, PG_GET_COLLATION(),
					  &tinfo, fcinfo->flinfo);
	PG_RETURN_POINTER(v);
}
