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
 * ora_stats_anova.c
 *
 * Oracle-compatible STATS_ONE_WAY_ANOVA(expr1, expr2 [, return_value])
 * statistical aggregate function.
 *
 * Performs a one-way analysis of variance (ANOVA) across arbitrary distinct
 * groups in expr1 on numeric values in expr2, supporting all eight Oracle
 * return_value selectors:
 *   SUM_SQUARES_BETWEEN, SUM_SQUARES_WITHIN, DF_BETWEEN, DF_WITHIN,
 *   MEAN_SQUARES_BETWEEN, MEAN_SQUARES_WITHIN, F_RATIO, SIG (default).
 *
 * Per-group moments are accumulated relative to each group's first finite
 * observation using power-of-2 scaled Welford/Chan updates.  Exact NUMBER,
 * numeric, and int8 inputs keep exact Numeric group origins and offset sums
 * so 53+ bit differences are never lost to early float8 coercion and mean
 * differences are formed over a common denominator before scaling, while
 * BINARY_DOUBLE/float8 inputs maintain exact two-band scaled Shewchuk
 * expansions for group sums so catastrophic cancellation and subnormal mean
 * midpoints are preserved in both serial and parallel execution.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_functions/ora_stats_anova.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include <float.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "access/htup_details.h"
#include "catalog/pg_aggregate.h"
#include "catalog/pg_type.h"
#include "executor/executor.h"
#include "fmgr.h"
#include "lib/stringinfo.h"
#include "libpq/pqformat.h"
#include "miscadmin.h"
#include "nodes/execnodes.h"
#include "nodes/miscnodes.h"
#include "nodes/nodeFuncs.h"
#include "optimizer/clauses.h"
#include "optimizer/optimizer.h"
#include "parser/parsetree.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/fmgrprotos.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/numeric.h"
#include "utils/syscache.h"
#include "utils/typcache.h"

typedef enum AnovaReturnKind
{
	ANOVA_RET_UNSET = 0,
	ANOVA_RET_SSB = 1,
	ANOVA_RET_SSW = 2,
	ANOVA_RET_DFB = 3,
	ANOVA_RET_DFW = 4,
	ANOVA_RET_MSB = 5,
	ANOVA_RET_MSW = 6,
	ANOVA_RET_F_RATIO = 7,
	ANOVA_RET_SIG = 8
} AnovaReturnKind;

/*
 * Maximum component count for a single scaled Shewchuk expansion band.
 * Each band spans ~1200 binary exponent bits (<= 24 strictly non-overlapping
 * IEEE-754 binary64 components after compression), leaving ample headroom
 * before compression triggers.
 */
#define ANOVA_EXP_MAX 64

typedef struct AnovaExpansion
{
	double	   *comps;
	int32		len;
	int32		cap;
}			AnovaExpansion;

typedef struct AnovaStackExp
{
	int32		len;
	double		comps[ANOVA_EXP_MAX];
}			AnovaStackExp;

/*
 * Per-group origin-relative power-of-2 scaled Welford moments plus exact
 * group-sum accumulators.
 *
 * In float8 mode (is_numeric_mode == false):
 *   exact_sum   = sum_hi * 2^(+512) + sum_lo * 2^(-512)
 *   actual_M2   = m2 * 2^(2 * scale_exp)
 *
 * In numeric mode (is_numeric_mode == true):
 *   actual_mean = origin_num + (sum_off_num / n)
 *   actual_M2   = m2 * 2^(2 * scale_exp)
 */
typedef struct AnovaGroupMoments
{
	int64		n;
	double		origin;
	Numeric		origin_num;
	Numeric		sum_off_num;
	AnovaExpansion sum_hi;
	AnovaExpansion sum_lo;
	int32		scale_exp;
	bool		has_nonzero;
	double		mean_off;
	double		m2;
}			AnovaGroupMoments;

typedef struct AnovaGroup
{
	Datum		key;
	uint32		hash;
	AnovaGroupMoments m;
}			AnovaGroup;

typedef struct AnovaState
{
	Oid			grp_type;
	Oid			grp_collation;
	int16		grp_typlen;
	bool		grp_typbyval;
	bool		eq_initialized;
	bool		has_hash;
	bool		is_numeric_mode;
	bool		has_nonfinite;
	int8		ret_kind;
	FmgrInfo	eq_finfo;
	FmgrInfo	hash_finfo;
	int32		ngroups;
	int32		cap;
	AnovaGroup *groups;
	int32		nbuckets;
	int32	   *buckets;
}			AnovaState;

PG_FUNCTION_INFO_V1(ora_stats_anova_selector_in);
PG_FUNCTION_INFO_V1(ora_stats_anova_selector_out);
PG_FUNCTION_INFO_V1(ora_stats_anova_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_anova_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_anova_num_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_anova_num_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_anova_int8_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_anova_int8_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_anova_combine);
PG_FUNCTION_INFO_V1(ora_stats_anova_serialize);
PG_FUNCTION_INFO_V1(ora_stats_anova_deserialize);
PG_FUNCTION_INFO_V1(ora_stats_anova_finalfn2);
PG_FUNCTION_INFO_V1(ora_stats_anova_finalfn);

/* -------------------------------------------------------------------------
 * Safe scaling, double-double, and Numeric conversion helpers
 * -------------------------------------------------------------------------
 */

/*
 * Shift a finite double down by shift_down >= 0 binary exponents without
 * risking signed integer overflow in ldexp().
 */
static inline double
anova_ldexp_down(double val, int64 shift_down)
{
	if (val == 0.0 || shift_down <= 0)
		return val;
	if (shift_down > 1100)
		return 0.0;
	return ldexp(val, -(int) shift_down);
}

/*
 * Apply an arbitrary int64 power-of-2 exponent to a positive/signed double,
 * returning +/-Inf on overflow and 0.0 on extreme underflow.
 */
static inline double
anova_ldexp_signed(double val, int64 exp2)
{
	if (val == 0.0)
		return 0.0;
	if (exp2 > 2200)
		return copysign(INFINITY, val);
	if (exp2 < -2200)
		return 0.0;
	return ldexp(val, (int) exp2);
}

/*
 * Knuth's error-free TwoSum transformation: a + b == *s_out + *err_out.
 */
static inline void
anova_two_sum(double a, double b, double *s_out, double *err_out)
{
	double		s = a + b;
	double		bb = s - a;

	*s_out = s;
	*err_out = (a - (s - bb)) + (b - bb);
}

/*
 * Compute a finite float8 difference (a - b) as normalized (mant, exp2)
 * without overflowing when a and b have opposite signs and large magnitudes.
 * Returns false iff a == b.
 */
static bool
anova_float8_diff_to_scaled(double a, double b,
							double *mant_out, int32 *exp2_out)
{
	double		diff = a - b;
	int			e;

	if (diff == 0.0)
	{
		*mant_out = 0.0;
		*exp2_out = 0;
		return false;
	}

	if (isfinite(diff))
	{
		*mant_out = frexp(diff, &e);
		*exp2_out = (int32) e;
	}
	else
	{
		double		half_diff = ldexp(a, -1) - ldexp(b, -1);

		*mant_out = frexp(half_diff, &e);
		*exp2_out = (int32) (e + 1);
	}
	return true;
}

/*
 * Convert a finite Numeric to power-of-2 normalized form:
 *   num ~= (*mant_out) * 2^(*exp2_out), with |*mant_out| in [0.5, 1.0).
 * Returns false iff num is exact zero.
 */
static bool
anova_numeric_to_scaled(Numeric num, double *mant_out, int32 *exp2_out)
{
	double		d;
	char	   *sci;
	char	   *ep;
	double		m10;
	int64		e10;
	double		log2_m10;
	double		hi_part;
	double		lo_part;
	int64		k2;
	double		frac;
	int64		k_adj;
	double		val2;
	int			adj;

	/* Fast path for normal-range finite doubles */
	d = DatumGetFloat8(DirectFunctionCall1(numeric_float8_no_overflow,
										   NumericGetDatum(num)));
	if (d != 0.0 && isfinite(d) && fabs(d) >= DBL_MIN)
	{
		int			e;

		*mant_out = frexp(d, &e);
		*exp2_out = (int32) e;
		return true;
	}

	/*
	 * Slow path: exact zero, subnormal, underflow (< DBL_MIN), or overflow (>
	 * DBL_MAX).  Format in scientific notation with 20 fractional digits.
	 */
	sci = numeric_out_sci(num, 20);
	ep = strchr(sci, 'e');
	if (ep == NULL)
		ep = strchr(sci, 'E');
	if (ep == NULL)
	{
		pfree(sci);
		elog(ERROR, "unexpected numeric scientific format in STATS_ONE_WAY_ANOVA");
	}

	*ep = '\0';
	m10 = strtod(sci, NULL);
	e10 = (int64) strtoll(ep + 1, NULL, 10);
	pfree(sci);

	if (m10 == 0.0)
	{
		*mant_out = 0.0;
		*exp2_out = 0;
		return false;
	}

	/*
	 * Compute log2(|m10| * 10^e10) = log2(|m10|) + e10 * log2(10).  Split
	 * log2(10) into exact 26-bit high part (222930820 / 2^26) plus low part
	 * so e10 * hi has zero rounding error across all Numeric exponents.
	 */
	log2_m10 = log(fabs(m10)) / M_LN2;
	hi_part = (double) e10 * 3.32192808389663696289;
	lo_part = (double) e10 * 1.09907253849796945458e-8;
	k2 = (int64) floor(hi_part);
	frac = (hi_part - (double) k2) + lo_part + log2_m10;
	k_adj = (int64) floor(frac);
	k2 += k_adj;
	frac -= (double) k_adj;

	val2 = copysign(exp2(frac), m10);
	*mant_out = frexp(val2, &adj);
	*exp2_out = (int32) (k2 + (int64) adj);
	return true;
}

/*
 * Veltkamp's exact 26+27 bit split of a normal-range binary64 value:
 * a == *hi_out + *lo_out with |*hi_out| having at most 26 significant bits
 * and |*lo_out| having at most 27 significant bits.  Using volatile for the
 * intermediate product prevents FMA contraction (-ffp-contract=fast) from
 * eliding the rounding step in (c - a).
 */
static inline void
anova_split_double(double a, double *hi_out, double *lo_out)
{
	volatile double c = 134217729.0 * a;
	double		abig = c - a;
	double		ahi = c - abig;

	*hi_out = ahi;
	*lo_out = a - ahi;
}

/*
 * Compress a Shewchuk floating-point expansion in-place into strictly
 * non-overlapping ascending magnitude order without losing any bits.
 * Guarantees *len_p <= 24 for values within a 1200-bit exponent span.
 */
static void
anova_exp_compress_buf(double *e, int32 *len_p)
{
	int32		m = *len_p;
	int			pass;

	if (m <= 1)
	{
		if (m == 1 && e[0] == 0.0)
			*len_p = 0;
		return;
	}

	for (pass = 0; pass < 16 && m > 1; pass++)
	{
		int32		i;
		int32		bottom;
		int32		top;
		double		q;
		bool		clean;

		/* Strip zeros and insertion-sort by ascending magnitude */
		top = 0;
		for (i = 0; i < m; i++)
		{
			if (e[i] != 0.0)
			{
				double		val = e[i];
				double		aval = fabs(val);
				int32		j = top;

				while (j > 0 && fabs(e[j - 1]) > aval)
				{
					e[j] = e[j - 1];
					j--;
				}
				e[j] = val;
				top++;
			}
		}
		m = top;
		if (m <= 1)
			break;

		/* Top-down sweep */
		q = e[m - 1];
		bottom = m - 1;
		for (i = m - 2; i >= 0; i--)
		{
			double		qnew;
			double		err;

			anova_two_sum(q, e[i], &qnew, &err);
			if (err != 0.0)
			{
				e[bottom--] = qnew;
				q = err;
			}
			else
			{
				q = qnew;
			}
		}
		e[bottom] = q;

		/* Bottom-up sweep */
		top = 0;
		q = e[bottom];
		for (i = bottom + 1; i < m; i++)
		{
			double		qnew;
			double		err;

			anova_two_sum(e[i], q, &qnew, &err);
			if (err != 0.0)
				e[top++] = err;
			q = qnew;
		}
		if (q != 0.0)
			e[top++] = q;

		m = top;
		if (m <= 1)
			break;

		/* Verify strong non-overlapping invariant in ascending order */
		clean = true;
		for (i = 0; i < m - 1; i++)
		{
			double		s;
			double		err;

			if (fabs(e[i]) > fabs(e[i + 1]))
			{
				clean = false;
				break;
			}
			anova_two_sum(e[i + 1], e[i], &s, &err);
			if (s != e[i + 1] || err != e[i])
			{
				clean = false;
				break;
			}
		}
		if (clean)
			break;
	}

	*len_p = m;
}

static void
anova_exp_grow(AnovaExpansion * acc, double b, MemoryContext aggcontext)
{
	double		q;
	int32		out;
	int32		i;

	if (b == 0.0)
		return;

	if (acc->comps == NULL)
	{
		acc->cap = 4;
		acc->comps = (double *) MemoryContextAlloc(aggcontext,
												   sizeof(double) * acc->cap);
		acc->comps[0] = b;
		acc->len = 1;
		return;
	}

	if (acc->len + 1 > acc->cap)
	{
		if (acc->len >= 4)
			anova_exp_compress_buf(acc->comps, &acc->len);

		if (acc->len + 1 > acc->cap)
		{
			int32		new_cap = acc->cap * 2;

			if (new_cap > ANOVA_EXP_MAX)
				new_cap = ANOVA_EXP_MAX;
			Assert(acc->len + 1 <= new_cap);
			acc->comps = (double *) repalloc(acc->comps,
											 sizeof(double) * new_cap);
			acc->cap = new_cap;
		}
	}

	q = b;
	out = 0;
	for (i = 0; i < acc->len; i++)
	{
		double		s;
		double		h;

		anova_two_sum(q, acc->comps[i], &s, &h);
		q = s;
		if (h != 0.0)
			acc->comps[out++] = h;
	}
	if (q != 0.0)
		acc->comps[out++] = q;
	acc->len = out;
}

static void
anova_exp_copy(AnovaExpansion * dst, const AnovaExpansion * src,
			   MemoryContext aggcontext)
{
	if (src->len <= 0 || src->comps == NULL)
	{
		dst->comps = NULL;
		dst->len = 0;
		dst->cap = 0;
		return;
	}

	Assert(src->len <= ANOVA_EXP_MAX);
	dst->cap = (src->len < 4) ? 4 : src->len;
	if (dst->cap > ANOVA_EXP_MAX)
		dst->cap = ANOVA_EXP_MAX;
	dst->comps = (double *) MemoryContextAlloc(aggcontext,
											   sizeof(double) * dst->cap);
	memcpy(dst->comps, src->comps, sizeof(double) * src->len);
	dst->len = src->len;
}

static void
anova_exp_merge(AnovaExpansion * dst, const AnovaExpansion * src,
				MemoryContext aggcontext)
{
	int32		i;

	for (i = 0; i < src->len; i++)
		anova_exp_grow(dst, src->comps[i], aggcontext);
}

/*
 * Accumulate one finite float8 observation into the group's exact two-band
 * scaled sum:
 *   |x| >= 1.0  -> sum_hi stores ldexp(x, -512) (represents val * 2^+512)
 *   0 < |x| < 1 -> sum_lo stores ldexp(x, +512) (represents val * 2^-512)
 *
 * Every scaled term lies strictly in normal binary64 range [2^-564, 2^511],
 * so TwoSum neither overflows (even for 2^62 rows of DBL_MAX) nor produces
 * subnormals (even for 2^-1074).
 */
static void
anova_exp_add_float8_obs(AnovaGroupMoments * m, double x,
						 MemoryContext aggcontext)
{
	if (x == 0.0)
		return;

	if (fabs(x) >= 1.0)
		anova_exp_grow(&m->sum_hi, ldexp(x, -512), aggcontext);
	else
		anova_exp_grow(&m->sum_lo, ldexp(x, 512), aggcontext);
}

static void
anova_stack_exp_grow(AnovaStackExp * acc, double b)
{
	double		q;
	int32		out;
	int32		i;

	if (b == 0.0)
		return;

	if (acc->len >= ANOVA_EXP_MAX - 1)
		anova_exp_compress_buf(acc->comps, &acc->len);

	q = b;
	out = 0;
	for (i = 0; i < acc->len; i++)
	{
		double		s;
		double		h;

		anova_two_sum(q, acc->comps[i], &s, &h);
		q = s;
		if (h != 0.0)
			acc->comps[out++] = h;
	}
	if (q != 0.0)
		acc->comps[out++] = q;
	acc->len = out;
}

/*
 * Exact multiplication-accumulation: dst += sign * factor * src, where
 * factor is a positive int64 split into three exact 21-bit parts so each
 * 26/27-bit Veltkamp half times a 21-bit chunk fits in <= 48 bits (exact).
 */
static void
anova_stack_exp_add_mul_int64(AnovaStackExp * dst,
							  const AnovaExpansion * src,
							  int64 factor,
							  double sign)
{
	double		c0;
	double		c1;
	double		c2;
	int32		i;

	if (src->len == 0 || factor == 0)
		return;

	c0 = sign * (double) (factor & 0x1FFFFFULL);
	c1 = sign * (double) ((factor >> 21) & 0x1FFFFFULL) * 2097152.0;
	c2 = sign * (double) (factor >> 42) * 4398046511104.0;

	for (i = 0; i < src->len; i++)
	{
		double		ahi;
		double		alo;

		anova_split_double(src->comps[i], &ahi, &alo);
		if (c0 != 0.0)
		{
			anova_stack_exp_grow(dst, ahi * c0);
			anova_stack_exp_grow(dst, alo * c0);
		}
		if (c1 != 0.0)
		{
			anova_stack_exp_grow(dst, ahi * c1);
			anova_stack_exp_grow(dst, alo * c1);
		}
		if (c2 != 0.0)
		{
			anova_stack_exp_grow(dst, ahi * c2);
			anova_stack_exp_grow(dst, alo * c2);
		}
	}
}

/*
 * Compute the exact centered mean difference (mu_i - mu_0) in float8 mode:
 *   mu_i - mu_0 = (n0 * S_i - ni * S_0) / (ni * n0)
 *
 * Keeps the numerator in exact scaled Shewchuk space through subtraction and
 * divides by (ni * n0) directly in normalized (mant, exp2) form so neither
 * large cancelling observations (e.g. [2^100, 1, -2^100]) nor subnormal
 * midpoints (e.g. [0, 2^-1074] vs [2^-1074]) are lost.
 */
static bool
anova_float8_mean_diff_to_scaled(const AnovaGroupMoments * mi,
								 const AnovaGroupMoments * m0,
								 double *mant_out,
								 int32 *exp2_out)
{
	AnovaStackExp hi_diff;
	AnovaStackExp lo_diff;
	double		num_mant;
	int32		num_exp;
	double		m_ni;
	double		m_n0;
	double		q_val;
	int			e_ni;
	int			e_n0;
	int			e_q;

	hi_diff.len = 0;
	lo_diff.len = 0;

	anova_stack_exp_add_mul_int64(&hi_diff, &mi->sum_hi, m0->n, 1.0);
	anova_stack_exp_add_mul_int64(&hi_diff, &m0->sum_hi, mi->n, -1.0);
	anova_exp_compress_buf(hi_diff.comps, &hi_diff.len);

	anova_stack_exp_add_mul_int64(&lo_diff, &mi->sum_lo, m0->n, 1.0);
	anova_stack_exp_add_mul_int64(&lo_diff, &m0->sum_lo, mi->n, -1.0);
	anova_exp_compress_buf(lo_diff.comps, &lo_diff.len);

	/*
	 * Each hi_diff term scales by 2^+512; each lo_diff term scales by 2^-512
	 * with |lo_diff * 2^-512| < 2^126.  If |hi_top| >= 2^-256 (true magnitude
	 * >= 2^256), hi_diff dominates lo_diff by > 2^130.  Otherwise every term
	 * of hi_diff has |h| < 2^-256, so ldexp(h, 1024) fits strictly in normal
	 * range (< 2^768) and merges cleanly into lo_diff.
	 */
	if (hi_diff.len > 0 &&
		fabs(hi_diff.comps[hi_diff.len - 1]) >= ldexp(1.0, -256))
	{
		int			e_top;
		double		top = hi_diff.comps[hi_diff.len - 1];

		if (hi_diff.len >= 2)
			top += hi_diff.comps[hi_diff.len - 2];
		num_mant = frexp(top, &e_top);
		num_exp = (int32) e_top + 512;
	}
	else
	{
		int32		j;

		for (j = 0; j < hi_diff.len; j++)
			anova_stack_exp_grow(&lo_diff, ldexp(hi_diff.comps[j], 1024));
		anova_exp_compress_buf(lo_diff.comps, &lo_diff.len);

		if (lo_diff.len == 0)
		{
			*mant_out = 0.0;
			*exp2_out = 0;
			return false;
		}
		else
		{
			int			e_top;
			double		top = lo_diff.comps[lo_diff.len - 1];

			if (lo_diff.len >= 2)
				top += lo_diff.comps[lo_diff.len - 2];
			num_mant = frexp(top, &e_top);
			num_exp = (int32) e_top - 512;
		}
	}

	m_ni = frexp((double) mi->n, &e_ni);
	m_n0 = frexp((double) m0->n, &e_n0);
	q_val = num_mant / (m_ni * m_n0);
	*mant_out = frexp(q_val, &e_q);
	*exp2_out = num_exp - (int32) e_ni - (int32) e_n0 + (int32) e_q;
	return true;
}

/*
 * Combine up to 4 power-of-2 scaled terms into a single normalized (mant,
 * exp2) value.  Returns false iff the combined sum is zero.
 */
static bool
anova_combine_scaled_terms(int nterms,
						   const double *mants,
						   const int32 *exps,
						   const bool *nz,
						   double *mant_out,
						   int32 *exp2_out)
{
	int32		max_exp = 0;
	bool		have_nz = false;
	double		acc = 0.0;
	int			i;
	int			e_acc;

	for (i = 0; i < nterms; i++)
	{
		if (nz[i] && (!have_nz || exps[i] > max_exp))
		{
			max_exp = exps[i];
			have_nz = true;
		}
	}
	if (!have_nz)
	{
		*mant_out = 0.0;
		*exp2_out = 0;
		return false;
	}

	for (i = 0; i < nterms; i++)
	{
		if (nz[i])
			acc += anova_ldexp_down(mants[i], (int64) max_exp - (int64) exps[i]);
	}
	if (acc == 0.0)
	{
		*mant_out = 0.0;
		*exp2_out = 0;
		return false;
	}

	*mant_out = frexp(acc, &e_acc);
	*exp2_out = max_exp + (int32) e_acc;
	return true;
}

/*
 * Compute the exact centered mean difference (mu_i - mu_0) in Numeric mode:
 *   mu_i - mu_0 = [n0 * (ni * (origin_i - origin_0) + sum_off_i)
 *                  - ni * sum_off_0] / (ni * n0)
 *
 * Forming the exact Numeric numerator over a common denominator avoids
 * per-group numeric_div_safe scale rounding (e.g. when sum_off_num has >16
 * integer digits).  If an extreme Numeric near 10^131071 overflows exact
 * intermediate multiplication/subtraction, falls back to scaled power-of-2
 * combination of the individual components.
 */
static bool
anova_numeric_mean_diff_to_scaled(const AnovaGroupMoments * mi,
								  const AnovaGroupMoments * m0,
								  double *mant_out,
								  int32 *exp2_out)
{
	ErrorSaveContext escontext = {T_ErrorSaveContext};
	Numeric		d_orig = NULL;
	Numeric		num = NULL;
	bool		have_d_orig = false;
	double		m_num;
	int32		e_num;

	d_orig = numeric_sub_safe(mi->origin_num, m0->origin_num,
							  (Node *) &escontext);
	if (!escontext.error_occurred)
		have_d_orig = true;

	/* Fast path: zero offset sums on both groups -> mu_i - mu_0 = d_orig */
	if (have_d_orig && mi->sum_off_num == NULL && m0->sum_off_num == NULL)
	{
		bool		nz = anova_numeric_to_scaled(d_orig, mant_out, exp2_out);

		pfree(d_orig);
		return nz;
	}

	if (have_d_orig)
	{
		Numeric		ni_num = int64_to_numeric(mi->n);
		Numeric		n0_num = int64_to_numeric(m0->n);
		Numeric		term_i = NULL;
		Numeric		lhs = NULL;
		Numeric		rhs = NULL;

		term_i = numeric_mul_safe(ni_num, d_orig, (Node *) &escontext);
		if (!escontext.error_occurred && mi->sum_off_num != NULL)
		{
			Numeric		tmp = numeric_add_safe(term_i, mi->sum_off_num,
											   (Node *) &escontext);

			pfree(term_i);
			term_i = tmp;
		}
		if (!escontext.error_occurred)
			lhs = numeric_mul_safe(n0_num, term_i, (Node *) &escontext);
		if (!escontext.error_occurred)
		{
			if (m0->sum_off_num != NULL)
			{
				rhs = numeric_mul_safe(ni_num, m0->sum_off_num,
									   (Node *) &escontext);
				if (!escontext.error_occurred)
					num = numeric_sub_safe(lhs, rhs, (Node *) &escontext);
			}
			else
			{
				num = lhs;
				lhs = NULL;
			}
		}

		if (rhs != NULL)
			pfree(rhs);
		if (lhs != NULL)
			pfree(lhs);
		if (term_i != NULL)
			pfree(term_i);
		pfree(ni_num);
		pfree(n0_num);
	}

	if (!escontext.error_occurred && num != NULL)
	{
		bool		nz = anova_numeric_to_scaled(num, &m_num, &e_num);

		pfree(num);
		if (d_orig != NULL)
			pfree(d_orig);

		if (!nz)
		{
			*mant_out = 0.0;
			*exp2_out = 0;
			return false;
		}
		else
		{
			int			e_ni;
			int			e_n0;
			int			e_q;
			double		m_ni = frexp((double) mi->n, &e_ni);
			double		m_n0 = frexp((double) m0->n, &e_n0);
			double		q_val = m_num / (m_ni * m_n0);

			*mant_out = frexp(q_val, &e_q);
			*exp2_out = e_num - (int32) e_ni - (int32) e_n0 + (int32) e_q;
			return true;
		}
	}

	/* Extreme-range overflow fallback (> 10^131072) */
	{
		double		tm[4] = {0.0, 0.0, 0.0, 0.0};
		int32		te[4] = {0, 0, 0, 0};
		bool		tnz[4] = {false, false, false, false};
		int			nt = 0;

		if (have_d_orig)
		{
			tnz[nt] = anova_numeric_to_scaled(d_orig, &tm[nt], &te[nt]);
			nt++;
		}
		else
		{
			tnz[nt] = anova_numeric_to_scaled(mi->origin_num, &tm[nt], &te[nt]);
			nt++;
			tnz[nt] = anova_numeric_to_scaled(m0->origin_num, &tm[nt], &te[nt]);
			if (tnz[nt])
				tm[nt] = -tm[nt];
			nt++;
		}

		if (mi->sum_off_num != NULL)
		{
			double		ms;
			int32		es;

			if (anova_numeric_to_scaled(mi->sum_off_num, &ms, &es))
			{
				int			e_ni;
				int			e_q;
				double		m_ni = frexp((double) mi->n, &e_ni);

				tm[nt] = frexp(ms / m_ni, &e_q);
				te[nt] = es - (int32) e_ni + (int32) e_q;
				tnz[nt] = true;
			}
			nt++;
		}

		if (m0->sum_off_num != NULL)
		{
			double		ms;
			int32		es;

			if (anova_numeric_to_scaled(m0->sum_off_num, &ms, &es))
			{
				int			e_n0;
				int			e_q;
				double		m_n0 = frexp((double) m0->n, &e_n0);

				tm[nt] = -frexp(ms / m_n0, &e_q);
				te[nt] = es - (int32) e_n0 + (int32) e_q;
				tnz[nt] = true;
			}
			nt++;
		}

		if (d_orig != NULL)
			pfree(d_orig);

		return anova_combine_scaled_terms(nt, tm, te, tnz, mant_out, exp2_out);
	}
}

/*
 * I/O functions for the non-collatable sys.ora_stats_anova_selector type.
 */
Datum
ora_stats_anova_selector_in(PG_FUNCTION_ARGS)
{
	const char *str = PG_GETARG_CSTRING(0);

	PG_RETURN_TEXT_P(cstring_to_text(str));
}

Datum
ora_stats_anova_selector_out(PG_FUNCTION_ARGS)
{
	Datum		txt = PG_GETARG_DATUM(0);

	PG_RETURN_CSTRING(TextDatumGetCString(txt));
}

/*
 * Return a finite double as sys.number (Numeric), raising overflow if
 * non-finite.
 */
static Datum
anova_float8_to_number(double val)
{
	if (!isfinite(val))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("value out of range: overflow")));
	if (val == 0.0)
		PG_RETURN_NUMERIC(int64_to_numeric(0));
	return DirectFunctionCall1(float8_numeric, Float8GetDatum(val));
}

/* -------------------------------------------------------------------------
 * Regularized incomplete beta function I_x(a, b) for F-distribution p-value
 * -------------------------------------------------------------------------
 */

/*
 * Evaluate the continued fraction part of the regularized incomplete beta
 * function using modified Lentz's algorithm (Numerical Recipes / DLMF 8.17.22).
 */
static double
anova_betacf(double a, double b, double x)
{
	const int	max_iter = 400;
	const double eps = 1.0e-14;
	const double fpmin = 1.0e-300;
	double		qab = a + b;
	double		qap = a + 1.0;
	double		qam = a - 1.0;
	double		c = 1.0;
	double		d = 1.0 - qab * x / qap;
	double		h;
	int			iter;

	if (x <= 0.0)
		return 1.0;

	if (fabs(d) < fpmin)
		d = fpmin;
	d = 1.0 / d;
	h = d;

	for (iter = 1; iter <= max_iter; iter++)
	{
		double		dm = (double) iter;
		double		m2 = 2.0 * dm;
		double		aa;
		double		del;

		/* Even step */
		aa = dm * (b - dm) * x / ((qam + m2) * (a + m2));
		d = 1.0 + aa * d;
		if (fabs(d) < fpmin)
			d = fpmin;
		c = 1.0 + aa / c;
		if (fabs(c) < fpmin)
			c = fpmin;
		d = 1.0 / d;
		h *= d * c;

		/* Odd step */
		aa = -(a + dm) * (qab + dm) * x / ((a + m2) * (qap + m2));
		d = 1.0 + aa * d;
		if (fabs(d) < fpmin)
			d = fpmin;
		c = 1.0 + aa / c;
		if (fabs(c) < fpmin)
			c = fpmin;
		d = 1.0 / d;
		del = d * c;
		h *= del;

		if (fabs(del - 1.0) <= eps)
			break;
	}

	return h;
}

/*
 * Regularized incomplete beta function I_x(a, b) given power-of-2 scaled
 * positive sums of squares:
 *   SSB = mb * 2^(total_eb),   SSW = mw * 2^(total_ew)
 *   x = SSW / (SSW + SSB),     y = 1 - x = SSB / (SSW + SSB).
 *
 * Keeps log(x) and log(y) directly in log space when the exponent gap
 * exp_diff = total_ew - total_eb causes x (or y) to underflow binary64, so
 * representable tail probabilities such as I_x(0.5, 0.5) ~ 2^-600 remain
 * accurate instead of prematurely rounding to zero.
 */
static double
anova_betainc_scaled(double a, double b,
					 double mb, int64 total_eb,
					 double mw, int64 total_ew)
{
	int64		exp_diff = total_ew - total_eb;
	double		x;
	double		y;
	double		log_x;
	double		log_y;
	double		log_bt;
	double		res;

	if (exp_diff < -50)
	{
		/* r = SSW / SSB < 2^-49, so x = r / (1 + r) and y = 1 / (1 + r) */
		double		r = (exp_diff > -1070) ? ldexp(mw / mb, (int) exp_diff) : 0.0;
		double		log1p_r = log1p(r);

		log_x = log(mw / mb) + (double) exp_diff * M_LN2 - log1p_r;
		log_y = -log1p_r;
		x = (r > 0.0) ? (r / (1.0 + r)) : 0.0;
		y = 1.0 / (1.0 + r);
	}
	else if (exp_diff > 50)
	{
		/* q = SSB / SSW < 2^-49, so y = q / (1 + q) and x = 1 / (1 + q) */
		double		q = (exp_diff < 1070) ? ldexp(mb / mw, -(int) exp_diff) : 0.0;
		double		log1p_q = log1p(q);

		log_y = log(mb / mw) - (double) exp_diff * M_LN2 - log1p_q;
		log_x = -log1p_q;
		y = (q > 0.0) ? (q / (1.0 + q)) : 0.0;
		x = 1.0 / (1.0 + q);
	}
	else
	{
		int64		max_e = (total_eb >= total_ew) ? total_eb : total_ew;
		double		b_aligned = ldexp(mb, (int) (total_eb - max_e));
		double		w_aligned = ldexp(mw, (int) (total_ew - max_e));
		double		total = w_aligned + b_aligned;

		x = w_aligned / total;
		y = b_aligned / total;
		log_x = (y < 0.5) ? log1p(-y) : log(x);
		log_y = (x < 0.5) ? log1p(-x) : log(y);
	}

	log_bt = lgamma(a + b) - lgamma(a) - lgamma(b) +
		a * log_x + b * log_y;

	/*
	 * Use the continued fraction for x < (a + 1) / (a + b + 2), rewritten as
	 * x * (b + 1) < y * (a + 1) to avoid precision loss near x = 1. Evaluate
	 * exp(log_bt - log(a)) before multiplying by betacf so large `a` does not
	 * force premature underflow near DBL_TRUE_MIN.
	 */
	if (x * (b + 1.0) < y * (a + 1.0))
	{
		double		log_term = log_bt - log(a);

		if (log_term < -746.0)
			res = 0.0;
		else
			res = exp(log_term) * anova_betacf(a, b, x);
	}
	else
	{
		double		log_term = log_bt - log(b);
		double		q_tail = (log_term < -746.0) ? 0.0 :
			exp(log_term) * anova_betacf(b, a, y);

		res = 1.0 - q_tail;
	}

	if (res < 0.0)
		res = 0.0;
	else if (res > 1.0)
		res = 1.0;

	return res;
}

/* -------------------------------------------------------------------------
 * Return value selector parsing, consistency, and empty-input validation
 * -------------------------------------------------------------------------
 */

static AnovaReturnKind
parse_anova_return_kind(const text *arg)
{
	const char *str = VARDATA_ANY(arg);
	int			len = VARSIZE_ANY_EXHDR(arg);

	if (len == 3 && memcmp(str, "SIG", 3) == 0)
		return ANOVA_RET_SIG;
	if (len == 7 && memcmp(str, "F_RATIO", 7) == 0)
		return ANOVA_RET_F_RATIO;
	if (len == 9 && memcmp(str, "DF_WITHIN", 9) == 0)
		return ANOVA_RET_DFW;
	if (len == 10 && memcmp(str, "DF_BETWEEN", 10) == 0)
		return ANOVA_RET_DFB;
	if (len == 18 && memcmp(str, "SUM_SQUARES_WITHIN", 18) == 0)
		return ANOVA_RET_SSW;
	if (len == 19 && memcmp(str, "SUM_SQUARES_BETWEEN", 19) == 0)
		return ANOVA_RET_SSB;
	if (len == 19 && memcmp(str, "MEAN_SQUARES_WITHIN", 19) == 0)
		return ANOVA_RET_MSW;
	if (len == 20 && memcmp(str, "MEAN_SQUARES_BETWEEN", 20) == 0)
		return ANOVA_RET_MSB;

	ereport(ERROR,
			(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
			 errmsg("invalid return_value argument for STATS_ONE_WAY_ANOVA"),
			 errhint("Valid values are 'SUM_SQUARES_BETWEEN', 'SUM_SQUARES_WITHIN', 'DF_BETWEEN', 'DF_WITHIN', 'MEAN_SQUARES_BETWEEN', 'MEAN_SQUARES_WITHIN', 'F_RATIO', and 'SIG'.")));

	return ANOVA_RET_UNSET;		/* keep compiler quiet */
}

/*
 * Test whether a WindowFunc corresponds to a 3-argument STATS_ONE_WAY_ANOVA
 * aggregate matching fnoid (either its aggtransfn or its aggfinalfn).
 */
static bool
anova_wfunc_matches_fnoid(WindowFunc *wfunc, Oid fnoid, bool match_final)
{
	HeapTuple	aggTuple;
	Form_pg_aggregate aggform;
	bool		matches;

	if (wfunc == NULL || !wfunc->winagg || list_length(wfunc->args) < 3)
		return false;

	aggTuple = SearchSysCache1(AGGFNOID, ObjectIdGetDatum(wfunc->winfnoid));
	if (!HeapTupleIsValid(aggTuple))
		return false;
	aggform = (Form_pg_aggregate) GETSTRUCT(aggTuple);
	matches = match_final ?
		(aggform->aggfinalfn == fnoid) :
		(aggform->aggtransfn == fnoid);
	ReleaseSysCache(aggTuple);
	return matches;
}

/*
 * Reject non-constant return_value expressions (including GROUP BY columns
 * and correlated subplans) while permitting literals, bind parameters, and
 * constant expressions.
 */
static void
anova_check_selector_expr_constant(Expr *sel_expr)
{
	if (sel_expr != NULL &&
		(contain_var_clause((Node *) sel_expr) ||
		 contain_subplans((Node *) sel_expr)))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("return_value argument in STATS_ONE_WAY_ANOVA must be a constant expression")));
}

static void
anova_check_selector_is_constant(FunctionCallInfo fcinfo)
{
	Aggref	   *aggref;

	if (PG_NARGS() < 4)
		return;

	aggref = AggGetAggref(fcinfo);
	if (aggref != NULL)
	{
		if (list_length(aggref->args) >= 3)
		{
			TargetEntry *sel_tle = (TargetEntry *) list_nth(aggref->args, 2);

			anova_check_selector_expr_constant(sel_tle->expr);
		}
		return;
	}

	if (fcinfo->context != NULL && IsA(fcinfo->context, WindowAggState))
	{
		WindowAggState *winstate = (WindowAggState *) fcinfo->context;
		ListCell   *lc;

		foreach(lc, winstate->funcs)
		{
			WindowFuncExprState *wfes = (WindowFuncExprState *) lfirst(lc);

			if (wfes != NULL &&
				anova_wfunc_matches_fnoid(wfes->wfunc,
										  fcinfo->flinfo->fn_oid,
										  false))
			{
				Expr	   *sel_expr = (Expr *) list_nth(wfes->wfunc->args, 2);

				anova_check_selector_expr_constant(sel_expr);
			}
		}
	}
}

static void
check_anova_return_kind(AnovaState * state, AnovaReturnKind kind)
{
	if (state->ret_kind == ANOVA_RET_UNSET)
		state->ret_kind = (int8) kind;
	else if (state->ret_kind != (int8) kind)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("return_value argument in STATS_ONE_WAY_ANOVA must be constant across rows")));
}

/*
 * Locate the original (non-combining) Aggref for a Finalize Aggregate so
 * empty-input selector validation works identically in serial and parallel
 * plans.
 */
static Aggref *
anova_find_orig_aggref(AggState *aggstate, Aggref *aggref)
{
	Plan	   *plan;
	AttrNumber	attno;
	TargetEntry *tle;

	if (!DO_AGGSPLIT_COMBINE(aggref->aggsplit))
		return aggref;

	if (aggref->args == NIL || list_length(aggref->args) != 1)
		return NULL;

	tle = linitial_node(TargetEntry, aggref->args);
	if (!IsA(tle->expr, Var))
		return NULL;
	attno = ((Var *) tle->expr)->varattno;

	plan = aggstate->ss.ps.plan->lefttree;
	while (plan != NULL)
	{
		TargetEntry *ptle = get_tle_by_resno(plan->targetlist, attno);

		if (ptle == NULL)
			return NULL;

		if (IsA(ptle->expr, Aggref))
		{
			Aggref	   *child_agg = (Aggref *) ptle->expr;

			if (!DO_AGGSPLIT_COMBINE(child_agg->aggsplit))
				return child_agg;
			if (child_agg->args == NIL || list_length(child_agg->args) != 1)
				return NULL;
			ptle = linitial_node(TargetEntry, child_agg->args);
		}

		if (IsA(ptle->expr, Var))
			attno = ((Var *) ptle->expr)->varattno;
		else
			return NULL;

		plan = plan->lefttree;
	}

	return NULL;
}

static void
anova_eval_and_validate_selector_expr(Expr *sel_expr, PlanState *ps)
{
	ExprState  *es;
	Datum		sel_datum;
	bool		sel_isnull = false;
	text	   *ret_arg;

	if (sel_expr == NULL)
		return;

	anova_check_selector_expr_constant(sel_expr);

	/*
	 * Use ExecInitExprWithParams so state->parent stays NULL and LLVM JIT
	 * never compiles per-group/per-frame empty-selector checks into
	 * TopMemoryContext, while still supporting both PARAM_EXTERN ($1) and
	 * PARAM_EXEC (InitPlan) values via ps->ps_ExprContext.
	 */
	es = ExecInitExprWithParams(sel_expr,
								ps->state != NULL ? ps->state->es_param_list_info : NULL);
	sel_datum = ExecEvalExpr(es, ps->ps_ExprContext, &sel_isnull);
	if (sel_isnull)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("return_value argument in STATS_ONE_WAY_ANOVA cannot be NULL")));

	ret_arg = DatumGetTextPP(sel_datum);
	(void) parse_anova_return_kind(ret_arg);
}

/*
 * When zero rows reach the transition function (e.g. ungrouped WHERE false,
 * FILTER (WHERE false), or an empty window frame), validate the 3rd
 * return_value argument.
 */
static void
anova_validate_empty_selector(FunctionCallInfo fcinfo)
{
	if (fcinfo->context == NULL)
		return;

	if (IsA(fcinfo->context, AggState))
	{
		Aggref	   *aggref = AggGetAggref(fcinfo);
		AggState   *aggstate = (AggState *) fcinfo->context;
		TargetEntry *sel_tle;

		if (aggref == NULL)
			return;

		aggref = anova_find_orig_aggref(aggstate, aggref);
		if (aggref == NULL || list_length(aggref->args) < 3)
			return;

		sel_tle = (TargetEntry *) list_nth(aggref->args, 2);
		anova_eval_and_validate_selector_expr(sel_tle->expr, &aggstate->ss.ps);
		return;
	}

	if (IsA(fcinfo->context, WindowAggState))
	{
		WindowAggState *winstate = (WindowAggState *) fcinfo->context;
		ListCell   *lc;

		foreach(lc, winstate->funcs)
		{
			WindowFuncExprState *wfes = (WindowFuncExprState *) lfirst(lc);

			if (wfes != NULL &&
				anova_wfunc_matches_fnoid(wfes->wfunc,
										  fcinfo->flinfo->fn_oid,
										  true))
			{
				Expr	   *sel_expr = (Expr *) list_nth(wfes->wfunc->args, 2);

				anova_eval_and_validate_selector_expr(sel_expr,
													  &winstate->ss.ps);
			}
		}
	}
}

/* -------------------------------------------------------------------------
 * Origin-relative power-of-2 scaled Welford / Chan moment accumulation
 * -------------------------------------------------------------------------
 */

/*
 * Incorporate one shifted offset (diff = diff_val * 2^diff_exp, or 0 if
 * !is_nonzero) into an already-initialized group (m->n >= 1).
 */
static void
anova_moments_add_shifted(AnovaGroupMoments * m,
						  bool is_nonzero,
						  double diff_val,
						  int32 diff_exp)
{
	double		sx;
	double		delta;
	double		delta2;

	if (!is_nonzero)
	{
		if (!m->has_nonzero)
		{
			/* All observations in this group equal origin -> exact zero M2 */
			m->n++;
			return;
		}
		sx = 0.0;
	}
	else
	{
		if (!m->has_nonzero)
		{
			/* Prior observations all equaled origin so mean_off and m2 are 0 */
			m->scale_exp = diff_exp;
			m->has_nonzero = true;
			sx = diff_val;
		}
		else if (diff_exp > m->scale_exp)
		{
			int64		de = (int64) diff_exp - (int64) m->scale_exp;

			m->mean_off = anova_ldexp_down(m->mean_off, de);
			m->m2 = anova_ldexp_down(m->m2, 2 * de);
			m->scale_exp = diff_exp;
			sx = diff_val;
		}
		else
		{
			int64		de = (int64) m->scale_exp - (int64) diff_exp;

			sx = anova_ldexp_down(diff_val, de);
		}
	}

	m->n++;
	delta = sx - m->mean_off;
	if (delta != 0.0)
	{
		m->mean_off += delta / (double) m->n;
		delta2 = sx - m->mean_off;
		m->m2 += delta * delta2;
	}
}

static void
anova_moments_add_float8(AnovaGroupMoments * m, double x,
						 MemoryContext aggcontext)
{
	double		diff_val;
	int32		diff_exp;
	bool		is_nonzero;

	if (m->n == 0)
	{
		m->n = 1;
		m->origin = x;
		m->origin_num = NULL;
		m->sum_off_num = NULL;
		m->sum_hi.comps = NULL;
		m->sum_hi.len = 0;
		m->sum_hi.cap = 0;
		m->sum_lo.comps = NULL;
		m->sum_lo.len = 0;
		m->sum_lo.cap = 0;
		anova_exp_add_float8_obs(m, x, aggcontext);
		m->scale_exp = 0;
		m->has_nonzero = false;
		m->mean_off = 0.0;
		m->m2 = 0.0;
		return;
	}

	anova_exp_add_float8_obs(m, x, aggcontext);
	is_nonzero = anova_float8_diff_to_scaled(x, m->origin,
											 &diff_val, &diff_exp);
	anova_moments_add_shifted(m, is_nonzero, diff_val, diff_exp);
}

static void
anova_moments_add_numeric(AnovaGroupMoments * m, Numeric x_num,
						  MemoryContext aggcontext)
{
	Numeric		diff_num;
	double		diff_val;
	int32		diff_exp;
	bool		is_nonzero;

	if (m->n == 0)
	{
		MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);

		m->origin_num = DatumGetNumericCopy(NumericGetDatum(x_num));
		MemoryContextSwitchTo(oldcxt);
		m->origin = 0.0;
		m->sum_off_num = NULL;
		m->n = 1;
		m->scale_exp = 0;
		m->has_nonzero = false;
		m->mean_off = 0.0;
		m->m2 = 0.0;
		return;
	}

	diff_num = numeric_sub_safe(x_num, m->origin_num, NULL);
	is_nonzero = anova_numeric_to_scaled(diff_num, &diff_val, &diff_exp);

	if (is_nonzero)
	{
		MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);
		Numeric		new_sum;

		if (m->sum_off_num == NULL)
			new_sum = DatumGetNumericCopy(NumericGetDatum(diff_num));
		else
		{
			new_sum = numeric_add_safe(m->sum_off_num, diff_num, NULL);
			pfree(m->sum_off_num);
		}
		m->sum_off_num = new_sum;
		MemoryContextSwitchTo(oldcxt);
	}

	pfree(diff_num);
	anova_moments_add_shifted(m, is_nonzero, diff_val, diff_exp);
}

static void
anova_moments_combine(AnovaGroupMoments * dst, const AnovaGroupMoments * src,
					  bool is_numeric_mode, MemoryContext aggcontext)
{
	double		d_val = 0.0;
	int32		d_exp = 0;
	bool		d_nonzero = false;
	Numeric		d_orig_num = NULL;
	int32		common_exp = 0;
	bool		have_exp = false;
	double		mean1;
	double		m2_1;
	double		mean2_local;
	double		m2_2;
	double		d_s;
	double		delta;
	int64		n_tot;

	if (src->n == 0)
		return;

	if (dst->n == 0)
	{
		*dst = *src;
		if (is_numeric_mode)
		{
			MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);

			if (src->origin_num != NULL)
				dst->origin_num = DatumGetNumericCopy(NumericGetDatum(src->origin_num));
			if (src->sum_off_num != NULL)
				dst->sum_off_num = DatumGetNumericCopy(NumericGetDatum(src->sum_off_num));
			MemoryContextSwitchTo(oldcxt);
		}
		else
		{
			anova_exp_copy(&dst->sum_hi, &src->sum_hi, aggcontext);
			anova_exp_copy(&dst->sum_lo, &src->sum_lo, aggcontext);
		}
		return;
	}

	/* Compute shift from src's origin into dst's origin frame */
	if (is_numeric_mode)
	{
		d_orig_num = numeric_sub_safe(src->origin_num, dst->origin_num, NULL);
		d_nonzero = anova_numeric_to_scaled(d_orig_num, &d_val, &d_exp);

		if (src->sum_off_num != NULL || d_nonzero)
		{
			MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);
			Numeric		acc = NULL;

			if (dst->sum_off_num != NULL)
				acc = DatumGetNumericCopy(NumericGetDatum(dst->sum_off_num));

			if (src->sum_off_num != NULL)
			{
				if (acc == NULL)
					acc = DatumGetNumericCopy(NumericGetDatum(src->sum_off_num));
				else
				{
					Numeric		tmp = numeric_add_safe(acc, src->sum_off_num, NULL);

					pfree(acc);
					acc = tmp;
				}
			}

			if (d_nonzero)
			{
				Numeric		n_src_num = int64_to_numeric(src->n);
				Numeric		shift_sum = numeric_mul_safe(d_orig_num, n_src_num, NULL);

				pfree(n_src_num);
				if (acc == NULL)
					acc = shift_sum;
				else
				{
					Numeric		tmp = numeric_add_safe(acc, shift_sum, NULL);

					pfree(acc);
					pfree(shift_sum);
					acc = tmp;
				}
			}

			if (dst->sum_off_num != NULL)
				pfree(dst->sum_off_num);
			dst->sum_off_num = acc;
			MemoryContextSwitchTo(oldcxt);
		}

		pfree(d_orig_num);
	}
	else
	{
		anova_exp_merge(&dst->sum_hi, &src->sum_hi, aggcontext);
		anova_exp_merge(&dst->sum_lo, &src->sum_lo, aggcontext);
		d_nonzero = anova_float8_diff_to_scaled(src->origin, dst->origin,
												&d_val, &d_exp);
	}

	if (!dst->has_nonzero && !src->has_nonzero && !d_nonzero)
	{
		dst->n += src->n;
		return;
	}

	if (dst->has_nonzero)
	{
		common_exp = dst->scale_exp;
		have_exp = true;
	}
	if (src->has_nonzero && (!have_exp || src->scale_exp > common_exp))
	{
		common_exp = src->scale_exp;
		have_exp = true;
	}
	if (d_nonzero && (!have_exp || d_exp > common_exp))
	{
		common_exp = d_exp;
		have_exp = true;
	}

	mean1 = dst->has_nonzero ?
		anova_ldexp_down(dst->mean_off,
						 (int64) common_exp - (int64) dst->scale_exp) : 0.0;
	m2_1 = dst->has_nonzero ?
		anova_ldexp_down(dst->m2,
						 2 * ((int64) common_exp - (int64) dst->scale_exp)) : 0.0;
	mean2_local = src->has_nonzero ?
		anova_ldexp_down(src->mean_off,
						 (int64) common_exp - (int64) src->scale_exp) : 0.0;
	m2_2 = src->has_nonzero ?
		anova_ldexp_down(src->m2,
						 2 * ((int64) common_exp - (int64) src->scale_exp)) : 0.0;
	d_s = d_nonzero ?
		anova_ldexp_down(d_val, (int64) common_exp - (int64) d_exp) : 0.0;

	n_tot = dst->n + src->n;
	delta = d_s + (mean2_local - mean1);

	dst->mean_off = mean1 + delta * ((double) src->n / (double) n_tot);
	dst->m2 = m2_1 + m2_2 +
		delta * delta * (((double) dst->n * (double) src->n) / (double) n_tot);
	dst->n = n_tot;
	dst->scale_exp = common_exp;
	dst->has_nonzero = true;
}

/* -------------------------------------------------------------------------
 * Grouping type cache, expr1-only collation resolution, and hash table
 * -------------------------------------------------------------------------
 */

/*
 * Resolve the grouping collation strictly from expr1 (argument 0 of the SQL
 * aggregate).  Because expr2 (numeric/float8/int8) and the 3rd selector type
 * (sys.ora_stats_anova_selector) are both non-collatable, the per-call
 * inputcollid passed via PG_GET_COLLATION() in both AggState and
 * WindowAggState reflects this specific call's expr1 alone, independent of
 * selector collations and sibling window functions in the same WindowAgg.
 */
static Oid
anova_resolve_grp_collation(FunctionCallInfo fcinfo)
{
	Aggref	   *aggref = AggGetAggref(fcinfo);

	if (aggref != NULL && aggref->args != NIL)
	{
		TargetEntry *tle = linitial_node(TargetEntry, aggref->args);

		return exprCollation((Node *) tle->expr);
	}

	return PG_GET_COLLATION();
}

static void
anova_init_typecache(AnovaState * state, Oid grp_type, Oid collation,
					 MemoryContext cxt)
{
	TypeCacheEntry *typentry;

	if (state->eq_initialized)
		return;

	if (grp_type == UNKNOWNOID)
		grp_type = TEXTOID;

	/*
	 * Request the default equality operator (from btree or hash opclass) and
	 * its compatible hash function.  This supports hash-only types such as
	 * xid without requiring a B-tree comparator, while falling back to linear
	 * equality scanning for types without hashing (e.g. bit).
	 */
	typentry = lookup_type_cache(grp_type,
								 TYPECACHE_EQ_OPR_FINFO |
								 TYPECACHE_HASH_PROC_FINFO);
	if (!OidIsValid(typentry->eq_opr_finfo.fn_oid))
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_FUNCTION),
				 errmsg("could not identify an equality operator for type %s",
						format_type_be(grp_type))));

	state->grp_type = grp_type;
	state->grp_collation = type_is_collatable(grp_type) ? collation : InvalidOid;
	state->grp_typlen = typentry->typlen;
	state->grp_typbyval = typentry->typbyval;
	fmgr_info_cxt(typentry->eq_opr_finfo.fn_oid, &state->eq_finfo, cxt);

	if (OidIsValid(typentry->hash_proc_finfo.fn_oid))
	{
		fmgr_info_cxt(typentry->hash_proc_finfo.fn_oid,
					  &state->hash_finfo, cxt);
		state->has_hash = true;
	}
	else
	{
		state->has_hash = false;
	}

	state->eq_initialized = true;
}

static inline bool
anova_key_eq(AnovaState * state, Datum a, Datum b)
{
	return DatumGetBool(FunctionCall2Coll(&state->eq_finfo,
										  state->grp_collation,
										  a, b));
}

static inline uint32
anova_key_hash(AnovaState * state, Datum key)
{
	return DatumGetUInt32(FunctionCall1Coll(&state->hash_finfo,
											state->grp_collation,
											key));
}

static void
anova_rehash(AnovaState * state, int32 new_nbuckets, MemoryContext aggcontext)
{
	int32	   *new_buckets;
	uint32		mask = (uint32) (new_nbuckets - 1);
	int32		i;

	new_buckets = (int32 *) MemoryContextAlloc(aggcontext,
											   sizeof(int32) * new_nbuckets);
	for (i = 0; i < new_nbuckets; i++)
		new_buckets[i] = -1;

	for (i = 0; i < state->ngroups; i++)
	{
		uint32		slot = state->groups[i].hash & mask;

		while (new_buckets[slot] >= 0)
			slot = (slot + 1) & mask;
		new_buckets[slot] = i;
	}

	if (state->buckets != NULL)
		pfree(state->buckets);
	state->buckets = new_buckets;
	state->nbuckets = new_nbuckets;
}

static AnovaGroup *
anova_find_or_insert_group(AnovaState * state, Datum key,
						   MemoryContext aggcontext)
{
	uint32		h = 0;
	int32		idx;

	if (state->has_hash)
	{
		h = anova_key_hash(state, key);

		if (state->buckets != NULL)
		{
			uint32		mask = (uint32) (state->nbuckets - 1);
			uint32		slot = h & mask;

			while (state->buckets[slot] >= 0)
			{
				idx = state->buckets[slot];
				if (state->groups[idx].hash == h &&
					anova_key_eq(state, state->groups[idx].key, key))
					return &state->groups[idx];
				slot = (slot + 1) & mask;
			}
		}
	}
	else
	{
		for (idx = 0; idx < state->ngroups; idx++)
		{
			if (anova_key_eq(state, state->groups[idx].key, key))
				return &state->groups[idx];
		}
	}

	/* Insert new group in aggcontext */
	if (state->ngroups >= state->cap)
	{
		int32		new_cap;

		if (state->cap > PG_INT32_MAX / 2)
			ereport(ERROR,
					(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
					 errmsg("too many distinct groups in STATS_ONE_WAY_ANOVA")));
		new_cap = (state->cap == 0) ? 16 : (state->cap * 2);

		if (state->groups == NULL)
			state->groups = (AnovaGroup *)
				MemoryContextAlloc(aggcontext, sizeof(AnovaGroup) * new_cap);
		else
			state->groups = (AnovaGroup *)
				repalloc(state->groups, sizeof(AnovaGroup) * new_cap);
		state->cap = new_cap;
	}

	idx = state->ngroups;
	{
		MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);

		state->groups[idx].key = datumCopy(key,
										   state->grp_typbyval,
										   state->grp_typlen);
		MemoryContextSwitchTo(oldcxt);
	}
	state->groups[idx].hash = h;
	memset(&state->groups[idx].m, 0, sizeof(AnovaGroupMoments));
	state->ngroups++;

	if (state->has_hash)
	{
		if (state->buckets == NULL || state->ngroups * 2 >= state->nbuckets)
		{
			int32		new_nbuckets;

			if (state->nbuckets > PG_INT32_MAX / 2)
				ereport(ERROR,
						(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
						 errmsg("too many distinct groups in STATS_ONE_WAY_ANOVA")));
			new_nbuckets = (state->nbuckets == 0) ? 32 : (state->nbuckets * 2);

			anova_rehash(state, new_nbuckets, aggcontext);
		}
		else
		{
			uint32		mask = (uint32) (state->nbuckets - 1);
			uint32		slot = h & mask;

			while (state->buckets[slot] >= 0)
				slot = (slot + 1) & mask;
			state->buckets[slot] = idx;
		}
	}

	return &state->groups[idx];
}

static AnovaState *
get_or_init_anova_state(FunctionCallInfo fcinfo, bool is_numeric_mode,
						MemoryContext *aggcxt_out)
{
	MemoryContext aggcontext;
	AnovaState *state;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "aggregate function called in non-aggregate context");

	*aggcxt_out = aggcontext;

	if (PG_ARGISNULL(0))
	{
		Oid			grp_type = get_fn_expr_argtype(fcinfo->flinfo, 1);
		Oid			grp_coll;

		if (!OidIsValid(grp_type))
			elog(ERROR, "could not determine grouping argument type");

		grp_coll = anova_resolve_grp_collation(fcinfo);
		state = (AnovaState *) MemoryContextAllocZero(aggcontext,
													  sizeof(AnovaState));
		state->is_numeric_mode = is_numeric_mode;
		anova_init_typecache(state, grp_type, grp_coll, aggcontext);
		return state;
	}

	return (AnovaState *) PG_GETARG_POINTER(0);
}

/* -------------------------------------------------------------------------
 * Serialization helpers for arbitrary Datums and Numeric values
 * -------------------------------------------------------------------------
 */

static void
anova_send_datum(StringInfo buf, Datum val, bool typbyval, int16 typlen,
				 const char *what)
{
	Size		dsize;
	char	   *dbuf;
	char	   *p;

	dsize = datumEstimateSpace(val, false, typbyval, typlen);
	if (dsize > MaxAllocSize || dsize > (Size) PG_INT32_MAX)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("serialized %s too large in STATS_ONE_WAY_ANOVA", what)));

	dbuf = (char *) palloc(dsize);
	p = dbuf;
	datumSerialize(val, false, typbyval, typlen, &p);
	Assert((Size) (p - dbuf) == dsize);

	pq_sendint32(buf, (uint32) dsize);
	pq_sendbytes(buf, dbuf, (int) dsize);
	pfree(dbuf);
}

static Datum
anova_recv_datum(StringInfo buf, bool typbyval, const char *what)
{
	int32		dlen;
	const char *dbytes;
	int			header;
	char	   *p;
	bool		isnull = false;
	Datum		res;

	dlen = (int32) pq_getmsgint(buf, 4);
	if (dlen < (int32) sizeof(int))
		elog(ERROR, "invalid serialized %s length in STATS_ONE_WAY_ANOVA", what);
	dbytes = pq_getmsgbytes(buf, dlen);

	memcpy(&header, dbytes, sizeof(int));
	if (header == -1)
	{
		if (!typbyval || dlen != (int32) (sizeof(int) + sizeof(Datum)))
			elog(ERROR, "invalid serialized %s payload in STATS_ONE_WAY_ANOVA", what);
	}
	else if (header > 0)
	{
		if (typbyval || header != dlen - (int32) sizeof(int))
			elog(ERROR, "invalid serialized %s payload in STATS_ONE_WAY_ANOVA", what);
	}
	else
	{
		elog(ERROR, "invalid serialized %s header in STATS_ONE_WAY_ANOVA", what);
	}

	p = unconstify(char *, dbytes);
	res = datumRestore(&p, &isnull);
	if (isnull)
		elog(ERROR, "unexpected NULL serialized %s in STATS_ONE_WAY_ANOVA", what);
	Assert((int32) (p - dbytes) == dlen);
	return res;
}

static void
anova_send_expansion(StringInfo buf, const AnovaExpansion * acc)
{
	int32		j;

	pq_sendint32(buf, (uint32) acc->len);
	for (j = 0; j < acc->len; j++)
		pq_sendfloat8(buf, acc->comps[j]);
}

static void
anova_recv_expansion(StringInfo buf, AnovaExpansion * acc, const char *what)
{
	int32		len = (int32) pq_getmsgint(buf, 4);
	int32		j;

	if (len < 0 || len > ANOVA_EXP_MAX)
		elog(ERROR, "invalid serialized %s length in STATS_ONE_WAY_ANOVA", what);

	acc->len = len;
	acc->cap = len;
	if (len == 0)
	{
		acc->comps = NULL;
		return;
	}

	acc->comps = (double *) palloc(sizeof(double) * len);
	for (j = 0; j < len; j++)
	{
		double		v = pq_getmsgfloat8(buf);

		if (!isfinite(v))
			elog(ERROR, "nonfinite serialized %s component in STATS_ONE_WAY_ANOVA", what);
		acc->comps[j] = v;
	}
}

/* -------------------------------------------------------------------------
 * Aggregate transition, combine, serialize, deserialize, and final functions
 * -------------------------------------------------------------------------
 */

static AnovaReturnKind
anova_get_arg3_kind(FunctionCallInfo fcinfo)
{
	text	   *ret_arg;
	AnovaReturnKind kind;

	if (PG_ARGISNULL(0))
		anova_check_selector_is_constant(fcinfo);

	if (PG_ARGISNULL(3))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("return_value argument in STATS_ONE_WAY_ANOVA cannot be NULL")));

	ret_arg = PG_GETARG_TEXT_PP(3);
	kind = parse_anova_return_kind(ret_arg);
	PG_FREE_IF_COPY(ret_arg, 3);
	return kind;
}

static Datum
anova_float8_transfn_common(FunctionCallInfo fcinfo, AnovaReturnKind kind)
{
	MemoryContext aggcontext;
	AnovaState *state = get_or_init_anova_state(fcinfo, false, &aggcontext);

	check_anova_return_kind(state, kind);

	/*
	 * Check every non-NULL observation for finiteness before discarding rows
	 * with NULL grouping keys so (NULL, NaN/Inf) still propagates NULL.
	 */
	if (!PG_ARGISNULL(2))
	{
		double		val = PG_GETARG_FLOAT8(2);

		if (!isfinite(val))
		{
			state->has_nonfinite = true;
		}
		else if (!PG_ARGISNULL(1) && !state->has_nonfinite)
		{
			AnovaGroup *grp = anova_find_or_insert_group(state,
														 PG_GETARG_DATUM(1),
														 aggcontext);

			if (state->ret_kind == ANOVA_RET_DFB ||
				state->ret_kind == ANOVA_RET_DFW)
				grp->m.n++;
			else
				anova_moments_add_float8(&grp->m, val, aggcontext);
		}
	}

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_anova_transfn2(PG_FUNCTION_ARGS)
{
	return anova_float8_transfn_common(fcinfo, ANOVA_RET_SIG);
}

Datum
ora_stats_anova_transfn3(PG_FUNCTION_ARGS)
{
	AnovaReturnKind kind = anova_get_arg3_kind(fcinfo);

	return anova_float8_transfn_common(fcinfo, kind);
}

static Datum
anova_num_transfn_common(FunctionCallInfo fcinfo, AnovaReturnKind kind)
{
	MemoryContext aggcontext;
	AnovaState *state = get_or_init_anova_state(fcinfo, true, &aggcontext);

	check_anova_return_kind(state, kind);

	/*
	 * Check every non-NULL observation for finiteness before testing the
	 * grouping key.  For DF_BETWEEN and DF_WITHIN, track group membership and
	 * counts only so extreme finite Numeric inputs whose difference exceeds
	 * Numeric range cannot fail degree-of-freedom selectors.
	 */
	if (!PG_ARGISNULL(2))
	{
		Numeric		val = PG_GETARG_NUMERIC(2);

		if (numeric_is_nan(val) || numeric_is_inf(val))
		{
			state->has_nonfinite = true;
		}
		else if (!PG_ARGISNULL(1) && !state->has_nonfinite)
		{
			AnovaGroup *grp = anova_find_or_insert_group(state,
														 PG_GETARG_DATUM(1),
														 aggcontext);

			if (state->ret_kind == ANOVA_RET_DFB ||
				state->ret_kind == ANOVA_RET_DFW)
				grp->m.n++;
			else
				anova_moments_add_numeric(&grp->m, val, aggcontext);
		}
		PG_FREE_IF_COPY(val, 2);
	}

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_anova_num_transfn2(PG_FUNCTION_ARGS)
{
	return anova_num_transfn_common(fcinfo, ANOVA_RET_SIG);
}

Datum
ora_stats_anova_num_transfn3(PG_FUNCTION_ARGS)
{
	AnovaReturnKind kind = anova_get_arg3_kind(fcinfo);

	return anova_num_transfn_common(fcinfo, kind);
}

static Datum
anova_int8_transfn_common(FunctionCallInfo fcinfo, AnovaReturnKind kind)
{
	MemoryContext aggcontext;
	AnovaState *state = get_or_init_anova_state(fcinfo, true, &aggcontext);

	check_anova_return_kind(state, kind);

	if (!PG_ARGISNULL(1) && !PG_ARGISNULL(2) && !state->has_nonfinite)
	{
		AnovaGroup *grp = anova_find_or_insert_group(state,
													 PG_GETARG_DATUM(1),
													 aggcontext);

		if (state->ret_kind == ANOVA_RET_DFB ||
			state->ret_kind == ANOVA_RET_DFW)
		{
			grp->m.n++;
		}
		else
		{
			Numeric		val = int64_to_numeric(PG_GETARG_INT64(2));

			anova_moments_add_numeric(&grp->m, val, aggcontext);
			pfree(val);
		}
	}

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_anova_int8_transfn2(PG_FUNCTION_ARGS)
{
	return anova_int8_transfn_common(fcinfo, ANOVA_RET_SIG);
}

Datum
ora_stats_anova_int8_transfn3(PG_FUNCTION_ARGS)
{
	AnovaReturnKind kind = anova_get_arg3_kind(fcinfo);

	return anova_int8_transfn_common(fcinfo, kind);
}

Datum
ora_stats_anova_combine(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext;
	AnovaState *state1;
	AnovaState *state2;
	int32		i;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "aggregate function called in non-aggregate context");

	state1 = PG_ARGISNULL(0) ? NULL : (AnovaState *) PG_GETARG_POINTER(0);
	state2 = PG_ARGISNULL(1) ? NULL : (AnovaState *) PG_GETARG_POINTER(1);

	if (state2 == NULL)
	{
		if (state1 == NULL)
			PG_RETURN_NULL();
		PG_RETURN_POINTER(state1);
	}

	if (state1 == NULL)
	{
		state1 = (AnovaState *) MemoryContextAllocZero(aggcontext,
													   sizeof(AnovaState));
		state1->is_numeric_mode = state2->is_numeric_mode;
		anova_init_typecache(state1, state2->grp_type, state2->grp_collation,
							 aggcontext);
	}
	else if (state1->is_numeric_mode != state2->is_numeric_mode)
	{
		elog(ERROR, "incompatible partial aggregate states in STATS_ONE_WAY_ANOVA");
	}

	if (state2->ret_kind != ANOVA_RET_UNSET)
		check_anova_return_kind(state1, (AnovaReturnKind) state2->ret_kind);

	if (state2->has_nonfinite)
		state1->has_nonfinite = true;

	if (!state1->has_nonfinite)
	{
		bool		df_only = (state1->ret_kind == ANOVA_RET_DFB ||
							   state1->ret_kind == ANOVA_RET_DFW);

		for (i = 0; i < state2->ngroups; i++)
		{
			AnovaGroup *dst;

			CHECK_FOR_INTERRUPTS();
			dst = anova_find_or_insert_group(state1, state2->groups[i].key,
											 aggcontext);
			if (df_only)
				dst->m.n += state2->groups[i].m.n;
			else
				anova_moments_combine(&dst->m, &state2->groups[i].m,
									  state1->is_numeric_mode, aggcontext);
		}
	}

	PG_RETURN_POINTER(state1);
}

Datum
ora_stats_anova_serialize(PG_FUNCTION_ARGS)
{
	AnovaState *state = (AnovaState *) PG_GETARG_POINTER(0);
	StringInfoData buf;
	int32		i;

	if (!AggCheckCallContext(fcinfo, NULL))
		elog(ERROR, "aggregate function called in non-aggregate context");

	pq_begintypsend(&buf);
	pq_sendint32(&buf, (uint32) state->grp_type);
	pq_sendint32(&buf, (uint32) state->grp_collation);
	pq_sendint16(&buf, (uint16) state->grp_typlen);
	pq_sendbyte(&buf, (uint8) (state->grp_typbyval ? 1 : 0));
	pq_sendbyte(&buf, (uint8) (state->is_numeric_mode ? 1 : 0));
	pq_sendbyte(&buf, (uint8) state->ret_kind);
	pq_sendbyte(&buf, (uint8) (state->has_nonfinite ? 1 : 0));
	pq_sendint32(&buf, (uint32) state->ngroups);

	for (i = 0; i < state->ngroups; i++)
	{
		AnovaGroup *g = &state->groups[i];

		CHECK_FOR_INTERRUPTS();

		anova_send_datum(&buf, g->key,
						 state->grp_typbyval, state->grp_typlen, "key");

		pq_sendint64(&buf, g->m.n);
		if (state->is_numeric_mode)
		{
			bool		has_origin = (g->m.origin_num != NULL);
			bool		has_sum_off = (g->m.sum_off_num != NULL);

			pq_sendbyte(&buf, (uint8) (has_origin ? 1 : 0));
			if (has_origin)
				anova_send_datum(&buf, NumericGetDatum(g->m.origin_num),
								 false, -1, "origin");

			pq_sendbyte(&buf, (uint8) (has_sum_off ? 1 : 0));
			if (has_sum_off)
				anova_send_datum(&buf, NumericGetDatum(g->m.sum_off_num),
								 false, -1, "offset sum");
		}
		else
		{
			pq_sendfloat8(&buf, g->m.origin);
			anova_send_expansion(&buf, &g->m.sum_hi);
			anova_send_expansion(&buf, &g->m.sum_lo);
		}
		pq_sendint32(&buf, (uint32) g->m.scale_exp);
		pq_sendbyte(&buf, (uint8) (g->m.has_nonzero ? 1 : 0));
		pq_sendfloat8(&buf, g->m.mean_off);
		pq_sendfloat8(&buf, g->m.m2);
	}

	PG_RETURN_BYTEA_P(pq_endtypsend(&buf));
}

Datum
ora_stats_anova_deserialize(PG_FUNCTION_ARGS)
{
	bytea	   *sstate = PG_GETARG_BYTEA_PP(0);
	StringInfoData buf;
	AnovaState *state;
	Oid			grp_type;
	Oid			grp_collation;
	int16		grp_typlen;
	bool		grp_typbyval;
	bool		is_numeric_mode;
	uint8		ret_kind;
	bool		has_nonfinite;
	int32		ngroups;
	int32		i;

	if (!AggCheckCallContext(fcinfo, NULL))
		elog(ERROR, "aggregate function called in non-aggregate context");

	initReadOnlyStringInfo(&buf, VARDATA_ANY(sstate), VARSIZE_ANY_EXHDR(sstate));

	grp_type = (Oid) pq_getmsgint(&buf, 4);
	grp_collation = (Oid) pq_getmsgint(&buf, 4);
	grp_typlen = (int16) pq_getmsgint(&buf, 2);
	grp_typbyval = (pq_getmsgbyte(&buf) != 0);
	is_numeric_mode = (pq_getmsgbyte(&buf) != 0);
	ret_kind = (uint8) pq_getmsgbyte(&buf);
	has_nonfinite = (pq_getmsgbyte(&buf) != 0);
	ngroups = (int32) pq_getmsgint(&buf, 4);

	if (ngroups < 0 || (Size) ngroups > MaxAllocSize / sizeof(AnovaGroup))
		elog(ERROR, "invalid serialized group count in STATS_ONE_WAY_ANOVA");

	state = palloc0_object(AnovaState);
	state->grp_type = grp_type;
	state->grp_collation = grp_collation;
	state->grp_typlen = grp_typlen;
	state->grp_typbyval = grp_typbyval;
	state->is_numeric_mode = is_numeric_mode;
	state->ret_kind = (int8) ret_kind;
	state->has_nonfinite = has_nonfinite;
	state->ngroups = ngroups;
	state->cap = ngroups;

	if (ngroups > 0)
		state->groups = (AnovaGroup *) palloc0(sizeof(AnovaGroup) * ngroups);

	for (i = 0; i < ngroups; i++)
	{
		CHECK_FOR_INTERRUPTS();

		state->groups[i].key = anova_recv_datum(&buf, grp_typbyval, "key");
		state->groups[i].hash = 0;
		state->groups[i].m.n = pq_getmsgint64(&buf);
		if (is_numeric_mode)
		{
			bool		has_origin = (pq_getmsgbyte(&buf) != 0);
			bool		has_sum_off;

			if (has_origin)
				state->groups[i].m.origin_num =
					DatumGetNumeric(anova_recv_datum(&buf, false, "origin"));

			has_sum_off = (pq_getmsgbyte(&buf) != 0);
			if (has_sum_off)
				state->groups[i].m.sum_off_num =
					DatumGetNumeric(anova_recv_datum(&buf, false, "offset sum"));
		}
		else
		{
			state->groups[i].m.origin = pq_getmsgfloat8(&buf);
			anova_recv_expansion(&buf, &state->groups[i].m.sum_hi, "high sum");
			anova_recv_expansion(&buf, &state->groups[i].m.sum_lo, "low sum");
		}
		state->groups[i].m.scale_exp = (int32) pq_getmsgint(&buf, 4);
		state->groups[i].m.has_nonzero = (pq_getmsgbyte(&buf) != 0);
		state->groups[i].m.mean_off = pq_getmsgfloat8(&buf);
		state->groups[i].m.m2 = pq_getmsgfloat8(&buf);
	}

	pq_getmsgend(&buf);
	PG_FREE_IF_COPY(sstate, 0);

	PG_RETURN_POINTER(state);
}

static Datum
anova_finalfn_common(FunctionCallInfo fcinfo, bool validate_empty)
{
	AnovaState *state;
	int64		total_n = 0;
	int64		k;
	int64		df_b;
	int64		df_w;
	int32		ssb_exp = 0;
	bool		has_ssb = false;
	int32		ssw_exp = 0;
	bool		has_ssw = false;
	double		ssb_s = 0.0;
	double		ssw_s = 0.0;
	double		res;
	int32		i;

	if (!AggCheckCallContext(fcinfo, NULL))
		elog(ERROR, "aggregate function called in non-aggregate context");

	if (PG_ARGISNULL(0))
	{
		if (validate_empty)
			anova_validate_empty_selector(fcinfo);
		PG_RETURN_NULL();
	}

	state = (AnovaState *) PG_GETARG_POINTER(0);
	if (state->has_nonfinite || state->ngroups == 0)
		PG_RETURN_NULL();

	k = (int64) state->ngroups;
	for (i = 0; i < state->ngroups; i++)
	{
		const		AnovaGroupMoments *m = &state->groups[i].m;

		total_n += m->n;
		if (m->m2 > 0.0)
		{
			if (!has_ssw || m->scale_exp > ssw_exp)
			{
				ssw_exp = m->scale_exp;
				has_ssw = true;
			}
		}
	}

	if (total_n == 0)
		PG_RETURN_NULL();

	df_b = k - 1;
	df_w = total_n - k;

	/* Fast paths for exact integer degrees of freedom */
	if (state->ret_kind == ANOVA_RET_DFB)
		PG_RETURN_NUMERIC(int64_to_numeric(df_b));
	if (state->ret_kind == ANOVA_RET_DFW)
		PG_RETURN_NUMERIC(int64_to_numeric(df_w));

	/*
	 * Accumulate scaled within-group sum of squares relative to ssw_exp so
	 * huge inter-group magnitude differences (e.g. {1e200, 1e200} vs {1, 3})
	 * cannot underflow positive within-group variance.
	 */
	if (has_ssw)
	{
		for (i = 0; i < state->ngroups; i++)
		{
			const		AnovaGroupMoments *m = &state->groups[i].m;

			if (m->m2 > 0.0)
			{
				int64		de = (int64) ssw_exp - (int64) m->scale_exp;

				ssw_s += anova_ldexp_down(m->m2, 2 * de);
			}
		}
	}

	/*
	 * Return within-group selectors directly before computing between-group
	 * residuals so extreme inter-group separation (e.g. 9e131071 vs
	 * -9e131071) never interferes with SUM_SQUARES_WITHIN or
	 * MEAN_SQUARES_WITHIN.
	 */
	if (state->ret_kind == ANOVA_RET_SSW)
	{
		res = has_ssw ? anova_ldexp_signed(ssw_s, 2 * (int64) ssw_exp) : 0.0;
		return anova_float8_to_number(res);
	}
	if (state->ret_kind == ANOVA_RET_MSW)
	{
		if (df_w <= 0)
			PG_RETURN_NULL();
		res = has_ssw ?
			anova_ldexp_signed(ssw_s / (double) df_w, 2 * (int64) ssw_exp) : 0.0;
		return anova_float8_to_number(res);
	}

	/*
	 * Compute between-group sum of squares by forming exact centered mean
	 * differences (mu_i - mu_0) in scaled form BEFORE computing the weighted
	 * grand mean, and choosing ssb_exp strictly from nonzero centered mean
	 * residuals.  This preserves exact equality across arbitrary observation
	 * orderings, large cancelling float8 terms, subnormal midpoints, half-ULP
	 * midpoints, and zero-mean huge-spread groups.
	 */
	if (state->ngroups > 1)
	{
		double	   *r_mant = (double *) palloc0(sizeof(double) * state->ngroups);
		int32	   *r_exp = (int32 *) palloc0(sizeof(int32) * state->ngroups);
		bool	   *r_nz = (bool *) palloc0(sizeof(bool) * state->ngroups);

		for (i = 1; i < state->ngroups; i++)
		{
			if (state->is_numeric_mode)
				r_nz[i] = anova_numeric_mean_diff_to_scaled(&state->groups[i].m,
															&state->groups[0].m,
															&r_mant[i],
															&r_exp[i]);
			else
				r_nz[i] = anova_float8_mean_diff_to_scaled(&state->groups[i].m,
														   &state->groups[0].m,
														   &r_mant[i],
														   &r_exp[i]);

			if (r_nz[i] && (!has_ssb || r_exp[i] > ssb_exp))
			{
				ssb_exp = r_exp[i];
				has_ssb = true;
			}
		}

		if (has_ssb)
		{
			double		centered_weighted_sum = 0.0;
			double		d_bar;

			for (i = 1; i < state->ngroups; i++)
			{
				if (r_nz[i])
				{
					double		ri = anova_ldexp_down(r_mant[i],
													  (int64) ssb_exp - (int64) r_exp[i]);

					centered_weighted_sum += (double) state->groups[i].m.n * ri;
				}
			}

			d_bar = centered_weighted_sum / (double) total_n;

			for (i = 0; i < state->ngroups; i++)
			{
				double		ri = r_nz[i] ?
					anova_ldexp_down(r_mant[i],
									 (int64) ssb_exp - (int64) r_exp[i]) : 0.0;
				double		diff = ri - d_bar;

				ssb_s += (double) state->groups[i].m.n * diff * diff;
			}
		}

		pfree(r_mant);
		pfree(r_exp);
		pfree(r_nz);
	}

	switch ((AnovaReturnKind) state->ret_kind)
	{
		case ANOVA_RET_SSB:
			res = has_ssb ? anova_ldexp_signed(ssb_s, 2 * (int64) ssb_exp) : 0.0;
			return anova_float8_to_number(res);

		case ANOVA_RET_MSB:
			if (df_b <= 0)
				PG_RETURN_NULL();
			res = has_ssb ?
				anova_ldexp_signed(ssb_s / (double) df_b, 2 * (int64) ssb_exp) : 0.0;
			return anova_float8_to_number(res);

		case ANOVA_RET_F_RATIO:
			if (df_b <= 0 || df_w <= 0 || !has_ssw || ssw_s <= 0.0)
				PG_RETURN_NULL();
			if (!has_ssb || ssb_s <= 0.0)
				PG_RETURN_NUMERIC(int64_to_numeric(0));
			{
				int			eb;
				int			ew;
				double		mb = frexp(ssb_s / (double) df_b, &eb);
				double		mw = frexp(ssw_s / (double) df_w, &ew);
				int64		f_exp = ((int64) eb - (int64) ew) +
					2 * ((int64) ssb_exp - (int64) ssw_exp);

				res = anova_ldexp_signed(mb / mw, f_exp);
			}
			return anova_float8_to_number(res);

		case ANOVA_RET_SIG:
		case ANOVA_RET_UNSET:
			if (df_b <= 0 || df_w <= 0 || !has_ssw || ssw_s <= 0.0)
				PG_RETURN_NULL();
			if (!has_ssb || ssb_s <= 0.0)
				PG_RETURN_NUMERIC(int64_to_numeric(1));
			{
				int			eb;
				int			ew;
				double		mb = frexp(ssb_s, &eb);
				double		mw = frexp(ssw_s, &ew);
				int64		total_eb = (int64) eb + 2 * (int64) ssb_exp;
				int64		total_ew = (int64) ew + 2 * (int64) ssw_exp;

				res = anova_betainc_scaled(0.5 * (double) df_w,
										   0.5 * (double) df_b,
										   mb, total_eb,
										   mw, total_ew);
			}
			return anova_float8_to_number(res);

		default:
			PG_RETURN_NULL();
	}
}

Datum
ora_stats_anova_finalfn2(PG_FUNCTION_ARGS)
{
	return anova_finalfn_common(fcinfo, false);
}

Datum
ora_stats_anova_finalfn(PG_FUNCTION_ARGS)
{
	return anova_finalfn_common(fcinfo, true);
}
