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
 * ora_stats_ttest.c
 *
 * Oracle-compatible Student's t-test statistical aggregate functions:
 * STATS_T_TEST_ONE, STATS_T_TEST_PAIRED, STATS_T_TEST_INDEP, and
 * STATS_T_TEST_INDEPU.
 *
 * Exact NUMBER, numeric, and int8 inputs retain exact Numeric origins and
 * offset sums before forming differences (with soft-error scaled-binary64
 * fallback near Numeric exponent limits ~10^131072), while float8 and
 * BINARY_DOUBLE inputs use a two-band fixed-shift Shewchuk non-overlapping
 * floating-point expansion paired with power-of-2 scaled Welford/Chan
 * variance updates and regularized incomplete beta evaluation of Student's
 * t significance.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_functions/ora_stats_ttest.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include <float.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#include "catalog/pg_type.h"
#include "fmgr.h"
#include "libpq/pqformat.h"
#include "nodes/makefuncs.h"
#include "nodes/miscnodes.h"
#include "nodes/nodeFuncs.h"
#include "optimizer/optimizer.h"
#include "parser/parse_collate.h"
#include "parser/parse_coerce.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/fmgrprotos.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/numeric.h"
#include "utils/typcache.h"

PG_FUNCTION_INFO_V1(ora_stats_ttest_one_transfn1);
PG_FUNCTION_INFO_V1(ora_stats_ttest_one_num_transfn1);
PG_FUNCTION_INFO_V1(ora_stats_ttest_one_int8_transfn1);
PG_FUNCTION_INFO_V1(ora_stats_ttest_one_text_transfn1);
PG_FUNCTION_INFO_V1(ora_stats_ttest_one_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_ttest_one_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_ttest_one_num_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_ttest_one_num_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_ttest_paired_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_ttest_paired_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_ttest_paired_num_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_ttest_paired_num_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_ttest_one_combine);
PG_FUNCTION_INFO_V1(ora_stats_ttest_one_serialize);
PG_FUNCTION_INFO_V1(ora_stats_ttest_one_deserialize);
PG_FUNCTION_INFO_V1(ora_stats_ttest_one_finalfn);

PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_transfn4);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_num_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_num_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_num_transfn4);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_int8_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_int8_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_int8_transfn4);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_text_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_text_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_text_transfn4);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_combine);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_serialize);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_deserialize);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_finalfn);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indepu_finalfn);

typedef enum TTestReturnKind
{
	TTEST_RET_UNSET = 0,
	TTEST_RET_TWO_SIDED_SIG = 1,
	TTEST_RET_ONE_SIDED_SIG = 2,
	TTEST_RET_STATISTIC = 3,
	TTEST_RET_DF = 4
} TTestReturnKind;

/*
 * Two-band fixed-shift Shewchuk non-overlapping floating-point expansion:
 *   value = 2^(+512) * sum(hi.e[]) + 2^(-512) * sum(lo.e[])
 *
 * Every finite binary64 value is split at magnitude 1.0:
 *   |x| >= 1.0    -> stored in hi scaled by 2^(-512) (stored exp [-511, +512])
 *   0 < |x| < 1.0 -> stored in lo scaled by 2^(+512) (stored exp [-562, +512])
 *
 * Neither band can overflow (even scaled by INT64_MAX) or underflow to
 * subnormal/zero, and no dynamic shift rescaling ever discards low-order
 * observations such as 1e-290 when extreme observations such as 1e308 cancel.
 */
#define TTEST_BAND_MAX 64
#define TTEST_BAND_SHIFT 512

typedef struct TTestBand
{
	int32		len;
	double		e[TTEST_BAND_MAX];
}			TTestBand;

typedef struct TTestExp2
{
	TTestBand	hi;				/* limbs represent e[i] * 2^(+512) */
	TTestBand	lo;				/* limbs represent e[i] * 2^(-512) */
}			TTestExp2;

/*
 * Origin-relative, power-of-2 scaled Welford/Chan online moment state.
 *
 * In float8 mode (is_numeric_mode == false):
 *   exact sample sum = sum_x (two-band fixed-shift Shewchuk expansion)
 *   actual_M2        = m2 * 2^(2 * scale_exp)
 *
 * In numeric mode (is_numeric_mode == true):
 *   when !use_scaled_fallback:
 *     exact sample sum = n * origin_num + sum_off_num
 *   when use_scaled_fallback (triggered only if Numeric arithmetic overflows
 *   near ~10^131072):
 *     actual mean = origin * 2^(origin_exp) + mean_off * 2^(scale_exp)
 *   actual_M2 = m2 * 2^(2 * scale_exp)
 */
typedef struct TTestMoments
{
	int64		n;
	int32		origin_exp;
	double		origin;
	double		origin_sub;		/* paired subtrahend y0 in float8 mode */
	Numeric		origin_num;
	Numeric		sum_off_num;
	TTestExp2	sum_x;
	int32		scale_exp;
	double		mean_off;
	double		m2;
	bool		has_nan;
	bool		has_inf;
	bool		all_equal;
	bool		use_scaled_fallback;
}			TTestMoments;

typedef struct TTestOneState
{
	TTestMoments m;
	TTestReturnKind ret_kind;
	bool		is_numeric_mode;
	bool		has_mu0;
	bool		mu0_is_null;
	bool		mu0_is_nan;
	bool		mu0_is_inf;
	double		mu0;
	Numeric		mu0_num;
}			TTestOneState;

typedef struct TTestIndepState
{
	Oid			grp_type;
	Oid			grp_collation;
	int16		grp_typlen;
	bool		grp_typbyval;
	bool		cmp_initialized;
	FmgrInfo	cmp_finfo;

	Oid			high_type;
	int16		high_typlen;
	bool		high_typbyval;

	TTestReturnKind ret_kind;
	bool		is_numeric_mode;
	bool		has_high_arg;
	bool		high_is_null;
	bool		has_high_val;
	Datum		high_val;

	int32		ngroups;
	Datum		grp_key[2];
	TTestMoments grp_m[2];
}			TTestIndepState;

/* -------------------------------------------------------------------------
 * Numerical helpers: safe scaling, two-band Shewchuk expansions, Numeric
 * -------------------------------------------------------------------------
 */

static inline double
ttest_ldexp_safe(double val, int64 exp_delta)
{
	if (val == 0.0 || exp_delta == 0)
		return val;
	if (exp_delta < -2048)
		return 0.0;
	if (exp_delta > 2048)
		return (val > 0.0) ? INFINITY : -INFINITY;
	return ldexp(val, (int) exp_delta);
}

static inline void
ttest_two_sum(double a, double b, double *s_out, double *e_out)
{
	double		s = a + b;
	double		b_virt = s - a;
	double		a_virt = s - b_virt;
	double		b_roundoff = b - b_virt;
	double		a_roundoff = a - a_virt;

	*s_out = s;
	*e_out = a_roundoff + b_roundoff;
}

/*
 * Compress a non-overlapping expansion band (Shewchuk 1997, Theorem 23).
 */
static void
ttest_band_compress_buf(double *buf, int n, TTestBand * dst)
{
	double		q_val;
	int			bottom;
	int			top;
	int			i;

	if (n <= 0)
	{
		dst->len = 0;
		return;
	}

	/* Top-down sweep */
	q_val = buf[n - 1];
	bottom = n - 1;
	for (i = n - 2; i >= 0; i--)
	{
		double		q_new;
		double		rem;

		ttest_two_sum(q_val, buf[i], &q_new, &rem);
		if (rem != 0.0)
		{
			buf[bottom--] = q_new;
			q_val = rem;
		}
		else
			q_val = q_new;
	}
	buf[bottom] = q_val;

	/* Bottom-up sweep */
	top = 0;
	for (i = bottom + 1; i < n; i++)
	{
		double		q_new;
		double		rem;

		ttest_two_sum(buf[i], q_val, &q_new, &rem);
		if (rem != 0.0)
			buf[top++] = rem;
		q_val = q_new;
	}
	if (q_val != 0.0)
		buf[top++] = q_val;

	if (top == 0)
	{
		dst->len = 0;
		return;
	}

	/* Defensive cap (unreachable for IEEE-754 binary64 exponents) */
	if (top > TTEST_BAND_MAX)
	{
		int			drop = top - TTEST_BAND_MAX;
		double		tail = 0.0;

		for (i = 0; i <= drop; i++)
			tail += buf[i];
		dst->e[0] = tail;
		for (i = 1; i < TTEST_BAND_MAX; i++)
			dst->e[i] = buf[drop + i];
		dst->len = TTEST_BAND_MAX;
	}
	else
	{
		memcpy(dst->e, buf, (size_t) top * sizeof(double));
		dst->len = top;
	}
}

static void
ttest_band_add(TTestBand * band, double v)
{
	double		tmp[TTEST_BAND_MAX + 1];
	double		q_val;
	int			out_len = 0;
	int			i;

	if (v == 0.0)
		return;

	if (band->len == 0)
	{
		band->e[0] = v;
		band->len = 1;
		return;
	}

	q_val = v;
	for (i = 0; i < band->len; i++)
	{
		double		s;
		double		h;

		ttest_two_sum(q_val, band->e[i], &s, &h);
		q_val = s;
		if (h != 0.0)
			tmp[out_len++] = h;
	}
	if (q_val != 0.0)
		tmp[out_len++] = q_val;

	ttest_band_compress_buf(tmp, out_len, band);
}

/*
 * Add val * 2^(val_exp) into a two-band fixed-shift Shewchuk expansion.
 */
static void
ttest_exp2_add_scaled(TTestExp2 * ex, double val, int32 val_exp)
{
	int			fe;
	double		m;
	int64		total_exp;

	if (val == 0.0)
		return;

	m = frexp(val, &fe);
	total_exp = (int64) val_exp + (int64) fe;

	if (total_exp >= 1)
		ttest_band_add(&ex->hi, ttest_ldexp_safe(m, total_exp - TTEST_BAND_SHIFT));
	else
		ttest_band_add(&ex->lo, ttest_ldexp_safe(m, total_exp + TTEST_BAND_SHIFT));
}

static void
ttest_exp2_add_exp(TTestExp2 * dst, const TTestExp2 * src)
{
	int			i;

	for (i = 0; i < src->hi.len; i++)
		ttest_band_add(&dst->hi, src->hi.e[i]);
	for (i = 0; i < src->lo.len; i++)
		ttest_band_add(&dst->lo, src->lo.e[i]);
}

static void
ttest_exp2_add_band_scaled_int64(TTestExp2 * dst, const TTestBand * band,
								 int32 band_shift, int64 factor)
{
	uint64		uf;
	double		sign;
	double		f_lo;
	double		f_hi;
	int			i;

	if (factor == 0 || band->len == 0)
		return;

	if (factor < 0)
	{
		uf = (uint64) (-(factor + 1)) + 1ULL;
		sign = -1.0;
	}
	else
	{
		uf = (uint64) factor;
		sign = 1.0;
	}

	f_lo = (double) (uf & 0xFFFFFFFFULL);
	f_hi = (double) (uf >> 32);

	for (i = 0; i < band->len; i++)
	{
		int			fe;
		double		m = frexp(band->e[i], &fe);
		int32		comp_exp = band_shift + (int32) fe;

		if (f_lo != 0.0)
		{
			int			elo;
			double		mlo = frexp(f_lo, &elo);
			double		sm = sign * m;
			double		p = sm * mlo;
			double		err = fma(sm, mlo, -p);

			ttest_exp2_add_scaled(dst, p, comp_exp + (int32) elo);
			if (err != 0.0)
				ttest_exp2_add_scaled(dst, err, comp_exp + (int32) elo);
		}
		if (f_hi != 0.0)
		{
			int			ehi;
			double		mhi = frexp(f_hi, &ehi);
			double		sm = sign * m;
			double		p = sm * mhi;
			double		err = fma(sm, mhi, -p);

			ttest_exp2_add_scaled(dst, p, comp_exp + (int32) ehi + 32);
			if (err != 0.0)
				ttest_exp2_add_scaled(dst, err, comp_exp + (int32) ehi + 32);
		}
	}
}

/*
 * Accumulate (factor * src) into dst exactly for any signed int64 factor.
 */
static void
ttest_exp2_add_scaled_int64(TTestExp2 * dst, const TTestExp2 * src,
							int64 factor)
{
	ttest_exp2_add_band_scaled_int64(dst, &src->hi, TTEST_BAND_SHIFT, factor);
	ttest_exp2_add_band_scaled_int64(dst, &src->lo, -TTEST_BAND_SHIFT, factor);
}

/*
 * Reconcile limbs that crossed magnitude 1.0 between lo and hi bands.
 */
static void
ttest_exp2_reconcile(TTestExp2 * ex)
{
	const double hi_threshold = ldexp(1.0, TTEST_BAND_SHIFT);
	const double lo_threshold = ldexp(1.0, -TTEST_BAND_SHIFT);
	int			pass;

	for (pass = 0; pass < 2; pass++)
	{
		bool		moved = false;
		double		carry_up[TTEST_BAND_MAX];
		int			n_up = 0;
		double		carry_dn[TTEST_BAND_MAX];
		int			n_dn = 0;
		int			keep;
		int			i;

		/* Move limbs >= 1.0 from lo up to hi */
		keep = 0;
		for (i = 0; i < ex->lo.len; i++)
		{
			if (fabs(ex->lo.e[i]) >= hi_threshold)
			{
				carry_up[n_up++] = ldexp(ex->lo.e[i], -2 * TTEST_BAND_SHIFT);
				moved = true;
			}
			else
				ex->lo.e[keep++] = ex->lo.e[i];
		}
		ex->lo.len = keep;
		for (i = 0; i < n_up; i++)
			ttest_band_add(&ex->hi, carry_up[i]);

		/* Move limbs < 1.0 from hi down to lo */
		keep = 0;
		for (i = 0; i < ex->hi.len; i++)
		{
			if (fabs(ex->hi.e[i]) < lo_threshold)
			{
				carry_dn[n_dn++] = ldexp(ex->hi.e[i], 2 * TTEST_BAND_SHIFT);
				moved = true;
			}
			else
				ex->hi.e[keep++] = ex->hi.e[i];
		}
		ex->hi.len = keep;
		for (i = 0; i < n_dn; i++)
			ttest_band_add(&ex->lo, carry_dn[i]);

		if (!moved)
			break;
	}
}

/*
 * Extract the top one or two normalized (mant, exp2) limbs from a two-band
 * expansion, resolving cross-boundary cancellation (e.g. +1.0 in hi and
 * -0.5 in lo) exactly.  Returns false iff the expansion sums to exact zero.
 */
static bool
ttest_exp2_top_two_limbs(const TTestExp2 * src,
						 double *m1_out, int64 *e1_out,
						 bool *has2_out, double *m2_out, int64 *e2_out)
{
	TTestExp2	ex = *src;
	const		TTestBand *active;
	int32		active_shift;
	TTestBand	merged;
	int			fe;

	*m1_out = 0.0;
	*e1_out = 0;
	*has2_out = false;
	*m2_out = 0.0;
	*e2_out = 0;

	ttest_exp2_reconcile(&ex);

	if (ex.hi.len == 0 && ex.lo.len == 0)
		return false;

	if (ex.hi.len == 0)
	{
		active = &ex.lo;
		active_shift = -TTEST_BAND_SHIFT;
	}
	else if (ex.lo.len == 0)
	{
		active = &ex.hi;
		active_shift = TTEST_BAND_SHIFT;
	}
	else
	{
		int			top_e;
		int32		true_top_e;

		(void) frexp(ex.hi.e[ex.hi.len - 1], &top_e);
		true_top_e = TTEST_BAND_SHIFT + (int32) top_e;

		if (true_top_e <= 450)
		{
			/*
			 * Every limb of hi fits cleanly inside lo's +512 scale frame (450
			 * + 512 = 962 < 1024), so merging resolves any opposite-sign
			 * cross-boundary cancellation (e.g. 1.0 - 0.5) exactly.
			 */
			int			i;

			merged = ex.lo;
			for (i = 0; i < ex.hi.len; i++)
				ttest_band_add(&merged, ldexp(ex.hi.e[i], 2 * TTEST_BAND_SHIFT));

			if (merged.len == 0)
				return false;
			active = &merged;
			active_shift = -TTEST_BAND_SHIFT;
		}
		else
		{
			/*
			 * |hi| >= 2^450 while |lo| < 1.0, so lo is >= 450 bits below hi.
			 */
			active = &ex.hi;
			active_shift = TTEST_BAND_SHIFT;
		}
	}

	*m1_out = frexp(active->e[active->len - 1], &fe);
	*e1_out = (int64) active_shift + (int64) fe;

	if (active->len >= 2)
	{
		int			fe2;

		*m2_out = frexp(active->e[active->len - 2], &fe2);
		*e2_out = (int64) active_shift + (int64) fe2;
		*has2_out = (*m2_out != 0.0);
	}

	return (*m1_out != 0.0);
}

/*
 * Convert a two-band expansion to a single normalized (*mant_out) * 2^(*exp_out),
 * returning false iff the expansion is exact zero.
 */
static bool
ttest_exp2_to_scaled(const TTestExp2 * ex, double *mant_out, int32 *exp_out)
{
	double		m1;
	int64		e1;
	bool		has2;
	double		m2;
	int64		e2;
	double		top;
	int			fe;

	if (!ttest_exp2_top_two_limbs(ex, &m1, &e1, &has2, &m2, &e2))
	{
		*mant_out = 0.0;
		*exp_out = 0;
		return false;
	}

	top = m1;
	if (has2)
		top += ttest_ldexp_safe(m2, e2 - e1);
	if (top == 0.0)
	{
		*mant_out = 0.0;
		*exp_out = 0;
		return false;
	}

	*mant_out = frexp(top, &fe);
	*exp_out = (int32) (e1 + (int64) fe);
	return true;
}

/*
 * Divide normalized (nmant * 2^nexp) by positive int64 divisor n.
 */
static void
ttest_div_scaled_int64(double nmant, int32 nexp, int64 n,
					   double *mant_out, int32 *exp_out)
{
	int			ne;
	double		nm;
	int			qe;
	double		q;

	if (nmant == 0.0)
	{
		*mant_out = 0.0;
		*exp_out = 0;
		return;
	}

	nm = frexp((double) n, &ne);
	q = nmant / nm;
	*mant_out = frexp(q, &qe);
	*exp_out = nexp - (int32) ne + (int32) qe;
}

/*
 * Divide normalized (nmant * 2^nexp) by positive product n1 * n2 without
 * intermediate overflow.
 */
static void
ttest_div_scaled_int64_pair(double nmant, int32 nexp, int64 n1, int64 n2,
							double *mant_out, int32 *exp_out)
{
	int			e1;
	int			e2;
	double		m1;
	double		m2;
	int			qe;
	double		q;

	if (nmant == 0.0)
	{
		*mant_out = 0.0;
		*exp_out = 0;
		return;
	}

	m1 = frexp((double) n1, &e1);
	m2 = frexp((double) n2, &e2);
	q = nmant / (m1 * m2);
	*mant_out = frexp(q, &qe);
	*exp_out = nexp - (int32) e1 - (int32) e2 + (int32) qe;
}

/*
 * Compute (a * 2^ea) - (b * 2^eb) as (*mant_out) * 2^(*exp_out), where
 * *mant_out is either 0.0 (with *exp_out = 0) or normalized in (-1, -0.5] U
 * [0.5, 1).  Avoids intermediate overflow, subnormal underflow, and
 * zero-operand scale pollution.
 */
static void
ttest_sub_scaled(double a, int32 ea, double b, int32 eb,
				 double *mant_out, int32 *exp_out)
{
	int			fa = 0;
	int			fb = 0;
	double		ma;
	double		mb;
	int64		exp_a;
	int64		exp_b;
	int64		top_exp;
	double		diff;
	int			fd;

	if (a == 0.0 && b == 0.0)
	{
		*mant_out = 0.0;
		*exp_out = 0;
		return;
	}
	if (b == 0.0)
	{
		*mant_out = frexp(a, &fa);
		*exp_out = (int32) ((int64) fa + (int64) ea);
		return;
	}
	if (a == 0.0)
	{
		*mant_out = frexp(-b, &fb);
		*exp_out = (int32) ((int64) fb + (int64) eb);
		return;
	}

	ma = frexp(a, &fa);
	mb = frexp(b, &fb);
	exp_a = (int64) fa + (int64) ea;
	exp_b = (int64) fb + (int64) eb;
	top_exp = Max(exp_a, exp_b);

	diff = ttest_ldexp_safe(ma, exp_a - top_exp) -
		ttest_ldexp_safe(mb, exp_b - top_exp);
	if (diff == 0.0)
	{
		*mant_out = 0.0;
		*exp_out = 0;
		return;
	}
	*mant_out = frexp(diff, &fd);
	*exp_out = (int32) (top_exp + (int64) fd);
}

/*
 * Exact Shewchuk-compensated sum of up to 4 power-of-2 scaled binary64 terms
 * sum(m_in[i] * 2^e_in[i]).  Preserves smaller terms (such as mu0 or mean_off)
 * whenever larger terms cancel across arbitrary exponent gaps.
 */
static void
ttest_sum_scaled_terms(const double *m_in, const int32 *e_in, int count,
					   double *mant_out, int32 *exp_out)
{
	double		tm[4];
	int64		te[4];
	int			n = 0;
	int			i;
	int			idx = 0;
	TTestBand	band;
	int64		base_exp = 0;

	Assert(count >= 0 && count <= 4);

	for (i = 0; i < count; i++)
	{
		if (m_in[i] != 0.0)
		{
			int			fe;

			tm[n] = frexp(m_in[i], &fe);
			te[n] = (int64) e_in[i] + (int64) fe;
			n++;
		}
	}

	if (n == 0)
	{
		*mant_out = 0.0;
		*exp_out = 0;
		return;
	}

	/* Insertion-sort descending by exponent */
	for (i = 1; i < n; i++)
	{
		double		km = tm[i];
		int64		ke = te[i];
		int			j = i - 1;

		while (j >= 0 && te[j] < ke)
		{
			tm[j + 1] = tm[j];
			te[j + 1] = te[j];
			j--;
		}
		tm[j + 1] = km;
		te[j + 1] = ke;
	}

	band.len = 0;
	for (;;)
	{
		int			fe;
		int64		top_e;
		double		top;

		if (band.len == 0)
		{
			if (idx >= n)
			{
				*mant_out = 0.0;
				*exp_out = 0;
				return;
			}
			base_exp = te[idx];
			ttest_band_add(&band, tm[idx]);
			idx++;
		}

		while (idx < n && (base_exp - te[idx]) <= 212)
		{
			ttest_band_add(&band, ldexp(tm[idx], (int) (te[idx] - base_exp)));
			idx++;
		}

		if (band.len == 0)
			continue;

		(void) frexp(band.e[band.len - 1], &fe);
		top_e = base_exp + (int64) fe;

		if (idx < n && (top_e - te[idx]) <= 212)
		{
			int64		shift = base_exp - top_e;
			int			j;

			for (j = 0; j < band.len; j++)
				band.e[j] = ttest_ldexp_safe(band.e[j], shift);
			base_exp = top_e;
			continue;
		}

		top = band.e[band.len - 1];
		if (band.len >= 2)
			top += band.e[band.len - 2];
		if (top == 0.0)
		{
			*mant_out = 0.0;
			*exp_out = 0;
			return;
		}
		*mant_out = frexp(top, &fe);
		*exp_out = (int32) (base_exp + (int64) fe);
		return;
	}
}

/*
 * Convert an exact 53-bit binary64 value (mant * 2^exp2, |mant| in [0.5, 1)
 * or mant == 0.0) to an exact PostgreSQL Numeric with ZERO %.15g truncation.
 * Returns NULL (setting escontext->error_occurred on Numeric overflow) if
 * exp2 lies outside the exact-fast power-of-2 conversion window [-4096, 20000].
 */
static Numeric
ttest_scaled_binary64_to_numeric(double mant, int64 exp2,
								 ErrorSaveContext *escontext)
{
	int			adj;
	int64		sig;
	uint64		usig;
	int64		p;
	Numeric		res;
	Numeric		base;
	uint64		steps;

	if (mant == 0.0)
		return int64_to_numeric(0);

	mant = frexp(mant, &adj);
	exp2 += (int64) adj;

	/* Extract exact 53-bit integer significand: mant * 2^exp2 == sig * 2^p */
	sig = (int64) llround(ldexp(mant, 53));
	p = exp2 - 53;

	usig = (sig < 0) ? (uint64) (-sig) : (uint64) sig;
	while ((usig & 1ULL) == 0 && usig != 0)
	{
		usig >>= 1;
		p++;
	}
	sig = (sig < 0) ? -(int64) usig : (int64) usig;

	if (p > 20000 || p < -4096)
		return NULL;

	res = int64_to_numeric(sig);
	if (p == 0)
		return res;

	if (p > 0)
	{
		base = int64_to_numeric(2);
		steps = (uint64) p;
	}
	else
	{
		base = DatumGetNumeric(DirectFunctionCall3(numeric_in,
												   CStringGetDatum("0.5"),
												   ObjectIdGetDatum(InvalidOid),
												   Int32GetDatum(-1)));
		steps = (uint64) (-p);
	}

	while (steps > 0)
	{
		if ((steps & 1ULL) != 0)
		{
			Numeric		tmp = numeric_mul_safe(res, base, (Node *) escontext);

			pfree(res);
			if (escontext->error_occurred)
			{
				pfree(base);
				return NULL;
			}
			res = tmp;
		}
		steps >>= 1;
		if (steps > 0)
		{
			Numeric		sq = numeric_mul_safe(base, base, (Node *) escontext);

			pfree(base);
			if (escontext->error_occurred)
			{
				pfree(res);
				return NULL;
			}
			base = sq;
		}
	}

	pfree(base);
	return res;
}

static Numeric
ttest_float8_exact_to_numeric(double val, ErrorSaveContext *escontext)
{
	int			e;
	double		m;

	if (val == 0.0)
		return int64_to_numeric(0);

	m = frexp(val, &e);
	return ttest_scaled_binary64_to_numeric(m, (int64) e, escontext);
}

/*
 * Convert a finite Numeric to power-of-2 normalized form:
 *   num ~= (*mant_out) * 2^(*exp2_out), with |*mant_out| in [0.5, 1.0).
 * Returns false iff num is exact zero.
 */
static bool
ttest_numeric_to_scaled(Numeric num, double *mant_out, int32 *exp2_out)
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
		elog(ERROR, "unexpected numeric scientific format in STATS_T_TEST");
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

static Numeric
ttest_text_to_numeric(Datum text_datum)
{
	text	   *t = DatumGetTextPP(text_datum);
	char	   *cstr = text_to_cstring(t);
	Numeric		num;

	num = DatumGetNumeric(DirectFunctionCall3(numeric_in,
											  CStringGetDatum(cstr),
											  ObjectIdGetDatum(InvalidOid),
											  Int32GetDatum(-1)));
	pfree(cstr);
	if ((Pointer) t != DatumGetPointer(text_datum))
		pfree(t);
	return num;
}

static Numeric
ttest_make_special_numeric(const char *lit)
{
	return DatumGetNumeric(DirectFunctionCall3(numeric_in,
											   CStringGetDatum(lit),
											   ObjectIdGetDatum(InvalidOid),
											   Int32GetDatum(-1)));
}

/* -------------------------------------------------------------------------
 * Moment state manipulation (two-band float8 mode & exact Numeric mode)
 * -------------------------------------------------------------------------
 */

static void
ttest_moments_rescale(TTestMoments * m, int32 new_exp)
{
	int64		d;

	if (new_exp == m->scale_exp)
		return;

	if (m->mean_off == 0.0 && m->m2 == 0.0)
	{
		m->scale_exp = new_exp;
		return;
	}

	d = (int64) new_exp - (int64) m->scale_exp;
	m->mean_off = ttest_ldexp_safe(m->mean_off, -d);
	if (d > 1024)
		m->m2 = 0.0;
	else if (d < -1024)
		m->m2 = (m->m2 > 0.0) ? INFINITY : 0.0;
	else
		m->m2 = ttest_ldexp_safe(m->m2, -2 * d);
	m->scale_exp = new_exp;
}

static void
ttest_moments_welford_step(TTestMoments * m, bool is_nonzero,
						   double dmant, int32 dexp)
{
	double		ds;
	double		delta;
	double		delta2;

	if (is_nonzero)
	{
		if (m->mean_off == 0.0 && m->m2 == 0.0)
			m->scale_exp = dexp;
		else if (dexp > m->scale_exp)
			ttest_moments_rescale(m, dexp);
		ds = ttest_ldexp_safe(dmant, (int64) dexp - (int64) m->scale_exp);
	}
	else
		ds = 0.0;

	m->n++;
	delta = ds - m->mean_off;
	m->mean_off += delta / (double) m->n;
	delta2 = ds - m->mean_off;
	m->m2 += delta * delta2;
	if (m->m2 < 0.0)
		m->m2 = 0.0;
}

/*
 * Accumulate one finite float8 observation (x - y) into the Welford variance
 * state without rounding away paired-difference residuals.  When both y == 0
 * and m->origin_sub == 0 (single-sample / independent-samples paths), uses
 * direct scaled subtraction; otherwise forms the exact shifted difference
 * (x - y) - (origin - origin_sub) in a two-band Shewchuk expansion so variance
 * sees the exact same paired differences as sum_x.
 */
static void
ttest_moments_add_float8_pair(TTestMoments * m, double x, double y)
{
	double		dmant;
	int32		dexp;

	if (m->n == 0)
	{
		m->n = 1;
		m->origin = (x == 0.0) ? 0.0 : x;
		m->origin_sub = (y == 0.0) ? 0.0 : y;
		m->origin_exp = 0;
		m->scale_exp = 0;
		m->mean_off = 0.0;
		m->m2 = 0.0;
		m->all_equal = true;
		return;
	}

	if (y == 0.0 && m->origin_sub == 0.0)
	{
		if (m->all_equal && x == m->origin)
		{
			m->n++;
			return;
		}
		m->all_equal = false;
		ttest_sub_scaled(x, 0, m->origin, 0, &dmant, &dexp);
		ttest_moments_welford_step(m, dmant != 0.0, dmant, dexp);
		return;
	}

	if (m->all_equal && x == m->origin && y == m->origin_sub)
	{
		m->n++;
		return;
	}

	{
		TTestExp2	diff_exp;
		bool		is_nonzero;

		memset(&diff_exp, 0, sizeof(TTestExp2));
		ttest_exp2_add_scaled(&diff_exp, x, 0);
		ttest_exp2_add_scaled(&diff_exp, -y, 0);
		ttest_exp2_add_scaled(&diff_exp, -m->origin, 0);
		ttest_exp2_add_scaled(&diff_exp, m->origin_sub, 0);

		is_nonzero = ttest_exp2_to_scaled(&diff_exp, &dmant, &dexp);
		if (!is_nonzero && m->all_equal)
		{
			m->n++;
			return;
		}

		m->all_equal = false;
		ttest_moments_welford_step(m, is_nonzero, dmant, dexp);
	}
}

static void
ttest_moments_add(TTestMoments * m, double x)
{
	if (isnan(x))
	{
		m->has_nan = true;
		return;
	}
	if (isinf(x))
	{
		m->has_inf = true;
		return;
	}

	ttest_exp2_add_scaled(&m->sum_x, x, 0);
	ttest_moments_add_float8_pair(m, x, 0.0);
}

static void
ttest_moments_add_diff(TTestMoments * m, double x, double y)
{
	if (isnan(x) || isnan(y))
	{
		m->has_nan = true;
		return;
	}
	if (isinf(x) || isinf(y))
	{
		m->has_inf = true;
		return;
	}

	/*
	 * Accumulate +x and -y separately so large cancelling terms keep
	 * residuals, and feed the same exact paired difference (x - y) into
	 * Welford variance tracking.
	 */
	ttest_exp2_add_scaled(&m->sum_x, x, 0);
	ttest_exp2_add_scaled(&m->sum_x, -y, 0);
	ttest_moments_add_float8_pair(m, x, y);
}

static void
ttest_moments_enter_scaled_fallback(TTestMoments * m)
{
	m->use_scaled_fallback = true;
	if (m->sum_off_num != NULL)
	{
		pfree(m->sum_off_num);
		m->sum_off_num = NULL;
	}
}

/*
 * Accumulate one scaled finite value (val_m * 2^val_e) into a Numeric-mode
 * moment state after Numeric overflow triggered scaled fallback.
 */
static void
ttest_moments_add_numeric_scaled_fallback(TTestMoments * m,
										  double val_m, int32 val_e)
{
	double		dmant;
	int32		dexp;

	ttest_moments_enter_scaled_fallback(m);

	if (m->n == 0)
	{
		m->n = 1;
		m->origin = val_m;
		m->origin_exp = (val_m == 0.0) ? 0 : val_e;
		m->origin_num = NULL;
		m->sum_off_num = NULL;
		m->scale_exp = 0;
		m->mean_off = 0.0;
		m->m2 = 0.0;
		m->all_equal = true;
		return;
	}

	ttest_sub_scaled(val_m, (val_m == 0.0) ? 0 : val_e,
					 m->origin, m->origin_exp, &dmant, &dexp);
	if (dmant == 0.0 && m->all_equal)
	{
		m->n++;
		return;
	}

	m->all_equal = false;
	ttest_moments_welford_step(m, dmant != 0.0, dmant, dexp);
}

static void
ttest_moments_add_numeric(TTestMoments * m, Numeric x_num,
						  MemoryContext aggcontext)
{
	ErrorSaveContext escontext = {T_ErrorSaveContext};
	Numeric		diff_num;
	double		dmant;
	int32		dexp;
	bool		is_nonzero;

	if (numeric_is_nan(x_num))
	{
		m->has_nan = true;
		return;
	}
	if (numeric_is_inf(x_num))
	{
		m->has_inf = true;
		return;
	}

	if (m->n == 0)
	{
		MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);

		m->origin_num = DatumGetNumericCopy(NumericGetDatum(x_num));
		MemoryContextSwitchTo(oldcxt);
		(void) ttest_numeric_to_scaled(x_num, &m->origin, &m->origin_exp);
		m->sum_off_num = NULL;
		m->n = 1;
		m->scale_exp = 0;
		m->mean_off = 0.0;
		m->m2 = 0.0;
		m->all_equal = true;
		m->use_scaled_fallback = false;
		return;
	}

	if (m->use_scaled_fallback)
	{
		double		xm;
		int32		xe;

		(void) ttest_numeric_to_scaled(x_num, &xm, &xe);
		ttest_moments_add_numeric_scaled_fallback(m, xm, xe);
		return;
	}

	diff_num = numeric_sub_safe(x_num, m->origin_num, (Node *) &escontext);
	if (escontext.error_occurred)
	{
		double		xm;
		int32		xe;

		(void) ttest_numeric_to_scaled(x_num, &xm, &xe);
		ttest_moments_add_numeric_scaled_fallback(m, xm, xe);
		return;
	}

	is_nonzero = ttest_numeric_to_scaled(diff_num, &dmant, &dexp);

	if (!is_nonzero && m->all_equal)
	{
		pfree(diff_num);
		m->n++;
		return;
	}

	m->all_equal = false;

	if (is_nonzero)
	{
		MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);

		if (m->sum_off_num == NULL)
			m->sum_off_num = DatumGetNumericCopy(NumericGetDatum(diff_num));
		else
		{
			ErrorSaveContext add_es = {T_ErrorSaveContext};
			Numeric		new_sum = numeric_add_safe(m->sum_off_num, diff_num,
												   (Node *) &add_es);

			if (add_es.error_occurred)
				ttest_moments_enter_scaled_fallback(m);
			else
			{
				pfree(m->sum_off_num);
				m->sum_off_num = new_sum;
			}
		}
		MemoryContextSwitchTo(oldcxt);
	}

	pfree(diff_num);
	ttest_moments_welford_step(m, is_nonzero, dmant, dexp);
}

static void
ttest_moments_add_diff_numeric(TTestMoments * m, Numeric x_num, Numeric y_num,
							   MemoryContext aggcontext)
{
	ErrorSaveContext escontext = {T_ErrorSaveContext};
	Numeric		diff_num;

	if (numeric_is_nan(x_num) || numeric_is_nan(y_num))
	{
		m->has_nan = true;
		return;
	}
	if (numeric_is_inf(x_num) || numeric_is_inf(y_num))
	{
		m->has_inf = true;
		return;
	}

	diff_num = numeric_sub_safe(x_num, y_num, (Node *) &escontext);
	if (escontext.error_occurred)
	{
		double		xm;
		int32		xe;
		double		ym;
		int32		ye;
		double		dm;
		int32		de;

		(void) ttest_numeric_to_scaled(x_num, &xm, &xe);
		(void) ttest_numeric_to_scaled(y_num, &ym, &ye);
		ttest_sub_scaled(xm, xe, ym, ye, &dm, &de);
		ttest_moments_add_numeric_scaled_fallback(m, dm, de);
		return;
	}

	ttest_moments_add_numeric(m, diff_num, aggcontext);
	pfree(diff_num);
}

/*
 * Scaled binary64 fallback mean difference (mean1 - mean2) for extreme
 * Numeric magnitudes near 10^131072 that overflow Numeric arithmetic.
 */
static void
ttest_moments_mean_diff_scaled_fallback(const TTestMoments * m1,
										const TTestMoments * m2,
										double *mant_out, int32 *exp_out)
{
	double		m_terms[4];
	int32		e_terms[4];

	m_terms[0] = m1->origin;
	e_terms[0] = m1->origin_exp;
	m_terms[1] = m1->mean_off;
	e_terms[1] = m1->scale_exp;
	m_terms[2] = -m2->origin;
	e_terms[2] = m2->origin_exp;
	m_terms[3] = -m2->mean_off;
	e_terms[3] = m2->scale_exp;

	ttest_sum_scaled_terms(m_terms, e_terms, 4, mant_out, exp_out);
}

/*
 * Exact common-denominator numerator for (mean1 - mean2) in Numeric mode:
 *   total = n2 * (n1 * (origin1 - origin2) + sum_off1) - n1 * sum_off2
 * so mean1 - mean2 = total / (n1 * n2).  Sets escontext->error_occurred and
 * returns NULL if any intermediate overflows Numeric format.
 */
static Numeric
ttest_moments_mean_diff_numeric_num(const TTestMoments * m1,
									const TTestMoments * m2,
									ErrorSaveContext *escontext)
{
	Numeric		d_orig;
	Numeric		n1_num;
	Numeric		n2_num;
	Numeric		term1;
	Numeric		num1;
	Numeric		prod1;
	Numeric		total;

	d_orig = numeric_sub_safe(m1->origin_num, m2->origin_num,
							  (Node *) escontext);
	if (escontext->error_occurred)
		return NULL;

	n1_num = int64_to_numeric(m1->n);
	n2_num = int64_to_numeric(m2->n);

	term1 = numeric_mul_safe(n1_num, d_orig, (Node *) escontext);
	pfree(d_orig);
	if (escontext->error_occurred)
	{
		pfree(n1_num);
		pfree(n2_num);
		return NULL;
	}

	if (m1->sum_off_num != NULL)
	{
		num1 = numeric_add_safe(term1, m1->sum_off_num, (Node *) escontext);
		pfree(term1);
		if (escontext->error_occurred)
		{
			pfree(n1_num);
			pfree(n2_num);
			return NULL;
		}
	}
	else
		num1 = term1;

	prod1 = numeric_mul_safe(n2_num, num1, (Node *) escontext);
	pfree(num1);
	pfree(n2_num);
	if (escontext->error_occurred)
	{
		pfree(n1_num);
		return NULL;
	}

	if (m2->sum_off_num != NULL)
	{
		Numeric		prod2 = numeric_mul_safe(n1_num, m2->sum_off_num,
											 (Node *) escontext);

		pfree(n1_num);
		if (escontext->error_occurred)
		{
			pfree(prod1);
			return NULL;
		}
		total = numeric_sub_safe(prod1, prod2, (Node *) escontext);
		pfree(prod2);
		pfree(prod1);
		if (escontext->error_occurred)
			return NULL;
	}
	else
	{
		pfree(n1_num);
		total = prod1;
	}

	return total;
}

/*
 * Exact common-denominator numerator for (mean1 - mean2) in float8 mode:
 *   *num_out = n2 * sum_x1 - n1 * sum_x2
 * so mean1 - mean2 = (*num_out) / (n1 * n2).
 */
static void
ttest_moments_mean_diff_exp_num(const TTestMoments * m1,
								const TTestMoments * m2,
								TTestExp2 * num_out)
{
	memset(num_out, 0, sizeof(TTestExp2));
	ttest_exp2_add_scaled_int64(num_out, &m1->sum_x, m2->n);
	ttest_exp2_add_scaled_int64(num_out, &m2->sum_x, -m1->n);
}

static void
ttest_moments_copy_into_cxt(TTestMoments * dst, const TTestMoments * src,
							bool is_numeric_mode, MemoryContext aggcontext)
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
}

static void
ttest_moments_combine(TTestMoments * dst, const TTestMoments * src,
					  bool is_numeric_mode, MemoryContext aggcontext)
{
	bool		has_nan = dst->has_nan || src->has_nan;
	bool		has_inf = dst->has_inf || src->has_inf;
	bool		has_exp = false;
	int32		new_exp = 0;
	double		del_m = 0.0;
	int32		del_e = 0;
	double		s_m2;
	double		delta_s;
	double		n_a;
	double		n_b;
	double		n_ab;
	int64		d_src;

	if (src->n == 0)
	{
		dst->has_nan = has_nan;
		dst->has_inf = has_inf;
		return;
	}

	if (dst->n == 0)
	{
		ttest_moments_copy_into_cxt(dst, src, is_numeric_mode, aggcontext);
		dst->has_nan = has_nan;
		dst->has_inf = has_inf;
		return;
	}

	dst->has_nan = has_nan;
	dst->has_inf = has_inf;

	if (is_numeric_mode)
	{
		bool		need_fallback = dst->use_scaled_fallback || src->use_scaled_fallback;

		if (!need_fallback)
		{
			ErrorSaveContext escontext = {T_ErrorSaveContext};
			Numeric		d_orig_num = numeric_sub_safe(src->origin_num,
													  dst->origin_num,
													  (Node *) &escontext);

			if (escontext.error_occurred)
				need_fallback = true;
			else
			{
				double		omant;
				int32		oexp;
				bool		d_orig_nz = ttest_numeric_to_scaled(d_orig_num,
																&omant, &oexp);

				if (dst->all_equal && src->all_equal && !d_orig_nz)
				{
					pfree(d_orig_num);
					dst->n += src->n;
					return;
				}

				dst->all_equal = false;

				/* Exact mean difference (mean_src - mean_dst) for Chan's M2 */
				{
					ErrorSaveContext diff_es = {T_ErrorSaveContext};
					Numeric		delta_num = ttest_moments_mean_diff_numeric_num(src, dst, &diff_es);

					if (diff_es.error_occurred)
						ttest_moments_mean_diff_scaled_fallback(src, dst, &del_m, &del_e);
					else
					{
						double		nmant;
						int32		nexp;

						if (ttest_numeric_to_scaled(delta_num, &nmant, &nexp))
							ttest_div_scaled_int64_pair(nmant, nexp, src->n, dst->n,
														&del_m, &del_e);
						pfree(delta_num);
					}
				}

				/* Update exact offset sum in dst->origin_num frame */
				if (src->sum_off_num != NULL || d_orig_nz)
				{
					MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);
					ErrorSaveContext sum_es = {T_ErrorSaveContext};
					Numeric		acc = NULL;

					if (dst->sum_off_num != NULL)
						acc = DatumGetNumericCopy(NumericGetDatum(dst->sum_off_num));

					if (src->sum_off_num != NULL)
					{
						if (acc == NULL)
							acc = DatumGetNumericCopy(NumericGetDatum(src->sum_off_num));
						else
						{
							Numeric		tmp = numeric_add_safe(acc, src->sum_off_num,
															   (Node *) &sum_es);

							pfree(acc);
							acc = sum_es.error_occurred ? NULL : tmp;
						}
					}

					if (!sum_es.error_occurred && d_orig_nz)
					{
						Numeric		n_src_num = int64_to_numeric(src->n);
						Numeric		shift_sum = numeric_mul_safe(d_orig_num, n_src_num,
																 (Node *) &sum_es);

						pfree(n_src_num);
						if (!sum_es.error_occurred)
						{
							if (acc == NULL)
								acc = shift_sum;
							else
							{
								Numeric		tmp = numeric_add_safe(acc, shift_sum,
																   (Node *) &sum_es);

								pfree(acc);
								pfree(shift_sum);
								acc = sum_es.error_occurred ? NULL : tmp;
							}
						}
						else if (acc != NULL)
						{
							pfree(acc);
							acc = NULL;
						}
					}

					if (sum_es.error_occurred)
						ttest_moments_enter_scaled_fallback(dst);
					else
					{
						if (dst->sum_off_num != NULL)
							pfree(dst->sum_off_num);
						dst->sum_off_num = acc;
					}
					MemoryContextSwitchTo(oldcxt);
				}

				pfree(d_orig_num);
			}
		}

		if (need_fallback)
		{
			ttest_moments_enter_scaled_fallback(dst);
			ttest_moments_mean_diff_scaled_fallback(src, dst, &del_m, &del_e);
			if (dst->all_equal && src->all_equal && del_m == 0.0)
			{
				dst->n += src->n;
				return;
			}
			dst->all_equal = false;
		}
	}
	else
	{
		TTestExp2	delta_num;
		double		nmant;
		int32		nexp;
		bool		delta_nz;

		/*
		 * Exact mean difference (mean_src - mean_dst) without losing paired
		 * or subnormal residuals.  When both partial states are constant,
		 * they remain constant iff this exact mean difference is zero.
		 */
		ttest_moments_mean_diff_exp_num(src, dst, &delta_num);
		delta_nz = ttest_exp2_to_scaled(&delta_num, &nmant, &nexp);

		if (dst->all_equal && src->all_equal && !delta_nz)
		{
			ttest_exp2_add_exp(&dst->sum_x, &src->sum_x);
			dst->n += src->n;
			return;
		}

		dst->all_equal = false;

		if (delta_nz)
			ttest_div_scaled_int64_pair(nmant, nexp, src->n, dst->n,
										&del_m, &del_e);

		/* Merge exact sample sums */
		ttest_exp2_add_exp(&dst->sum_x, &src->sum_x);
	}

	if (dst->mean_off != 0.0 || dst->m2 != 0.0)
	{
		new_exp = dst->scale_exp;
		has_exp = true;
	}
	if (src->mean_off != 0.0 || src->m2 != 0.0)
	{
		if (!has_exp || src->scale_exp > new_exp)
			new_exp = src->scale_exp;
		has_exp = true;
	}
	if (del_m != 0.0)
	{
		if (!has_exp || del_e > new_exp)
			new_exp = del_e;
		has_exp = true;
	}

	ttest_moments_rescale(dst, new_exp);

	d_src = (int64) new_exp - (int64) src->scale_exp;
	if (d_src > 1024)
		s_m2 = 0.0;
	else if (d_src < -1024)
		s_m2 = (src->m2 > 0.0) ? INFINITY : 0.0;
	else
		s_m2 = ttest_ldexp_safe(src->m2, -2 * d_src);

	delta_s = (del_m == 0.0) ? 0.0 :
		ttest_ldexp_safe(del_m, (int64) del_e - (int64) new_exp);

	n_a = (double) dst->n;
	n_b = (double) src->n;
	n_ab = n_a + n_b;

	dst->mean_off += delta_s * (n_b / n_ab);
	dst->m2 += s_m2 + delta_s * delta_s * ((n_a / n_ab) * n_b);
	dst->n += src->n;
	if (dst->m2 < 0.0)
		dst->m2 = 0.0;

	/* Keep |mean_off| < 1.0 across arbitrary combine trees */
	if (fabs(dst->mean_off) >= 1.0)
	{
		int			me;

		(void) frexp(fabs(dst->mean_off), &me);
		if (me > 0)
			ttest_moments_rescale(dst, dst->scale_exp + (int32) me);
	}
}

/* -------------------------------------------------------------------------
 * Serialization helpers (datumSerialize / datumRestore with header check)
 * -------------------------------------------------------------------------
 */

static void
ttest_send_datum(StringInfo buf, Datum val, bool typbyval, int16 typlen,
				 const char *what)
{
	Size		needed = datumEstimateSpace(val, false, typbyval, typlen);
	char	   *tmp;
	char	   *ptr;

	if (needed > MaxAllocSize || needed > (Size) PG_INT32_MAX)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("serialized %s too large in STATS_T_TEST", what)));

	tmp = (char *) palloc(needed);
	ptr = tmp;
	datumSerialize(val, false, typbyval, typlen, &ptr);
	Assert((Size) (ptr - tmp) == needed);

	pq_sendint32(buf, (uint32) needed);
	pq_sendbytes(buf, tmp, (int) needed);
	pfree(tmp);
}

static Datum
ttest_recv_datum(StringInfo buf, bool typbyval, const char *what)
{
	int32		len = (int32) pq_getmsgint(buf, 4);
	const char *raw;
	int			header;
	char	   *ptr;
	bool		isnull = false;
	Datum		val;

	if (len < (int32) sizeof(int))
		elog(ERROR, "invalid serialized %s length %d in STATS_T_TEST",
			 what, len);

	raw = pq_getmsgbytes(buf, len);
	memcpy(&header, raw, sizeof(int));
	if (header == -1)
	{
		if (!typbyval || len != (int32) (sizeof(int) + sizeof(Datum)))
			elog(ERROR, "invalid serialized %s payload in STATS_T_TEST", what);
	}
	else if (header > 0)
	{
		if (typbyval || header != len - (int32) sizeof(int))
			elog(ERROR, "invalid serialized %s payload in STATS_T_TEST", what);
	}
	else
		elog(ERROR, "invalid serialized %s header in STATS_T_TEST", what);

	ptr = unconstify(char *, raw);
	val = datumRestore(&ptr, &isnull);
	if (ptr != raw + len || isnull)
		elog(ERROR, "corrupt serialized %s payload in STATS_T_TEST", what);

	return val;
}

static void
ttest_moments_send(StringInfo buf, const TTestMoments * m, bool is_numeric_mode)
{
	uint8		flags = 0;

	if (m->has_nan)
		flags |= 1;
	if (m->has_inf)
		flags |= 2;
	if (m->all_equal)
		flags |= 4;
	if (is_numeric_mode)
	{
		if (m->origin_num != NULL)
			flags |= 8;
		if (m->sum_off_num != NULL)
			flags |= 16;
		if (m->use_scaled_fallback)
			flags |= 32;
	}

	pq_sendint64(buf, m->n);
	pq_sendint32(buf, (uint32) m->origin_exp);
	pq_sendfloat8(buf, m->origin);
	pq_sendint32(buf, (uint32) m->scale_exp);
	pq_sendfloat8(buf, m->mean_off);
	pq_sendfloat8(buf, m->m2);
	pq_sendbyte(buf, flags);

	if (is_numeric_mode)
	{
		if (m->origin_num != NULL)
			ttest_send_datum(buf, NumericGetDatum(m->origin_num), false, -1,
							 "origin numeric");
		if (m->sum_off_num != NULL)
			ttest_send_datum(buf, NumericGetDatum(m->sum_off_num), false, -1,
							 "offset sum numeric");
	}
	else
	{
		int			i;

		pq_sendfloat8(buf, m->origin_sub);
		pq_sendint32(buf, (uint32) m->sum_x.hi.len);
		for (i = 0; i < m->sum_x.hi.len; i++)
			pq_sendfloat8(buf, m->sum_x.hi.e[i]);
		pq_sendint32(buf, (uint32) m->sum_x.lo.len);
		for (i = 0; i < m->sum_x.lo.len; i++)
			pq_sendfloat8(buf, m->sum_x.lo.e[i]);
	}
}

static void
ttest_moments_recv(StringInfo buf, TTestMoments * m, bool is_numeric_mode)
{
	uint8		flags;

	memset(m, 0, sizeof(TTestMoments));
	m->n = pq_getmsgint64(buf);
	if (m->n < 0)
		elog(ERROR, "invalid serialized observation count in STATS_T_TEST");
	m->origin_exp = (int32) pq_getmsgint(buf, 4);
	m->origin = pq_getmsgfloat8(buf);
	m->scale_exp = (int32) pq_getmsgint(buf, 4);
	m->mean_off = pq_getmsgfloat8(buf);
	m->m2 = pq_getmsgfloat8(buf);
	flags = (uint8) pq_getmsgbyte(buf);
	m->has_nan = (flags & 1) != 0;
	m->has_inf = (flags & 2) != 0;
	m->all_equal = (flags & 4) != 0;

	if (is_numeric_mode)
	{
		m->use_scaled_fallback = (flags & 32) != 0;
		if ((flags & 8) != 0)
			m->origin_num = DatumGetNumeric(ttest_recv_datum(buf, false,
															 "origin numeric"));
		if ((flags & 16) != 0)
			m->sum_off_num = DatumGetNumeric(ttest_recv_datum(buf, false,
															  "offset sum numeric"));
		if (m->n > 0 && !m->use_scaled_fallback && m->origin_num == NULL)
			elog(ERROR, "missing serialized origin numeric in STATS_T_TEST");
	}
	else
	{
		int			i;

		m->origin_sub = pq_getmsgfloat8(buf);
		m->sum_x.hi.len = (int32) pq_getmsgint(buf, 4);
		if (m->sum_x.hi.len < 0 || m->sum_x.hi.len > TTEST_BAND_MAX)
			elog(ERROR, "invalid serialized hi-band length %d in STATS_T_TEST",
				 m->sum_x.hi.len);
		for (i = 0; i < m->sum_x.hi.len; i++)
			m->sum_x.hi.e[i] = pq_getmsgfloat8(buf);

		m->sum_x.lo.len = (int32) pq_getmsgint(buf, 4);
		if (m->sum_x.lo.len < 0 || m->sum_x.lo.len > TTEST_BAND_MAX)
			elog(ERROR, "invalid serialized lo-band length %d in STATS_T_TEST",
				 m->sum_x.lo.len);
		for (i = 0; i < m->sum_x.lo.len; i++)
			m->sum_x.lo.e[i] = pq_getmsgfloat8(buf);
	}
}

/* -------------------------------------------------------------------------
 * Student's t regularized incomplete beta evaluation & result formatting
 * -------------------------------------------------------------------------
 */

/*
 * Log of Beta(a, 1/2) = lgamma(a) + 0.5*log(pi) - lgamma(a + 0.5).
 * Uses Stirling's asymptotic expansion for large a to eliminate catastrophic
 * cancellation between lgamma(a) and lgamma(a + 0.5).
 */
static double
log_beta_half(double a)
{
	if (a > 1000.0)
	{
		double		inv_a = 1.0 / a;
		double		inv_a2 = inv_a * inv_a;

		return 0.5 * log(M_PI / a) +
			inv_a * (0.125 - inv_a2 * (1.0 / 192.0 - inv_a2 / 640.0));
	}
	return lgamma(a) + 0.5 * log(M_PI) - lgamma(a + 0.5);
}

/*
 * Modified Lentz continued fraction for regularized incomplete beta I_x(a, b).
 */
static double
betacf(double a, double b, double x)
{
	const int	maxit = 500;
	const double eps = 1.0e-15;
	const double fpmin = 1.0e-300;
	double		qab = a + b;
	double		qap = a + 1.0;
	double		qam = a - 1.0;
	double		c = 1.0;
	double		d = 1.0 - qab * x / qap;
	double		h;
	int			m;

	if (fabs(d) < fpmin)
		d = fpmin;
	d = 1.0 / d;
	h = d;

	for (m = 1; m <= maxit; m++)
	{
		int			m2 = 2 * m;
		double		dm = (double) m;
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
 * Exact leading-term Student's t far-tail probability for r = |t|/sqrt(df)
 * >= 2^44 (~1.76e13) and df < 1e5, where df/r^2 < 3.3e-22 << DBL_EPSILON
 * and I_{1/(1+r^2)}(df/2, 1/2) = r^(-df) / (a * B(a, 1/2)) * (1 + O(1e-21)).
 * Evaluates in base-2 log space so both huge finite |t| (e.g. 1e200) and
 * float8-overflowing |t| (e.g. 1e310) preserve representable normal and
 * subnormal probabilities for integer and fractional Welch degrees of freedom.
 */
static double
student_t_far_tail_p(double log2_r, double df, bool one_sided_upper)
{
	double		a = 0.5 * df;
	double		log2_p;
	double		k_d;

	log2_p = -df * log2_r - (log(a) + log_beta_half(a)) / M_LN2;
	if (one_sided_upper)
		log2_p -= 1.0;

	k_d = floor(log2_p);
	if (k_d < -1075.0)
		return 0.0;

	return ttest_ldexp_safe(exp2(log2_p - k_d), (int64) k_d);
}

/*
 * Two-sided p-value P(|T_df| >= |t|) = I_{df / (df + t^2)}(df / 2, 1 / 2).
 */
static double
student_t_two_sided_p(double t_stat, double df)
{
	double		at;
	double		r;
	double		x;
	double		one_minus_x;
	double		a;
	double		b;
	double		log_x;
	double		log_1mx;
	double		log_bt;
	double		bt;
	double		p;

	if (isinf(t_stat))
		return 0.0;

	at = fabs(t_stat);
	if (at == 0.0)
		return 1.0;

	/* Exact closed forms for df = 1 (Cauchy), df = 2, and asymptotic normal */
	if (df >= 1.0e12)
		return erfc(at / M_SQRT2);

	/*
	 * For large df (>= 1e5), Hill's (1970) Algorithm 395 expansion achieves
	 * ~15-digit accuracy in O(1) time without continued-fraction slowness or
	 * cancellation when x = df / (df + t^2) is very close to 1.
	 */
	if (df >= 1.0e5)
	{
		double		r_lg = at / sqrt(df);
		double		a_lg;
		double		b_lg;
		double		y;

		if (r_lg > 1.0)
			return 0.0;
		a_lg = df - 0.5;
		y = a_lg * log1p(r_lg * r_lg);
		if (y > 1600.0)
			return 0.0;
		b_lg = 48.0 * a_lg * a_lg;
		y = (((((-0.4 * y - 3.3) * y - 24.0) * y - 85.5) /
			  (0.8 * y * y + 100.0 + b_lg) + y + 3.0) / b_lg + 1.0) *
			sqrt(y);
		return erfc(y / M_SQRT2);
	}

	if (df == 1.0)
	{
		if (at > 1.0)
			return (2.0 / M_PI) * atan(1.0 / at);
		return 1.0 - (2.0 / M_PI) * atan(at);
	}

	if (df == 2.0)
	{
		if (at >= 1.0e8)
		{
			double		u = 1.0 / at;
			double		r2 = sqrt(1.0 + 2.0 * u * u);

			return (u / r2) * ((2.0 * u) / (r2 + 1.0));
		}
		else
		{
			double		s = hypot(at, M_SQRT2);

			return 2.0 / (s * (s + at));
		}
	}

	r = at / sqrt(df);
	if (r > 1.0e14)
		return student_t_far_tail_p(log2(r), df, false);

	if (r >= 1.0)
	{
		double		inv_r2 = 1.0 / (r * r);

		x = inv_r2 / (1.0 + inv_r2);
		one_minus_x = 1.0 / (1.0 + inv_r2);
	}
	else
	{
		double		r2 = r * r;

		one_minus_x = r2 / (1.0 + r2);
		x = 1.0 / (1.0 + r2);
	}

	if (x <= 0.0)
		return 0.0;
	if (one_minus_x <= 0.0)
		return 1.0;

	a = 0.5 * df;
	b = 0.5;
	log_x = (one_minus_x < 0.5) ? log1p(-one_minus_x) : log(x);
	log_1mx = (x < 0.5) ? log1p(-x) : log(one_minus_x);
	log_bt = a * log_x + b * log_1mx - log_beta_half(a);

	if (log_bt < -745.0)
		bt = 0.0;
	else
		bt = exp(log_bt);

	if (one_minus_x > (b + 1.0) / (a + b + 2.0))
		p = bt * betacf(a, b, x) / a;
	else
		p = 1.0 - bt * betacf(b, a, one_minus_x) / b;

	if (p < 0.0)
		p = 0.0;
	else if (p > 1.0)
		p = 1.0;

	return p;
}

/*
 * Scaled two-sided p-value for t = t_mant * 2^t_exp (t_mant == 0 means t = 0).
 * Retains representable normal and subnormal tail probabilities for both
 * Cauchy (df = 1) and arbitrary fractional Welch degrees of freedom even when
 * |t| is huge (e.g. 1e200) or overflows float8 (e.g. 1e310).
 */
static double
student_t_two_sided_p_scaled(double t_mant, int64 t_exp, double df)
{
	double		t_stat;

	if (t_mant == 0.0)
		return 1.0;

	if (df < 1.0e5 && df != 1.0 && df != 2.0)
	{
		double		log2_r = log2(fabs(t_mant)) + (double) t_exp - 0.5 * log2(df);

		if (log2_r > 44.0)
			return student_t_far_tail_p(log2_r, df, false);
	}

	t_stat = ttest_ldexp_safe(t_mant, t_exp);
	if (isinf(t_stat))
	{
		if (df == 1.0)
			return ttest_ldexp_safe((2.0 / M_PI) / fabs(t_mant), -t_exp);
		if (df == 2.0)
			return ttest_ldexp_safe(1.0 / (t_mant * t_mant), -2 * t_exp);
		return 0.0;
	}

	return student_t_two_sided_p(t_stat, df);
}

/*
 * Upper-tail one-sided p-value P(T_df >= t) from scaled t = t_mant * 2^t_exp.
 */
static double
student_t_one_sided_p_scaled(double t_mant, int64 t_exp, double df)
{
	double		p2;

	if (t_mant > 0.0)
	{
		if (df == 1.0 && isinf(ttest_ldexp_safe(t_mant, t_exp)))
			return ttest_ldexp_safe((1.0 / M_PI) / fabs(t_mant), -t_exp);

		if (df < 1.0e5 && df != 1.0 && df != 2.0)
		{
			double		log2_r = log2(fabs(t_mant)) + (double) t_exp - 0.5 * log2(df);

			if (log2_r > 44.0)
				return student_t_far_tail_p(log2_r, df, true);
		}
	}

	p2 = student_t_two_sided_p_scaled(t_mant, t_exp, df);
	if (t_mant >= 0.0)
		return 0.5 * p2;
	return 1.0 - 0.5 * p2;
}

static TTestReturnKind
parse_ttest_return_kind(const text *ret_text, bool has_high_arg)
{
	char	   *str;
	TTestReturnKind kind;

	str = text_to_cstring(ret_text);

	if (strcmp(str, "TWO_SIDED_SIG") == 0)
		kind = TTEST_RET_TWO_SIDED_SIG;
	else if (strcmp(str, "ONE_SIDED_SIG") == 0)
		kind = TTEST_RET_ONE_SIDED_SIG;
	else if (strcmp(str, "STATISTIC") == 0)
		kind = TTEST_RET_STATISTIC;
	else if (strcmp(str, "DF") == 0)
		kind = TTEST_RET_DF;
	else
	{
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid return value \"%s\" for STATS_T_TEST", str),
				 errhint("Valid values are 'STATISTIC', 'DF', 'ONE_SIDED_SIG', and 'TWO_SIDED_SIG'.")));
	}

	pfree(str);

	if (has_high_arg &&
		kind != TTEST_RET_STATISTIC &&
		kind != TTEST_RET_ONE_SIDED_SIG)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("fourth argument (high group value) is only valid for 'STATISTIC' and 'ONE_SIDED_SIG'")));

	return kind;
}

static void
check_ttest_return_kind_consistent(TTestReturnKind * dst, TTestReturnKind incoming)
{
	if (*dst == TTEST_RET_UNSET)
		*dst = incoming;
	else if (*dst != incoming)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("return_value argument in STATS_T_TEST must be constant across rows")));
}

static inline Datum
ttest_float8_to_number(double val)
{
	if (val == 0.0)
		val = 0.0;				/* normalize -0.0 to +0.0 */
	if (isfinite(val) && trunc(val) == val &&
		val >= -9223372036854775808.0 && val < 9223372036854775808.0)
		return NumericGetDatum(int64_to_numeric((int64) val));
	return DirectFunctionCall1(float8_numeric, Float8GetDatum(val));
}

/*
 * Divide num by denom in Numeric arithmetic while guaranteeing at least 16
 * fractional digits even when the quotient has >= 16 integer digits (where
 * select_div_scale() would otherwise choose rscale = 0 and round away the
 * fractional part, e.g. 18446744073709551619 / 3).  Callers trim trailing
 * fractional zeros with numeric_trim_scale().
 */
static Numeric
ttest_numeric_div_min_scale(Numeric num, Numeric denom,
							ErrorSaveContext *escontext)
{
	Numeric		zero16;
	Numeric		num_scaled;
	Numeric		q;

	zero16 = DatumGetNumeric(DirectFunctionCall3(numeric_in,
												 CStringGetDatum("0.0000000000000000"),
												 ObjectIdGetDatum(InvalidOid),
												 Int32GetDatum(-1)));
	num_scaled = numeric_add_safe(num, zero16, (Node *) escontext);
	pfree(zero16);
	if (escontext->error_occurred)
		return NULL;

	q = numeric_div_safe(num_scaled, denom, (Node *) escontext);
	pfree(num_scaled);
	if (escontext->error_occurred)
		return NULL;

	return q;
}

/*
 * Format STATISTIC = num / denom from a two-band Shewchuk expansion using
 * exact binary64-to-Numeric conversion (never routing intermediate binary64
 * values through float8_numeric()'s %.15g rounding).  Cancels the common
 * power-of-2 factor 2^denom_e before conversion so extreme-magnitude inputs
 * (1e308 or 1e-320) stay compact and exact.  Falls back to scaled float8 only
 * when the quotient exponent exceeds the exact Numeric window.
 */
static Datum
ttest_exp2_div_to_number(const TTestExp2 * num, double denom_m, int64 denom_e)
{
	double		m1;
	int64		e1;
	bool		has2;
	double		m2;
	int64		e2;
	int64		q_e1;
	int64		q_e2;
	ErrorSaveContext escontext = {T_ErrorSaveContext};
	Numeric		n1;
	Numeric		n_sum;
	Numeric		d_num;
	Numeric		q;
	Datum		trimmed;

	if (!ttest_exp2_top_two_limbs(num, &m1, &e1, &has2, &m2, &e2))
		return ttest_float8_to_number(0.0);

	q_e1 = e1 - denom_e;
	q_e2 = e2 - denom_e;

	n1 = ttest_scaled_binary64_to_numeric(m1, q_e1, &escontext);
	if (n1 != NULL && !escontext.error_occurred)
	{
		n_sum = n1;
		if (has2 && (e1 - e2) <= 128)
		{
			Numeric		n2 = ttest_scaled_binary64_to_numeric(m2, q_e2, &escontext);

			if (n2 != NULL && !escontext.error_occurred)
			{
				Numeric		tmp = numeric_add_safe(n1, n2, (Node *) &escontext);

				pfree(n2);
				if (!escontext.error_occurred)
				{
					pfree(n1);
					n_sum = tmp;
				}
			}
			else if (n2 != NULL)
				pfree(n2);
		}

		if (!escontext.error_occurred)
		{
			d_num = ttest_scaled_binary64_to_numeric(denom_m, 0, &escontext);
			if (d_num != NULL && !escontext.error_occurred)
			{
				q = ttest_numeric_div_min_scale(n_sum, d_num, &escontext);
				pfree(d_num);
				pfree(n_sum);
				if (q != NULL && !escontext.error_occurred)
				{
					trimmed = DirectFunctionCall1(numeric_trim_scale,
												  NumericGetDatum(q));
					pfree(q);
					return trimmed;
				}
				return ttest_float8_to_number(ttest_ldexp_safe(m1 / denom_m,
															   q_e1));
			}
			if (d_num != NULL)
				pfree(d_num);
		}
		pfree(n_sum);
	}
	else if (n1 != NULL)
		pfree(n1);

	return ttest_float8_to_number(ttest_ldexp_safe(m1 / denom_m, q_e1));
}

/* Packed Numeric uses fourteen bits for its fractional scale. */
#define TTEST_NUMERIC_STORAGE_SCALE 16383

static Numeric
ttest_make_pow10_numeric(int exp10)
{
	char		buf[32];

	snprintf(buf, sizeof(buf), "1e%d", exp10);
	return DatumGetNumeric(DirectFunctionCall3(numeric_in,
											   CStringGetDatum(buf),
											   ObjectIdGetDatum(InvalidOid),
											   Int32GetDatum(-1)));
}

/*
 * Convert a scaled nonzero binary64 value (mant * 2^exp2) that underflows
 * float8 into Numeric, rounding at the maximum packed fractional scale
 * after conversion of the binary exponent to a decimal exponent.
 */
static Datum
ttest_scaled_float_to_numeric_sci(double mant, int64 exp2)
{
	/* Split log10(2) into exact 26-bit high part + residual for large exp2 */
	const double log10_2_hi = 20201781.0 / 67108864.0;
	const double log10_2_lo = 0.30102999566398119521373889472449 - log10_2_hi;
	double		log10_val;
	int64		e10;
	double		frac;
	double		m10;
	char		buf[64];
	Numeric		num;
	Datum		trimmed;

	log10_val = log10(fabs(mant)) + (double) exp2 * log10_2_hi +
		(double) exp2 * log10_2_lo;
	e10 = (int64) floor(log10_val);
	frac = log10_val - (double) e10;
	m10 = pow(10.0, frac);
	if (m10 >= 10.0)
	{
		m10 *= 0.1;
		e10++;
	}
	if (mant < 0.0)
		m10 = -m10;

	/*
	 * Build the mantissa and the decimal scale separately. numeric_in would
	 * reject a mantissa with 16 fraction digits and exponent -16383, even
	 * when the rounded product still fits. numeric_mul rounds at that limit.
	 */
	if (e10 < -TTEST_NUMERIC_STORAGE_SCALE - 1)
		return NumericGetDatum(int64_to_numeric(0));
	if (e10 == -TTEST_NUMERIC_STORAGE_SCALE - 1)
	{
		m10 *= 0.1;
		e10++;
	}
	snprintf(buf, sizeof(buf), "%.17g", m10);
	num = DatumGetNumeric(DirectFunctionCall3(numeric_in, CStringGetDatum(buf),
								ObjectIdGetDatum(InvalidOid), Int32GetDatum(-1)));
	{
		Numeric		power10 = ttest_make_pow10_numeric((int) e10);
		Numeric		product = numeric_mul_safe(num, power10, NULL);

		trimmed = DirectFunctionCall1(numeric_trim_scale, NumericGetDatum(product));
		pfree(product);
		pfree(power10);
		pfree(num);
	}
	return trimmed;
}

/*
 * Format STATISTIC = num / denom from an exact Numeric numerator.  When
 * exact_denom != NULL (e.g. n == 2 where n * SE == |sum_off_num|), divides in
 * pure Numeric arithmetic; otherwise converts the exact 53-bit binary64
 * denominator (denom_m * 2^denom_e) to Numeric without %.15g truncation.
 *
 * When the quotient magnitude lies below the standard division scale (where select_div_scale()'s
 * NUMERIC_MAX_DISPLAY_SCALE = 1000 clamp would round tiny nonzero statistics
 * such as -1e-1001 to zero) but within Numeric's fractional scale limit
 * (up to 16383 fractional digits), rescales by an exact power of 10 before dividing and rescales
 * the trimmed quotient back via numeric_mul_safe().
 */
static Datum
ttest_numeric_div_to_number(Numeric num, double denom_m, int64 denom_e,
							Numeric exact_denom)
{
	double		nmant;
	int32		nexp;
	int64		q_exp2;
	int64		q10;
	ErrorSaveContext escontext = {T_ErrorSaveContext};
	Numeric		d_num = NULL;
	bool		free_d = false;
	Numeric		q = NULL;
	Datum		trimmed;

	if (!ttest_numeric_to_scaled(num, &nmant, &nexp))
		return ttest_float8_to_number(0.0);

	q_exp2 = (int64) nexp - denom_e;
	q10 = (int64) floor((double) q_exp2 * 0.3010299956639812);

	if (exact_denom != NULL)
		d_num = exact_denom;
	else
	{
		d_num = ttest_scaled_binary64_to_numeric(denom_m, denom_e, &escontext);
		free_d = (d_num != NULL);
	}

	if (d_num != NULL && !escontext.error_occurred)
	{
		if (q10 < -(NUMERIC_MAX_DISPLAY_SCALE - 32))
		{
			/*
			 * Shift only the numerator. Leave eight decimal orders of
			 * headroom below the denominator so the intermediate cannot
			 * overflow even when the denominator is near Numeric's limit.
			 * Multiplying back rounds only at the true storage scale.
			 */
			int			shift = (int) Min(-q10 - 8, TTEST_NUMERIC_STORAGE_SCALE);
			Numeric		up = ttest_make_pow10_numeric(shift);
			Numeric		down = ttest_make_pow10_numeric(-shift);
			Numeric		shifted = numeric_mul_safe(num, up, (Node *) &escontext);

			if (!escontext.error_occurred)
			{
				Numeric		mid = ttest_numeric_div_min_scale(shifted, d_num,
														  &escontext);

				if (!escontext.error_occurred)
				{
					q = numeric_mul_safe(mid, down, (Node *) &escontext);
					pfree(mid);
				}
				pfree(shifted);
			}
			pfree(up);
			pfree(down);
		}
		else
			q = ttest_numeric_div_min_scale(num, d_num, &escontext);

		if (free_d)
			pfree(d_num);
		if (q != NULL && !escontext.error_occurred)
		{
			trimmed = DirectFunctionCall1(numeric_trim_scale, NumericGetDatum(q));
			pfree(q);
			return trimmed;
		}
	}
	else if (free_d)
		pfree(d_num);

	{
		int			qfe;
		double		qm = frexp(nmant / denom_m, &qfe);
		int64		qe = q_exp2 + (int64) qfe;

		if (q10 < -300)
			return ttest_scaled_float_to_numeric_sci(qm, qe);

		return ttest_float8_to_number(ttest_ldexp_safe(qm, qe));
	}
}

static Datum
ttest_finish_result_scaled(TTestReturnKind ret_kind,
						   double t_mant, int64 t_exp,
						   double df, bool *isnull)
{
	*isnull = false;

	switch (ret_kind)
	{
		case TTEST_RET_DF:
			return ttest_float8_to_number(df);
		case TTEST_RET_STATISTIC:
			if (t_mant != 0.0)
			{
				int64		q10 = (int64) floor((double) t_exp * 0.3010299956639812);

				if (q10 < -300)
					return ttest_scaled_float_to_numeric_sci(t_mant, t_exp);
			}
			return ttest_float8_to_number(ttest_ldexp_safe(t_mant, t_exp));
		case TTEST_RET_ONE_SIDED_SIG:
			return ttest_float8_to_number(student_t_one_sided_p_scaled(t_mant,
																	   t_exp,
																	   df));
		case TTEST_RET_TWO_SIDED_SIG:
		case TTEST_RET_UNSET:
			return ttest_float8_to_number(student_t_two_sided_p_scaled(t_mant,
																	   t_exp,
																	   df));
	}

	*isnull = true;
	return (Datum) 0;
}

/* -------------------------------------------------------------------------
 * STATS_T_TEST_ONE & STATS_T_TEST_PAIRED
 * -------------------------------------------------------------------------
 */

static TTestOneState *
get_or_init_ttest_one_state(FunctionCallInfo fcinfo, bool is_numeric_mode,
							MemoryContext *aggcxt_out)
{
	MemoryContext aggcontext;
	TTestOneState *state;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "aggregate function called in non-aggregate context");

	if (aggcxt_out != NULL)
		*aggcxt_out = aggcontext;

	if (PG_ARGISNULL(0))
	{
		state = (TTestOneState *) MemoryContextAllocZero(aggcontext,
														 sizeof(TTestOneState));
		state->is_numeric_mode = is_numeric_mode;
		return state;
	}

	return (TTestOneState *) PG_GETARG_POINTER(0);
}

static void
record_ttest_mu0(TTestOneState * state, bool isnull, double mu0)
{
	if (!state->has_mu0)
	{
		state->has_mu0 = true;
		state->mu0_is_null = isnull;
		state->mu0 = isnull ? 0.0 : mu0;
		return;
	}

	if (state->mu0_is_null != isnull)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("constant mean argument in STATS_T_TEST_ONE must be constant across rows")));

	if (!isnull)
	{
		if (isnan(state->mu0) != isnan(mu0) ||
			(!isnan(mu0) && state->mu0 != mu0))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("constant mean argument in STATS_T_TEST_ONE must be constant across rows")));
	}
}

static void
record_ttest_mu0_num(TTestOneState * state, bool isnull, Numeric mu0,
					 MemoryContext aggcontext)
{
	if (!state->has_mu0)
	{
		state->has_mu0 = true;
		state->mu0_is_null = isnull;
		if (!isnull && mu0 != NULL)
		{
			MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);

			state->mu0_num = DatumGetNumericCopy(NumericGetDatum(mu0));
			MemoryContextSwitchTo(oldcxt);
			state->mu0_is_nan = numeric_is_nan(mu0);
			state->mu0_is_inf = numeric_is_inf(mu0);
		}
		else
		{
			state->mu0_num = NULL;
			state->mu0_is_nan = false;
			state->mu0_is_inf = false;
		}
		return;
	}

	if (state->mu0_is_null != isnull)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("constant mean argument in STATS_T_TEST_ONE must be constant across rows")));

	if (!isnull)
	{
		Numeric		lhs = state->mu0_num;
		Numeric		rhs = mu0;
		Numeric		zero = NULL;
		int32		cmp;

		if (lhs == NULL && rhs == NULL)
			return;
		if (lhs == NULL || rhs == NULL)
		{
			zero = int64_to_numeric(0);
			if (lhs == NULL)
				lhs = zero;
			if (rhs == NULL)
				rhs = zero;
		}
		cmp = DatumGetInt32(DirectFunctionCall2(numeric_cmp,
												NumericGetDatum(lhs),
												NumericGetDatum(rhs)));
		if (zero != NULL)
			pfree(zero);
		if (cmp != 0)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("constant mean argument in STATS_T_TEST_ONE must be constant across rows")));
	}
}

/*
 * Convert a concrete overload measurement argument (FLOAT8OID, INT8OID,
 * NUMBEROID, NUMERICOID, or TEXTOID) to exact Numeric without %.15g loss.
 * Preserves NaN/+Infinity/-Infinity as special Numeric values so both
 * observation handling and constant-mu0 checks remain exact.
 */
static Numeric
ttest_concrete_arg_to_numeric(FunctionCallInfo fcinfo, int argno,
							  bool *needs_free)
{
	Oid			raw_type = get_fn_expr_argtype(fcinfo->flinfo, argno);
	Oid			base_type;
	Datum		val = PG_GETARG_DATUM(argno);

	if (!OidIsValid(raw_type))
		elog(ERROR, "could not determine measurement argument type");

	base_type = getBaseType(raw_type);

	switch (base_type)
	{
		case NUMBEROID:
		case NUMERICOID:
			{
				Numeric		num = DatumGetNumeric(val);

				*needs_free = ((Pointer) num != DatumGetPointer(val));
				return num;
			}

		case INT8OID:
			*needs_free = true;
			return int64_to_numeric(DatumGetInt64(val));

		case FLOAT8OID:
			{
				double		d = DatumGetFloat8(val);

				*needs_free = true;
				if (isnan(d))
					return ttest_make_special_numeric("NaN");
				if (isinf(d))
					return ttest_make_special_numeric((d > 0.0) ? "Infinity" : "-Infinity");
				else
				{
					ErrorSaveContext escontext = {T_ErrorSaveContext};
					Numeric		num = ttest_float8_exact_to_numeric(d, &escontext);

					if (num == NULL || escontext.error_occurred)
						return DatumGetNumeric(DirectFunctionCall1(float8_numeric,
																   Float8GetDatum(d)));
					return num;
				}
			}

		case TEXTOID:
			*needs_free = true;
			return ttest_text_to_numeric(val);

		default:
			elog(ERROR, "unexpected concrete measurement type %u in STATS_T_TEST",
				 base_type);
			*needs_free = false;
			return NULL;
	}
}

static TTestReturnKind
ttest_get_arg3_kind(FunctionCallInfo fcinfo, const char *fn_name)
{
	text	   *ret_arg;
	TTestReturnKind kind;

	if (PG_ARGISNULL(3))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("return_value argument in %s cannot be NULL", fn_name)));

	ret_arg = PG_GETARG_TEXT_PP(3);
	kind = parse_ttest_return_kind(ret_arg, false);
	PG_FREE_IF_COPY(ret_arg, 3);
	return kind;
}

Datum
ora_stats_ttest_one_transfn1(PG_FUNCTION_ARGS)
{
	TTestOneState *state = get_or_init_ttest_one_state(fcinfo, false, NULL);

	check_ttest_return_kind_consistent(&state->ret_kind, TTEST_RET_TWO_SIDED_SIG);
	record_ttest_mu0(state, false, 0.0);

	if (!PG_ARGISNULL(1))
		ttest_moments_add(&state->m, PG_GETARG_FLOAT8(1));

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ttest_one_num_transfn1(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext;
	TTestOneState *state = get_or_init_ttest_one_state(fcinfo, true, &aggcontext);

	check_ttest_return_kind_consistent(&state->ret_kind, TTEST_RET_TWO_SIDED_SIG);
	record_ttest_mu0_num(state, false, NULL, aggcontext);

	if (!PG_ARGISNULL(1))
	{
		Numeric		x = PG_GETARG_NUMERIC(1);

		ttest_moments_add_numeric(&state->m, x, aggcontext);
		PG_FREE_IF_COPY(x, 1);
	}

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ttest_one_int8_transfn1(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext;
	TTestOneState *state = get_or_init_ttest_one_state(fcinfo, true, &aggcontext);

	check_ttest_return_kind_consistent(&state->ret_kind, TTEST_RET_TWO_SIDED_SIG);
	record_ttest_mu0_num(state, false, NULL, aggcontext);

	if (!PG_ARGISNULL(1))
	{
		Numeric		x = int64_to_numeric(PG_GETARG_INT64(1));

		ttest_moments_add_numeric(&state->m, x, aggcontext);
		pfree(x);
	}

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ttest_one_text_transfn1(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext;
	TTestOneState *state = get_or_init_ttest_one_state(fcinfo, true, &aggcontext);

	check_ttest_return_kind_consistent(&state->ret_kind, TTEST_RET_TWO_SIDED_SIG);
	record_ttest_mu0_num(state, false, NULL, aggcontext);

	if (!PG_ARGISNULL(1))
	{
		Numeric		x = ttest_text_to_numeric(PG_GETARG_DATUM(1));

		ttest_moments_add_numeric(&state->m, x, aggcontext);
		pfree(x);
	}

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ttest_one_transfn2(PG_FUNCTION_ARGS)
{
	TTestOneState *state = get_or_init_ttest_one_state(fcinfo, false, NULL);

	check_ttest_return_kind_consistent(&state->ret_kind, TTEST_RET_TWO_SIDED_SIG);
	record_ttest_mu0(state, PG_ARGISNULL(2),
					 PG_ARGISNULL(2) ? 0.0 : PG_GETARG_FLOAT8(2));

	if (!PG_ARGISNULL(1))
		ttest_moments_add(&state->m, PG_GETARG_FLOAT8(1));

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ttest_one_transfn3(PG_FUNCTION_ARGS)
{
	TTestOneState *state = get_or_init_ttest_one_state(fcinfo, false, NULL);
	TTestReturnKind kind = ttest_get_arg3_kind(fcinfo, "STATS_T_TEST_ONE");

	check_ttest_return_kind_consistent(&state->ret_kind, kind);
	record_ttest_mu0(state, PG_ARGISNULL(2),
					 PG_ARGISNULL(2) ? 0.0 : PG_GETARG_FLOAT8(2));

	if (!PG_ARGISNULL(1))
		ttest_moments_add(&state->m, PG_GETARG_FLOAT8(1));

	PG_RETURN_POINTER(state);
}

static Datum
ttest_one_num_transfn_common(FunctionCallInfo fcinfo, TTestReturnKind kind)
{
	MemoryContext aggcontext;
	TTestOneState *state = get_or_init_ttest_one_state(fcinfo, true, &aggcontext);

	check_ttest_return_kind_consistent(&state->ret_kind, kind);

	if (PG_ARGISNULL(2))
		record_ttest_mu0_num(state, true, NULL, aggcontext);
	else
	{
		bool		free_mu0 = false;
		Numeric		mu0 = ttest_concrete_arg_to_numeric(fcinfo, 2, &free_mu0);

		record_ttest_mu0_num(state, false, mu0, aggcontext);
		if (free_mu0)
			pfree(mu0);
	}

	if (!PG_ARGISNULL(1))
	{
		bool		free_x = false;
		Numeric		x = ttest_concrete_arg_to_numeric(fcinfo, 1, &free_x);

		ttest_moments_add_numeric(&state->m, x, aggcontext);
		if (free_x)
			pfree(x);
	}

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ttest_one_num_transfn2(PG_FUNCTION_ARGS)
{
	return ttest_one_num_transfn_common(fcinfo, TTEST_RET_TWO_SIDED_SIG);
}

Datum
ora_stats_ttest_one_num_transfn3(PG_FUNCTION_ARGS)
{
	TTestReturnKind kind = ttest_get_arg3_kind(fcinfo, "STATS_T_TEST_ONE");

	return ttest_one_num_transfn_common(fcinfo, kind);
}

Datum
ora_stats_ttest_paired_transfn2(PG_FUNCTION_ARGS)
{
	TTestOneState *state = get_or_init_ttest_one_state(fcinfo, false, NULL);

	check_ttest_return_kind_consistent(&state->ret_kind, TTEST_RET_TWO_SIDED_SIG);
	record_ttest_mu0(state, false, 0.0);

	if (!PG_ARGISNULL(1) && !PG_ARGISNULL(2))
		ttest_moments_add_diff(&state->m,
							   PG_GETARG_FLOAT8(1),
							   PG_GETARG_FLOAT8(2));

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ttest_paired_transfn3(PG_FUNCTION_ARGS)
{
	TTestOneState *state = get_or_init_ttest_one_state(fcinfo, false, NULL);
	TTestReturnKind kind = ttest_get_arg3_kind(fcinfo, "STATS_T_TEST_PAIRED");

	check_ttest_return_kind_consistent(&state->ret_kind, kind);
	record_ttest_mu0(state, false, 0.0);

	if (!PG_ARGISNULL(1) && !PG_ARGISNULL(2))
		ttest_moments_add_diff(&state->m,
							   PG_GETARG_FLOAT8(1),
							   PG_GETARG_FLOAT8(2));

	PG_RETURN_POINTER(state);
}

static Datum
ttest_paired_num_transfn_common(FunctionCallInfo fcinfo, TTestReturnKind kind)
{
	MemoryContext aggcontext;
	TTestOneState *state = get_or_init_ttest_one_state(fcinfo, true, &aggcontext);

	check_ttest_return_kind_consistent(&state->ret_kind, kind);
	record_ttest_mu0_num(state, false, NULL, aggcontext);

	if (!PG_ARGISNULL(1) && !PG_ARGISNULL(2))
	{
		bool		free_x = false;
		bool		free_y = false;
		Numeric		x = ttest_concrete_arg_to_numeric(fcinfo, 1, &free_x);
		Numeric		y = ttest_concrete_arg_to_numeric(fcinfo, 2, &free_y);

		ttest_moments_add_diff_numeric(&state->m, x, y, aggcontext);
		if (free_x)
			pfree(x);
		if (free_y)
			pfree(y);
	}

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ttest_paired_num_transfn2(PG_FUNCTION_ARGS)
{
	return ttest_paired_num_transfn_common(fcinfo, TTEST_RET_TWO_SIDED_SIG);
}

Datum
ora_stats_ttest_paired_num_transfn3(PG_FUNCTION_ARGS)
{
	TTestReturnKind kind = ttest_get_arg3_kind(fcinfo, "STATS_T_TEST_PAIRED");

	return ttest_paired_num_transfn_common(fcinfo, kind);
}

Datum
ora_stats_ttest_one_combine(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext;
	TTestOneState *state1;
	TTestOneState *state2;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "aggregate function called in non-aggregate context");

	state1 = PG_ARGISNULL(0) ? NULL : (TTestOneState *) PG_GETARG_POINTER(0);
	state2 = PG_ARGISNULL(1) ? NULL : (TTestOneState *) PG_GETARG_POINTER(1);

	if (state2 == NULL)
	{
		if (state1 == NULL)
			PG_RETURN_NULL();
		PG_RETURN_POINTER(state1);
	}

	if (state1 == NULL)
	{
		state1 = (TTestOneState *) MemoryContextAllocZero(aggcontext,
														  sizeof(TTestOneState));
		state1->ret_kind = state2->ret_kind;
		state1->is_numeric_mode = state2->is_numeric_mode;
		state1->has_mu0 = state2->has_mu0;
		state1->mu0_is_null = state2->mu0_is_null;
		state1->mu0_is_nan = state2->mu0_is_nan;
		state1->mu0_is_inf = state2->mu0_is_inf;
		state1->mu0 = state2->mu0;
		if (state2->is_numeric_mode && state2->mu0_num != NULL)
		{
			MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);

			state1->mu0_num = DatumGetNumericCopy(NumericGetDatum(state2->mu0_num));
			MemoryContextSwitchTo(oldcxt);
		}
		ttest_moments_copy_into_cxt(&state1->m, &state2->m,
									state2->is_numeric_mode, aggcontext);
		PG_RETURN_POINTER(state1);
	}

	if (state1->is_numeric_mode != state2->is_numeric_mode)
		elog(ERROR, "mismatched internal modes in STATS_T_TEST_ONE combine");

	if (state2->ret_kind != TTEST_RET_UNSET)
		check_ttest_return_kind_consistent(&state1->ret_kind, state2->ret_kind);
	if (state2->has_mu0)
	{
		if (state1->is_numeric_mode)
			record_ttest_mu0_num(state1, state2->mu0_is_null, state2->mu0_num,
								 aggcontext);
		else
			record_ttest_mu0(state1, state2->mu0_is_null, state2->mu0);
	}

	ttest_moments_combine(&state1->m, &state2->m,
						  state1->is_numeric_mode, aggcontext);

	PG_RETURN_POINTER(state1);
}

Datum
ora_stats_ttest_one_serialize(PG_FUNCTION_ARGS)
{
	TTestOneState *state = (TTestOneState *) PG_GETARG_POINTER(0);
	StringInfoData buf;
	uint8		flags = 0;

	if (!AggCheckCallContext(fcinfo, NULL))
		elog(ERROR, "aggregate function called in non-aggregate context");

	if (state->has_mu0)
		flags |= 1;
	if (state->mu0_is_null)
		flags |= 2;
	if (state->is_numeric_mode)
		flags |= 4;
	if (state->mu0_is_nan)
		flags |= 8;
	if (state->mu0_is_inf)
		flags |= 16;
	if (state->is_numeric_mode && state->mu0_num != NULL)
		flags |= 32;

	pq_begintypsend(&buf);
	pq_sendbyte(&buf, flags);
	pq_sendbyte(&buf, (uint8) state->ret_kind);
	ttest_moments_send(&buf, &state->m, state->is_numeric_mode);
	if (state->is_numeric_mode)
	{
		if (state->mu0_num != NULL)
			ttest_send_datum(&buf, NumericGetDatum(state->mu0_num), false, -1,
							 "mu0 numeric");
	}
	else
		pq_sendfloat8(&buf, state->mu0);

	PG_RETURN_BYTEA_P(pq_endtypsend(&buf));
}

Datum
ora_stats_ttest_one_deserialize(PG_FUNCTION_ARGS)
{
	bytea	   *sstate = PG_GETARG_BYTEA_PP(0);
	TTestOneState *state;
	StringInfoData buf;
	uint8		flags;

	if (!AggCheckCallContext(fcinfo, NULL))
		elog(ERROR, "aggregate function called in non-aggregate context");

	state = (TTestOneState *) palloc0(sizeof(TTestOneState));

	initReadOnlyStringInfo(&buf, VARDATA_ANY(sstate), VARSIZE_ANY_EXHDR(sstate));
	flags = (uint8) pq_getmsgbyte(&buf);
	state->has_mu0 = (flags & 1) != 0;
	state->mu0_is_null = (flags & 2) != 0;
	state->is_numeric_mode = (flags & 4) != 0;
	state->mu0_is_nan = (flags & 8) != 0;
	state->mu0_is_inf = (flags & 16) != 0;
	state->ret_kind = (TTestReturnKind) pq_getmsgbyte(&buf);
	ttest_moments_recv(&buf, &state->m, state->is_numeric_mode);
	if (state->is_numeric_mode)
	{
		if ((flags & 32) != 0)
			state->mu0_num = DatumGetNumeric(ttest_recv_datum(&buf, false,
															  "mu0 numeric"));
	}
	else
		state->mu0 = pq_getmsgfloat8(&buf);
	pq_getmsgend(&buf);
	PG_FREE_IF_COPY(sstate, 0);

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ttest_one_finalfn(PG_FUNCTION_ARGS)
{
	TTestOneState *state;
	double		df;
	double		se_at_m;
	int			se_e;
	double		se_m;
	int			n_e;
	double		n_m;
	int			denom_fe;
	double		denom_m;
	int64		denom_e;
	double		dmant = 0.0;
	int32		dexp = 0;
	double		t_mant = 0.0;
	int64		t_exp = 0;
	bool		isnull = false;
	Datum		res;

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	state = (TTestOneState *) PG_GETARG_POINTER(0);

	if (state->is_numeric_mode)
	{
		if (state->mu0_is_null || state->mu0_is_nan || state->mu0_is_inf)
			PG_RETURN_NULL();
	}
	else
	{
		if (state->mu0_is_null || isnan(state->mu0) || isinf(state->mu0))
			PG_RETURN_NULL();
	}

	if (state->m.has_nan || state->m.has_inf || state->m.n < 2)
		PG_RETURN_NULL();

	if (state->ret_kind == TTEST_RET_DF)
		PG_RETURN_NUMERIC(int64_to_numeric(state->m.n - 1));

	df = (double) (state->m.n - 1);

	if (state->m.all_equal || state->m.m2 <= 0.0 || !isfinite(state->m.m2))
		PG_RETURN_NULL();

	se_at_m = sqrt(state->m.m2 / (df * (double) state->m.n));
	if (se_at_m <= 0.0 || !isfinite(se_at_m))
		PG_RETURN_NULL();

	se_m = frexp(se_at_m, &se_e);
	n_m = frexp((double) state->m.n, &n_e);
	denom_m = frexp(n_m * se_m, &denom_fe);
	denom_e = (int64) state->m.scale_exp + (int64) se_e +
		(int64) n_e + (int64) denom_fe;

	if (state->is_numeric_mode)
	{
		bool		use_fallback = state->m.use_scaled_fallback;

		if (!use_fallback)
		{
			ErrorSaveContext escontext = {T_ErrorSaveContext};
			Numeric		diff_orig;
			Numeric		n_num = int64_to_numeric(state->m.n);
			Numeric		term = NULL;
			Numeric		num = NULL;

			if (state->mu0_num != NULL)
				diff_orig = numeric_sub_safe(state->m.origin_num,
											 state->mu0_num,
											 (Node *) &escontext);
			else
				diff_orig = state->m.origin_num;

			if (!escontext.error_occurred)
				term = numeric_mul_safe(diff_orig, n_num, (Node *) &escontext);

			if (!escontext.error_occurred)
			{
				if (state->m.sum_off_num != NULL)
					num = numeric_add_safe(term, state->m.sum_off_num,
										   (Node *) &escontext);
				else
					num = term;
			}

			if (escontext.error_occurred)
			{
				if (num != NULL && num != term)
					pfree(num);
				if (term != NULL)
					pfree(term);
				if (diff_orig != NULL && diff_orig != state->m.origin_num)
					pfree(diff_orig);
				pfree(n_num);
				use_fallback = true;
			}
			else
			{
				if (state->ret_kind == TTEST_RET_STATISTIC)
				{
					Numeric		exact_denom = NULL;

					/*
					 * For n == 2 (df == 1), n * SE == |x_2 - x_1| ==
					 * |sum_off_num| is exact in Numeric domain.
					 */
					if (state->m.n == 2 && state->m.sum_off_num != NULL)
						exact_denom = DatumGetNumeric(DirectFunctionCall1(numeric_abs,
																		  NumericGetDatum(state->m.sum_off_num)));

					res = ttest_numeric_div_to_number(num, denom_m, denom_e,
													  exact_denom);
					if (exact_denom != NULL)
						pfree(exact_denom);
					if (num != term)
						pfree(num);
					pfree(term);
					if (diff_orig != state->m.origin_num)
						pfree(diff_orig);
					pfree(n_num);
					PG_RETURN_DATUM(res);
				}

				{
					double		nmant;
					int32		nexp;

					if (ttest_numeric_to_scaled(num, &nmant, &nexp))
						ttest_div_scaled_int64(nmant, nexp, state->m.n,
											   &dmant, &dexp);
				}

				if (num != term)
					pfree(num);
				pfree(term);
				if (diff_orig != state->m.origin_num)
					pfree(diff_orig);
				pfree(n_num);
			}
		}

		if (use_fallback)
		{
			double		mu_m = 0.0;
			int32		mu_e = 0;
			double		m_terms[3];
			int32		e_terms[3];

			if (state->mu0_num != NULL)
				(void) ttest_numeric_to_scaled(state->mu0_num, &mu_m, &mu_e);

			m_terms[0] = state->m.origin;
			e_terms[0] = state->m.origin_exp;
			m_terms[1] = state->m.mean_off;
			e_terms[1] = state->m.scale_exp;
			m_terms[2] = -mu_m;
			e_terms[2] = mu_e;

			ttest_sum_scaled_terms(m_terms, e_terms, 3, &dmant, &dexp);
		}
	}
	else
	{
		TTestExp2	diff = state->m.sum_x;
		double		nmant;
		int32		nexp;

		if (state->mu0 != 0.0)
		{
			TTestExp2	mu_exp;

			memset(&mu_exp, 0, sizeof(TTestExp2));
			ttest_exp2_add_scaled(&mu_exp, state->mu0, 0);
			ttest_exp2_add_scaled_int64(&diff, &mu_exp, -state->m.n);
		}

		if (state->ret_kind == TTEST_RET_STATISTIC)
			PG_RETURN_DATUM(ttest_exp2_div_to_number(&diff, denom_m, denom_e));

		if (ttest_exp2_to_scaled(&diff, &nmant, &nexp))
			ttest_div_scaled_int64(nmant, nexp, state->m.n, &dmant, &dexp);
	}

	if (dmant != 0.0)
	{
		int			fe;

		t_mant = frexp(dmant / se_m, &fe);
		t_exp = ((int64) dexp - ((int64) state->m.scale_exp + (int64) se_e)) +
			(int64) fe;
	}

	if (isnan(t_mant))
		PG_RETURN_NULL();

	res = ttest_finish_result_scaled(state->ret_kind, t_mant, t_exp,
									 df, &isnull);
	if (isnull)
		PG_RETURN_NULL();

	PG_RETURN_DATUM(res);
}

/* -------------------------------------------------------------------------
 * STATS_T_TEST_INDEP & STATS_T_TEST_INDEPU
 * -------------------------------------------------------------------------
 */

static void
init_ttest_indep_typecache(TTestIndepState * state, Oid grp_type, Oid collation,
						   MemoryContext aggcontext)
{
	TypeCacheEntry *typentry;

	if (state->cmp_initialized)
		return;

	typentry = lookup_type_cache(grp_type, TYPECACHE_CMP_PROC_FINFO);
	if (!OidIsValid(typentry->cmp_proc_finfo.fn_oid))
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_FUNCTION),
				 errmsg("could not identify a comparison function for type %s",
						format_type_be(grp_type))));

	state->grp_type = grp_type;
	state->grp_collation = type_is_collatable(grp_type) ? collation : InvalidOid;
	state->grp_typlen = typentry->typlen;
	state->grp_typbyval = typentry->typbyval;
	fmgr_info_cxt(typentry->cmp_proc_finfo.fn_oid,
				  &state->cmp_finfo,
				  aggcontext);
	state->cmp_initialized = true;
}

static TTestIndepState *
get_or_init_ttest_indep_state(FunctionCallInfo fcinfo, bool is_numeric_mode,
							  MemoryContext *aggcxt_out)
{
	MemoryContext aggcontext;
	TTestIndepState *state;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "aggregate function called in non-aggregate context");

	*aggcxt_out = aggcontext;

	if (PG_ARGISNULL(0))
	{
		Oid			grp_type = get_fn_expr_argtype(fcinfo->flinfo, 1);

		if (!OidIsValid(grp_type))
			elog(ERROR, "could not determine grouping argument type");

		state = (TTestIndepState *) MemoryContextAllocZero(aggcontext,
														   sizeof(TTestIndepState));
		state->is_numeric_mode = is_numeric_mode;
		init_ttest_indep_typecache(state, grp_type, PG_GET_COLLATION(), aggcontext);
		return state;
	}

	return (TTestIndepState *) PG_GETARG_POINTER(0);
}

static int32
ttest_indep_cmp(TTestIndepState * state, Datum a, Datum b)
{
	return DatumGetInt32(FunctionCall2Coll(&state->cmp_finfo,
										   state->grp_collation,
										   a, b));
}

/*
 * The fourth SQL argument has type "any": its type must never widen the
 * grouping expression. Keep its own representation all the way through
 * combine and serialization, including the cstring of an unknown literal.
 */
static void
ttest_init_high(TTestIndepState *state, Oid type)
{
	if (!OidIsValid(type))
		elog(ERROR, "could not determine high group argument type");
	state->high_type = type;
	get_typlenbyval(type, &state->high_typlen, &state->high_typbyval);
}

static int32
ttest_high_cmp(TTestIndepState *state, Datum a, Datum b)
{
	TypeCacheEntry *entry;

	if (state->high_type == state->grp_type)
		return ttest_indep_cmp(state, a, b);
	if (state->high_type == UNKNOWNOID)
		return strcmp(DatumGetCString(a), DatumGetCString(b));
	entry = lookup_type_cache(state->high_type, TYPECACHE_CMP_PROC_FINFO);
	if (!OidIsValid(entry->cmp_proc_finfo.fn_oid))
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_FUNCTION),
				 errmsg("could not identify a comparison function for type %s",
						format_type_be(state->high_type))));
	return DatumGetInt32(FunctionCall2Coll(&entry->cmp_proc_finfo,
										  OidIsValid(state->grp_collation) ? state->grp_collation :
										  get_typcollation(state->high_type), a, b));
}

/* Distinct integer keys above 2^53 must not collapse when selecting them. */
static bool
ttest_exact_numeric_type(Oid type)
{
	switch (type)
	{
		case INT2OID:
		case INT4OID:
		case INT8OID:
		case FLOAT4OID:
		case FLOAT8OID:
		case BINARY_FLOATOID:
		case BINARY_DOUBLEOID:
		case NUMERICOID:
		case NUMBEROID:
			return true;
		default:
			return false;
	}
}

static Numeric
ttest_high_numeric(Oid type, Datum v)
{
	double		d;
	ErrorSaveContext escontext = {T_ErrorSaveContext};

	switch (type)
	{
		case INT2OID:
			return int64_to_numeric(DatumGetInt16(v));
		case INT4OID:
			return int64_to_numeric(DatumGetInt32(v));
		case INT8OID:
			return int64_to_numeric(DatumGetInt64(v));
		case NUMERICOID:
		case NUMBEROID:
			return DatumGetNumeric(v);
		case FLOAT4OID:
		case BINARY_FLOATOID:
			d = (double) DatumGetFloat4(v);
			break;
		case FLOAT8OID:
		case BINARY_DOUBLEOID:
			d = DatumGetFloat8(v);
			break;
		default:
			elog(ERROR, "unexpected numeric group type %u", type);
			return NULL;
	}
	if (!isfinite(d))
		return ttest_make_special_numeric(isnan(d) ? "NaN" :
										  (d > 0 ? "Infinity" : "-Infinity"));
	/* Every finite binary32/binary64 converts exactly within Numeric range. */
	return ttest_float8_exact_to_numeric(d, &escontext);
}

static Const *
ttest_cast_group_const(Const *v, Oid target)
{
	Node	   *coerced = coerce_to_common_type(NULL, (Node *) v, target,
											   "STATS_T_TEST_INDEP");

	if (IsA(coerced, Const))
		return (Const *) coerced;
	assign_expr_collations(NULL, coerced);
	return (Const *) evaluate_expr((Expr *) coerced, target, -1,
										exprCollation(coerced));
}

/*
 * Apply ordinary common-type coercion only when matching the final two
 * keys. Unknown literals infer the key type. For mixed numeric arguments
 * use an exact common representation even if SQL would prefer float8.
 */
static bool
ttest_matches_high(TTestIndepState *state, Datum key)
{
	Oid			kt = getBaseType(state->grp_type);
	Oid			ht = getBaseType(state->high_type);
	Const	   *k;
	Const	   *h;
	Oid			common;
	TypeCacheEntry *entry;
	Oid			collation;

	if (kt == ht)
		return ttest_indep_cmp(state, key, state->high_val) == 0;
	if (ttest_exact_numeric_type(kt) && ttest_exact_numeric_type(ht))
		return DatumGetInt32(DirectFunctionCall2(numeric_cmp,
							NumericGetDatum(ttest_high_numeric(kt, key)),
							NumericGetDatum(ttest_high_numeric(ht, state->high_val)))) == 0;

	k = makeConst(state->grp_type, -1, state->grp_collation, state->grp_typlen,
				  key, false, state->grp_typbyval);
	h = makeConst(state->high_type, -1,
				  type_is_collatable(state->high_type) && OidIsValid(state->grp_collation) ?
				  state->grp_collation : get_typcollation(state->high_type),
				  state->high_typlen, state->high_val, false, state->high_typbyval);
	common = select_common_type(NULL, list_make2(k, h), "STATS_T_TEST_INDEP", NULL);
	k = ttest_cast_group_const(k, common);
	h = ttest_cast_group_const(h, common);
	if (k->constisnull || h->constisnull)
		return false;
	if (common == state->grp_type)
		return ttest_indep_cmp(state, k->constvalue, h->constvalue) == 0;
	entry = lookup_type_cache(common, TYPECACHE_CMP_PROC_FINFO);
	if (!OidIsValid(entry->cmp_proc_finfo.fn_oid))
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_FUNCTION),
				 errmsg("could not identify a comparison function for type %s",
						format_type_be(common))));
	collation = OidIsValid(state->grp_collation) ? state->grp_collation :
		get_typcollation(common);
	return DatumGetInt32(FunctionCall2Coll(&entry->cmp_proc_finfo, collation,
										  k->constvalue, h->constvalue)) == 0;
}

static void
record_ttest_indep_high(TTestIndepState * state, Oid type, bool isnull, Datum val,
						MemoryContext aggcontext)
{
	if (!state->has_high_arg)
	{
		ttest_init_high(state, type);
		state->has_high_arg = true;
		state->high_is_null = isnull;
		if (!isnull)
		{
			MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);

			state->high_val = datumCopy(val, state->high_typbyval, state->high_typlen);
			MemoryContextSwitchTo(oldcxt);
			state->has_high_val = true;
		}
		return;
	}

	if (state->high_is_null != isnull)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("fourth argument in STATS_T_TEST_INDEP/INDEPU must be constant across rows")));

	if (!isnull && ttest_high_cmp(state, state->high_val, val) != 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("fourth argument in STATS_T_TEST_INDEP/INDEPU must be constant across rows")));
}

static TTestMoments *
find_or_add_ttest_indep_group(TTestIndepState * state, Datum grp_key,
							  MemoryContext aggcontext)
{
	int			i;

	for (i = 0; i < state->ngroups; i++)
	{
		if (ttest_indep_cmp(state, state->grp_key[i], grp_key) == 0)
			return &state->grp_m[i];
	}

	if (state->ngroups < 2)
	{
		MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);
		int			idx = state->ngroups;

		state->grp_key[idx] = datumCopy(grp_key,
										state->grp_typbyval,
										state->grp_typlen);
		MemoryContextSwitchTo(oldcxt);
		memset(&state->grp_m[idx], 0, sizeof(TTestMoments));
		state->ngroups++;
		return &state->grp_m[idx];
	}

	ereport(ERROR,
			(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
			 errmsg("grouping expression in STATS_T_TEST_INDEP/INDEPU must have at most two distinct values")));
	return NULL;				/* unreachable */
}

static TTestReturnKind
ttest_indep_get_arg3_kind(FunctionCallInfo fcinfo, bool has_high_arg)
{
	text	   *ret_arg;
	TTestReturnKind kind;

	if (PG_ARGISNULL(3))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("return_value argument in STATS_T_TEST_INDEP/INDEPU cannot be NULL")));

	ret_arg = PG_GETARG_TEXT_PP(3);
	kind = parse_ttest_return_kind(ret_arg, has_high_arg);
	PG_FREE_IF_COPY(ret_arg, 3);
	return kind;
}

static Datum
ttest_indep_float8_transfn_common(FunctionCallInfo fcinfo, TTestReturnKind kind,
								  bool has_high_arg)
{
	MemoryContext aggcontext;
	TTestIndepState *state = get_or_init_ttest_indep_state(fcinfo, false, &aggcontext);

	check_ttest_return_kind_consistent(&state->ret_kind, kind);
	if (has_high_arg)
		record_ttest_indep_high(state, get_fn_expr_argtype(fcinfo->flinfo, 4),
								PG_ARGISNULL(4),
								PG_ARGISNULL(4) ? (Datum) 0 : PG_GETARG_DATUM(4),
								aggcontext);

	if (!PG_ARGISNULL(1))
	{
		TTestMoments *m = find_or_add_ttest_indep_group(state,
														PG_GETARG_DATUM(1),
														aggcontext);

		if (!PG_ARGISNULL(2))
			ttest_moments_add(m, PG_GETARG_FLOAT8(2));
	}

	PG_RETURN_POINTER(state);
}

static Datum
ttest_indep_num_transfn_common(FunctionCallInfo fcinfo, TTestReturnKind kind,
							   bool has_high_arg)
{
	MemoryContext aggcontext;
	TTestIndepState *state = get_or_init_ttest_indep_state(fcinfo, true, &aggcontext);

	check_ttest_return_kind_consistent(&state->ret_kind, kind);
	if (has_high_arg)
		record_ttest_indep_high(state, get_fn_expr_argtype(fcinfo->flinfo, 4),
								PG_ARGISNULL(4),
								PG_ARGISNULL(4) ? (Datum) 0 : PG_GETARG_DATUM(4),
								aggcontext);

	if (!PG_ARGISNULL(1))
	{
		TTestMoments *m = find_or_add_ttest_indep_group(state,
														PG_GETARG_DATUM(1),
														aggcontext);

		if (!PG_ARGISNULL(2))
		{
			Numeric		x = PG_GETARG_NUMERIC(2);

			ttest_moments_add_numeric(m, x, aggcontext);
			PG_FREE_IF_COPY(x, 2);
		}
	}

	PG_RETURN_POINTER(state);
}

static Datum
ttest_indep_int8_transfn_common(FunctionCallInfo fcinfo, TTestReturnKind kind,
								bool has_high_arg)
{
	MemoryContext aggcontext;
	TTestIndepState *state = get_or_init_ttest_indep_state(fcinfo, true, &aggcontext);

	check_ttest_return_kind_consistent(&state->ret_kind, kind);
	if (has_high_arg)
		record_ttest_indep_high(state, get_fn_expr_argtype(fcinfo->flinfo, 4),
								PG_ARGISNULL(4),
								PG_ARGISNULL(4) ? (Datum) 0 : PG_GETARG_DATUM(4),
								aggcontext);

	if (!PG_ARGISNULL(1))
	{
		TTestMoments *m = find_or_add_ttest_indep_group(state,
														PG_GETARG_DATUM(1),
														aggcontext);

		if (!PG_ARGISNULL(2))
		{
			Numeric		x = int64_to_numeric(PG_GETARG_INT64(2));

			ttest_moments_add_numeric(m, x, aggcontext);
			pfree(x);
		}
	}

	PG_RETURN_POINTER(state);
}

static Datum
ttest_indep_text_transfn_common(FunctionCallInfo fcinfo, TTestReturnKind kind,
								bool has_high_arg)
{
	MemoryContext aggcontext;
	TTestIndepState *state = get_or_init_ttest_indep_state(fcinfo, true, &aggcontext);

	check_ttest_return_kind_consistent(&state->ret_kind, kind);
	if (has_high_arg)
		record_ttest_indep_high(state, get_fn_expr_argtype(fcinfo->flinfo, 4),
								PG_ARGISNULL(4),
								PG_ARGISNULL(4) ? (Datum) 0 : PG_GETARG_DATUM(4),
								aggcontext);

	if (!PG_ARGISNULL(1))
	{
		TTestMoments *m = find_or_add_ttest_indep_group(state,
														PG_GETARG_DATUM(1),
														aggcontext);

		if (!PG_ARGISNULL(2))
		{
			Numeric		x = ttest_text_to_numeric(PG_GETARG_DATUM(2));

			ttest_moments_add_numeric(m, x, aggcontext);
			pfree(x);
		}
	}

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ttest_indep_transfn2(PG_FUNCTION_ARGS)
{
	return ttest_indep_float8_transfn_common(fcinfo, TTEST_RET_TWO_SIDED_SIG, false);
}

Datum
ora_stats_ttest_indep_transfn3(PG_FUNCTION_ARGS)
{
	TTestReturnKind kind = ttest_indep_get_arg3_kind(fcinfo, false);

	return ttest_indep_float8_transfn_common(fcinfo, kind, false);
}

Datum
ora_stats_ttest_indep_transfn4(PG_FUNCTION_ARGS)
{
	TTestReturnKind kind = ttest_indep_get_arg3_kind(fcinfo, true);

	return ttest_indep_float8_transfn_common(fcinfo, kind, true);
}

Datum
ora_stats_ttest_indep_num_transfn2(PG_FUNCTION_ARGS)
{
	return ttest_indep_num_transfn_common(fcinfo, TTEST_RET_TWO_SIDED_SIG, false);
}

Datum
ora_stats_ttest_indep_num_transfn3(PG_FUNCTION_ARGS)
{
	TTestReturnKind kind = ttest_indep_get_arg3_kind(fcinfo, false);

	return ttest_indep_num_transfn_common(fcinfo, kind, false);
}

Datum
ora_stats_ttest_indep_num_transfn4(PG_FUNCTION_ARGS)
{
	TTestReturnKind kind = ttest_indep_get_arg3_kind(fcinfo, true);

	return ttest_indep_num_transfn_common(fcinfo, kind, true);
}

Datum
ora_stats_ttest_indep_int8_transfn2(PG_FUNCTION_ARGS)
{
	return ttest_indep_int8_transfn_common(fcinfo, TTEST_RET_TWO_SIDED_SIG, false);
}

Datum
ora_stats_ttest_indep_int8_transfn3(PG_FUNCTION_ARGS)
{
	TTestReturnKind kind = ttest_indep_get_arg3_kind(fcinfo, false);

	return ttest_indep_int8_transfn_common(fcinfo, kind, false);
}

Datum
ora_stats_ttest_indep_int8_transfn4(PG_FUNCTION_ARGS)
{
	TTestReturnKind kind = ttest_indep_get_arg3_kind(fcinfo, true);

	return ttest_indep_int8_transfn_common(fcinfo, kind, true);
}

Datum
ora_stats_ttest_indep_text_transfn2(PG_FUNCTION_ARGS)
{
	return ttest_indep_text_transfn_common(fcinfo, TTEST_RET_TWO_SIDED_SIG, false);
}

Datum
ora_stats_ttest_indep_text_transfn3(PG_FUNCTION_ARGS)
{
	TTestReturnKind kind = ttest_indep_get_arg3_kind(fcinfo, false);

	return ttest_indep_text_transfn_common(fcinfo, kind, false);
}

Datum
ora_stats_ttest_indep_text_transfn4(PG_FUNCTION_ARGS)
{
	TTestReturnKind kind = ttest_indep_get_arg3_kind(fcinfo, true);

	return ttest_indep_text_transfn_common(fcinfo, kind, true);
}

Datum
ora_stats_ttest_indep_combine(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext;
	TTestIndepState *state1;
	TTestIndepState *state2;
	int			j;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "aggregate function called in non-aggregate context");

	state1 = PG_ARGISNULL(0) ? NULL : (TTestIndepState *) PG_GETARG_POINTER(0);
	state2 = PG_ARGISNULL(1) ? NULL : (TTestIndepState *) PG_GETARG_POINTER(1);

	if (state2 == NULL)
	{
		if (state1 == NULL)
			PG_RETURN_NULL();
		PG_RETURN_POINTER(state1);
	}

	if (state1 == NULL)
	{
		MemoryContext oldcxt;
		int			i;

		state1 = (TTestIndepState *) MemoryContextAllocZero(aggcontext,
															sizeof(TTestIndepState));
		init_ttest_indep_typecache(state1, state2->grp_type,
								   state2->grp_collation, aggcontext);
		state1->ret_kind = state2->ret_kind;
		state1->is_numeric_mode = state2->is_numeric_mode;
		if (state2->has_high_arg)
			ttest_init_high(state1, state2->high_type);
		state1->has_high_arg = state2->has_high_arg;
		state1->high_is_null = state2->high_is_null;
		state1->has_high_val = state2->has_high_val;
		state1->ngroups = state2->ngroups;

		oldcxt = MemoryContextSwitchTo(aggcontext);
		if (state2->has_high_val)
			state1->high_val = datumCopy(state2->high_val,
										 state1->high_typbyval,
										 state1->high_typlen);
		for (i = 0; i < state2->ngroups; i++)
			state1->grp_key[i] = datumCopy(state2->grp_key[i],
										   state1->grp_typbyval,
										   state1->grp_typlen);
		MemoryContextSwitchTo(oldcxt);

		for (i = 0; i < state2->ngroups; i++)
			ttest_moments_copy_into_cxt(&state1->grp_m[i], &state2->grp_m[i],
										state2->is_numeric_mode, aggcontext);

		PG_RETURN_POINTER(state1);
	}

	if (state1->is_numeric_mode != state2->is_numeric_mode)
		elog(ERROR, "mismatched internal modes in STATS_T_TEST_INDEP combine");

	if (!state1->cmp_initialized)
		init_ttest_indep_typecache(state1, state1->grp_type,
								   state1->grp_collation, aggcontext);

	if (state2->ret_kind != TTEST_RET_UNSET)
		check_ttest_return_kind_consistent(&state1->ret_kind, state2->ret_kind);

	if (state2->has_high_arg)
		record_ttest_indep_high(state1, state2->high_type, state2->high_is_null,
								state2->has_high_val ? state2->high_val : (Datum) 0,
								aggcontext);

	for (j = 0; j < state2->ngroups; j++)
	{
		int			i;
		bool		matched = false;

		for (i = 0; i < state1->ngroups; i++)
		{
			if (ttest_indep_cmp(state1, state1->grp_key[i], state2->grp_key[j]) == 0)
			{
				ttest_moments_combine(&state1->grp_m[i], &state2->grp_m[j],
									  state1->is_numeric_mode, aggcontext);
				matched = true;
				break;
			}
		}

		if (!matched)
		{
			if (state1->ngroups < 2)
			{
				MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);
				int			idx = state1->ngroups;

				state1->grp_key[idx] = datumCopy(state2->grp_key[j],
												 state1->grp_typbyval,
												 state1->grp_typlen);
				MemoryContextSwitchTo(oldcxt);
				ttest_moments_copy_into_cxt(&state1->grp_m[idx],
											&state2->grp_m[j],
											state1->is_numeric_mode,
											aggcontext);
				state1->ngroups++;
			}
			else
			{
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						 errmsg("grouping expression in STATS_T_TEST_INDEP/INDEPU must have at most two distinct values")));
			}
		}
	}

	PG_RETURN_POINTER(state1);
}

Datum
ora_stats_ttest_indep_serialize(PG_FUNCTION_ARGS)
{
	TTestIndepState *state = (TTestIndepState *) PG_GETARG_POINTER(0);
	StringInfoData buf;
	uint8		flags = 0;
	int			i;

	if (!AggCheckCallContext(fcinfo, NULL))
		elog(ERROR, "aggregate function called in non-aggregate context");

	pq_begintypsend(&buf);
	pq_sendint32(&buf, (uint32) state->grp_type);
	pq_sendint32(&buf, (uint32) state->grp_collation);
	pq_sendbyte(&buf, (uint8) state->ret_kind);

	if (state->has_high_arg)
		flags |= 1;
	if (state->high_is_null)
		flags |= 2;
	if (state->has_high_val)
		flags |= 4;
	if (state->is_numeric_mode)
		flags |= 8;
	pq_sendbyte(&buf, flags);
	pq_sendbyte(&buf, (uint8) state->ngroups);

	if (state->has_high_arg)
		pq_sendint32(&buf, state->high_type);
	if (state->has_high_val)
		ttest_send_datum(&buf, state->high_val,
						 state->high_typbyval, state->high_typlen,
						 "high group key");

	for (i = 0; i < state->ngroups; i++)
	{
		ttest_send_datum(&buf, state->grp_key[i],
						 state->grp_typbyval, state->grp_typlen,
						 "group key");
		ttest_moments_send(&buf, &state->grp_m[i], state->is_numeric_mode);
	}

	PG_RETURN_BYTEA_P(pq_endtypsend(&buf));
}

Datum
ora_stats_ttest_indep_deserialize(PG_FUNCTION_ARGS)
{
	bytea	   *sstate = PG_GETARG_BYTEA_PP(0);
	TTestIndepState *state;
	StringInfoData buf;
	uint8		flags;
	int			i;

	if (!AggCheckCallContext(fcinfo, NULL))
		elog(ERROR, "aggregate function called in non-aggregate context");

	/*
	 * Allocate deserialized transient state and restored datums in
	 * CurrentMemoryContext so parallel combine does not leak per-worker
	 * states into aggcontext; combine initializes cmp_finfo in aggcontext.
	 */
	state = (TTestIndepState *) palloc0(sizeof(TTestIndepState));

	initReadOnlyStringInfo(&buf, VARDATA_ANY(sstate), VARSIZE_ANY_EXHDR(sstate));
	state->grp_type = (Oid) pq_getmsgint(&buf, 4);
	state->grp_collation = (Oid) pq_getmsgint(&buf, 4);
	get_typlenbyval(state->grp_type, &state->grp_typlen, &state->grp_typbyval);
	state->cmp_initialized = false;

	state->ret_kind = (TTestReturnKind) pq_getmsgbyte(&buf);
	flags = (uint8) pq_getmsgbyte(&buf);
	state->has_high_arg = (flags & 1) != 0;
	state->high_is_null = (flags & 2) != 0;
	state->has_high_val = (flags & 4) != 0;
	state->is_numeric_mode = (flags & 8) != 0;
	state->ngroups = (int32) pq_getmsgbyte(&buf);

	if (state->ngroups < 0 || state->ngroups > 2)
		elog(ERROR, "invalid serialized group count %d in STATS_T_TEST_INDEP",
			 state->ngroups);

	if (state->has_high_arg)
		ttest_init_high(state, (Oid) pq_getmsgint(&buf, 4));
	if (state->has_high_val)
		state->high_val = ttest_recv_datum(&buf, state->high_typbyval,
										   "high group key");

	for (i = 0; i < state->ngroups; i++)
	{
		state->grp_key[i] = ttest_recv_datum(&buf, state->grp_typbyval,
											 "group key");
		ttest_moments_recv(&buf, &state->grp_m[i], state->is_numeric_mode);
	}

	pq_getmsgend(&buf);
	PG_FREE_IF_COPY(sstate, 0);

	PG_RETURN_POINTER(state);
}

static Datum
ttest_indep_finalize_common(FunctionCallInfo fcinfo, bool pooled, bool *isnull)
{
	TTestIndepState *state;
	int			idx1;
	int			idx2;
	const		TTestMoments *m1;
	const		TTestMoments *m2;
	double		df;
	double		se_s;
	int32		var_exp;
	double		m2_1_s;
	double		m2_2_s;
	int			se_e;
	double		se_m;
	int			e1;
	int			e2;
	double		nm1;
	double		nm2;
	int			denom_fe;
	double		denom_m;
	int64		denom_e;
	double		dmant = 0.0;
	int32		dexp = 0;
	double		t_mant = 0.0;
	int64		t_exp = 0;

	*isnull = true;

	if (PG_ARGISNULL(0))
		return (Datum) 0;

	state = (TTestIndepState *) PG_GETARG_POINTER(0);

	if (!state->cmp_initialized)
	{
		MemoryContext aggcontext;

		if (AggCheckCallContext(fcinfo, &aggcontext))
			init_ttest_indep_typecache(state, state->grp_type,
									   state->grp_collation, aggcontext);
		else
			init_ttest_indep_typecache(state, state->grp_type,
									   state->grp_collation, CurrentMemoryContext);
	}

	if (state->has_high_arg && state->high_is_null)
		return (Datum) 0;

	if (state->ngroups < 2)
		return (Datum) 0;

	if (state->has_high_arg)
	{
		if (ttest_matches_high(state, state->grp_key[0]))
		{
			idx1 = 0;
			idx2 = 1;
		}
		else if (ttest_matches_high(state, state->grp_key[1]))
		{
			idx1 = 1;
			idx2 = 0;
		}
		else
			return (Datum) 0;
	}
	else
	{
		/* Deterministic canonical order: higher sort-order key is group 1 */
		if (ttest_indep_cmp(state, state->grp_key[0], state->grp_key[1]) >= 0)
		{
			idx1 = 0;
			idx2 = 1;
		}
		else
		{
			idx1 = 1;
			idx2 = 0;
		}
	}

	m1 = &state->grp_m[idx1];
	m2 = &state->grp_m[idx2];

	if (m1->has_nan || m1->has_inf || m2->has_nan || m2->has_inf)
		return (Datum) 0;

	if (pooled)
	{
		double		sp2_s;

		if (m1->n < 1 || m2->n < 1 || (m1->n + m2->n) < 3)
			return (Datum) 0;

		if (state->ret_kind == TTEST_RET_DF)
		{
			*isnull = false;
			return NumericGetDatum(int64_to_numeric(m1->n + m2->n - 2));
		}

		df = (double) (m1->n + m2->n - 2);

		if (m1->m2 <= 0.0 && m2->m2 <= 0.0)
			return (Datum) 0;

		/* Compute pooled SE at the largest non-zero variance exponent */
		if (m1->m2 > 0.0 && m2->m2 > 0.0)
			var_exp = Max(m1->scale_exp, m2->scale_exp);
		else if (m1->m2 > 0.0)
			var_exp = m1->scale_exp;
		else
			var_exp = m2->scale_exp;

		m2_1_s = ttest_ldexp_safe(m1->m2,
								  2 * ((int64) m1->scale_exp - (int64) var_exp));
		m2_2_s = ttest_ldexp_safe(m2->m2,
								  2 * ((int64) m2->scale_exp - (int64) var_exp));
		sp2_s = (m2_1_s + m2_2_s) / df;
		if (sp2_s <= 0.0 || !isfinite(sp2_s))
			return (Datum) 0;

		se_s = sqrt(sp2_s * (1.0 / (double) m1->n + 1.0 / (double) m2->n));
		if (se_s <= 0.0 || !isfinite(se_s))
			return (Datum) 0;
	}
	else
	{
		double		w1;
		double		w2;
		double		wsum;
		double		wmax;
		double		u1;
		double		u2;

		if (m1->n < 2 || m2->n < 2)
			return (Datum) 0;

		if (m1->m2 <= 0.0 && m2->m2 <= 0.0)
			return (Datum) 0;

		if (m1->m2 > 0.0 && m2->m2 > 0.0)
			var_exp = Max(m1->scale_exp, m2->scale_exp);
		else if (m1->m2 > 0.0)
			var_exp = m1->scale_exp;
		else
			var_exp = m2->scale_exp;

		m2_1_s = ttest_ldexp_safe(m1->m2,
								  2 * ((int64) m1->scale_exp - (int64) var_exp));
		m2_2_s = ttest_ldexp_safe(m2->m2,
								  2 * ((int64) m2->scale_exp - (int64) var_exp));
		w1 = m2_1_s / ((double) (m1->n - 1) * (double) m1->n);
		w2 = m2_2_s / ((double) (m2->n - 1) * (double) m2->n);
		wsum = w1 + w2;
		if (wsum <= 0.0 || !isfinite(wsum))
			return (Datum) 0;

		wmax = (w1 >= w2) ? w1 : w2;
		u1 = w1 / wmax;
		u2 = w2 / wmax;
		df = ((u1 + u2) * (u1 + u2)) /
			((u1 * u1) / (double) (m1->n - 1) +
			 (u2 * u2) / (double) (m2->n - 1));
		if (df <= 0.0 || !isfinite(df))
			return (Datum) 0;

		if (state->ret_kind == TTEST_RET_DF)
		{
			*isnull = false;
			return ttest_float8_to_number(df);
		}

		se_s = sqrt(wsum);
		if (se_s <= 0.0 || !isfinite(se_s))
			return (Datum) 0;
	}

	se_m = frexp(se_s, &se_e);
	nm1 = frexp((double) m1->n, &e1);
	nm2 = frexp((double) m2->n, &e2);
	denom_m = frexp((nm1 * nm2) * se_m, &denom_fe);
	denom_e = (int64) var_exp + (int64) se_e + (int64) e1 +
		(int64) e2 + (int64) denom_fe;

	if (state->is_numeric_mode)
	{
		bool		use_fallback = m1->use_scaled_fallback || m2->use_scaled_fallback;

		if (!use_fallback)
		{
			ErrorSaveContext escontext = {T_ErrorSaveContext};
			Numeric		num = ttest_moments_mean_diff_numeric_num(m1, m2,
																  &escontext);

			if (escontext.error_occurred || num == NULL)
				use_fallback = true;
			else
			{
				double		nmant;
				int32		nexp;

				if (state->ret_kind == TTEST_RET_STATISTIC)
				{
					Datum		res = ttest_numeric_div_to_number(num, denom_m,
																  denom_e, NULL);

					pfree(num);
					*isnull = false;
					return res;
				}

				if (ttest_numeric_to_scaled(num, &nmant, &nexp))
					ttest_div_scaled_int64_pair(nmant, nexp, m1->n, m2->n,
												&dmant, &dexp);
				pfree(num);
			}
		}

		if (use_fallback)
			ttest_moments_mean_diff_scaled_fallback(m1, m2, &dmant, &dexp);
	}
	else
	{
		TTestExp2	num;
		double		nmant;
		int32		nexp;

		ttest_moments_mean_diff_exp_num(m1, m2, &num);

		if (state->ret_kind == TTEST_RET_STATISTIC)
		{
			*isnull = false;
			return ttest_exp2_div_to_number(&num, denom_m, denom_e);
		}

		if (ttest_exp2_to_scaled(&num, &nmant, &nexp))
			ttest_div_scaled_int64_pair(nmant, nexp, m1->n, m2->n,
										&dmant, &dexp);
	}

	if (dmant != 0.0)
	{
		int			fe;

		t_mant = frexp(dmant / se_m, &fe);
		t_exp = ((int64) dexp - ((int64) var_exp + (int64) se_e)) +
			(int64) fe;
	}

	if (isnan(t_mant))
		return (Datum) 0;

	return ttest_finish_result_scaled(state->ret_kind, t_mant, t_exp,
									  df, isnull);
}

Datum
ora_stats_ttest_indep_finalfn(PG_FUNCTION_ARGS)
{
	bool		isnull = false;
	Datum		res = ttest_indep_finalize_common(fcinfo, true, &isnull);

	if (isnull)
		PG_RETURN_NULL();
	PG_RETURN_DATUM(res);
}

Datum
ora_stats_ttest_indepu_finalfn(PG_FUNCTION_ARGS)
{
	bool		isnull = false;
	Datum		res = ttest_indep_finalize_common(fcinfo, false, &isnull);

	if (isnull)
		PG_RETURN_NULL();
	PG_RETURN_DATUM(res);
}
