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
 * numeric, and int8 inputs keep exact Numeric group origins and two-limb
 * radix-10^65536 exact group sums so 53+ bit differences, extreme-range
 * cancellation, and wide sums/differences beyond 10^131072 never overflow or
 * lose precision before scaling, while BINARY_DOUBLE/float8 inputs maintain
 * exact two-band scaled Shewchuk expansions for group sums so catastrophic
 * cancellation and subnormal mean midpoints are preserved in both serial and
 * parallel execution.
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
 * Split radix 10^65536 (= 10000^16384, an exact single base-10000 digit) used
 * for exact two-limb Numeric sums and differences.  Any finite Numeric has
 * |x| < 10^131072, so splitting at 10^65536 leaves >65,000 decimal digits of
 * headroom in both limbs for int64 counts and common-denominator numerators.
 */
#define ANOVA_WIDE_EXP10 65536

/*
 * Per-group origin-relative power-of-2 scaled Welford moments plus exact
 * group-sum accumulators.
 *
 * In float8 mode (is_numeric_mode == false):
 *   exact_sum   = sum_hi * 2^(+512) + sum_lo * 2^(-512)
 *   actual_M2   = m2 * 2^(2 * scale_exp)
 *
 * In numeric mode (is_numeric_mode == true):
 *   exact_sum   = sum_num_hi * 10^65536 + sum_num_lo
 *   actual_mean = exact_sum / n
 *   actual_M2   = m2 * 2^(2 * scale_exp)
 */
typedef struct AnovaGroupMoments
{
	int64		n;
	double		origin;
	Numeric		origin_num;
	Numeric		sum_num_hi;
	Numeric		sum_num_lo;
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
 * Convert a finite Numeric scaled by 10^extra_e10 to power-of-2 normalized
 * form:
 *   num * 10^extra_e10 ~= (*mant_out) * 2^(*exp2_out), |*mant_out| in [0.5, 1.0).
 * Returns false iff num is exact zero.
 */
static bool
anova_numeric_to_scaled_pow10(Numeric num, int64 extra_e10,
							  double *mant_out, int32 *exp2_out)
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
	if (extra_e10 == 0)
	{
		d = DatumGetFloat8(DirectFunctionCall1(numeric_float8_no_overflow,
											   NumericGetDatum(num)));
		if (d != 0.0 && isfinite(d) && fabs(d) >= DBL_MIN)
		{
			int			e;

			*mant_out = frexp(d, &e);
			*exp2_out = (int32) e;
			return true;
		}
	}

	/*
	 * Slow path: exact zero, subnormal, underflow (< DBL_MIN), overflow (>
	 * DBL_MAX), or non-zero extra_e10.  Format in scientific notation with 20
	 * fractional digits.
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
	e10 = (int64) strtoll(ep + 1, NULL, 10) + extra_e10;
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

static inline bool
anova_numeric_to_scaled(Numeric num, double *mant_out, int32 *exp2_out)
{
	return anova_numeric_to_scaled_pow10(num, 0, mant_out, exp2_out);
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

/* -------------------------------------------------------------------------
 * Range-safe exact two-limb Numeric arithmetic (radix 10^65536)
 * -------------------------------------------------------------------------
 */

static Numeric
anova_numeric_zero(void)
{
	static Numeric zero_num = NULL;

	if (zero_num == NULL)
	{
		Numeric		tmp = int64_to_numeric(0);
		MemoryContext oldcxt = MemoryContextSwitchTo(TopMemoryContext);

		zero_num = DatumGetNumericCopy(NumericGetDatum(tmp));
		MemoryContextSwitchTo(oldcxt);
		pfree(tmp);
	}
	return zero_num;
}

static Numeric
anova_widenum_base(void)
{
	static Numeric base_num = NULL;

	if (base_num == NULL)
	{
		Numeric		tmp = DatumGetNumeric(DirectFunctionCall3(numeric_in,
															  CStringGetDatum("1e65536"),
															  ObjectIdGetDatum(InvalidOid),
															  Int32GetDatum(-1)));
		MemoryContext oldcxt = MemoryContextSwitchTo(TopMemoryContext);

		base_num = DatumGetNumericCopy(NumericGetDatum(tmp));
		MemoryContextSwitchTo(oldcxt);
		pfree(tmp);
	}
	return base_num;
}

static inline bool
anova_numeric_is_zero(Numeric num)
{
	if (num == NULL)
		return true;
	return DatumGetInt32(DirectFunctionCall2(numeric_cmp,
											 NumericGetDatum(num),
											 NumericGetDatum(anova_numeric_zero()))) == 0;
}

static int64
anova_gcd_int64(int64 a, int64 b)
{
	Assert(a > 0 && b > 0);
	while (b != 0)
	{
		int64		r = a % b;

		a = b;
		b = r;
	}
	return a;
}

/*
 * Split any finite Numeric x into exact (*hi_out) * 10^65536 + (*lo_out)
 * with |*lo_out| < 10^65536, representing zero limbs as NULL.  Allocates
 * non-NULL outputs in CurrentMemoryContext.
 */
static void
anova_widenum_split(Numeric x, Numeric *hi_out, Numeric *lo_out)
{
	double		d;
	Numeric		q;
	Numeric		hi_part;
	Numeric		r;

	if (anova_numeric_is_zero(x))
	{
		*hi_out = NULL;
		*lo_out = NULL;
		return;
	}

	/* Fast path: values within binary64 range are strictly below 10^65536 */
	d = DatumGetFloat8(DirectFunctionCall1(numeric_float8_no_overflow,
										   NumericGetDatum(x)));
	if (isfinite(d))
	{
		*hi_out = NULL;
		*lo_out = DatumGetNumericCopy(NumericGetDatum(x));
		return;
	}

	q = DatumGetNumeric(DirectFunctionCall2(numeric_div_trunc,
											NumericGetDatum(x),
											NumericGetDatum(anova_widenum_base())));
	if (anova_numeric_is_zero(q))
	{
		pfree(q);
		*hi_out = NULL;
		*lo_out = DatumGetNumericCopy(NumericGetDatum(x));
		return;
	}

	/*
	 * numeric_trunc(x, -65536) equals q * 10^65536 exactly with the same sign
	 * as x and magnitude <= |x|, so x - hi_part never overflows and retains
	 * all lower integer and fractional digits up to dscale = 16383.
	 */
	hi_part = DatumGetNumeric(DirectFunctionCall2(numeric_trunc,
												  NumericGetDatum(x),
												  Int32GetDatum(-ANOVA_WIDE_EXP10)));
	r = numeric_sub_safe(x, hi_part, NULL);
	pfree(hi_part);

	*hi_out = q;
	if (anova_numeric_is_zero(r))
	{
		pfree(r);
		*lo_out = NULL;
	}
	else
	{
		*lo_out = r;
	}
}

/*
 * Add a bounded non-overflowing Numeric term into *acc_p (allocated in cxt),
 * collapsing exact zero sums to NULL.
 */
static void
anova_widenum_add_limb(Numeric *acc_p, Numeric term, MemoryContext cxt)
{
	MemoryContext oldcxt;
	Numeric		new_val;

	if (anova_numeric_is_zero(term))
		return;

	oldcxt = MemoryContextSwitchTo(cxt);
	if (*acc_p == NULL)
	{
		*acc_p = DatumGetNumericCopy(NumericGetDatum(term));
	}
	else
	{
		new_val = numeric_add_safe(*acc_p, term, NULL);
		pfree(*acc_p);
		if (anova_numeric_is_zero(new_val))
		{
			pfree(new_val);
			*acc_p = NULL;
		}
		else
		{
			*acc_p = new_val;
		}
	}
	MemoryContextSwitchTo(oldcxt);
}

/*
 * Ensure |*lo_p| < 10^65536 by carrying any quotient into *hi_p.
 */
static void
anova_widenum_normalize(Numeric *hi_p, Numeric *lo_p, MemoryContext cxt)
{
	double		d;
	Numeric		carry = NULL;
	Numeric		rem = NULL;
	MemoryContext oldcxt;

	if (*lo_p == NULL)
		return;

	d = DatumGetFloat8(DirectFunctionCall1(numeric_float8_no_overflow,
										   NumericGetDatum(*lo_p)));
	if (isfinite(d))
		return;

	anova_widenum_split(*lo_p, &carry, &rem);
	if (carry == NULL)
	{
		if (rem != NULL)
			pfree(rem);
		return;
	}

	oldcxt = MemoryContextSwitchTo(cxt);
	pfree(*lo_p);
	*lo_p = (rem != NULL) ? DatumGetNumericCopy(NumericGetDatum(rem)) : NULL;
	MemoryContextSwitchTo(oldcxt);

	anova_widenum_add_limb(hi_p, carry, cxt);

	pfree(carry);
	if (rem != NULL)
		pfree(rem);
}

/*
 * Add a finite Numeric observation x into exact two-limb accumulator
 * (*hi_p * 10^65536 + *lo_p) owned by cxt.  Normal-range sums remain on the
 * single-limb fast path with zero splitting overhead.
 */
static void
anova_widenum_add_numeric(Numeric *hi_p, Numeric *lo_p, Numeric x,
						  MemoryContext cxt)
{
	Numeric		x_hi = NULL;
	Numeric		x_lo = NULL;

	if (anova_numeric_is_zero(x))
		return;

	if (*hi_p == NULL)
	{
		if (*lo_p == NULL)
		{
			MemoryContext oldcxt = MemoryContextSwitchTo(cxt);

			*lo_p = DatumGetNumericCopy(NumericGetDatum(x));
			MemoryContextSwitchTo(oldcxt);
			return;
		}
		else
		{
			ErrorSaveContext escontext = {T_ErrorSaveContext};
			Numeric		tmp = numeric_add_safe(*lo_p, x, (Node *) &escontext);

			if (!escontext.error_occurred)
			{
				MemoryContext oldcxt = MemoryContextSwitchTo(cxt);

				pfree(*lo_p);
				if (anova_numeric_is_zero(tmp))
					*lo_p = NULL;
				else
					*lo_p = DatumGetNumericCopy(NumericGetDatum(tmp));
				MemoryContextSwitchTo(oldcxt);
				pfree(tmp);
				return;
			}
		}

		/*
		 * Single-limb sum overflowed 10^131072: promote *lo_p into normalized
		 * two-limb form (|*lo_p| < 10^65536) before adding the split x.
		 */
		anova_widenum_normalize(hi_p, lo_p, cxt);
	}

	anova_widenum_split(x, &x_hi, &x_lo);
	if (x_hi != NULL)
	{
		anova_widenum_add_limb(hi_p, x_hi, cxt);
		pfree(x_hi);
	}
	if (x_lo != NULL)
	{
		anova_widenum_add_limb(lo_p, x_lo, cxt);
		pfree(x_lo);
	}
}

/*
 * Copy (hi, lo) into newly allocated normalized limbs in CurrentMemoryContext
 * with |*lo_out| < 10^65536 and zero limbs represented as NULL.
 */
static void
anova_widenum_copy_normalized(Numeric hi, Numeric lo,
							  Numeric *hi_out, Numeric *lo_out)
{
	Numeric		carry = NULL;
	Numeric		l_norm = NULL;
	Numeric		h_norm = NULL;

	if (lo != NULL)
		anova_widenum_split(lo, &carry, &l_norm);

	if (hi != NULL && carry != NULL)
	{
		h_norm = numeric_add_safe(hi, carry, NULL);
		if (anova_numeric_is_zero(h_norm))
		{
			pfree(h_norm);
			h_norm = NULL;
		}
	}
	else if (hi != NULL && !anova_numeric_is_zero(hi))
	{
		h_norm = DatumGetNumericCopy(NumericGetDatum(hi));
	}
	else if (carry != NULL)
	{
		h_norm = DatumGetNumericCopy(NumericGetDatum(carry));
	}

	if (carry != NULL)
		pfree(carry);

	*hi_out = h_norm;
	*lo_out = l_norm;
}

/*
 * Merge two-limb accumulator (src_hi, src_lo) into (*dst_hi, *dst_lo) owned
 * by cxt without overflowing Numeric.
 */
static void
anova_widenum_add_widenum(Numeric *dst_hi, Numeric *dst_lo,
						  Numeric src_hi, Numeric src_lo,
						  MemoryContext cxt)
{
	Numeric		s_hi = NULL;
	Numeric		s_lo = NULL;

	if (src_hi == NULL && src_lo == NULL)
		return;

	if (*dst_hi == NULL && src_hi == NULL)
	{
		anova_widenum_add_numeric(dst_hi, dst_lo, src_lo, cxt);
		return;
	}

	anova_widenum_normalize(dst_hi, dst_lo, cxt);
	anova_widenum_copy_normalized(src_hi, src_lo, &s_hi, &s_lo);

	if (s_hi != NULL)
	{
		anova_widenum_add_limb(dst_hi, s_hi, cxt);
		pfree(s_hi);
	}
	if (s_lo != NULL)
	{
		anova_widenum_add_limb(dst_lo, s_lo, cxt);
		pfree(s_lo);
	}

	anova_widenum_normalize(dst_hi, dst_lo, cxt);
}

/*
 * Convert an exact two-limb value (hi * 10^65536 + lo) to normalized power-of-2
 * form (mant, exp2) while preserving exact cross-boundary cancellation when
 * the combined value fits in Numeric.  Returns false iff the value is zero.
 */
static bool
anova_widenum_to_scaled(Numeric hi, Numeric lo,
						double *mant_out, int32 *exp2_out)
{
	Numeric		carry = NULL;
	Numeric		l_norm = NULL;
	Numeric		h_norm = NULL;
	ErrorSaveContext escontext = {T_ErrorSaveContext};
	Numeric		scaled_h = NULL;
	Numeric		combined = NULL;
	bool		nz;

	if (hi == NULL)
	{
		if (lo == NULL)
		{
			*mant_out = 0.0;
			*exp2_out = 0;
			return false;
		}
		return anova_numeric_to_scaled(lo, mant_out, exp2_out);
	}

	/* Normalize so |l_norm| < 10^65536 and h_norm is an exact integer */
	if (lo != NULL)
		anova_widenum_split(lo, &carry, &l_norm);

	if (carry != NULL)
	{
		h_norm = numeric_add_safe(hi, carry, NULL);
		pfree(carry);
	}
	else
	{
		h_norm = DatumGetNumericCopy(NumericGetDatum(hi));
	}

	if (anova_numeric_is_zero(h_norm))
	{
		pfree(h_norm);
		if (l_norm == NULL)
		{
			*mant_out = 0.0;
			*exp2_out = 0;
			return false;
		}
		nz = anova_numeric_to_scaled(l_norm, mant_out, exp2_out);
		pfree(l_norm);
		return nz;
	}

	/*
	 * Try forming the exact single Numeric h_norm * 10^65536 + l_norm so any
	 * cross-boundary cancellation (e.g. +1 * 10^65536 - (10^65536 - 1) = 1)
	 * is preserved to full precision.
	 */
	scaled_h = numeric_mul_safe(h_norm, anova_widenum_base(),
								(Node *) &escontext);
	if (!escontext.error_occurred)
	{
		if (l_norm != NULL)
		{
			combined = numeric_add_safe(scaled_h, l_norm, (Node *) &escontext);
			pfree(scaled_h);
		}
		else
		{
			combined = scaled_h;
		}

		if (!escontext.error_occurred)
		{
			nz = anova_numeric_to_scaled(combined, mant_out, exp2_out);
			pfree(combined);
			pfree(h_norm);
			if (l_norm != NULL)
				pfree(l_norm);
			return nz;
		}
	}

	/*
	 * The product or the sum overflowed.  The low limb is smaller than
	 * 10^65536, so it cannot affect the leading 53 bits at this magnitude.
	 * Scale the high limb directly.
	 */
	nz = anova_numeric_to_scaled_pow10(h_norm, ANOVA_WIDE_EXP10,
									   mant_out, exp2_out);
	pfree(h_norm);
	if (l_norm != NULL)
		pfree(l_norm);
	return nz;
}

/*
 * Compute the difference (a - b) of two finite Numeric values in normalized
 * (mant, exp2) form without overflowing Numeric when a and b have opposite
 * signs and magnitudes near 10^131071.  Returns false iff a == b.
 */
static bool
anova_numeric_diff_to_scaled(Numeric a, Numeric b,
							 double *mant_out, int32 *exp2_out)
{
	ErrorSaveContext escontext = {T_ErrorSaveContext};
	Numeric		diff;
	Numeric		a_hi = NULL;
	Numeric		a_lo = NULL;
	Numeric		b_hi = NULL;
	Numeric		b_lo = NULL;
	Numeric		d_hi = NULL;
	Numeric		d_lo = NULL;
	bool		nz;

	diff = numeric_sub_safe(a, b, (Node *) &escontext);
	if (!escontext.error_occurred)
	{
		nz = anova_numeric_to_scaled(diff, mant_out, exp2_out);
		pfree(diff);
		return nz;
	}

	anova_widenum_split(a, &a_hi, &a_lo);
	anova_widenum_split(b, &b_hi, &b_lo);

	if (a_hi != NULL && b_hi != NULL)
		d_hi = numeric_sub_safe(a_hi, b_hi, NULL);
	else if (a_hi != NULL)
		d_hi = DatumGetNumericCopy(NumericGetDatum(a_hi));
	else if (b_hi != NULL)
		d_hi = numeric_sub_safe(anova_numeric_zero(), b_hi, NULL);

	if (a_lo != NULL && b_lo != NULL)
		d_lo = numeric_sub_safe(a_lo, b_lo, NULL);
	else if (a_lo != NULL)
		d_lo = DatumGetNumericCopy(NumericGetDatum(a_lo));
	else if (b_lo != NULL)
		d_lo = numeric_sub_safe(anova_numeric_zero(), b_lo, NULL);

	nz = anova_widenum_to_scaled(d_hi, d_lo, mant_out, exp2_out);

	if (d_hi != NULL)
		pfree(d_hi);
	if (d_lo != NULL)
		pfree(d_lo);
	if (a_hi != NULL)
		pfree(a_hi);
	if (a_lo != NULL)
		pfree(a_lo);
	if (b_hi != NULL)
		pfree(b_hi);
	if (b_lo != NULL)
		pfree(b_lo);

	return nz;
}

/*
 * Helper for exact bounded limb linear combination: fa * a - fb * b.
 * Returns NULL when exact zero.
 */
static Numeric
anova_widenum_lincomb(Numeric fa, Numeric a, Numeric fb, Numeric b)
{
	Numeric		pa = NULL;
	Numeric		pb = NULL;
	Numeric		res = NULL;

	if (a != NULL)
		pa = numeric_mul_safe(fa, a, NULL);
	if (b != NULL)
		pb = numeric_mul_safe(fb, b, NULL);

	if (pa != NULL && pb != NULL)
	{
		res = numeric_sub_safe(pa, pb, NULL);
		pfree(pa);
		pfree(pb);
	}
	else if (pa != NULL)
	{
		res = pa;
	}
	else if (pb != NULL)
	{
		res = numeric_sub_safe(anova_numeric_zero(), pb, NULL);
		pfree(pb);
	}

	if (res != NULL && anova_numeric_is_zero(res))
	{
		pfree(res);
		return NULL;
	}
	return res;
}

/*
 * Compute the exact centered mean difference (mu_i - mu_0) in Numeric mode:
 *   mu_i - mu_0 = (n0' * S_i - ni' * S_0) / (ni' * n0)
 * where g = gcd(ni, n0), ni' = ni / g, n0' = n0 / g, and each group's exact
 * sum S = sum_num_hi * 10^65536 + sum_num_lo.
 *
 * Uses single-limb exact Numeric arithmetic on the common fast path and
 * overflow-free two-limb radix-10^65536 exact arithmetic when group sums or
 * common-denominator products exceed 10^131072, so extreme-magnitude equal
 * and unequal-count group differences are never lost to early float8 scaling.
 */
static bool
anova_numeric_mean_diff_to_scaled(const AnovaGroupMoments * mi,
								  const AnovaGroupMoments * m0,
								  double *mant_out,
								  int32 *exp2_out)
{
	int64		g = anova_gcd_int64(mi->n, m0->n);
	int64		ni_r = mi->n / g;
	int64		n0_r = m0->n / g;
	double		m_num = 0.0;
	int32		e_num = 0;
	bool		nz = false;
	bool		have_num = false;

	/* Fast path when both group sums fit in single limbs */
	if (mi->sum_num_hi == NULL && m0->sum_num_hi == NULL)
	{
		ErrorSaveContext escontext = {T_ErrorSaveContext};
		Numeric		num = NULL;

		if (mi->sum_num_lo == NULL && m0->sum_num_lo == NULL)
		{
			*mant_out = 0.0;
			*exp2_out = 0;
			return false;
		}

		if (ni_r == 1 && n0_r == 1)
		{
			if (mi->sum_num_lo != NULL && m0->sum_num_lo != NULL)
				num = numeric_sub_safe(mi->sum_num_lo, m0->sum_num_lo,
									   (Node *) &escontext);
			else if (mi->sum_num_lo != NULL)
				num = DatumGetNumericCopy(NumericGetDatum(mi->sum_num_lo));
			else
				num = numeric_sub_safe(anova_numeric_zero(), m0->sum_num_lo,
									   (Node *) &escontext);
		}
		else
		{
			Numeric		ni_r_num = int64_to_numeric(ni_r);
			Numeric		n0_r_num = int64_to_numeric(n0_r);
			Numeric		lhs = NULL;
			Numeric		rhs = NULL;

			if (mi->sum_num_lo != NULL)
				lhs = numeric_mul_safe(n0_r_num, mi->sum_num_lo,
									   (Node *) &escontext);
			if (!escontext.error_occurred && m0->sum_num_lo != NULL)
				rhs = numeric_mul_safe(ni_r_num, m0->sum_num_lo,
									   (Node *) &escontext);
			if (!escontext.error_occurred)
			{
				if (lhs != NULL && rhs != NULL)
					num = numeric_sub_safe(lhs, rhs, (Node *) &escontext);
				else if (lhs != NULL)
				{
					num = lhs;
					lhs = NULL;
				}
				else if (rhs != NULL)
					num = numeric_sub_safe(anova_numeric_zero(), rhs,
										   (Node *) &escontext);
			}

			if (lhs != NULL)
				pfree(lhs);
			if (rhs != NULL)
				pfree(rhs);
			pfree(ni_r_num);
			pfree(n0_r_num);
		}

		if (!escontext.error_occurred)
		{
			if (num != NULL)
			{
				nz = anova_numeric_to_scaled(num, &m_num, &e_num);
				pfree(num);
			}
			have_num = true;
		}
		else if (num != NULL)
		{
			pfree(num);
		}
	}

	/*
	 * Overflow-free two-limb exact path: normalize each group sum into |lo| <
	 * 10^65536 so n0' * hi, ni' * hi, n0' * lo, and ni' * lo are all strictly
	 * bounded below 10^65600 << 10^131072.
	 */
	if (!have_num)
	{
		Numeric		ni_r_num = int64_to_numeric(ni_r);
		Numeric		n0_r_num = int64_to_numeric(n0_r);
		Numeric		si_hi = NULL;
		Numeric		si_lo = NULL;
		Numeric		s0_hi = NULL;
		Numeric		s0_lo = NULL;
		Numeric		num_hi;
		Numeric		num_lo;

		anova_widenum_copy_normalized(mi->sum_num_hi, mi->sum_num_lo,
									  &si_hi, &si_lo);
		anova_widenum_copy_normalized(m0->sum_num_hi, m0->sum_num_lo,
									  &s0_hi, &s0_lo);

		num_hi = anova_widenum_lincomb(n0_r_num, si_hi, ni_r_num, s0_hi);
		num_lo = anova_widenum_lincomb(n0_r_num, si_lo, ni_r_num, s0_lo);
		nz = anova_widenum_to_scaled(num_hi, num_lo, &m_num, &e_num);

		if (num_hi != NULL)
			pfree(num_hi);
		if (num_lo != NULL)
			pfree(num_lo);
		if (si_hi != NULL)
			pfree(si_hi);
		if (si_lo != NULL)
			pfree(si_lo);
		if (s0_hi != NULL)
			pfree(s0_hi);
		if (s0_lo != NULL)
			pfree(s0_lo);
		pfree(ni_r_num);
		pfree(n0_r_num);
	}

	if (!nz)
	{
		*mant_out = 0.0;
		*exp2_out = 0;
		return false;
	}
	else
	{
		int			e_nir;
		int			e_n0;
		int			e_q;
		double		m_nir = frexp((double) ni_r, &e_nir);
		double		m_n0 = frexp((double) m0->n, &e_n0);
		double		q_val = m_num / (m_nir * m_n0);

		*mant_out = frexp(q_val, &e_q);
		*exp2_out = e_num - (int32) e_nir - (int32) e_n0 + (int32) e_q;
		return true;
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

/*
 * Convert mant * 2^exp2 into sys.number without overflowing at the IEEE-754
 * float8 range limit (~1.8e308), so NUMBER mode can return results across the
 * full sys.number magnitude range (~10^-16383 .. ~10^131072).
 */
static Datum
anova_scaled_to_number(double mant, int64 exp2)
{
	/* Exact 25-bit HI + residual LO split of log10(2) (error < 2e-17 at 2^20). */
	static const double log10_2_hi = 80807124.0 / 268435456.0;
	static const double log10_2_lo = 5.801722962879576e-10;
	static const int64 max_dscale = 16383;	/* NUMERIC_DSCALE_MAX */
	bool		neg;
	double		abs_m;
	int			mexp = 0;
	double		mnorm;
	int64		total_exp2;
	double		p_hi;
	int64		k10;
	double		frac;
	double		mant10;
	char		mant_buf[64];
	char		sci_buf[96];
	size_t		len;
	char	   *dot;
	ErrorSaveContext escontext = {T_ErrorSaveContext};
	Datum		res;

	if (!isfinite(mant))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("value out of range: overflow")));
	if (mant == 0.0)
		PG_RETURN_NUMERIC(int64_to_numeric(0));

	neg = (mant < 0.0);
	abs_m = neg ? -mant : mant;
	mnorm = frexp(abs_m, &mexp);
	total_exp2 = exp2 + (int64) mexp;

	/* Normal IEEE-754 range matches float8_numeric output directly. */
	if (total_exp2 >= -1020 && total_exp2 <= 1023)
	{
		double		d = ldexp(mnorm, (int) total_exp2);

		return anova_float8_to_number(neg ? -d : d);
	}

	if (total_exp2 > 440000)
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("value out of range: overflow")));
	if (total_exp2 < -55000)
		PG_RETURN_NUMERIC(int64_to_numeric(0));

	p_hi = (double) total_exp2 * log10_2_hi;
	k10 = (int64) floor(p_hi);
	frac = (p_hi - (double) k10) + (double) total_exp2 * log10_2_lo;
	mant10 = mnorm * pow(10.0, frac);

	while (mant10 >= 10.0)
	{
		mant10 *= 0.1;
		k10++;
	}
	while (mant10 < 1.0 && mant10 > 0.0)
	{
		mant10 *= 10.0;
		k10--;
	}

	if (k10 < -(max_dscale + 1))
		PG_RETURN_NUMERIC(int64_to_numeric(0));

	if (k10 == -(max_dscale + 1))
	{
		/*
		 * Value is mant10 * 10^-(max_dscale + 1) with mant10 in [1, 10).
		 * Rounding to NUMERIC_DSCALE_MAX yields 1e-max_dscale iff mant10 >= 5,
		 * and 0 otherwise.
		 */
		if (mant10 < 5.0)
			PG_RETURN_NUMERIC(int64_to_numeric(0));
		strlcpy(mant_buf, "1", sizeof(mant_buf));
		k10 = -max_dscale;
	}
	else
	{
		int			frac_digits = DBL_DIG - 1;

		/*
		 * Round small negative exponents to the decimal scale supported by
		 * numeric_in() (NUMERIC_DSCALE_MAX = 16383) so values like
		 * 5.0625e-16382 round to 5.1e-16382 instead of failing scale checks.
		 */
		if (k10 < 0 && max_dscale + k10 < frac_digits)
			frac_digits = (int) (max_dscale + k10);

		snprintf(mant_buf, sizeof(mant_buf), "%.*f", frac_digits, mant10);
		if (strcmp(mant_buf, "10") == 0 || strncmp(mant_buf, "10.", 3) == 0)
		{
			strlcpy(mant_buf, "1", sizeof(mant_buf));
			k10++;
		}
	}

	dot = strchr(mant_buf, '.');
	if (dot != NULL)
	{
		len = strlen(mant_buf);
		while (len > 0 && mant_buf[len - 1] == '0')
			len--;
		if (len > 0 && mant_buf[len - 1] == '.')
			len--;
		mant_buf[len] = '\0';
	}

	snprintf(sci_buf, sizeof(sci_buf), "%s%se%c" INT64_FORMAT,
			 neg ? "-" : "", mant_buf,
			 (k10 < 0) ? '-' : '+',
			 (k10 < 0) ? -k10 : k10);

	if (!DirectInputFunctionCallSafe(numeric_in, sci_buf, InvalidOid, -1,
									 (Node *) &escontext, &res))
	{
		if (k10 < 0)
			PG_RETURN_NUMERIC(int64_to_numeric(0));
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("value out of range: overflow")));
	}

	return res;
}

static Datum
anova_return_scaled_number(bool is_numeric_mode, double mant, int64 exp2)
{
	if (is_numeric_mode)
		return anova_scaled_to_number(mant, exp2);
	return anova_float8_to_number(anova_ldexp_signed(mant, exp2));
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
 * exp_diff = total_ew - total_eb causes x (or y) to underflow binary64.
 * In Numeric mode, tails below the binary64 normal range remain in log/scaled
 * form and convert directly to sys.number via anova_scaled_to_number(),
 * preserving positive significance values down to 10^-16383.
 */
static Datum
anova_betainc_scaled_to_number(bool is_numeric_mode,
							   double a, double b,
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

		if (is_numeric_mode && log_term < -708.0)
		{
			double		cf = anova_betacf(a, b, x);

			if (cf <= 0.0 || !isfinite(cf))
				PG_RETURN_NUMERIC(int64_to_numeric(0));
			{
				/* Exact 28-bit HI + residual LO split of ln(2). */
				static const double ln2_hi = 186065279.0 / 268435456.0;
				static const double ln2_lo = 1.82063597531367805e-09;
				double		log_val = log_term + log(cf);
				double		exp2_d;
				int64		exp2_int;
				double		rem;

				if (!isfinite(log_val) || log_val < -38000.0)
					PG_RETURN_NUMERIC(int64_to_numeric(0));
				if (log_val >= 0.0)
					PG_RETURN_NUMERIC(int64_to_numeric(1));

				exp2_d = floor(log_val / M_LN2);
				exp2_int = (int64) exp2_d;
				rem = (log_val - exp2_d * ln2_hi) - exp2_d * ln2_lo;
				return anova_scaled_to_number(exp(rem), exp2_int);
			}
		}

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

	return anova_float8_to_number(res);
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
 * Per-WindowAggState binding mapping each distinct 3-argument
 * STATS_ONE_WAY_ANOVA finalfn FmgrInfo in winstate->peragg to its exact
 * WindowFunc node in O(1) amortized time.
 *
 * eval_windowaggregates() invokes non-strict finalfns for every plain
 * aggregate in winstate->peragg in strict first-occurrence wfuncno order,
 * regardless of whether a call's frame is empty or nonempty.  Binding each
 * FmgrInfo on its first finalfn call via fcinfo->flinfo->fn_extra ensures
 * that empty frames validate only the active call's selector (O(k) instead of
 * O(k^2) across k sibling calls).  A MemoryContextCallback on es_query_cxt
 * automatically unlinks the binding on query end or error abort.
 */
typedef struct AnovaWinBinding
{
	WindowAggState *winstate;
	bool		final_initialized;
	WindowFunc **wfuncs;
	int			nwfuncs;
	int			next_idx;
	Oid			checked_trans_oids[4];
	int			nchecked_trans;
	struct AnovaWinBinding *prev;
	struct AnovaWinBinding *next;
	MemoryContextCallback cb;
}			AnovaWinBinding;

static AnovaWinBinding * anova_win_bindings = NULL;

static void
anova_win_binding_reset_cb(void *arg)
{
	AnovaWinBinding *b = (AnovaWinBinding *) arg;

	if (b->prev != NULL)
		b->prev->next = b->next;
	else if (anova_win_bindings == b)
		anova_win_bindings = b->next;

	if (b->next != NULL)
		b->next->prev = b->prev;

	b->prev = NULL;
	b->next = NULL;
}

static AnovaWinBinding *
anova_window_get_binding(WindowAggState *winstate, MemoryContext fallback_mcxt)
{
	AnovaWinBinding *b;
	MemoryContext mcxt;

	for (b = anova_win_bindings; b != NULL; b = b->next)
	{
		if (b->winstate == winstate)
			return b;
	}

	mcxt = (winstate->ss.ps.state != NULL &&
			winstate->ss.ps.state->es_query_cxt != NULL) ?
		winstate->ss.ps.state->es_query_cxt : fallback_mcxt;
	if (mcxt == NULL)
		return NULL;

	b = (AnovaWinBinding *) MemoryContextAllocZero(mcxt,
												   sizeof(AnovaWinBinding));
	b->winstate = winstate;
	b->cb.func = anova_win_binding_reset_cb;
	b->cb.arg = b;
	MemoryContextRegisterResetCallback(mcxt, &b->cb);

	b->next = anova_win_bindings;
	if (anova_win_bindings != NULL)
		anova_win_bindings->prev = b;
	anova_win_bindings = b;
	return b;
}

/*
 * Return the exact active WindowFunc for the current 3-argument
 * ora_stats_anova_finalfn invocation in a WindowAggState.
 */
static WindowFunc *
anova_window_bind_finalfn(FunctionCallInfo fcinfo)
{
	WindowAggState *winstate;
	AnovaWinBinding *b;
	WindowFunc *wfunc;

	if (fcinfo->flinfo == NULL || fcinfo->context == NULL ||
		!IsA(fcinfo->context, WindowAggState))
		return NULL;

	if (fcinfo->flinfo->fn_extra != NULL)
		return (WindowFunc *) fcinfo->flinfo->fn_extra;

	winstate = (WindowAggState *) fcinfo->context;
	b = anova_window_get_binding(winstate, fcinfo->flinfo->fn_mcxt);
	if (b == NULL)
		return NULL;

	if (!b->final_initialized)
	{
		MemoryContext mcxt = (winstate->ss.ps.state != NULL &&
							  winstate->ss.ps.state->es_query_cxt != NULL) ?
			winstate->ss.ps.state->es_query_cxt : fcinfo->flinfo->fn_mcxt;
		int			max_len = list_length(winstate->funcs);
		int			max_wfuncno = -1;
		ListCell   *lc;

		if (max_len > 0)
			b->wfuncs = (WindowFunc **)
				MemoryContextAlloc(mcxt, sizeof(WindowFunc *) * max_len);

		foreach(lc, winstate->funcs)
		{
			WindowFuncExprState *wfes = (WindowFuncExprState *) lfirst(lc);

			if (wfes == NULL || wfes->wfuncno <= max_wfuncno)
				continue;
			max_wfuncno = wfes->wfuncno;

			if (anova_wfunc_matches_fnoid(wfes->wfunc,
										  fcinfo->flinfo->fn_oid,
										  true))
				b->wfuncs[b->nwfuncs++] = wfes->wfunc;
		}
		b->final_initialized = true;
	}

	if (b->next_idx >= b->nwfuncs)
		return NULL;

	wfunc = b->wfuncs[b->next_idx++];
	fcinfo->flinfo->fn_extra = (void *) wfunc;
	return wfunc;
}

typedef struct AnovaInitPlanWalkCtx
{
	const PlannedStmt *pstmt;
	Bitmapset  *visited_subplans;
} AnovaInitPlanWalkCtx;

typedef struct AnovaFindInitPlanCtx
{
	int			paramid;
	SubPlan	   *found;
} AnovaFindInitPlanCtx;

static bool anova_plan_has_volatile(const Plan *plan, AnovaInitPlanWalkCtx *ctx);

static bool
anova_walk_plan_tree(const Plan *plan,
					 bool (*visit)(const Plan *, void *),
					 void *arg)
{
	const List *sublist = NIL;
	const Plan *single_child = NULL;
	ListCell   *lc;

	if (plan == NULL)
		return false;

	check_stack_depth();

	if (visit(plan, arg))
		return true;

	if (anova_walk_plan_tree(plan->lefttree, visit, arg) ||
		anova_walk_plan_tree(plan->righttree, visit, arg))
		return true;

	switch (nodeTag(plan))
	{
		case T_Append:
			sublist = ((const Append *) plan)->appendplans;
			break;
		case T_MergeAppend:
			sublist = ((const MergeAppend *) plan)->mergeplans;
			break;
		case T_BitmapAnd:
			sublist = ((const BitmapAnd *) plan)->bitmapplans;
			break;
		case T_BitmapOr:
			sublist = ((const BitmapOr *) plan)->bitmapplans;
			break;
		case T_CustomScan:
			sublist = ((const CustomScan *) plan)->custom_plans;
			break;
		case T_SubqueryScan:
			single_child = ((const SubqueryScan *) plan)->subplan;
			break;
		default:
			break;
	}

	if (single_child != NULL &&
		anova_walk_plan_tree(single_child, visit, arg))
		return true;

	foreach(lc, sublist)
	{
		if (anova_walk_plan_tree((const Plan *) lfirst(lc), visit, arg))
			return true;
	}

	return false;
}

static bool
anova_find_initplan_visit(const Plan *plan, void *arg)
{
	AnovaFindInitPlanCtx *ctx = (AnovaFindInitPlanCtx *) arg;
	ListCell   *lc;

	foreach(lc, plan->initPlan)
	{
		SubPlan	   *sp = lfirst_node(SubPlan, lc);

		if (sp->isInitPlan && list_member_int(sp->setParam, ctx->paramid))
		{
			ctx->found = sp;
			return true;
		}
	}

	return false;
}

static SubPlan *
anova_find_initplan_by_paramid(const PlannedStmt *pstmt, int paramid)
{
	AnovaFindInitPlanCtx fctx;
	ListCell   *lc;

	if (pstmt == NULL)
		return NULL;

	fctx.paramid = paramid;
	fctx.found = NULL;

	if (anova_walk_plan_tree(pstmt->planTree, anova_find_initplan_visit, &fctx))
		return fctx.found;

	foreach(lc, pstmt->subplans)
	{
		const Plan *subp = (const Plan *) lfirst(lc);

		if (anova_walk_plan_tree(subp, anova_find_initplan_visit, &fctx))
			return fctx.found;
	}

	return NULL;
}

static bool
anova_subplan_id_has_volatile(int plan_id, AnovaInitPlanWalkCtx *ctx)
{
	const Plan *subp;

	if (ctx == NULL || ctx->pstmt == NULL)
		return false;
	if (plan_id < 1 || plan_id > list_length(ctx->pstmt->subplans))
		return false;
	if (bms_is_member(plan_id, ctx->visited_subplans))
		return false;

	ctx->visited_subplans = bms_add_member(ctx->visited_subplans, plan_id);
	subp = (const Plan *) list_nth(ctx->pstmt->subplans, plan_id - 1);

	return anova_plan_has_volatile(subp, ctx);
}

static bool
anova_param_exec_volatile_walker(Node *node, AnovaInitPlanWalkCtx *ctx)
{
	if (node == NULL)
		return false;

	if (IsA(node, Param))
	{
		const Param *prm = (const Param *) node;

		if (prm->paramkind == PARAM_EXEC && ctx->pstmt != NULL)
		{
			SubPlan	   *sp = anova_find_initplan_by_paramid(ctx->pstmt, prm->paramid);

			if (sp != NULL && anova_subplan_id_has_volatile(sp->plan_id, ctx))
				return true;
		}
		return false;
	}

	if (IsA(node, SubPlan))
	{
		const SubPlan *sp = (const SubPlan *) node;

		if (anova_subplan_id_has_volatile(sp->plan_id, ctx))
			return true;
		/* Fall through so expression_tree_walker inspects testexpr and args. */
	}

	return expression_tree_walker(node, anova_param_exec_volatile_walker, ctx);
}

static bool
anova_expr_has_volatile(Node *node, AnovaInitPlanWalkCtx *ctx)
{
	if (node == NULL)
		return false;
	if (contain_volatile_functions(node))
		return true;
	if (ctx == NULL || ctx->pstmt == NULL)
		return false;
	return anova_param_exec_volatile_walker(node, ctx);
}

static bool
anova_plan_node_has_volatile_visit(const Plan *plan, void *arg)
{
	AnovaInitPlanWalkCtx *ctx = (AnovaInitPlanWalkCtx *) arg;
	ListCell   *lc;

	if (anova_expr_has_volatile((Node *) plan->targetlist, ctx) ||
		anova_expr_has_volatile((Node *) plan->qual, ctx) ||
		anova_expr_has_volatile((Node *) plan->initPlan, ctx))
		return true;

	switch (nodeTag(plan))
	{
		case T_Result:
			return anova_expr_has_volatile(((const Result *) plan)->resconstantqual, ctx);
		case T_NestLoop:
			return anova_expr_has_volatile((Node *) ((const NestLoop *) plan)->join.joinqual,
										   ctx);
		case T_MergeJoin:
			{
				const MergeJoin *mj = (const MergeJoin *) plan;

				return anova_expr_has_volatile((Node *) mj->join.joinqual, ctx) ||
					anova_expr_has_volatile((Node *) mj->mergeclauses, ctx);
			}
		case T_HashJoin:
			{
				const HashJoin *hj = (const HashJoin *) plan;

				return anova_expr_has_volatile((Node *) hj->join.joinqual, ctx) ||
					anova_expr_has_volatile((Node *) hj->hashclauses, ctx);
			}
		case T_FunctionScan:
			foreach(lc, ((const FunctionScan *) plan)->functions)
			{
				RangeTblFunction *rtfunc = lfirst_node(RangeTblFunction, lc);

				if (anova_expr_has_volatile(rtfunc->funcexpr, ctx))
					return true;
			}
			return false;
		case T_ValuesScan:
			return anova_expr_has_volatile((Node *) ((const ValuesScan *) plan)->values_lists,
										   ctx);
		case T_Limit:
			{
				const Limit *lim = (const Limit *) plan;

				return anova_expr_has_volatile(lim->limitOffset, ctx) ||
					anova_expr_has_volatile(lim->limitCount, ctx);
			}
		case T_CteScan:
			return anova_subplan_id_has_volatile(((const CteScan *) plan)->ctePlanId,
												 ctx);
		default:
			return false;
	}
}

static bool
anova_plan_has_volatile(const Plan *plan, AnovaInitPlanWalkCtx *ctx)
{
	return anova_walk_plan_tree(plan, anova_plan_node_has_volatile_visit, ctx);
}

/*
 * Reject non-constant return_value expressions (including GROUP BY columns,
 * correlated subplans, and volatile expressions — including scalar InitPlan
 * subqueries referencing volatile functions) while permitting literals, bind
 * parameters, and nonvolatile constant expressions.
 */
static void
anova_check_selector_expr_constant(Expr *sel_expr, EState *estate)
{
	AnovaInitPlanWalkCtx ctx;
	bool		is_nonconst = false;

	if (sel_expr == NULL)
		return;

	ctx.pstmt = estate != NULL ? estate->es_plannedstmt : NULL;
	ctx.visited_subplans = NULL;

	if (contain_var_clause((Node *) sel_expr) ||
		contain_subplans((Node *) sel_expr) ||
		anova_expr_has_volatile((Node *) sel_expr, &ctx))
		is_nonconst = true;

	if (ctx.visited_subplans != NULL)
		bms_free(ctx.visited_subplans);

	if (is_nonconst)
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
		EState	   *estate = (fcinfo->context != NULL && IsA(fcinfo->context, AggState)) ?
			((AggState *) fcinfo->context)->ss.ps.state : NULL;

		if (list_length(aggref->args) >= 3)
		{
			TargetEntry *sel_tle = (TargetEntry *) list_nth(aggref->args, 2);

			anova_check_selector_expr_constant(sel_tle->expr, estate);
		}
		return;
	}

	if (fcinfo->context != NULL && IsA(fcinfo->context, WindowAggState))
	{
		WindowAggState *winstate = (WindowAggState *) fcinfo->context;
		AnovaWinBinding *b = anova_window_get_binding(winstate,
													  fcinfo->flinfo->fn_mcxt);
		Oid			fnoid = fcinfo->flinfo->fn_oid;
		int			j;
		ListCell   *lc;

		if (b != NULL)
		{
			for (j = 0; j < b->nchecked_trans; j++)
			{
				if (b->checked_trans_oids[j] == fnoid)
					return;
			}
		}

		foreach(lc, winstate->funcs)
		{
			WindowFuncExprState *wfes = (WindowFuncExprState *) lfirst(lc);

			if (wfes != NULL &&
				anova_wfunc_matches_fnoid(wfes->wfunc, fnoid, false))
			{
				Expr	   *sel_expr = (Expr *) list_nth(wfes->wfunc->args, 2);

				anova_check_selector_expr_constant(sel_expr,
												   winstate->ss.ps.state);
			}
		}

		if (b != NULL && b->nchecked_trans < 4)
			b->checked_trans_oids[b->nchecked_trans++] = fnoid;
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

	anova_check_selector_expr_constant(sel_expr, ps != NULL ? ps->state : NULL);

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
 * return_value argument of the active call.
 */
static void
anova_validate_empty_selector(FunctionCallInfo fcinfo,
							  WindowFunc *active_wfunc)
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

		if (active_wfunc != NULL && list_length(active_wfunc->args) >= 3)
		{
			Expr	   *sel_expr = (Expr *) list_nth(active_wfunc->args, 2);

			anova_eval_and_validate_selector_expr(sel_expr, &winstate->ss.ps);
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
		m->sum_num_hi = NULL;
		m->sum_num_lo = NULL;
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
	double		diff_val;
	int32		diff_exp;
	bool		is_nonzero;

	if (m->n == 0)
	{
		MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);

		m->origin_num = DatumGetNumericCopy(NumericGetDatum(x_num));
		m->sum_num_hi = NULL;
		m->sum_num_lo = anova_numeric_is_zero(x_num) ? NULL :
			DatumGetNumericCopy(NumericGetDatum(x_num));
		MemoryContextSwitchTo(oldcxt);
		m->origin = 0.0;
		m->n = 1;
		m->scale_exp = 0;
		m->has_nonzero = false;
		m->mean_off = 0.0;
		m->m2 = 0.0;
		return;
	}

	is_nonzero = anova_numeric_diff_to_scaled(x_num, m->origin_num,
											  &diff_val, &diff_exp);
	anova_widenum_add_numeric(&m->sum_num_hi, &m->sum_num_lo, x_num,
							  aggcontext);
	anova_moments_add_shifted(m, is_nonzero, diff_val, diff_exp);
}

static void
anova_moments_combine(AnovaGroupMoments * dst, const AnovaGroupMoments * src,
					  bool is_numeric_mode, MemoryContext aggcontext)
{
	double		d_val = 0.0;
	int32		d_exp = 0;
	bool		d_nonzero = false;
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
			if (src->sum_num_hi != NULL)
				dst->sum_num_hi = DatumGetNumericCopy(NumericGetDatum(src->sum_num_hi));
			if (src->sum_num_lo != NULL)
				dst->sum_num_lo = DatumGetNumericCopy(NumericGetDatum(src->sum_num_lo));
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
		d_nonzero = anova_numeric_diff_to_scaled(src->origin_num,
												 dst->origin_num,
												 &d_val, &d_exp);
		anova_widenum_add_widenum(&dst->sum_num_hi, &dst->sum_num_lo,
								  src->sum_num_hi, src->sum_num_lo,
								  aggcontext);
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
			bool		has_sum_hi = (g->m.sum_num_hi != NULL);
			bool		has_sum_lo = (g->m.sum_num_lo != NULL);

			pq_sendbyte(&buf, (uint8) (has_origin ? 1 : 0));
			if (has_origin)
				anova_send_datum(&buf, NumericGetDatum(g->m.origin_num),
								 false, -1, "origin");

			pq_sendbyte(&buf, (uint8) (has_sum_hi ? 1 : 0));
			if (has_sum_hi)
				anova_send_datum(&buf, NumericGetDatum(g->m.sum_num_hi),
								 false, -1, "high sum");

			pq_sendbyte(&buf, (uint8) (has_sum_lo ? 1 : 0));
			if (has_sum_lo)
				anova_send_datum(&buf, NumericGetDatum(g->m.sum_num_lo),
								 false, -1, "low sum");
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
			bool		has_sum_hi;
			bool		has_sum_lo;

			if (has_origin)
				state->groups[i].m.origin_num =
					DatumGetNumeric(anova_recv_datum(&buf, false, "origin"));

			has_sum_hi = (pq_getmsgbyte(&buf) != 0);
			if (has_sum_hi)
				state->groups[i].m.sum_num_hi =
					DatumGetNumeric(anova_recv_datum(&buf, false, "high sum"));

			has_sum_lo = (pq_getmsgbyte(&buf) != 0);
			if (has_sum_lo)
				state->groups[i].m.sum_num_lo =
					DatumGetNumeric(anova_recv_datum(&buf, false, "low sum"));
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
	WindowFunc *active_wfunc = NULL;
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
	int32		i;

	if (!AggCheckCallContext(fcinfo, NULL))
		elog(ERROR, "aggregate function called in non-aggregate context");

	/*
	 * Bind this FmgrInfo to its exact WindowFunc before branching on NULL
	 * state so mixed empty and nonempty 3-argument window calls stay in
	 * strict 1-to-1 order with winstate->peragg.
	 */
	if (validate_empty && fcinfo->context != NULL &&
		IsA(fcinfo->context, WindowAggState))
		active_wfunc = anova_window_bind_finalfn(fcinfo);

	if (PG_ARGISNULL(0))
	{
		if (validate_empty)
			anova_validate_empty_selector(fcinfo, active_wfunc);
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
		if (!has_ssw)
			PG_RETURN_NUMERIC(int64_to_numeric(0));
		return anova_return_scaled_number(state->is_numeric_mode,
										  ssw_s, 2 * (int64) ssw_exp);
	}
	if (state->ret_kind == ANOVA_RET_MSW)
	{
		if (df_w <= 0)
			PG_RETURN_NULL();
		if (!has_ssw)
			PG_RETURN_NUMERIC(int64_to_numeric(0));
		return anova_return_scaled_number(state->is_numeric_mode,
										  ssw_s / (double) df_w,
										  2 * (int64) ssw_exp);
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
			if (!has_ssb)
				PG_RETURN_NUMERIC(int64_to_numeric(0));
			return anova_return_scaled_number(state->is_numeric_mode,
											  ssb_s, 2 * (int64) ssb_exp);

		case ANOVA_RET_MSB:
			if (df_b <= 0)
				PG_RETURN_NULL();
			if (!has_ssb)
				PG_RETURN_NUMERIC(int64_to_numeric(0));
			return anova_return_scaled_number(state->is_numeric_mode,
											  ssb_s / (double) df_b,
											  2 * (int64) ssb_exp);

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

				return anova_return_scaled_number(state->is_numeric_mode,
												  mb / mw, f_exp);
			}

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

				return anova_betainc_scaled_to_number(state->is_numeric_mode,
													  0.5 * (double) df_w,
													  0.5 * (double) df_b,
													  mb, total_eb,
													  mw, total_ew);
			}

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
