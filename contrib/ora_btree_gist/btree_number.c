/*
 * contrib/ora_btree_gist/btree_number.c
 */
#include "postgres.h"

#include <math.h>
#include <float.h>

#include "btree_gist.h"
#include "btree_utils_var.h"
#include "nodes/miscnodes.h"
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

/*
 * Truncate fractional digits and scale a finite Numeric by 0.0001 (10^-4),
 * shifting its base-10000 weight down by one digit so subtracting opposing
 * extremes near +/-1e131072 cannot overflow NUMERIC_WEIGHT_MAX.
 */
static Numeric
gbt_number_scale_down(Numeric num, Numeric scale, Node *escontext)
{
	Numeric		trunc_num;
	Numeric		scaled;

	trunc_num = DatumGetNumeric(DirectFunctionCall2(numeric_trunc,
													NumericGetDatum(num),
													Int32GetDatum(0)));
	scaled = numeric_mul_safe(trunc_num, scale, escontext);
	pfree(trunc_num);
	return scaled;
}

/*
 * Natural log of 10 and upper bound on ln(1 + delta) across all finite
 * Numeric spans (delta < 2 * 10^131072 => ln(1 + delta) < 301805.33).
 */
#define GBT_NUMBER_LN10				2.30258509299404568402
#define GBT_NUMBER_HALFBOUND_LOG_MAX	302000.0

/*
 * Compute ln(1 + delta) for a positive finite Numeric using a bounded
 * scientific-notation representation ("d.dddddddddddddddde+nnnnn") derived
 * directly from the stored NumericVar weight.  This avoids formatting huge
 * fixed-point decimal strings (e.g., 100,001 digits for 1e100000) and avoids
 * arbitrary-precision numeric_ln().
 *
 * Ordinary deltas (exp10 <= 300, strictly within float8 range) use log1p() on
 * the float8 value so small-delta ordering is preserved.  Larger deltas use
 * log(significand) + exp10 * ln(10), which agrees with log1p(delta) to full
 * float8 precision at the exp10 = 300..301 transition.
 */
static float8
gbt_number_halfbound_log1p(Numeric delta)
{
	char	   *sci;
	char	   *ep;
	float8		sig;
	long		exp10;
	float8		res;

	sci = numeric_out_sci(delta, 16);
	ep = strchr(sci, 'e');
	if (ep == NULL)
		ep = strchr(sci, 'E');

	if (ep == NULL)
	{
		float8		dval = strtod(sci, NULL);

		pfree(sci);
		if (isnan(dval) || dval <= 0.0)
			return 0.0;
		return log1p(dval);
	}

	exp10 = strtol(ep + 1, NULL, 10);
	if (exp10 <= -325)
	{
		pfree(sci);
		return 0.0;
	}

	if (exp10 <= 300)
	{
		float8		dval = strtod(sci, NULL);

		pfree(sci);
		if (isnan(dval) || dval <= 0.0)
			return 0.0;
		return log1p(dval);
	}

	*ep = '\0';
	sig = strtod(sci, NULL);
	pfree(sci);

	if (isnan(sig) || sig <= 0.0)
		return 0.0;

	res = log(sig) + (float8) exp10 * GBT_NUMBER_LN10;
	return (isnan(res) || res <= 0.0) ? 0.0 : res;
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
			ErrorSaveContext escontext = {T_ErrorSaveContext};
			Numeric		us = NULL;
			Numeric		os = NULL;
			Numeric		ds = NULL;

			us = numeric_sub_safe(uk_hi, uk_lo, (Node *) &escontext);
			if (!escontext.error_occurred)
				os = numeric_sub_safe(ok_hi, ok_lo, (Node *) &escontext);
			if (!escontext.error_occurred)
				ds = numeric_sub_safe(us, os, (Node *) &escontext);

			if (escontext.error_occurred)
			{
				/*
				 * Span subtraction overflowed NUMERIC_WEIGHT_MAX (e.g.,
				 * opposing extremes near +/-1e131072).  Because ds / us is
				 * scale-invariant, retry with all four endpoints truncated
				 * and scaled down by 1e-4 so small relative expansions keep
				 * their true float4 penalty instead of saturating near 1.0f.
				 */
				Numeric		scale = int64_div_fast_to_numeric(1, 4);
				Numeric		uk_hi_s = NULL;
				Numeric		uk_lo_s = NULL;
				Numeric		ok_hi_s = NULL;
				Numeric		ok_lo_s = NULL;

				if (us != NULL)
				{
					pfree(us);
					us = NULL;
				}
				if (os != NULL)
				{
					pfree(os);
					os = NULL;
				}
				if (ds != NULL)
				{
					pfree(ds);
					ds = NULL;
				}

				escontext.error_occurred = false;
				uk_hi_s = gbt_number_scale_down(uk_hi, scale, (Node *) &escontext);
				if (!escontext.error_occurred)
					uk_lo_s = gbt_number_scale_down(uk_lo, scale, (Node *) &escontext);
				if (!escontext.error_occurred)
					ok_hi_s = gbt_number_scale_down(ok_hi, scale, (Node *) &escontext);
				if (!escontext.error_occurred)
					ok_lo_s = gbt_number_scale_down(ok_lo, scale, (Node *) &escontext);
				if (!escontext.error_occurred)
					us = numeric_sub_safe(uk_hi_s, uk_lo_s, (Node *) &escontext);
				if (!escontext.error_occurred)
					os = numeric_sub_safe(ok_hi_s, ok_lo_s, (Node *) &escontext);
				if (!escontext.error_occurred)
					ds = numeric_sub_safe(us, os, (Node *) &escontext);

				if (uk_hi_s != NULL)
					pfree(uk_hi_s);
				if (uk_lo_s != NULL)
					pfree(uk_lo_s);
				if (ok_hi_s != NULL)
					pfree(ok_hi_s);
				if (ok_lo_s != NULL)
					pfree(ok_lo_s);
				pfree(scale);
			}

			if (escontext.error_occurred)
			{
				*result = nextafterf(1.0f, 0.0f);
			}
			else if (DatumGetBool(DirectFunctionCall2(numeric_gt,
													  NumericGetDatum(ds),
													  NumericGetDatum(zero))))
			{
				Numeric		ratio;

				ratio = numeric_div_safe(ds, us, (Node *) &escontext);
				if (escontext.error_occurred)
					*result = nextafterf(1.0f, 0.0f);
				else
				{
					float8		rval;

					rval = DatumGetFloat8(DirectFunctionCall1(numeric_float8_no_overflow,
															  NumericGetDatum(ratio)));
					if (isnan(rval) || rval < 0.0)
						rval = 0.0;
					else if (rval > 1.0)
						rval = 1.0;

					/*
					 * Keep finite expansion scores strictly below the
					 * cross-category penalty of 1.0f, including degenerate
					 * point expansions (os == 0, ds/us == 1.0) and extreme
					 * finite expansions whose ratio rounds up to 1.0f in
					 * float4.
					 */
					*result = FLT_MIN + (float4) rval;
					if (*result >= 1.0f)
						*result = nextafterf(1.0f, 0.0f);
					pfree(ratio);
				}
			}
			else
			{
				/*
				 * A bound strictly expanded (lo_changed || hi_changed), but
				 * truncation in the overflow fallback rounded ds to 0 (e.g.,
				 * a fractional expansion on a ~1e131072 span); keep the score
				 * strictly positive so it never ties containment.
				 */
				*result = FLT_MIN;
			}

			if (us != NULL)
				pfree(us);
			if (os != NULL)
				pfree(os);
			if (ds != NULL)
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
			 *
			 * Because GiST's penalty callback returns a single float4, no
			 * score mapping can strictly separate every pair of distinct
			 * arbitrary-precision NUMBER deltas (for example, 1e100000 vs
			 * 1.000001e100000).  Our routing resolution contract is to keep
			 * all half-bounded scores strictly below the cross-category
			 * penalty (1.0f) while retaining float4-distinguishable monotonic
			 * ordering across: - ordinary expansions via the concave term
			 * log_d / (log_d + 1) - extreme magnitudes up to the full finite
			 * Numeric span (delta < 2 * 10^131072, log_d < 301806 < 302000)
			 * down to single-decade steps (e.g., 1e100000 vs 1e100001 and
			 * 1e100000 vs 1e100100) via the linear-log term log_d /
			 * GBT_NUMBER_HALFBOUND_LOG_MAX.
			 *
			 * Blending both monotonic terms 50/50 maps log_d into (0,
			 * ~0.9997) (>5,000 float4 ULPs below 1.0f) with ~64 ULPs per
			 * factor-of-10 step even at 1e100000.  The final nextafterf guard
			 * remains only as a defensive safety cap.
			 */
			ErrorSaveContext escontext = {T_ErrorSaveContext};
			Numeric		hi_end = NULL;
			Numeric		lo_end = NULL;
			Numeric		delta = NULL;
			float8		log_offset = 0.0;

			if (hi_changed && uk_hi_kind == GBT_NUM_FINITE &&
				ok_hi_kind == GBT_NUM_FINITE)
			{
				hi_end = uk_hi;
				lo_end = ok_hi;
			}
			else if (lo_changed && uk_lo_kind == GBT_NUM_FINITE &&
					 ok_lo_kind == GBT_NUM_FINITE)
			{
				hi_end = ok_lo;
				lo_end = uk_lo;
			}

			if (hi_end != NULL)
			{
				delta = numeric_sub_safe(hi_end, lo_end, (Node *) &escontext);
				if (escontext.error_occurred)
				{
					/*
					 * delta >= 1e131072 overflows NUMERIC_WEIGHT_MAX; scale
					 * both endpoints by 1e-4 and add ln(10000) to preserve
					 * exact logarithmic continuity across 1e131072.
					 */
					Numeric		scale = int64_div_fast_to_numeric(1, 4);
					Numeric		hi_s = NULL;
					Numeric		lo_s = NULL;

					escontext.error_occurred = false;
					hi_s = gbt_number_scale_down(hi_end, scale, (Node *) &escontext);
					if (!escontext.error_occurred)
						lo_s = gbt_number_scale_down(lo_end, scale, (Node *) &escontext);
					if (!escontext.error_occurred)
						delta = numeric_sub_safe(hi_s, lo_s, (Node *) &escontext);
					if (!escontext.error_occurred)
						log_offset = log(10000.0);

					if (hi_s != NULL)
						pfree(hi_s);
					if (lo_s != NULL)
						pfree(lo_s);
					pfree(scale);
				}
			}

			if (escontext.error_occurred)
			{
				*result = nextafterf(1.0f, 0.0f);
			}
			else if (delta != NULL &&
					 DatumGetBool(DirectFunctionCall2(numeric_gt,
													  NumericGetDatum(delta),
													  NumericGetDatum(zero))))
			{
				float8		log_d;
				float8		rval;

				log_d = gbt_number_halfbound_log1p(delta) + log_offset;

				if (isnan(log_d) || log_d <= 0.0)
					rval = 0.0;
				else if (isinf(log_d))
					rval = 1.0;
				else
				{
					float8		lin = log_d / GBT_NUMBER_HALFBOUND_LOG_MAX;

					if (lin > 1.0)
						lin = 1.0;
					rval = 0.5 * (log_d / (log_d + 1.0)) + 0.5 * lin;
				}

				*result = FLT_MIN + (float4) rval;
				if (*result >= 1.0f)
					*result = nextafterf(1.0f, 0.0f);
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
