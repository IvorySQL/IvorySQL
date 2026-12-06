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
 * ora_stats_ftest.c
 *
 * Oracle-compatible two-sample variance-ratio F-test aggregate function:
 *   - STATS_F_TEST(expr1, expr2 [, return_value [, expr3]])
 *
 * Supported return_value options:
 *   - 'TWO_SIDED_SIG' (default; 4th argument expr3 is not permitted)
 *   - 'ONE_SIDED_SIG' (upper-tail probability P(F_{df_num, df_den} >= f))
 *   - 'STATISTIC'     (variance ratio s_num^2 / s_den^2)
 *   - 'DF_NUM'        (numerator degrees of freedom n_num - 1)
 *   - 'DF_DEN'        (denominator degrees of freedom n_den - 1)
 *
 * Uses power-of-2 scaled Welford/Chan online moments for overflow-,
 * underflow-, and cancellation-free sample variance accumulation across
 * arbitrary magnitudes, exact (mantissa, exp2) variance ratios, complementary
 * (x, y) regularized incomplete beta evaluation (with Stirling log-beta and
 * Temme's O(1/a^2) incomplete-gamma reduction for extreme df), bit-exact
 * datumSerialize/datumRestore parallel state transfer, and full PARALLEL SAFE
 * execution.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_functions/ora_stats_ftest.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include <float.h>
#include <math.h>

#include "fmgr.h"
#include "lib/stringinfo.h"
#include "libpq/pqformat.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/typcache.h"

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

typedef enum FTestReturnKind
{
	FTEST_RET_UNSET = 0,
	FTEST_RET_TWO_SIDED_SIG = 1,
	FTEST_RET_ONE_SIDED_SIG = 2,
	FTEST_RET_STATISTIC = 3,
	FTEST_RET_DF_NUM = 4,
	FTEST_RET_DF_DEN = 5
} FTestReturnKind;

/*
 * Portable 106-bit double-double value (hi + lo, |lo| <= 0.5 ulp(hi)) used
 * for shifted moment accumulation and tie-consistent variance comparisons
 * independent of row order, partition boundaries, or FMA contraction.
 */
typedef struct FTestDD
{
	double		hi;
	double		lo;
}			FTestDD;

/*
 * Numerically stable power-of-2 scaled double-double online moments
 * accumulated around the exact unscaled local origin first_val (the first
 * finite value seen in the group).  True sample mean is
 * first_val + (mean.hi + mean.lo) * 2^scale_exp; true sum of squared
 * deviations M2 is (m2.hi + m2.lo) * 2^(2 * scale_exp).  Accumulating shifted
 * 106-bit residuals prevents rounding an absolute mean from collapsing
 * differences between adjacent float8 values (e.g. 2^52 and 2^52 + 1) and
 * keeps exact variance ties invariant across sequential and partitioned plans.
 * all_equal tracks constant datasets exactly so non-binary-exact decimals
 * (e.g. 0.1) never drift to spurious non-zero M2.
 */
typedef struct FTestMoments
{
	int64		n;
	FTestDD		mean;
	FTestDD		m2;
	int32		scale_exp;
	bool		all_equal;
	double		first_val;
	bool		has_nan;
	bool		has_inf;
}			FTestMoments;

/*
 * Exact normalized positive double-double variance representation:
 *   variance = (mant.hi + mant.lo) * 2^exp2, with mant.hi in [0.5, 1.0)
 * when !is_zero.
 */
typedef struct FTestVariance
{
	bool		is_zero;
	FTestDD		mant;
	int64		exp2;
}			FTestVariance;

typedef struct FTestState
{
	Oid			grp_type;
	Oid			grp_collation;
	int16		grp_typlen;
	bool		grp_typbyval;
	FmgrInfo	cmp_finfo;
	bool		cmp_initialized;

	FTestReturnKind ret_kind;
	bool		has_high_arg;
	bool		high_is_null;
	bool		has_high_val;
	Datum		high_val;

	int32		ngroups;
	Datum		grp_key[2];
	FTestMoments grp_m[2];
}			FTestState;

PG_FUNCTION_INFO_V1(ora_stats_ftest_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_ftest_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_ftest_transfn4);
PG_FUNCTION_INFO_V1(ora_stats_ftest_combine);
PG_FUNCTION_INFO_V1(ora_stats_ftest_serialize);
PG_FUNCTION_INFO_V1(ora_stats_ftest_deserialize);
PG_FUNCTION_INFO_V1(ora_stats_ftest_finalfn);

static double
ftest_ldexp_safe(double val, int64 exp_shift)
{
	if (val == 0.0)
		return 0.0;
	if (exp_shift > 2100)
		return (val > 0.0) ? INFINITY : -INFINITY;
	if (exp_shift < -2100)
		return 0.0;
	return ldexp(val, (int) exp_shift);
}

static inline FTestDD
ftest_dd_zero(void)
{
	FTestDD		r = {0.0, 0.0};

	return r;
}

static inline FTestDD
ftest_dd_quick_two_sum(double a, double b)
{
	FTestDD		r;
	double		s = a + b;

	r.hi = s;
	r.lo = b - (s - a);
	return r;
}

static inline FTestDD
ftest_dd_two_sum(double a, double b)
{
	FTestDD		r;
	double		s = a + b;
	double		bb = s - a;

	r.hi = s;
	r.lo = (a - (s - bb)) + (b - bb);
	return r;
}

static inline FTestDD
ftest_dd_from_uint64(uint64 v)
{
	double		hi_part = (double) (v >> 32) * 4294967296.0;
	double		lo_part = (double) (uint32) v;

	return ftest_dd_two_sum(hi_part, lo_part);
}

static inline FTestDD
ftest_dd_add(FTestDD a, FTestDD b)
{
	FTestDD		s = ftest_dd_two_sum(a.hi, b.hi);
	FTestDD		t = ftest_dd_two_sum(a.lo, b.lo);

	s.lo += t.hi;
	s = ftest_dd_quick_two_sum(s.hi, s.lo);
	s.lo += t.lo;
	return ftest_dd_quick_two_sum(s.hi, s.lo);
}

static inline FTestDD
ftest_dd_sub(FTestDD a, FTestDD b)
{
	FTestDD		nb;

	nb.hi = -b.hi;
	nb.lo = -b.lo;
	return ftest_dd_add(a, nb);
}

static inline FTestDD
ftest_dd_mul(FTestDD a, FTestDD b)
{
	double		p = a.hi * b.hi;
	double		e = fma(a.hi, b.hi, -p);

	e += a.hi * b.lo + a.lo * b.hi;
	return ftest_dd_quick_two_sum(p, e);
}

static inline FTestDD
ftest_dd_div(FTestDD a, FTestDD b)
{
	double		q1;
	double		q2;
	double		q3;
	FTestDD		r;
	FTestDD		s;
	FTestDD		q1d;
	FTestDD		q2d;
	FTestDD		q3d;

	if (a.hi == 0.0 && a.lo == 0.0)
		return ftest_dd_zero();

	q1 = a.hi / b.hi;
	q1d.hi = q1;
	q1d.lo = 0.0;
	r = ftest_dd_sub(a, ftest_dd_mul(q1d, b));

	q2 = r.hi / b.hi;
	q2d.hi = q2;
	q2d.lo = 0.0;
	r = ftest_dd_sub(r, ftest_dd_mul(q2d, b));

	q3 = r.hi / b.hi;
	q3d.hi = q3;
	q3d.lo = 0.0;
	s = ftest_dd_quick_two_sum(q1, q2);
	return ftest_dd_add(s, q3d);
}

static inline FTestDD
ftest_dd_ldexp_safe(FTestDD a, int64 exp_shift)
{
	FTestDD		r;

	r.hi = ftest_ldexp_safe(a.hi, exp_shift);
	if (!isfinite(r.hi))
		r.lo = 0.0;
	else
		r.lo = ftest_ldexp_safe(a.lo, exp_shift);
	return r;
}

static void
ftest_moments_rescale(FTestMoments * m, int32 new_exp)
{
	int64		diff;

	if (m->scale_exp == new_exp)
		return;

	diff = (int64) new_exp - (int64) m->scale_exp;
	m->mean = ftest_dd_ldexp_safe(m->mean, -diff);
	if (diff > 1050)
		m->m2 = ftest_dd_zero();
	else if (diff < -1050)
	{
		m->m2.hi = (m->m2.hi > 0.0) ? INFINITY : 0.0;
		m->m2.lo = 0.0;
	}
	else
		m->m2 = ftest_dd_ldexp_safe(m->m2, -2 * diff);

	m->scale_exp = new_exp;
}

/*
 * Compute (a - b) in normalized 106-bit double-double binary form:
 *   a - b = (return_value.hi + return_value.lo) * 2^(*exp_out),
 * with |return_value.hi| in [0.5, 1.0) when a != b, and 0.0 (exp 0) when
 * a == b.  Avoids overflow when a or b is near DBL_MAX via exact power-of-2
 * half-scaling before subtraction, and preserves the exact TwoSum residual.
 */
static FTestDD
ftest_scaled_diff(double a, double b, int32 *exp_out)
{
	FTestDD		d;
	FTestDD		r;
	int			e;

	if (a == b)
	{
		*exp_out = 0;
		return ftest_dd_zero();
	}

	if (fabs(a) > DBL_MAX * 0.25 || fabs(b) > DBL_MAX * 0.25)
	{
		d = ftest_dd_two_sum(ldexp(a, -1), -ldexp(b, -1));
		r.hi = frexp(d.hi, &e);
		r.lo = ftest_ldexp_safe(d.lo, -(int64) e);
		*exp_out = (int32) e + 1;
		return r;
	}

	d = ftest_dd_two_sum(a, -b);
	r.hi = frexp(d.hi, &e);
	r.lo = ftest_ldexp_safe(d.lo, -(int64) e);
	*exp_out = (int32) e;
	return r;
}

static void
ftest_moments_add(FTestMoments * m, double x)
{
	FTestDD		mant;
	int32		e;
	FTestDD		xs;
	FTestDD		delta;
	FTestDD		delta2;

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

	if (m->n == 0)
	{
		m->scale_exp = 0;
		m->mean = ftest_dd_zero();
		m->m2 = ftest_dd_zero();
		m->n = 1;
		m->all_equal = true;
		m->first_val = x;
		return;
	}

	if (m->all_equal)
	{
		if (x == m->first_val)
		{
			m->n++;
			return;
		}
		m->all_equal = false;
	}

	if (x == m->first_val)
	{
		xs = ftest_dd_zero();
	}
	else
	{
		mant = ftest_scaled_diff(x, m->first_val, &e);
		if (m->mean.hi == 0.0 && m->mean.lo == 0.0 &&
			m->m2.hi == 0.0 && m->m2.lo == 0.0)
		{
			m->scale_exp = e;
			xs = mant;
		}
		else if (e > m->scale_exp)
		{
			ftest_moments_rescale(m, e);
			xs = mant;
		}
		else
		{
			xs = ftest_dd_ldexp_safe(mant, (int64) e - (int64) m->scale_exp);
		}
	}

	m->n++;
	delta = ftest_dd_sub(xs, m->mean);
	m->mean = ftest_dd_add(m->mean,
						   ftest_dd_div(delta, ftest_dd_from_uint64((uint64) m->n)));
	delta2 = ftest_dd_sub(xs, m->mean);
	m->m2 = ftest_dd_add(m->m2, ftest_dd_mul(delta, delta2));
}

static void
ftest_moments_combine(FTestMoments * dst, const FTestMoments * src)
{
	bool		has_nan = dst->has_nan || src->has_nan;
	bool		has_inf = dst->has_inf || src->has_inf;
	bool		dst_has_scale;
	bool		src_has_scale;
	bool		orig_has_scale;
	bool		have_exp = false;
	int32		new_exp = 0;
	int32		o_exp;
	FTestDD		o_mant;
	FTestDD		o_scaled;
	int64		d_src;
	FTestDD		s_mean;
	FTestDD		s_m2;
	FTestDD		n_a;
	FTestDD		n_b;
	FTestDD		n_ab;
	FTestDD		delta;
	FTestDD		weight;
	FTestDD		m2_cross;

	if (src->n == 0)
	{
		dst->has_nan = has_nan;
		dst->has_inf = has_inf;
		return;
	}

	if (dst->n == 0)
	{
		*dst = *src;
		dst->has_nan = has_nan;
		dst->has_inf = has_inf;
		return;
	}

	dst->has_nan = has_nan;
	dst->has_inf = has_inf;

	if (dst->all_equal && src->all_equal && dst->first_val == src->first_val)
	{
		dst->n += src->n;
		return;
	}

	dst->all_equal = false;

	o_mant = ftest_scaled_diff(src->first_val, dst->first_val, &o_exp);
	dst_has_scale = (dst->mean.hi != 0.0 || dst->mean.lo != 0.0 ||
					 dst->m2.hi != 0.0 || dst->m2.lo != 0.0);
	src_has_scale = (src->mean.hi != 0.0 || src->mean.lo != 0.0 ||
					 src->m2.hi != 0.0 || src->m2.lo != 0.0);
	orig_has_scale = (o_mant.hi != 0.0 || o_mant.lo != 0.0);

	if (dst_has_scale)
	{
		new_exp = dst->scale_exp;
		have_exp = true;
	}
	if (src_has_scale && (!have_exp || src->scale_exp > new_exp))
	{
		new_exp = src->scale_exp;
		have_exp = true;
	}
	if (orig_has_scale && (!have_exp || o_exp > new_exp))
	{
		new_exp = o_exp;
		have_exp = true;
	}

	ftest_moments_rescale(dst, new_exp);

	if (src_has_scale)
	{
		d_src = (int64) new_exp - (int64) src->scale_exp;
		s_mean = ftest_dd_ldexp_safe(src->mean, -d_src);
		if (d_src > 1050)
			s_m2 = ftest_dd_zero();
		else if (d_src < -1050)
		{
			s_m2.hi = (src->m2.hi > 0.0) ? INFINITY : 0.0;
			s_m2.lo = 0.0;
		}
		else
			s_m2 = ftest_dd_ldexp_safe(src->m2, -2 * d_src);
	}
	else
	{
		s_mean = ftest_dd_zero();
		s_m2 = ftest_dd_zero();
	}

	o_scaled = orig_has_scale
		? ftest_dd_ldexp_safe(o_mant, (int64) o_exp - (int64) new_exp)
		: ftest_dd_zero();

	n_a = ftest_dd_from_uint64((uint64) dst->n);
	n_b = ftest_dd_from_uint64((uint64) src->n);
	n_ab = ftest_dd_add(n_a, n_b);

	if (fabs(dst->mean.hi) >= fabs(s_mean.hi))
		delta = ftest_dd_add(ftest_dd_sub(o_scaled, dst->mean), s_mean);
	else
		delta = ftest_dd_sub(ftest_dd_add(o_scaled, s_mean), dst->mean);

	weight = ftest_dd_div(n_b, n_ab);
	dst->mean = ftest_dd_add(dst->mean, ftest_dd_mul(delta, weight));
	m2_cross = ftest_dd_mul(ftest_dd_mul(delta, delta),
							ftest_dd_div(ftest_dd_mul(n_a, n_b), n_ab));
	dst->m2 = ftest_dd_add(dst->m2, ftest_dd_add(s_m2, m2_cross));
	dst->n += src->n;

	if (fabs(dst->mean.hi) >= 1.0)
	{
		int			me;

		(void) frexp(dst->mean.hi, &me);
		if (me > 0)
			ftest_moments_rescale(dst, dst->scale_exp + (int32) me);
	}
}

static void
ftest_moments_send(StringInfo buf, const FTestMoments * m)
{
	uint8		flags = 0;

	pq_sendint64(buf, m->n);
	pq_sendfloat8(buf, m->mean.hi);
	pq_sendfloat8(buf, m->mean.lo);
	pq_sendfloat8(buf, m->m2.hi);
	pq_sendfloat8(buf, m->m2.lo);
	pq_sendint32(buf, (uint32) m->scale_exp);
	if (m->all_equal)
		flags |= 1;
	if (m->has_nan)
		flags |= 2;
	if (m->has_inf)
		flags |= 4;
	pq_sendbyte(buf, flags);
	pq_sendfloat8(buf, m->first_val);
}

static void
ftest_moments_recv(StringInfo buf, FTestMoments * m)
{
	uint8		flags;

	m->n = pq_getmsgint64(buf);
	m->mean.hi = pq_getmsgfloat8(buf);
	m->mean.lo = pq_getmsgfloat8(buf);
	m->m2.hi = pq_getmsgfloat8(buf);
	m->m2.lo = pq_getmsgfloat8(buf);
	m->scale_exp = (int32) pq_getmsgint(buf, 4);
	flags = (uint8) pq_getmsgbyte(buf);
	m->all_equal = (flags & 1) != 0;
	m->has_nan = (flags & 2) != 0;
	m->has_inf = (flags & 4) != 0;
	m->first_val = pq_getmsgfloat8(buf);
}

/*
 * Exact normalized 106-bit sample variance
 *   s^2 = (m2 / (n - 1)) * 2^(2 * scale_exp).
 */
static FTestVariance
ftest_compute_variance(const FTestMoments * m)
{
	FTestVariance v;
	FTestDD		raw;
	int			e;

	if (m->all_equal || m->m2.hi <= 0.0 || m->n < 2)
	{
		v.is_zero = true;
		v.mant = ftest_dd_zero();
		v.exp2 = 0;
		return v;
	}

	raw = ftest_dd_div(m->m2, ftest_dd_from_uint64((uint64) (m->n - 1)));
	if (raw.hi <= 0.0)
	{
		v.is_zero = true;
		v.mant = ftest_dd_zero();
		v.exp2 = 0;
		return v;
	}

	v.is_zero = false;
	v.mant.hi = frexp(raw.hi, &e);
	v.mant.lo = ftest_ldexp_safe(raw.lo, -(int64) e);
	v.exp2 = (int64) 2 * (int64) m->scale_exp + (int64) e;
	return v;
}

/*
 * Compare two normalized non-negative 106-bit variances: returns >0 if a > b,
 * <0 if a < b, 0 if tied.
 *
 * Aligns across adjacent power-of-2 boundaries (|exp2_a - exp2_b| <= 1) and
 * treats relative differences <= 1e-24 (~2^-80) as exact ties.  Because
 * double-double moment accumulation noise is O(2^-105) (~1e-32) while even a
 * 1-ULP difference between float8 sample variances is >= 2^-53 (~1.1e-16),
 * this resolves exact rational ties consistently across sequential and
 * arbitrary partial-state plans without conflating distinct float8 variances.
 */
static int
ftest_variance_cmp(const FTestVariance * a, const FTestVariance * b)
{
	int64		exp_diff;
	int64		max_e;
	FTestDD		ma;
	FTestDD		mb;
	FTestDD		diff;
	double		scale;

	if (a->is_zero && b->is_zero)
		return 0;
	if (a->is_zero)
		return -1;
	if (b->is_zero)
		return 1;

	exp_diff = a->exp2 - b->exp2;
	if (exp_diff > 1)
		return 1;
	if (exp_diff < -1)
		return -1;

	max_e = Max(a->exp2, b->exp2);
	ma = ftest_dd_ldexp_safe(a->mant, a->exp2 - max_e);
	mb = ftest_dd_ldexp_safe(b->mant, b->exp2 - max_e);
	diff = ftest_dd_sub(ma, mb);
	scale = (ma.hi > mb.hi) ? ma.hi : mb.hi;

	if (fabs(diff.hi) <= scale * 1.0e-24)
		return 0;
	return (diff.hi > 0.0) ? 1 : -1;
}

/*
 * Stirling correction series for lgamma(z) - ((z - 0.5)*log(z) - z + 0.5*log(2*pi))
 * for z >= 10.0, accurate to full IEEE-754 float8 precision.
 */
static double
stirling_corr(double z)
{
	double		inv = 1.0 / z;
	double		inv2 = inv * inv;

	return inv * (1.0 / 12.0 -
				  inv2 * (1.0 / 360.0 -
						  inv2 * (1.0 / 1260.0 - inv2 / 1680.0)));
}

/*
 * Cancellation-free log Beta(a, b) = lgamma(a) + lgamma(b) - lgamma(a + b).
 */
static double
log_beta_exact(double a, double b)
{
	if (a < b)
	{
		double		tmp = a;

		a = b;
		b = tmp;
	}

	if (a >= 10.0 && b >= 10.0)
	{
		double		ab = a + b;
		double		r = b / ab;

		return 0.5 * log(2.0 * M_PI) - 0.5 * log(ab) +
			(a - 0.5) * log1p(-r) + (b - 0.5) * log(r) +
			stirling_corr(a) + stirling_corr(b) - stirling_corr(ab);
	}

	if (a >= 10.0)
	{
		double		r = b / a;

		return lgamma(b) - b * log(a) - (a + b - 0.5) * log1p(r) + b +
			stirling_corr(a) - stirling_corr(a + b);
	}

	return lgamma(a) + lgamma(b) - lgamma(a + b);
}

/*
 * Regularized incomplete gamma P(a, z) (upper = false) or Q(a, z) (upper = true)
 * without 1 - x cancellation in either tail.
 */
static double
reg_inc_gamma(double a, double z, bool upper)
{
	if (z <= 0.0)
		return upper ? 1.0 : 0.0;

	if (z < a + 1.0)
	{
		double		ap = a;
		double		sum = 1.0 / a;
		double		del = sum;
		double		log_p;
		double		p;
		int			n;

		for (n = 1; n <= 500; n++)
		{
			ap += 1.0;
			del *= z / ap;
			sum += del;
			if (fabs(del) < fabs(sum) * 1.0e-15)
				break;
		}
		log_p = a * log(z) - z - lgamma(a) + log(sum);
		p = (log_p < -745.0) ? 0.0 : exp(log_p);
		if (p > 1.0)
			p = 1.0;
		return upper ? (1.0 - p) : p;
	}
	else
	{
		const double fpmin = 1.0e-300;
		double		bb = z + 1.0 - a;
		double		c = 1.0 / fpmin;
		double		d = 1.0 / bb;
		double		h = d;
		double		log_q;
		double		q;
		int			i;

		for (i = 1; i <= 500; i++)
		{
			double		an = -(double) i * ((double) i - a);
			double		del;

			bb += 2.0;
			d = an * d + bb;
			if (fabs(d) < fpmin)
				d = fpmin;
			c = bb + an / c;
			if (fabs(c) < fpmin)
				c = fpmin;
			d = 1.0 / d;
			del = d * c;
			h *= del;
			if (fabs(del - 1.0) <= 1.0e-15)
				break;
		}
		log_q = a * log(z) - z - lgamma(a) + log(h);
		q = (log_q < -745.0) ? 0.0 : exp(log_q);
		if (q > 1.0)
			q = 1.0;
		return upper ? q : (1.0 - q);
	}
}

/*
 * Modified Lentz continued fraction for regularized incomplete beta I_x(a, b).
 */
static double
betacf(double a, double b, double x)
{
	const int	maxit = 2000;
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
 * Regularized incomplete beta I_x(a, b) using complementary y = 1 - x to avoid
 * catastrophic cancellation when x is close to 1.0.
 */
static double
reg_inc_beta(double a, double b, double x, double y)
{
	double		log_x;
	double		log_y;
	double		log_bt;
	double		bt;
	double		p;

	if (x <= 0.0)
		return 0.0;
	if (y <= 0.0)
		return 1.0;

	/*
	 * Temme's (1992) O(1/a^2) asymptotic reduction to Q(b, z) avoids slow
	 * continued-fraction convergence when a is huge, b is moderate, and x is
	 * near 1.
	 */
	if (a >= 1.0e6 && b <= 100.0 && y < 0.01)
	{
		double		z = -(a + 0.5 * (b - 1.0)) * log1p(-y);

		p = reg_inc_gamma(b, z, true);
		if (p < 0.0)
			p = 0.0;
		else if (p > 1.0)
			p = 1.0;
		return p;
	}
	if (b >= 1.0e6 && a <= 100.0 && x < 0.01)
	{
		double		z = -(b + 0.5 * (a - 1.0)) * log1p(-x);

		p = reg_inc_gamma(a, z, false);
		if (p < 0.0)
			p = 0.0;
		else if (p > 1.0)
			p = 1.0;
		return p;
	}

	log_x = (y < 0.5) ? log1p(-y) : log(x);
	log_y = (x < 0.5) ? log1p(-x) : log(y);
	log_bt = a * log_x + b * log_y - log_beta_exact(a, b);
	bt = (log_bt < -745.0) ? 0.0 : exp(log_bt);

	if (x * (a + b + 2.0) < (a + 1.0))
		p = bt * betacf(a, b, x) / a;
	else
		p = 1.0 - bt * betacf(b, a, y) / b;

	if (p < 0.0)
		p = 0.0;
	else if (p > 1.0)
		p = 1.0;

	return p;
}

/*
 * Compute upper-tail P(F_{d1, d2} >= F) and two-sided 2*min(P(F <= F_obs),
 * P(F >= F_obs)) directly from exact normalized (f_mant, f_exp) so intermediate
 * d1 * F / d2 never overflows or loses precision.
 */
static void
ftest_eval_pvals(double f_mant, int64 f_exp, double d1, double d2,
				 double *p_upper_out, double *p_two_sided_out)
{
	int			e_d;
	double		u_mant;
	int64		u_exp;
	double		x;
	double		y;
	double		a_u = 0.5 * d2;
	double		b_u = 0.5 * d1;
	double		p_up;
	double		p_lo;
	double		p_small;

	u_mant = frexp((d1 / d2) * f_mant, &e_d);
	u_exp = f_exp + (int64) e_d;

	/*
	 * x = 1 / (1 + u), y = u / (1 + u) computed without 1 - x cancellation.
	 */
	if (u_exp > 1020)
	{
		x = 0.0;
		y = 1.0;
	}
	else if (u_exp < -1020)
	{
		x = 1.0;
		y = 0.0;
	}
	else
	{
		double		u = ldexp(u_mant, (int) u_exp);

		if (u >= 1.0)
		{
			double		inv_u = 1.0 / u;

			x = inv_u / (1.0 + inv_u);
			y = 1.0 / (1.0 + inv_u);
		}
		else
		{
			x = 1.0 / (1.0 + u);
			y = u / (1.0 + u);
		}
	}

	/* Evaluate the smaller tail directly to avoid 1 - ... cancellation */
	if (x * (a_u + b_u + 2.0) < (a_u + 1.0))
	{
		p_up = reg_inc_beta(a_u, b_u, x, y);
		p_lo = 1.0 - p_up;
	}
	else
	{
		p_lo = reg_inc_beta(b_u, a_u, y, x);
		p_up = 1.0 - p_lo;
	}

	*p_upper_out = p_up;
	p_small = (p_up < p_lo) ? p_up : p_lo;
	*p_two_sided_out = (2.0 * p_small > 1.0) ? 1.0 : (2.0 * p_small);
}

static FTestReturnKind
parse_ftest_return_kind(const text *ret_text, bool has_high_arg)
{
	char	   *str;
	FTestReturnKind kind;

	str = text_to_cstring(ret_text);

	if (strcmp(str, "TWO_SIDED_SIG") == 0)
		kind = FTEST_RET_TWO_SIDED_SIG;
	else if (strcmp(str, "ONE_SIDED_SIG") == 0)
		kind = FTEST_RET_ONE_SIDED_SIG;
	else if (strcmp(str, "STATISTIC") == 0)
		kind = FTEST_RET_STATISTIC;
	else if (strcmp(str, "DF_NUM") == 0)
		kind = FTEST_RET_DF_NUM;
	else if (strcmp(str, "DF_DEN") == 0)
		kind = FTEST_RET_DF_DEN;
	else
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid return_value \"%s\" for STATS_F_TEST", str),
				 errhint("Valid values are 'TWO_SIDED_SIG', 'ONE_SIDED_SIG', 'STATISTIC', 'DF_NUM', and 'DF_DEN'.")));

	pfree(str);

	if (has_high_arg && kind == FTEST_RET_TWO_SIDED_SIG)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("fourth argument expr3 is not allowed with 'TWO_SIDED_SIG' in STATS_F_TEST")));

	return kind;
}

static void
check_ftest_return_kind_consistent(FTestReturnKind * dst, FTestReturnKind kind)
{
	if (*dst == FTEST_RET_UNSET)
		*dst = kind;
	else if (*dst != kind)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("return_value argument to STATS_F_TEST must be constant across all rows")));
}

static void
init_ftest_typecache(FTestState * state, Oid grp_type, Oid collation,
					 MemoryContext cxt)
{
	TypeCacheEntry *typentry;

	typentry = lookup_type_cache(grp_type, TYPECACHE_CMP_PROC_FINFO);
	if (!OidIsValid(typentry->cmp_proc_finfo.fn_oid))
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_FUNCTION),
				 errmsg("could not identify a comparison function for type %s",
						format_type_be(grp_type))));

	state->grp_type = grp_type;
	state->grp_collation = collation;
	state->grp_typlen = typentry->typlen;
	state->grp_typbyval = typentry->typbyval;
	fmgr_info_cxt(typentry->cmp_proc_finfo.fn_oid, &state->cmp_finfo, cxt);
	state->cmp_initialized = true;
}

static int32
ftest_cmp(FTestState * state, Datum a, Datum b)
{
	return DatumGetInt32(FunctionCall2Coll(&state->cmp_finfo,
										   state->grp_collation,
										   a, b));
}

static void
record_ftest_high(FTestState * state, bool high_is_null, Datum high_val,
				  MemoryContext aggcontext)
{
	if (!state->has_high_arg)
	{
		state->has_high_arg = true;
		state->high_is_null = high_is_null;
		if (!high_is_null)
		{
			MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);

			state->high_val = datumCopy(high_val,
										state->grp_typbyval,
										state->grp_typlen);
			state->has_high_val = true;
			MemoryContextSwitchTo(oldcxt);
		}
		return;
	}

	if (state->high_is_null != high_is_null ||
		(!high_is_null && ftest_cmp(state, state->high_val, high_val) != 0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("fourth argument expr3 to STATS_F_TEST must be constant across all rows")));
}

static Datum
ftest_transfn_common(FunctionCallInfo fcinfo, bool has_ret, bool has_high)
{
	MemoryContext aggcontext;
	FTestState *state;
	FTestReturnKind kind = FTEST_RET_TWO_SIDED_SIG;
	bool		grp_isnull;
	bool		val_isnull;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "aggregate function called in non-aggregate context");

	if (has_ret)
	{
		text	   *ret_text;

		if (PG_ARGISNULL(3))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("return_value argument to STATS_F_TEST cannot be NULL")));

		ret_text = PG_GETARG_TEXT_PP(3);
		kind = parse_ftest_return_kind(ret_text, has_high);
		PG_FREE_IF_COPY(ret_text, 3);
	}

	state = PG_ARGISNULL(0) ? NULL : (FTestState *) PG_GETARG_POINTER(0);
	if (state == NULL)
	{
		Oid			grp_type = get_fn_expr_argtype(fcinfo->flinfo, 1);

		if (!OidIsValid(grp_type))
			elog(ERROR, "could not determine grouping type for STATS_F_TEST");

		state = (FTestState *) MemoryContextAllocZero(aggcontext,
													  sizeof(FTestState));
		init_ftest_typecache(state, grp_type, PG_GET_COLLATION(), aggcontext);
	}

	check_ftest_return_kind_consistent(&state->ret_kind, kind);

	if (has_high)
		record_ftest_high(state, PG_ARGISNULL(4),
						  PG_ARGISNULL(4) ? (Datum) 0 : PG_GETARG_DATUM(4),
						  aggcontext);

	grp_isnull = PG_ARGISNULL(1);
	val_isnull = PG_ARGISNULL(2);

	if (!grp_isnull && !val_isnull)
	{
		Datum		grp_val = PG_GETARG_DATUM(1);
		double		x = PG_GETARG_FLOAT8(2);
		int			i;
		bool		matched = false;

		for (i = 0; i < state->ngroups; i++)
		{
			if (ftest_cmp(state, state->grp_key[i], grp_val) == 0)
			{
				ftest_moments_add(&state->grp_m[i], x);
				matched = true;
				break;
			}
		}

		if (!matched)
		{
			if (state->ngroups < 2)
			{
				MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);
				int			idx = state->ngroups;

				state->grp_key[idx] = datumCopy(grp_val,
												state->grp_typbyval,
												state->grp_typlen);
				MemoryContextSwitchTo(oldcxt);
				ftest_moments_add(&state->grp_m[idx], x);
				state->ngroups++;
			}
			else
			{
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						 errmsg("grouping expression in STATS_F_TEST must have at most two distinct values")));
			}
		}
	}

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ftest_transfn2(PG_FUNCTION_ARGS)
{
	return ftest_transfn_common(fcinfo, false, false);
}

Datum
ora_stats_ftest_transfn3(PG_FUNCTION_ARGS)
{
	return ftest_transfn_common(fcinfo, true, false);
}

Datum
ora_stats_ftest_transfn4(PG_FUNCTION_ARGS)
{
	return ftest_transfn_common(fcinfo, true, true);
}

Datum
ora_stats_ftest_combine(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext;
	FTestState *state1;
	FTestState *state2;
	int			j;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "aggregate function called in non-aggregate context");

	state1 = PG_ARGISNULL(0) ? NULL : (FTestState *) PG_GETARG_POINTER(0);
	state2 = PG_ARGISNULL(1) ? NULL : (FTestState *) PG_GETARG_POINTER(1);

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

		state1 = (FTestState *) MemoryContextAllocZero(aggcontext,
													   sizeof(FTestState));
		init_ftest_typecache(state1, state2->grp_type,
							 state2->grp_collation, aggcontext);
		state1->ret_kind = state2->ret_kind;
		state1->has_high_arg = state2->has_high_arg;
		state1->high_is_null = state2->high_is_null;
		state1->has_high_val = state2->has_high_val;
		state1->ngroups = state2->ngroups;

		oldcxt = MemoryContextSwitchTo(aggcontext);
		if (state2->has_high_val)
			state1->high_val = datumCopy(state2->high_val,
										 state1->grp_typbyval,
										 state1->grp_typlen);
		for (i = 0; i < state2->ngroups; i++)
		{
			state1->grp_key[i] = datumCopy(state2->grp_key[i],
										   state1->grp_typbyval,
										   state1->grp_typlen);
			state1->grp_m[i] = state2->grp_m[i];
		}
		MemoryContextSwitchTo(oldcxt);

		PG_RETURN_POINTER(state1);
	}

	if (!state1->cmp_initialized)
		init_ftest_typecache(state1, state1->grp_type,
							 state1->grp_collation, aggcontext);

	if (state2->ret_kind != FTEST_RET_UNSET)
		check_ftest_return_kind_consistent(&state1->ret_kind, state2->ret_kind);

	if (state2->has_high_arg)
		record_ftest_high(state1, state2->high_is_null,
						  state2->has_high_val ? state2->high_val : (Datum) 0,
						  aggcontext);

	for (j = 0; j < state2->ngroups; j++)
	{
		int			i;
		bool		matched = false;

		for (i = 0; i < state1->ngroups; i++)
		{
			if (ftest_cmp(state1, state1->grp_key[i], state2->grp_key[j]) == 0)
			{
				ftest_moments_combine(&state1->grp_m[i], &state2->grp_m[j]);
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
				state1->grp_m[idx] = state2->grp_m[j];
				state1->ngroups++;
			}
			else
			{
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						 errmsg("grouping expression in STATS_F_TEST must have at most two distinct values")));
			}
		}
	}

	PG_RETURN_POINTER(state1);
}

static void
ftest_send_datum(StringInfo buf, Datum val, bool typbyval, int16 typlen)
{
	Size		needed = datumEstimateSpace(val, false, typbyval, typlen);
	char	   *tmp = (char *) palloc(needed);
	char	   *ptr = tmp;

	datumSerialize(val, false, typbyval, typlen, &ptr);
	pq_sendint32(buf, (uint32) (ptr - tmp));
	pq_sendbytes(buf, tmp, (int) (ptr - tmp));
	pfree(tmp);
}

static Datum
ftest_recv_datum(StringInfo buf)
{
	int			len = pq_getmsgint(buf, 4);
	const char *raw;
	char	   *tmp;
	char	   *ptr;
	int			header;
	bool		isnull = false;
	Datum		val;

	if (len < (int) sizeof(int))
		elog(ERROR, "invalid serialized datum length %d in STATS_F_TEST", len);

	raw = pq_getmsgbytes(buf, len);
	tmp = (char *) palloc(len);
	memcpy(tmp, raw, len);

	/* Validate 4-byte datumSerialize header against total payload length */
	memcpy(&header, tmp, sizeof(int));
	if (header == -1)
	{
		if ((Size) len != sizeof(int) + sizeof(Datum))
			elog(ERROR, "corrupt pass-by-value datum length %d in STATS_F_TEST",
				 len);
	}
	else if (header > 0)
	{
		if ((Size) len != sizeof(int) + (Size) header)
			elog(ERROR, "corrupt pass-by-reference datum length %d (header %d) in STATS_F_TEST",
				 len, header);
	}
	else
	{
		elog(ERROR, "unexpected serialized datum header %d in STATS_F_TEST",
			 header);
	}

	ptr = tmp;
	val = datumRestore(&ptr, &isnull);
	if (ptr != tmp + len || isnull)
		elog(ERROR, "corrupt serialized datum payload in STATS_F_TEST");
	pfree(tmp);

	return val;
}

Datum
ora_stats_ftest_serialize(PG_FUNCTION_ARGS)
{
	FTestState *state = (FTestState *) PG_GETARG_POINTER(0);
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
	pq_sendbyte(&buf, flags);
	pq_sendbyte(&buf, (uint8) state->ngroups);

	if (state->has_high_val)
		ftest_send_datum(&buf, state->high_val,
						 state->grp_typbyval, state->grp_typlen);

	for (i = 0; i < state->ngroups; i++)
	{
		ftest_send_datum(&buf, state->grp_key[i],
						 state->grp_typbyval, state->grp_typlen);
		ftest_moments_send(&buf, &state->grp_m[i]);
	}

	PG_RETURN_BYTEA_P(pq_endtypsend(&buf));
}

Datum
ora_stats_ftest_deserialize(PG_FUNCTION_ARGS)
{
	bytea	   *sstate = PG_GETARG_BYTEA_PP(0);
	FTestState *state;
	StringInfoData buf;
	uint8		flags;
	int			i;

	if (!AggCheckCallContext(fcinfo, NULL))
		elog(ERROR, "aggregate function called in non-aggregate context");

	/*
	 * Allocate transient deserialized state and restored datums in
	 * CurrentMemoryContext so parallel combine never leaks per-worker states
	 * into aggcontext.
	 */
	state = (FTestState *) palloc0(sizeof(FTestState));

	initReadOnlyStringInfo(&buf, VARDATA_ANY(sstate), VARSIZE_ANY_EXHDR(sstate));
	state->grp_type = (Oid) pq_getmsgint(&buf, 4);
	state->grp_collation = (Oid) pq_getmsgint(&buf, 4);
	get_typlenbyval(state->grp_type, &state->grp_typlen, &state->grp_typbyval);
	state->cmp_initialized = false;

	state->ret_kind = (FTestReturnKind) pq_getmsgbyte(&buf);
	flags = (uint8) pq_getmsgbyte(&buf);
	state->has_high_arg = (flags & 1) != 0;
	state->high_is_null = (flags & 2) != 0;
	state->has_high_val = (flags & 4) != 0;
	state->ngroups = (int32) pq_getmsgbyte(&buf);

	if (state->ngroups < 0 || state->ngroups > 2)
		elog(ERROR, "invalid serialized group count %d in STATS_F_TEST",
			 state->ngroups);

	if (state->has_high_val)
		state->high_val = ftest_recv_datum(&buf);

	for (i = 0; i < state->ngroups; i++)
	{
		state->grp_key[i] = ftest_recv_datum(&buf);
		ftest_moments_recv(&buf, &state->grp_m[i]);
	}

	pq_getmsgend(&buf);
	PG_FREE_IF_COPY(sstate, 0);

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ftest_finalfn(PG_FUNCTION_ARGS)
{
	FTestState *state;
	FTestVariance v0;
	FTestVariance v1;
	int			idx_num;
	int			idx_den;
	const		FTestMoments *m_num;
	const		FTestMoments *m_den;
	FTestVariance v_num;
	FTestVariance v_den;
	double		df_num;
	double		df_den;
	double		f_mant;
	int64		f_exp;
	int			e_f;
	double		p_upper;
	double		p_two_sided;

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	state = (FTestState *) PG_GETARG_POINTER(0);

	if (!state->cmp_initialized)
	{
		MemoryContext aggcontext;

		if (AggCheckCallContext(fcinfo, &aggcontext))
			init_ftest_typecache(state, state->grp_type,
								 state->grp_collation, aggcontext);
		else
			init_ftest_typecache(state, state->grp_type,
								 state->grp_collation, CurrentMemoryContext);
	}

	if (state->has_high_arg && state->high_is_null)
		PG_RETURN_NULL();

	if (state->ngroups < 2)
		PG_RETURN_NULL();

	if (state->grp_m[0].has_nan || state->grp_m[0].has_inf ||
		state->grp_m[1].has_nan || state->grp_m[1].has_inf)
		PG_RETURN_NULL();

	if (state->grp_m[0].n < 2 || state->grp_m[1].n < 2)
		PG_RETURN_NULL();

	v0 = ftest_compute_variance(&state->grp_m[0]);
	v1 = ftest_compute_variance(&state->grp_m[1]);

	if (state->has_high_arg)
	{
		if (ftest_cmp(state, state->grp_key[0], state->high_val) == 0)
		{
			idx_num = 0;
			idx_den = 1;
		}
		else if (ftest_cmp(state, state->grp_key[1], state->high_val) == 0)
		{
			idx_num = 1;
			idx_den = 0;
		}
		else
			PG_RETURN_NULL();
	}
	else
	{
		/*
		 * When expr3 is omitted, Oracle places the larger variance in the
		 * numerator (F >= 1).  Break exact variance ties deterministically
		 * using the higher sort-order group key.
		 */
		int			vcmp = ftest_variance_cmp(&v0, &v1);

		if (vcmp > 0 ||
			(vcmp == 0 &&
			 ftest_cmp(state, state->grp_key[0], state->grp_key[1]) >= 0))
		{
			idx_num = 0;
			idx_den = 1;
		}
		else
		{
			idx_num = 1;
			idx_den = 0;
		}
	}

	m_num = &state->grp_m[idx_num];
	m_den = &state->grp_m[idx_den];
	v_num = (idx_num == 0) ? v0 : v1;
	v_den = (idx_den == 0) ? v0 : v1;

	df_num = (double) (m_num->n - 1);
	df_den = (double) (m_den->n - 1);

	if (state->ret_kind == FTEST_RET_DF_NUM)
		PG_RETURN_FLOAT8(df_num);
	if (state->ret_kind == FTEST_RET_DF_DEN)
		PG_RETURN_FLOAT8(df_den);

	/* Zero-variance boundary cases */
	if (v_num.is_zero && v_den.is_zero)
		PG_RETURN_NULL();

	if (v_den.is_zero)
	{
		/*
		 * Positive variance over zero variance: F is undefined (division by
		 * zero) for STATISTIC / ONE_SIDED_SIG; two-sided significance is the
		 * exact limit 0.0 (symmetric with 0 / positive).
		 */
		if (state->ret_kind == FTEST_RET_TWO_SIDED_SIG)
			PG_RETURN_FLOAT8(0.0);
		PG_RETURN_NULL();
	}

	if (v_num.is_zero)
	{
		if (state->ret_kind == FTEST_RET_STATISTIC)
			PG_RETURN_FLOAT8(0.0);
		if (state->ret_kind == FTEST_RET_ONE_SIDED_SIG)
			PG_RETURN_FLOAT8(1.0);
		PG_RETURN_FLOAT8(0.0);
	}

	{
		FTestDD		f_dd = ftest_dd_div(v_num.mant, v_den.mant);

		f_mant = frexp(f_dd.hi, &e_f);
		f_exp = v_num.exp2 - v_den.exp2 + (int64) e_f;
	}

	if (state->ret_kind == FTEST_RET_STATISTIC)
	{
		double		f_stat = ftest_ldexp_safe(f_mant, f_exp);

		if (isinf(f_stat) || isnan(f_stat))
			PG_RETURN_NULL();
		PG_RETURN_FLOAT8(f_stat);
	}

	ftest_eval_pvals(f_mant, f_exp, df_num, df_den, &p_upper, &p_two_sided);

	if (state->ret_kind == FTEST_RET_ONE_SIDED_SIG)
		PG_RETURN_FLOAT8(p_upper);

	PG_RETURN_FLOAT8(p_two_sided);
}
