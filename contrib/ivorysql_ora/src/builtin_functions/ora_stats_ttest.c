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
 * Uses exact power-of-2 scaled Welford/Chan online moment accumulation so
 * large-offset, extreme-magnitude, and parallel-combined datasets avoid
 * overflow, underflow, and catastrophic cancellation, paired with a
 * regularized incomplete beta evaluation of Student's t significance.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_functions/ora_stats_ttest.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include <math.h>
#include <string.h>

#include "fmgr.h"
#include "libpq/pqformat.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/numeric.h"
#include "utils/typcache.h"

PG_FUNCTION_INFO_V1(ora_stats_ttest_one_transfn1);
PG_FUNCTION_INFO_V1(ora_stats_ttest_one_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_ttest_one_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_ttest_paired_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_ttest_paired_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_ttest_one_combine);
PG_FUNCTION_INFO_V1(ora_stats_ttest_one_serialize);
PG_FUNCTION_INFO_V1(ora_stats_ttest_one_deserialize);
PG_FUNCTION_INFO_V1(ora_stats_ttest_one_finalfn);

PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_ttest_indep_transfn4);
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
 * Origin-relative, exact power-of-2 scaled Welford/Chan online moment state.
 * The first finite observation is retained as origin * 2^origin_exp so small
 * deviations from a large sample offset (e.g. {2^52, 2^52 + 1}) retain exact
 * sub-ULP mean precision.  Deviations d_i = x_i - origin * 2^origin_exp are
 * represented as d_i,s = d_i * 2^(-scale_exp) so |d_i,s| <= 1.0 and
 * m2 = sum((d_i,s - mean_off)^2) never overflows or underflows float8.
 */
typedef struct TTestMoments
{
	int64		n;
	int32		origin_exp;
	double		origin;
	int32		scale_exp;
	double		mean_off;
	double		m2;
	bool		has_nan;
	bool		has_inf;
	bool		all_equal;
}			TTestMoments;

typedef struct TTestOneState
{
	TTestMoments m;
	TTestReturnKind ret_kind;
	bool		has_mu0;
	bool		mu0_is_null;
	double		mu0;
}			TTestOneState;

typedef struct TTestIndepState
{
	Oid			grp_type;
	Oid			grp_collation;
	int16		grp_typlen;
	bool		grp_typbyval;
	bool		cmp_initialized;
	FmgrInfo	cmp_finfo;

	TTestReturnKind ret_kind;
	bool		has_high_arg;
	bool		high_is_null;
	bool		has_high_val;
	Datum		high_val;

	int32		ngroups;
	Datum		grp_key[2];
	TTestMoments grp_m[2];
}			TTestIndepState;

/* -------------------------------------------------------------------------
 * Numerical helpers: safe scaling, Welford/Chan moments, incomplete beta
 * -------------------------------------------------------------------------
 */

static inline double
ttest_ldexp_safe(double val, int exp_delta)
{
	if (val == 0.0 || exp_delta == 0)
		return val;
	if (exp_delta < -2048)
		return 0.0;
	if (exp_delta > 2048)
		return (val > 0.0) ? INFINITY : -INFINITY;
	return ldexp(val, exp_delta);
}

/*
 * Compute (a * 2^ea) - (b * 2^eb) as (*mant_out) * 2^(*exp_out), where
 * *mant_out is either 0.0 (with *exp_out = 0) or normalized in (-1, -0.5] U
 * [0.5, 1).  Avoids intermediate overflow, subnormal underflow, and
 * zero-operand scale pollution.
 */
static void
ttest_sub_scaled(double a, int ea, double b, int eb,
				 double *mant_out, int *exp_out)
{
	int			fa = 0;
	int			fb = 0;
	double		ma;
	double		mb;
	int			exp_a;
	int			exp_b;
	int			top_exp;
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
		*exp_out = fa + ea;
		return;
	}
	if (a == 0.0)
	{
		*mant_out = frexp(-b, &fb);
		*exp_out = fb + eb;
		return;
	}

	ma = frexp(a, &fa);
	mb = frexp(b, &fb);
	exp_a = fa + ea;
	exp_b = fb + eb;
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
	*exp_out = top_exp + fd;
}

static inline void
ttest_add_scaled(double a, int ea, double b, int eb,
				 double *mant_out, int *exp_out)
{
	ttest_sub_scaled(a, ea, -b, eb, mant_out, exp_out);
}

static void
ttest_moments_rescale(TTestMoments * m, int new_exp)
{
	int			d;

	if (new_exp == m->scale_exp)
		return;

	if (m->mean_off == 0.0 && m->m2 == 0.0)
	{
		m->scale_exp = new_exp;
		return;
	}

	d = new_exp - m->scale_exp;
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
ttest_moments_add_scaled(TTestMoments * m, double x, int extra_exp)
{
	int			x_exp;
	double		dmant;
	int			dexp;
	double		ds;
	double		delta;
	double		delta2;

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

	x_exp = (x == 0.0) ? 0 : extra_exp;

	if (m->n == 0)
	{
		m->n = 1;
		m->origin = (x == 0.0) ? 0.0 : x;
		m->origin_exp = x_exp;
		m->scale_exp = 0;
		m->mean_off = 0.0;
		m->m2 = 0.0;
		m->all_equal = true;
		return;
	}

	if (m->all_equal && x_exp == m->origin_exp && x == m->origin)
	{
		m->n++;
		return;
	}

	m->all_equal = false;

	ttest_sub_scaled(x, x_exp, m->origin, m->origin_exp, &dmant, &dexp);
	if (dmant != 0.0)
	{
		if (m->mean_off == 0.0 && m->m2 == 0.0)
			m->scale_exp = dexp;
		else if (dexp > m->scale_exp)
			ttest_moments_rescale(m, dexp);
	}

	ds = ttest_ldexp_safe(dmant, dexp - m->scale_exp);
	m->n++;
	delta = ds - m->mean_off;
	m->mean_off += delta / (double) m->n;
	delta2 = ds - m->mean_off;
	m->m2 += delta * delta2;
	if (m->m2 < 0.0)
		m->m2 = 0.0;
}

static void
ttest_moments_add(TTestMoments * m, double x)
{
	ttest_moments_add_scaled(m, x, 0);
}

static void
ttest_moments_add_diff(TTestMoments * m, double x, double y)
{
	double		d;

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

	d = x - y;
	if (isinf(d))
		ttest_moments_add_scaled(m, 0.5 * x - 0.5 * y, 1);
	else
		ttest_moments_add_scaled(m, d, 0);
}

static void
ttest_moments_combine(TTestMoments * dst, const TTestMoments * src)
{
	bool		has_nan = dst->has_nan || src->has_nan;
	bool		has_inf = dst->has_inf || src->has_inf;
	bool		has_exp = false;
	int			new_exp = 0;
	double		omant;
	int			oexp;
	double		odiff_s;
	double		s_mean_off;
	double		s_m2;
	double		n_a;
	double		n_b;
	double		n_ab;
	double		delta;
	int			d_src;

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

	if (dst->all_equal && src->all_equal &&
		dst->origin_exp == src->origin_exp && dst->origin == src->origin)
	{
		dst->n += src->n;
		return;
	}

	dst->all_equal = false;

	/* Express src->origin relative to dst->origin as omant * 2^oexp */
	ttest_sub_scaled(src->origin, src->origin_exp,
					 dst->origin, dst->origin_exp,
					 &omant, &oexp);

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
	if (omant != 0.0)
	{
		if (!has_exp || oexp > new_exp)
			new_exp = oexp;
		has_exp = true;
	}

	ttest_moments_rescale(dst, new_exp);

	d_src = new_exp - src->scale_exp;
	s_mean_off = ttest_ldexp_safe(src->mean_off, -d_src);
	if (d_src > 1024)
		s_m2 = 0.0;
	else if (d_src < -1024)
		s_m2 = (src->m2 > 0.0) ? INFINITY : 0.0;
	else
		s_m2 = ttest_ldexp_safe(src->m2, -2 * d_src);

	odiff_s = ttest_ldexp_safe(omant, oexp - new_exp);

	n_a = (double) dst->n;
	n_b = (double) src->n;
	n_ab = n_a + n_b;
	delta = (odiff_s + s_mean_off) - dst->mean_off;

	dst->mean_off += delta * (n_b / n_ab);
	dst->m2 += s_m2 + delta * delta * ((n_a / n_ab) * n_b);
	dst->n += src->n;
	if (dst->m2 < 0.0)
		dst->m2 = 0.0;

	/* Keep |mean_off| < 1.0 across arbitrary combine trees */
	if (fabs(dst->mean_off) >= 1.0)
	{
		int			me;

		(void) frexp(fabs(dst->mean_off), &me);
		if (me > 0)
			ttest_moments_rescale(dst, dst->scale_exp + me);
	}
}

/*
 * Compute (mean1 - mean2) as (*mant_out) * 2^(*exp_out), preserving small
 * differences across large shared offsets and avoiding zero-group scale
 * pollution when one group has zero mean.
 */
static void
ttest_moments_mean_diff(const TTestMoments * m1, const TTestMoments * m2,
						double *mant_out, int *exp_out)
{
	double		omant;
	int			oexp;
	double		off_mant;
	int			off_exp;

	ttest_sub_scaled(m1->origin, m1->origin_exp,
					 m2->origin, m2->origin_exp,
					 &omant, &oexp);
	ttest_sub_scaled(m1->mean_off, m1->scale_exp,
					 m2->mean_off, m2->scale_exp,
					 &off_mant, &off_exp);
	ttest_add_scaled(omant, oexp, off_mant, off_exp, mant_out, exp_out);
}

static void
ttest_moments_send(StringInfo buf, const TTestMoments * m)
{
	uint8		flags = 0;

	if (m->has_nan)
		flags |= 1;
	if (m->has_inf)
		flags |= 2;
	if (m->all_equal)
		flags |= 4;

	pq_sendint64(buf, m->n);
	pq_sendint32(buf, (uint32) m->origin_exp);
	pq_sendfloat8(buf, m->origin);
	pq_sendint32(buf, (uint32) m->scale_exp);
	pq_sendfloat8(buf, m->mean_off);
	pq_sendfloat8(buf, m->m2);
	pq_sendbyte(buf, flags);
}

static void
ttest_moments_recv(StringInfo buf, TTestMoments * m)
{
	uint8		flags;

	m->n = pq_getmsgint64(buf);
	m->origin_exp = (int32) pq_getmsgint(buf, 4);
	m->origin = pq_getmsgfloat8(buf);
	m->scale_exp = (int32) pq_getmsgint(buf, 4);
	m->mean_off = pq_getmsgfloat8(buf);
	m->m2 = pq_getmsgfloat8(buf);
	flags = (uint8) pq_getmsgbyte(buf);
	m->has_nan = (flags & 1) != 0;
	m->has_inf = (flags & 2) != 0;
	m->all_equal = (flags & 4) != 0;
}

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
	if (r > 1.0e150)
		return 0.0;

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
 * Upper-tail one-sided p-value P(T_df >= t).
 */
static double
student_t_one_sided_p(double t_stat, double df)
{
	double		p2 = student_t_two_sided_p(t_stat, df);

	if (t_stat >= 0.0)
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
	return DirectFunctionCall1(float8_numeric, Float8GetDatum(val));
}

static Datum
ttest_finish_result(TTestReturnKind ret_kind, double t_stat, double df, bool *isnull)
{
	*isnull = false;

	switch (ret_kind)
	{
		case TTEST_RET_DF:
			return ttest_float8_to_number(df);
		case TTEST_RET_STATISTIC:
			return ttest_float8_to_number(t_stat);
		case TTEST_RET_ONE_SIDED_SIG:
			return ttest_float8_to_number(student_t_one_sided_p(t_stat, df));
		case TTEST_RET_TWO_SIDED_SIG:
		case TTEST_RET_UNSET:
			return ttest_float8_to_number(student_t_two_sided_p(t_stat, df));
	}

	*isnull = true;
	return (Datum) 0;
}

/* -------------------------------------------------------------------------
 * STATS_T_TEST_ONE & STATS_T_TEST_PAIRED
 * -------------------------------------------------------------------------
 */

static TTestOneState *
get_or_init_ttest_one_state(FunctionCallInfo fcinfo)
{
	MemoryContext aggcontext;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "aggregate function called in non-aggregate context");

	if (PG_ARGISNULL(0))
		return (TTestOneState *) MemoryContextAllocZero(aggcontext,
														sizeof(TTestOneState));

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

Datum
ora_stats_ttest_one_transfn1(PG_FUNCTION_ARGS)
{
	TTestOneState *state = get_or_init_ttest_one_state(fcinfo);

	check_ttest_return_kind_consistent(&state->ret_kind, TTEST_RET_TWO_SIDED_SIG);
	record_ttest_mu0(state, false, 0.0);

	if (!PG_ARGISNULL(1))
		ttest_moments_add(&state->m, PG_GETARG_FLOAT8(1));

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ttest_one_transfn2(PG_FUNCTION_ARGS)
{
	TTestOneState *state = get_or_init_ttest_one_state(fcinfo);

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
	TTestOneState *state = get_or_init_ttest_one_state(fcinfo);
	TTestReturnKind kind;

	if (PG_ARGISNULL(3))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("return_value argument in STATS_T_TEST_ONE cannot be NULL")));

	{
		text	   *ret_arg = PG_GETARG_TEXT_PP(3);

		kind = parse_ttest_return_kind(ret_arg, false);
		PG_FREE_IF_COPY(ret_arg, 3);
	}
	check_ttest_return_kind_consistent(&state->ret_kind, kind);
	record_ttest_mu0(state, PG_ARGISNULL(2),
					 PG_ARGISNULL(2) ? 0.0 : PG_GETARG_FLOAT8(2));

	if (!PG_ARGISNULL(1))
		ttest_moments_add(&state->m, PG_GETARG_FLOAT8(1));

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ttest_paired_transfn2(PG_FUNCTION_ARGS)
{
	TTestOneState *state = get_or_init_ttest_one_state(fcinfo);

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
	TTestOneState *state = get_or_init_ttest_one_state(fcinfo);
	TTestReturnKind kind;

	if (PG_ARGISNULL(3))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("return_value argument in STATS_T_TEST_PAIRED cannot be NULL")));

	{
		text	   *ret_arg = PG_GETARG_TEXT_PP(3);

		kind = parse_ttest_return_kind(ret_arg, false);
		PG_FREE_IF_COPY(ret_arg, 3);
	}
	check_ttest_return_kind_consistent(&state->ret_kind, kind);
	record_ttest_mu0(state, false, 0.0);

	if (!PG_ARGISNULL(1) && !PG_ARGISNULL(2))
		ttest_moments_add_diff(&state->m,
							   PG_GETARG_FLOAT8(1),
							   PG_GETARG_FLOAT8(2));

	PG_RETURN_POINTER(state);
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
		state1 = (TTestOneState *) MemoryContextAlloc(aggcontext,
													  sizeof(TTestOneState));
		*state1 = *state2;
		PG_RETURN_POINTER(state1);
	}

	if (state2->ret_kind != TTEST_RET_UNSET)
		check_ttest_return_kind_consistent(&state1->ret_kind, state2->ret_kind);
	if (state2->has_mu0)
		record_ttest_mu0(state1, state2->mu0_is_null, state2->mu0);

	ttest_moments_combine(&state1->m, &state2->m);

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

	pq_begintypsend(&buf);
	ttest_moments_send(&buf, &state->m);
	pq_sendbyte(&buf, (uint8) state->ret_kind);
	if (state->has_mu0)
		flags |= 1;
	if (state->mu0_is_null)
		flags |= 2;
	pq_sendbyte(&buf, flags);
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
	ttest_moments_recv(&buf, &state->m);
	state->ret_kind = (TTestReturnKind) pq_getmsgbyte(&buf);
	flags = (uint8) pq_getmsgbyte(&buf);
	state->has_mu0 = (flags & 1) != 0;
	state->mu0_is_null = (flags & 2) != 0;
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
	double		t_stat;
	double		omant;
	int			oexp;
	double		dmant;
	int			dexp;
	bool		isnull = false;
	Datum		res;

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	state = (TTestOneState *) PG_GETARG_POINTER(0);

	if (state->mu0_is_null || isnan(state->mu0) || isinf(state->mu0))
		PG_RETURN_NULL();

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

	ttest_sub_scaled(state->m.origin, state->m.origin_exp,
					 state->mu0, 0, &omant, &oexp);
	ttest_add_scaled(omant, oexp,
					 state->m.mean_off, state->m.scale_exp,
					 &dmant, &dexp);

	if (dmant == 0.0)
		t_stat = 0.0;
	else
	{
		int			se_e;
		double		se_m = frexp(se_at_m, &se_e);

		t_stat = ttest_ldexp_safe(dmant / se_m,
								  dexp - (state->m.scale_exp + se_e));
	}

	if (isnan(t_stat))
		PG_RETURN_NULL();

	res = ttest_finish_result(state->ret_kind, t_stat, df, &isnull);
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
get_or_init_ttest_indep_state(FunctionCallInfo fcinfo, MemoryContext *aggcxt_out)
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

static void
record_ttest_indep_high(TTestIndepState * state, bool isnull, Datum val,
						MemoryContext aggcontext)
{
	if (!state->has_high_arg)
	{
		state->has_high_arg = true;
		state->high_is_null = isnull;
		if (!isnull)
		{
			MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);

			state->high_val = datumCopy(val, state->grp_typbyval, state->grp_typlen);
			MemoryContextSwitchTo(oldcxt);
			state->has_high_val = true;
		}
		return;
	}

	if (state->high_is_null != isnull)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("fourth argument in STATS_T_TEST_INDEP/INDEPU must be constant across rows")));

	if (!isnull && ttest_indep_cmp(state, state->high_val, val) != 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("fourth argument in STATS_T_TEST_INDEP/INDEPU must be constant across rows")));
}

static void
add_ttest_indep_row(TTestIndepState * state, Datum grp_key,
					bool val_isnull, double val,
					MemoryContext aggcontext)
{
	int			i;

	for (i = 0; i < state->ngroups; i++)
	{
		if (ttest_indep_cmp(state, state->grp_key[i], grp_key) == 0)
		{
			if (!val_isnull)
				ttest_moments_add(&state->grp_m[i], val);
			return;
		}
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
		if (!val_isnull)
			ttest_moments_add(&state->grp_m[idx], val);
		state->ngroups++;
		return;
	}

	ereport(ERROR,
			(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
			 errmsg("grouping expression in STATS_T_TEST_INDEP/INDEPU must have at most two distinct values")));
}

Datum
ora_stats_ttest_indep_transfn2(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext;
	TTestIndepState *state = get_or_init_ttest_indep_state(fcinfo, &aggcontext);

	check_ttest_return_kind_consistent(&state->ret_kind, TTEST_RET_TWO_SIDED_SIG);

	if (!PG_ARGISNULL(1))
		add_ttest_indep_row(state, PG_GETARG_DATUM(1),
							PG_ARGISNULL(2),
							PG_ARGISNULL(2) ? 0.0 : PG_GETARG_FLOAT8(2),
							aggcontext);

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ttest_indep_transfn3(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext;
	TTestIndepState *state = get_or_init_ttest_indep_state(fcinfo, &aggcontext);
	TTestReturnKind kind;

	if (PG_ARGISNULL(3))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("return_value argument in STATS_T_TEST_INDEP/INDEPU cannot be NULL")));

	{
		text	   *ret_arg = PG_GETARG_TEXT_PP(3);

		kind = parse_ttest_return_kind(ret_arg, false);
		PG_FREE_IF_COPY(ret_arg, 3);
	}
	check_ttest_return_kind_consistent(&state->ret_kind, kind);

	if (!PG_ARGISNULL(1))
		add_ttest_indep_row(state, PG_GETARG_DATUM(1),
							PG_ARGISNULL(2),
							PG_ARGISNULL(2) ? 0.0 : PG_GETARG_FLOAT8(2),
							aggcontext);

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ttest_indep_transfn4(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext;
	TTestIndepState *state = get_or_init_ttest_indep_state(fcinfo, &aggcontext);
	TTestReturnKind kind;

	if (PG_ARGISNULL(3))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("return_value argument in STATS_T_TEST_INDEP/INDEPU cannot be NULL")));

	{
		text	   *ret_arg = PG_GETARG_TEXT_PP(3);

		kind = parse_ttest_return_kind(ret_arg, true);
		PG_FREE_IF_COPY(ret_arg, 3);
	}
	check_ttest_return_kind_consistent(&state->ret_kind, kind);
	record_ttest_indep_high(state, PG_ARGISNULL(4),
							PG_ARGISNULL(4) ? (Datum) 0 : PG_GETARG_DATUM(4),
							aggcontext);

	if (!PG_ARGISNULL(1))
		add_ttest_indep_row(state, PG_GETARG_DATUM(1),
							PG_ARGISNULL(2),
							PG_ARGISNULL(2) ? 0.0 : PG_GETARG_FLOAT8(2),
							aggcontext);

	PG_RETURN_POINTER(state);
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
		init_ttest_indep_typecache(state1, state1->grp_type,
								   state1->grp_collation, aggcontext);

	if (state2->ret_kind != TTEST_RET_UNSET)
		check_ttest_return_kind_consistent(&state1->ret_kind, state2->ret_kind);

	if (state2->has_high_arg)
		record_ttest_indep_high(state1, state2->high_is_null,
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
				ttest_moments_combine(&state1->grp_m[i], &state2->grp_m[j]);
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
						 errmsg("grouping expression in STATS_T_TEST_INDEP/INDEPU must have at most two distinct values")));
			}
		}
	}

	PG_RETURN_POINTER(state1);
}

static void
ttest_send_datum(StringInfo buf, Datum val, bool typbyval, int16 typlen)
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
ttest_recv_datum(StringInfo buf)
{
	int			len = pq_getmsgint(buf, 4);
	const char *raw;
	char	   *tmp;
	char	   *ptr;
	bool		isnull = false;
	Datum		val;

	if (len < (int) sizeof(int))
		elog(ERROR, "invalid serialized datum length %d in STATS_T_TEST_INDEP",
			 len);

	raw = pq_getmsgbytes(buf, len);
	tmp = (char *) palloc(len);
	memcpy(tmp, raw, len);
	ptr = tmp;
	val = datumRestore(&ptr, &isnull);
	if (ptr != tmp + len || isnull)
		elog(ERROR, "corrupt serialized datum payload in STATS_T_TEST_INDEP");
	pfree(tmp);

	return val;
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
	pq_sendbyte(&buf, flags);
	pq_sendbyte(&buf, (uint8) state->ngroups);

	if (state->has_high_val)
		ttest_send_datum(&buf, state->high_val,
						 state->grp_typbyval, state->grp_typlen);

	for (i = 0; i < state->ngroups; i++)
	{
		ttest_send_datum(&buf, state->grp_key[i],
						 state->grp_typbyval, state->grp_typlen);
		ttest_moments_send(&buf, &state->grp_m[i]);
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
	state->ngroups = (int32) pq_getmsgbyte(&buf);

	if (state->ngroups < 0 || state->ngroups > 2)
		elog(ERROR, "invalid serialized group count %d in STATS_T_TEST_INDEP",
			 state->ngroups);

	if (state->has_high_val)
		state->high_val = ttest_recv_datum(&buf);

	for (i = 0; i < state->ngroups; i++)
	{
		state->grp_key[i] = ttest_recv_datum(&buf);
		ttest_moments_recv(&buf, &state->grp_m[i]);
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
	double		t_stat;
	double		dmant;
	int			dexp;
	double		m2_1_s;
	double		m2_2_s;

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
		if (ttest_indep_cmp(state, state->grp_key[0], state->high_val) == 0)
		{
			idx1 = 0;
			idx2 = 1;
		}
		else if (ttest_indep_cmp(state, state->grp_key[1], state->high_val) == 0)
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
		double		se_s;
		int			var_exp;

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

		m2_1_s = ttest_ldexp_safe(m1->m2, 2 * (m1->scale_exp - var_exp));
		m2_2_s = ttest_ldexp_safe(m2->m2, 2 * (m2->scale_exp - var_exp));
		sp2_s = (m2_1_s + m2_2_s) / df;
		if (sp2_s <= 0.0 || !isfinite(sp2_s))
			return (Datum) 0;

		se_s = sqrt(sp2_s * (1.0 / (double) m1->n + 1.0 / (double) m2->n));
		if (se_s <= 0.0 || !isfinite(se_s))
			return (Datum) 0;

		ttest_moments_mean_diff(m1, m2, &dmant, &dexp);
		if (dmant == 0.0)
			t_stat = 0.0;
		else
		{
			int			se_e;
			double		se_m = frexp(se_s, &se_e);

			t_stat = ttest_ldexp_safe(dmant / se_m,
									  dexp - (var_exp + se_e));
		}
	}
	else
	{
		double		w1;
		double		w2;
		double		wsum;
		double		wmax;
		double		u1;
		double		u2;
		double		se_s;
		int			var_exp;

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

		m2_1_s = ttest_ldexp_safe(m1->m2, 2 * (m1->scale_exp - var_exp));
		m2_2_s = ttest_ldexp_safe(m2->m2, 2 * (m2->scale_exp - var_exp));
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

		ttest_moments_mean_diff(m1, m2, &dmant, &dexp);
		if (dmant == 0.0)
			t_stat = 0.0;
		else
		{
			int			se_e;
			double		se_m = frexp(se_s, &se_e);

			t_stat = ttest_ldexp_safe(dmant / se_m,
									  dexp - (var_exp + se_e));
		}
	}

	if (isnan(t_stat))
		return (Datum) 0;

	return ttest_finish_result(state->ret_kind, t_stat, df, isnull);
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
