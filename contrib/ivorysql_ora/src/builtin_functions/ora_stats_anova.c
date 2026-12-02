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
 * Per-group moments are accumulated with power-of-2 scaled Welford/Chan
 * updates so extreme magnitudes (e.g. 1e200, 1e-200) and large mean offsets
 * avoid overflow, underflow, and catastrophic cancellation.  Full parallel
 * aggregation is supported via COMBINEFUNC, SERIALFUNC, and DESERIALFUNC.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_functions/ora_stats_anova.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include <math.h>
#include <string.h>

#include "catalog/pg_type.h"
#include "fmgr.h"
#include "lib/stringinfo.h"
#include "libpq/pqformat.h"
#include "miscadmin.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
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
 * Per-group power-of-2 scaled Welford moments.
 *   actual_mean = mean * 2^(scale_exp)
 *   actual_M2   = m2   * 2^(2 * scale_exp)
 */
typedef struct AnovaGroupMoments
{
	int64		n;
	int32		scale_exp;
	bool		has_nonzero;
	double		mean;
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
	bool		cmp_initialized;
	bool		has_hash;
	bool		has_nonfinite;
	int8		ret_kind;
	FmgrInfo	cmp_finfo;
	FmgrInfo	hash_finfo;
	int32		ngroups;
	int32		cap;
	AnovaGroup *groups;
	int32		nbuckets;
	int32	   *buckets;
}			AnovaState;

PG_FUNCTION_INFO_V1(ora_stats_anova_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_anova_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_anova_combine);
PG_FUNCTION_INFO_V1(ora_stats_anova_serialize);
PG_FUNCTION_INFO_V1(ora_stats_anova_deserialize);
PG_FUNCTION_INFO_V1(ora_stats_anova_finalfn);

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
	int			m;

	if (fabs(d) < fpmin)
		d = fpmin;
	d = 1.0 / d;
	h = d;

	for (m = 1; m <= max_iter; m++)
	{
		double		dm = (double) m;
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
 * Regularized incomplete beta function I_x(a, b) with explicit complementary
 * argument y = 1 - x so both x ~ 0 and y ~ 0 preserve full precision without
 * catastrophic 1 - x cancellation.
 */
static double
anova_betainc(double a, double b, double x, double y)
{
	double		log_x;
	double		log_y;
	double		log_bt;
	double		bt;
	double		res;

	if (x <= 0.0)
		return 0.0;
	if (y <= 0.0)
		return 1.0;

	log_x = (y < 0.5) ? log1p(-y) : log(x);
	log_y = (x < 0.5) ? log1p(-x) : log(y);
	log_bt = lgamma(a + b) - lgamma(a) - lgamma(b) +
		a * log_x + b * log_y;
	bt = exp(log_bt);

	/*
	 * Use the continued fraction for x < (a + 1) / (a + b + 2), rewritten as
	 * x * (b + 1) < y * (a + 1) to avoid precision loss near x = 1.
	 */
	if (x * (b + 1.0) < y * (a + 1.0))
		res = bt * anova_betacf(a, b, x) / a;
	else
		res = 1.0 - bt * anova_betacf(b, a, y) / b;

	if (res < 0.0)
		res = 0.0;
	else if (res > 1.0)
		res = 1.0;

	return res;
}

/* -------------------------------------------------------------------------
 * Return value selector parsing and consistency checks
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

/* -------------------------------------------------------------------------
 * Power-of-2 scaled Welford / Chan moment accumulation
 * -------------------------------------------------------------------------
 */

static void
anova_moments_add(AnovaGroupMoments * m, double x)
{
	double		sx;
	double		delta;
	double		delta2;

	if (m->n == 0)
	{
		if (x == 0.0)
		{
			m->scale_exp = 0;
			m->has_nonzero = false;
			m->mean = 0.0;
		}
		else
		{
			int			e;

			(void) frexp(x, &e);
			m->scale_exp = e;
			m->has_nonzero = true;
			m->mean = ldexp(x, -e);
		}
		m->n = 1;
		m->m2 = 0.0;
		return;
	}

	if (x != 0.0)
	{
		int			e;

		(void) frexp(x, &e);
		if (!m->has_nonzero)
		{
			/* Prior values were all 0.0 so mean and m2 are both 0.0 */
			m->scale_exp = e;
			m->has_nonzero = true;
		}
		else if (e > m->scale_exp)
		{
			int			de = e - m->scale_exp;

			m->mean = ldexp(m->mean, -de);
			m->m2 = ldexp(m->m2, -2 * de);
			m->scale_exp = e;
		}
		sx = ldexp(x, -m->scale_exp);
	}
	else
	{
		sx = 0.0;
	}

	m->n++;
	delta = sx - m->mean;
	if (delta != 0.0)
	{
		m->mean += delta / (double) m->n;
		delta2 = sx - m->mean;
		m->m2 += delta * delta2;
	}
}

static void
anova_moments_combine(AnovaGroupMoments * dst, const AnovaGroupMoments * src)
{
	int32		common_exp;
	double		mean1;
	double		m2_1;
	double		mean2;
	double		m2_2;
	double		delta;
	int64		n_tot;

	if (src->n == 0)
		return;

	if (dst->n == 0)
	{
		*dst = *src;
		return;
	}

	if (!dst->has_nonzero && !src->has_nonzero)
	{
		dst->n += src->n;
		return;
	}

	if (!dst->has_nonzero)
	{
		common_exp = src->scale_exp;
		mean1 = 0.0;
		m2_1 = 0.0;
		mean2 = src->mean;
		m2_2 = src->m2;
	}
	else if (!src->has_nonzero)
	{
		common_exp = dst->scale_exp;
		mean1 = dst->mean;
		m2_1 = dst->m2;
		mean2 = 0.0;
		m2_2 = 0.0;
	}
	else
	{
		common_exp = (dst->scale_exp >= src->scale_exp) ?
			dst->scale_exp : src->scale_exp;

		if (dst->scale_exp < common_exp)
		{
			int			de = common_exp - dst->scale_exp;

			mean1 = ldexp(dst->mean, -de);
			m2_1 = ldexp(dst->m2, -2 * de);
		}
		else
		{
			mean1 = dst->mean;
			m2_1 = dst->m2;
		}

		if (src->scale_exp < common_exp)
		{
			int			de = common_exp - src->scale_exp;

			mean2 = ldexp(src->mean, -de);
			m2_2 = ldexp(src->m2, -2 * de);
		}
		else
		{
			mean2 = src->mean;
			m2_2 = src->m2;
		}
	}

	n_tot = dst->n + src->n;
	delta = mean2 - mean1;

	dst->mean = mean1 + delta * ((double) src->n / (double) n_tot);
	dst->m2 = m2_1 + m2_2 +
		delta * delta * (((double) dst->n * (double) src->n) / (double) n_tot);
	dst->n = n_tot;
	dst->scale_exp = common_exp;
	dst->has_nonzero = true;
}

/* -------------------------------------------------------------------------
 * Grouping type cache and dynamic hash table in aggcontext
 * -------------------------------------------------------------------------
 */

static void
anova_init_typecache(AnovaState * state, Oid grp_type, Oid collation,
					 MemoryContext cxt)
{
	TypeCacheEntry *typentry;

	if (state->cmp_initialized)
		return;

	if (grp_type == UNKNOWNOID)
		grp_type = TEXTOID;

	typentry = lookup_type_cache(grp_type,
								 TYPECACHE_CMP_PROC_FINFO |
								 TYPECACHE_HASH_PROC_FINFO);
	if (!OidIsValid(typentry->cmp_proc_finfo.fn_oid))
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_FUNCTION),
				 errmsg("could not identify a comparison function for type %s",
						format_type_be(grp_type))));

	state->grp_type = grp_type;
	state->grp_collation = type_is_collatable(grp_type) ? collation : InvalidOid;
	state->grp_typlen = typentry->typlen;
	state->grp_typbyval = typentry->typbyval;
	fmgr_info_cxt(typentry->cmp_proc_finfo.fn_oid, &state->cmp_finfo, cxt);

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

	state->cmp_initialized = true;
}

static inline int32
anova_key_cmp(AnovaState * state, Datum a, Datum b)
{
	return DatumGetInt32(FunctionCall2Coll(&state->cmp_finfo,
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
					anova_key_cmp(state, state->groups[idx].key, key) == 0)
					return &state->groups[idx];
				slot = (slot + 1) & mask;
			}
		}
	}
	else
	{
		for (idx = 0; idx < state->ngroups; idx++)
		{
			if (anova_key_cmp(state, state->groups[idx].key, key) == 0)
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
get_or_init_anova_state(FunctionCallInfo fcinfo, MemoryContext *aggcxt_out)
{
	MemoryContext aggcontext;
	AnovaState *state;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "aggregate function called in non-aggregate context");

	*aggcxt_out = aggcontext;

	if (PG_ARGISNULL(0))
	{
		Oid			grp_type = get_fn_expr_argtype(fcinfo->flinfo, 1);

		if (!OidIsValid(grp_type))
			elog(ERROR, "could not determine grouping argument type");

		state = (AnovaState *) MemoryContextAllocZero(aggcontext,
													  sizeof(AnovaState));
		anova_init_typecache(state, grp_type, PG_GET_COLLATION(), aggcontext);
		return state;
	}

	return (AnovaState *) PG_GETARG_POINTER(0);
}

/* -------------------------------------------------------------------------
 * Aggregate transition, combine, serialize, deserialize, and final functions
 * -------------------------------------------------------------------------
 */

Datum
ora_stats_anova_transfn2(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext;
	AnovaState *state = get_or_init_anova_state(fcinfo, &aggcontext);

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

			anova_moments_add(&grp->m, val);
		}
	}

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_anova_transfn3(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext;
	AnovaState *state = get_or_init_anova_state(fcinfo, &aggcontext);
	AnovaReturnKind kind;

	if (PG_ARGISNULL(3))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("return_value argument in STATS_ONE_WAY_ANOVA cannot be NULL")));

	{
		text	   *ret_arg = PG_GETARG_TEXT_PP(3);

		kind = parse_anova_return_kind(ret_arg);
		PG_FREE_IF_COPY(ret_arg, 3);
	}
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

			anova_moments_add(&grp->m, val);
		}
	}

	PG_RETURN_POINTER(state);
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
		anova_init_typecache(state1, state2->grp_type, state2->grp_collation,
							 aggcontext);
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
			anova_moments_combine(&dst->m, &state2->groups[i].m);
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
	pq_sendbyte(&buf, (uint8) state->ret_kind);
	pq_sendbyte(&buf, (uint8) (state->has_nonfinite ? 1 : 0));
	pq_sendint32(&buf, (uint32) state->ngroups);

	for (i = 0; i < state->ngroups; i++)
	{
		AnovaGroup *g = &state->groups[i];
		Size		ksize;
		char	   *kbuf;
		char	   *p;

		CHECK_FOR_INTERRUPTS();

		ksize = datumEstimateSpace(g->key, false,
								   state->grp_typbyval,
								   state->grp_typlen);
		if (ksize > MaxAllocSize || ksize > (Size) PG_INT32_MAX)
			ereport(ERROR,
					(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
					 errmsg("serialized group key too large in STATS_ONE_WAY_ANOVA")));

		kbuf = (char *) palloc(ksize);
		p = kbuf;
		datumSerialize(g->key, false,
					   state->grp_typbyval, state->grp_typlen, &p);
		Assert((Size) (p - kbuf) == ksize);

		pq_sendint32(&buf, (uint32) ksize);
		pq_sendbytes(&buf, kbuf, (int) ksize);
		pfree(kbuf);

		pq_sendint64(&buf, g->m.n);
		pq_sendint32(&buf, (uint32) g->m.scale_exp);
		pq_sendbyte(&buf, (uint8) (g->m.has_nonzero ? 1 : 0));
		pq_sendfloat8(&buf, g->m.mean);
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
	state->ret_kind = (int8) ret_kind;
	state->has_nonfinite = has_nonfinite;
	state->ngroups = ngroups;
	state->cap = ngroups;

	if (ngroups > 0)
		state->groups = (AnovaGroup *) palloc(sizeof(AnovaGroup) * ngroups);

	for (i = 0; i < ngroups; i++)
	{
		int32		klen;
		const char *kbytes;
		int			header;
		char	   *p;
		bool		isnull = false;

		CHECK_FOR_INTERRUPTS();

		klen = (int32) pq_getmsgint(&buf, 4);
		if (klen < (int32) sizeof(int))
			elog(ERROR, "invalid serialized key length in STATS_ONE_WAY_ANOVA");
		kbytes = pq_getmsgbytes(&buf, klen);

		memcpy(&header, kbytes, sizeof(int));
		if (header == -1)
		{
			if (!grp_typbyval ||
				klen != (int32) (sizeof(int) + sizeof(Datum)))
				elog(ERROR, "invalid serialized key payload in STATS_ONE_WAY_ANOVA");
		}
		else if (header > 0)
		{
			if (grp_typbyval ||
				header != klen - (int32) sizeof(int))
				elog(ERROR, "invalid serialized key payload in STATS_ONE_WAY_ANOVA");
		}
		else
		{
			elog(ERROR, "invalid serialized key header in STATS_ONE_WAY_ANOVA");
		}

		p = unconstify(char *, kbytes);
		state->groups[i].key = datumRestore(&p, &isnull);
		if (isnull)
			elog(ERROR, "unexpected NULL serialized key in STATS_ONE_WAY_ANOVA");
		Assert((int32) (p - kbytes) == klen);

		state->groups[i].hash = 0;
		state->groups[i].m.n = pq_getmsgint64(&buf);
		state->groups[i].m.scale_exp = (int32) pq_getmsgint(&buf, 4);
		state->groups[i].m.has_nonzero = (pq_getmsgbyte(&buf) != 0);
		state->groups[i].m.mean = pq_getmsgfloat8(&buf);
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
	int32		common_exp = 0;
	bool		any_nonzero = false;
	int32		ssw_exp = 0;
	bool		has_ssw = false;
	double		weighted_sum = 0.0;
	double		grand_mean;
	double		ssb_s = 0.0;
	double		ssw_s = 0.0;
	double		res;
	int32		i;

	if (!AggCheckCallContext(fcinfo, NULL))
		elog(ERROR, "aggregate function called in non-aggregate context");

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	state = (AnovaState *) PG_GETARG_POINTER(0);
	if (state->has_nonfinite || state->ngroups == 0)
		PG_RETURN_NULL();

	k = (int64) state->ngroups;
	for (i = 0; i < state->ngroups; i++)
	{
		const		AnovaGroupMoments *m = &state->groups[i].m;

		total_n += m->n;
		if (m->has_nonzero)
		{
			if (!any_nonzero || m->scale_exp > common_exp)
			{
				common_exp = m->scale_exp;
				any_nonzero = true;
			}
		}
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

	/* Fast paths for degrees of freedom */
	if (state->ret_kind == ANOVA_RET_DFB)
		PG_RETURN_FLOAT8((double) df_b);
	if (state->ret_kind == ANOVA_RET_DFW)
		PG_RETURN_FLOAT8((double) df_w);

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
				int			de = ssw_exp - m->scale_exp;

				ssw_s += (de > 0) ? ldexp(m->m2, -2 * de) : m->m2;
			}
		}
	}

	/* Compute scaled grand mean and between-group sum of squares */
	if (any_nonzero)
	{
		for (i = 0; i < state->ngroups; i++)
		{
			const		AnovaGroupMoments *m = &state->groups[i].m;

			if (m->has_nonzero)
			{
				int			de = common_exp - m->scale_exp;
				double		gm = (de > 0) ? ldexp(m->mean, -de) : m->mean;

				weighted_sum += (double) m->n * gm;
			}
		}

		grand_mean = weighted_sum / (double) total_n;

		for (i = 0; i < state->ngroups; i++)
		{
			const		AnovaGroupMoments *m = &state->groups[i].m;
			double		gm = 0.0;
			double		diff;

			if (m->has_nonzero)
			{
				int			de = common_exp - m->scale_exp;

				gm = (de > 0) ? ldexp(m->mean, -de) : m->mean;
			}
			diff = gm - grand_mean;
			ssb_s += (double) m->n * diff * diff;
		}
	}

	switch ((AnovaReturnKind) state->ret_kind)
	{
		case ANOVA_RET_SSB:
			res = any_nonzero ? ldexp(ssb_s, 2 * common_exp) : 0.0;
			if (!isfinite(res))
				ereport(ERROR,
						(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
						 errmsg("value out of range: overflow")));
			PG_RETURN_FLOAT8(res);

		case ANOVA_RET_SSW:
			res = has_ssw ? ldexp(ssw_s, 2 * ssw_exp) : 0.0;
			if (!isfinite(res))
				ereport(ERROR,
						(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
						 errmsg("value out of range: overflow")));
			PG_RETURN_FLOAT8(res);

		case ANOVA_RET_MSB:
			if (df_b <= 0)
				PG_RETURN_NULL();
			res = any_nonzero ? ldexp(ssb_s / (double) df_b, 2 * common_exp) : 0.0;
			if (!isfinite(res))
				ereport(ERROR,
						(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
						 errmsg("value out of range: overflow")));
			PG_RETURN_FLOAT8(res);

		case ANOVA_RET_MSW:
			if (df_w <= 0)
				PG_RETURN_NULL();
			res = has_ssw ? ldexp(ssw_s / (double) df_w, 2 * ssw_exp) : 0.0;
			if (!isfinite(res))
				ereport(ERROR,
						(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
						 errmsg("value out of range: overflow")));
			PG_RETURN_FLOAT8(res);

		case ANOVA_RET_F_RATIO:
			if (df_b <= 0 || df_w <= 0 || !has_ssw || ssw_s <= 0.0)
				PG_RETURN_NULL();
			if (ssb_s <= 0.0)
				PG_RETURN_FLOAT8(0.0);
			{
				int			eb;
				int			ew;
				double		mb = frexp(ssb_s / (double) df_b, &eb);
				double		mw = frexp(ssw_s / (double) df_w, &ew);
				int			f_exp = (eb - ew) + 2 * (common_exp - ssw_exp);

				res = ldexp(mb / mw, f_exp);
			}
			if (!isfinite(res))
				ereport(ERROR,
						(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
						 errmsg("value out of range: overflow")));
			PG_RETURN_FLOAT8(res);

		case ANOVA_RET_SIG:
		case ANOVA_RET_UNSET:
			if (df_b <= 0 || df_w <= 0 || !has_ssw || ssw_s <= 0.0)
				PG_RETURN_NULL();
			if (ssb_s <= 0.0)
				PG_RETURN_FLOAT8(1.0);

			/*
			 * P(F_{df_b, df_w} >= F_obs) = I_x(df_w / 2, df_b / 2) where x =
			 * SSW / (SSW + SSB) and y = 1 - x = SSB / (SSW + SSB). Normalize
			 * SSB and SSW to a shared exponent max_e so x and y avoid
			 * intermediate overflow/underflow and 1 - x cancellation.
			 */
			{
				int			eb;
				int			ew;
				double		mb = frexp(ssb_s, &eb);
				double		mw = frexp(ssw_s, &ew);
				int			total_eb = eb + 2 * common_exp;
				int			total_ew = ew + 2 * ssw_exp;
				int			max_e = (total_eb >= total_ew) ? total_eb : total_ew;
				double		b_aligned = ldexp(mb, total_eb - max_e);
				double		w_aligned = ldexp(mw, total_ew - max_e);
				double		total = w_aligned + b_aligned;
				double		x = w_aligned / total;
				double		y = b_aligned / total;

				res = anova_betainc(0.5 * (double) df_w,
									0.5 * (double) df_b,
									x, y);
			}
			PG_RETURN_FLOAT8(res);

		default:
			PG_RETURN_NULL();
	}
}
