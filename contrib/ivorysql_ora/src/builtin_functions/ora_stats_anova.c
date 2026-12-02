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
 * so 53+ bit differences are never lost to early float8 coercion, while
 * BINARY_DOUBLE/float8 inputs keep exact IEEE-754 origin-relative offsets
 * and double-double group means so 1-ULP variance and half-ULP midpoints
 * are preserved in both serial and parallel execution.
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

#include "catalog/pg_type.h"
#include "executor/executor.h"
#include "fmgr.h"
#include "lib/stringinfo.h"
#include "libpq/pqformat.h"
#include "miscadmin.h"
#include "nodes/execnodes.h"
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
 * Per-group origin-relative power-of-2 scaled Welford moments.
 *
 * In float8 mode (is_numeric_mode == false):
 *   actual_mean = origin + mean_off * 2^(scale_exp)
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

PG_FUNCTION_INFO_V1(ora_stats_anova_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_anova_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_anova_num_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_anova_num_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_anova_int8_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_anova_int8_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_anova_combine);
PG_FUNCTION_INFO_V1(ora_stats_anova_serialize);
PG_FUNCTION_INFO_V1(ora_stats_anova_deserialize);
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
 * Represent a float8-mode group's mean (origin + mean_off * 2^scale_exp) as
 * a 106-bit double-double pair (*hi_out + *lo_out).  Since the true mean of
 * finite float8 values always lies within [-DBL_MAX, +DBL_MAX], scaling down
 * by 2 bits during TwoSum prevents intermediate overflow when origin and
 * offset have extreme opposite signs, and scales back cleanly.
 */
static void
anova_float8_group_mean_dd(const AnovaGroupMoments * m,
						   double *hi_out, double *lo_out)
{
	double		a = m->origin;
	double		b;
	int			a_exp = 0;
	int			shift = 0;
	double		s;
	double		err;

	if (!m->has_nonzero || m->mean_off == 0.0)
	{
		*hi_out = a;
		*lo_out = 0.0;
		return;
	}

	if (a != 0.0)
		(void) frexp(a, &a_exp);

	if (a_exp > 1018 || m->scale_exp > 1018)
		shift = 2;

	if (shift > 0)
	{
		a = ldexp(a, -shift);
		b = anova_ldexp_signed(m->mean_off, (int64) m->scale_exp - shift);
	}
	else
	{
		b = anova_ldexp_signed(m->mean_off, (int64) m->scale_exp);
	}

	anova_two_sum(a, b, &s, &err);

	if (shift > 0)
	{
		*hi_out = ldexp(s, shift);
		*lo_out = ldexp(err, shift);
	}
	else
	{
		*hi_out = s;
		*lo_out = err;
	}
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

/*
 * When zero rows reach the transition function (e.g. ungrouped WHERE false
 * or FILTER (WHERE false)), evaluate and validate the 3rd return_value
 * argument if it does not depend on input tuple columns.
 */
static void
anova_validate_empty_selector(FunctionCallInfo fcinfo)
{
	Aggref	   *aggref;
	AggState   *aggstate;
	TargetEntry *sel_tle;
	Expr	   *sel_expr;
	ExprState  *es;
	Datum		sel_datum;
	bool		sel_isnull = false;
	text	   *ret_arg;

	if (fcinfo->context == NULL || !IsA(fcinfo->context, AggState))
		return;

	aggref = AggGetAggref(fcinfo);
	if (aggref == NULL)
		return;

	aggstate = (AggState *) fcinfo->context;
	aggref = anova_find_orig_aggref(aggstate, aggref);
	if (aggref == NULL || list_length(aggref->args) < 3)
		return;

	sel_tle = (TargetEntry *) list_nth(aggref->args, 2);
	sel_expr = sel_tle->expr;
	if (sel_expr == NULL)
		return;

	/*
	 * Evaluate constant, bind-parameter, and non-column expressions.  Skip
	 * expressions referencing input relation Vars or SubPlans because no
	 * input tuple exists on an empty scan.
	 */
	if (contain_var_clause((Node *) sel_expr) ||
		contain_subplans((Node *) sel_expr))
		return;

	es = ExecInitExprWithParams(sel_expr,
								aggstate->ss.ps.state->es_param_list_info);
	sel_datum = ExecEvalExpr(es, aggstate->ss.ps.ps_ExprContext, &sel_isnull);
	if (sel_isnull)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("return_value argument in STATS_ONE_WAY_ANOVA cannot be NULL")));

	ret_arg = DatumGetTextPP(sel_datum);
	(void) parse_anova_return_kind(ret_arg);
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
anova_moments_add_float8(AnovaGroupMoments * m, double x)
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
		m->scale_exp = 0;
		m->has_nonzero = false;
		m->mean_off = 0.0;
		m->m2 = 0.0;
		return;
	}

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
 * aggregate) so an explicit COLLATE on the 3rd selector argument never alters
 * key hashing or equality semantics.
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

	if (fcinfo->context != NULL && IsA(fcinfo->context, WindowAggState))
	{
		WindowAggState *winstate = (WindowAggState *) fcinfo->context;

		if (winstate->funcs != NIL)
		{
			ListCell   *lc;
			bool		found = false;
			bool		consistent = true;
			Oid			found_coll = InvalidOid;

			foreach(lc, winstate->funcs)
			{
				WindowFuncExprState *wfes = (WindowFuncExprState *) lfirst(lc);

				if (wfes != NULL && wfes->wfunc != NULL &&
					wfes->wfunc->args != NIL)
				{
					Oid			c = exprCollation((Node *) linitial(wfes->wfunc->args));

					if (!found)
					{
						found_coll = c;
						found = true;
					}
					else if (found_coll != c)
					{
						consistent = false;
						break;
					}
				}
			}

			if (found && consistent)
				return found_coll;
		}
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

/* -------------------------------------------------------------------------
 * Aggregate transition, combine, serialize, deserialize, and final functions
 * -------------------------------------------------------------------------
 */

static AnovaReturnKind
anova_get_arg3_kind(FunctionCallInfo fcinfo)
{
	text	   *ret_arg;
	AnovaReturnKind kind;

	if (PG_ARGISNULL(3))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("return_value argument in STATS_ONE_WAY_ANOVA cannot be NULL")));

	ret_arg = PG_GETARG_TEXT_PP(3);
	kind = parse_anova_return_kind(ret_arg);
	PG_FREE_IF_COPY(ret_arg, 3);
	return kind;
}

Datum
ora_stats_anova_transfn2(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext;
	AnovaState *state = get_or_init_anova_state(fcinfo, false, &aggcontext);

	check_anova_return_kind(state, ANOVA_RET_SIG);

	if (!PG_ARGISNULL(1) && !PG_ARGISNULL(2))
	{
		double		val = PG_GETARG_FLOAT8(2);

		if (!isfinite(val))
		{
			state->has_nonfinite = true;
		}
		else if (!state->has_nonfinite)
		{
			AnovaGroup *grp = anova_find_or_insert_group(state,
														 PG_GETARG_DATUM(1),
														 aggcontext);

			anova_moments_add_float8(&grp->m, val);
		}
	}

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_anova_transfn3(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext;
	AnovaState *state = get_or_init_anova_state(fcinfo, false, &aggcontext);
	AnovaReturnKind kind = anova_get_arg3_kind(fcinfo);

	check_anova_return_kind(state, kind);

	if (!PG_ARGISNULL(1) && !PG_ARGISNULL(2))
	{
		double		val = PG_GETARG_FLOAT8(2);

		if (!isfinite(val))
		{
			state->has_nonfinite = true;
		}
		else if (!state->has_nonfinite)
		{
			AnovaGroup *grp = anova_find_or_insert_group(state,
														 PG_GETARG_DATUM(1),
														 aggcontext);

			anova_moments_add_float8(&grp->m, val);
		}
	}

	PG_RETURN_POINTER(state);
}

static Datum
anova_num_transfn_common(FunctionCallInfo fcinfo, AnovaReturnKind kind)
{
	MemoryContext aggcontext;
	AnovaState *state = get_or_init_anova_state(fcinfo, true, &aggcontext);

	check_anova_return_kind(state, kind);

	if (!PG_ARGISNULL(1) && !PG_ARGISNULL(2))
	{
		Numeric		val = PG_GETARG_NUMERIC(2);

		if (numeric_is_nan(val) || numeric_is_inf(val))
		{
			state->has_nonfinite = true;
		}
		else if (!state->has_nonfinite)
		{
			AnovaGroup *grp = anova_find_or_insert_group(state,
														 PG_GETARG_DATUM(1),
														 aggcontext);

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
		Numeric		val = int64_to_numeric(PG_GETARG_INT64(2));
		AnovaGroup *grp = anova_find_or_insert_group(state,
													 PG_GETARG_DATUM(1),
													 aggcontext);

		anova_moments_add_numeric(&grp->m, val, aggcontext);
		pfree(val);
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
		for (i = 0; i < state2->ngroups; i++)
		{
			AnovaGroup *dst;

			CHECK_FOR_INTERRUPTS();
			dst = anova_find_or_insert_group(state1, state2->groups[i].key,
											 aggcontext);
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

Datum
ora_stats_anova_finalfn(PG_FUNCTION_ARGS)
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
	 * Compute between-group sum of squares by centering every group mean
	 * relative to group 0's mean BEFORE computing the weighted grand mean,
	 * and choosing ssb_exp strictly from nonzero centered mean residuals.
	 * This preserves half-ULP midpoints (e.g. [1-u, 1+u] vs [1, 1+2u]) and
	 * prevents a zero-mean huge-spread group (e.g. [-2^500, 2^500]) from
	 * underflowing small nonzero group means (e.g. [2^-100]).
	 */
	if (state->ngroups > 1)
	{
		double	   *r_mant = (double *) palloc0(sizeof(double) * state->ngroups);
		int32	   *r_exp = (int32 *) palloc0(sizeof(int32) * state->ngroups);
		bool	   *r_nz = (bool *) palloc0(sizeof(bool) * state->ngroups);

		if (state->is_numeric_mode)
		{
			Numeric		mu0;
			bool		free_mu0 = false;

			if (state->groups[0].m.sum_off_num != NULL)
			{
				Numeric		n0 = int64_to_numeric(state->groups[0].m.n);
				Numeric		off0 = numeric_div_safe(state->groups[0].m.sum_off_num,
													n0, NULL);

				pfree(n0);
				mu0 = numeric_add_safe(state->groups[0].m.origin_num, off0, NULL);
				pfree(off0);
				free_mu0 = true;
			}
			else
			{
				mu0 = state->groups[0].m.origin_num;
			}

			for (i = 1; i < state->ngroups; i++)
			{
				const		AnovaGroupMoments *m = &state->groups[i].m;
				Numeric		mui;
				bool		free_mui = false;
				Numeric		diff_mu;

				if (m->sum_off_num != NULL)
				{
					Numeric		ni = int64_to_numeric(m->n);
					Numeric		offi = numeric_div_safe(m->sum_off_num, ni, NULL);

					pfree(ni);
					mui = numeric_add_safe(m->origin_num, offi, NULL);
					pfree(offi);
					free_mui = true;
				}
				else
				{
					mui = m->origin_num;
				}

				diff_mu = numeric_sub_safe(mui, mu0, NULL);
				if (free_mui)
					pfree(mui);

				r_nz[i] = anova_numeric_to_scaled(diff_mu,
												  &r_mant[i], &r_exp[i]);
				pfree(diff_mu);

				if (r_nz[i] && (!has_ssb || r_exp[i] > ssb_exp))
				{
					ssb_exp = r_exp[i];
					has_ssb = true;
				}
			}

			if (free_mu0)
				pfree(mu0);
		}
		else
		{
			double		hi0;
			double		lo0;

			anova_float8_group_mean_dd(&state->groups[0].m, &hi0, &lo0);

			for (i = 1; i < state->ngroups; i++)
			{
				double		hii;
				double		loi;
				double		dh;

				anova_float8_group_mean_dd(&state->groups[i].m, &hii, &loi);
				dh = hii - hi0;

				if (isfinite(dh))
				{
					double		v = dh - hii;
					double		err = (hii - (dh - v)) - (hi0 + v);
					double		sum = dh + (err + (loi - lo0));

					if (sum != 0.0)
					{
						int			e;

						r_mant[i] = frexp(sum, &e);
						r_exp[i] = (int32) e;
						r_nz[i] = true;
					}
				}
				else
				{
					double		half_dh = ldexp(hii, -1) - ldexp(hi0, -1);
					double		half_lo = ldexp(loi, -1) - ldexp(lo0, -1);
					int			e;

					r_mant[i] = frexp(half_dh + half_lo, &e);
					r_exp[i] = (int32) (e + 1);
					r_nz[i] = true;
				}

				if (r_nz[i] && (!has_ssb || r_exp[i] > ssb_exp))
				{
					ssb_exp = r_exp[i];
					has_ssb = true;
				}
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

		case ANOVA_RET_SSW:
			res = has_ssw ? anova_ldexp_signed(ssw_s, 2 * (int64) ssw_exp) : 0.0;
			return anova_float8_to_number(res);

		case ANOVA_RET_MSB:
			if (df_b <= 0)
				PG_RETURN_NULL();
			res = has_ssb ?
				anova_ldexp_signed(ssb_s / (double) df_b, 2 * (int64) ssb_exp) : 0.0;
			return anova_float8_to_number(res);

		case ANOVA_RET_MSW:
			if (df_w <= 0)
				PG_RETURN_NULL();
			res = has_ssw ?
				anova_ldexp_signed(ssw_s / (double) df_w, 2 * (int64) ssw_exp) : 0.0;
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
