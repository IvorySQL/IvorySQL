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
 * ora_stats_agg.c
 *
 * Oracle-compatible statistical distribution shape aggregates:
 * SKEWNESS_POP, SKEWNESS_SAMP, KURTOSIS_POP, and KURTOSIS_SAMP.
 *
 * Uses Pebay's one-pass, numerically stable, parallel-combinable online
 * central-moment recurrence (orders 1..4) with exact power-of-2 IEEE-754
 * scaling (frexp/ldexp) so both large-offset and extreme-magnitude datasets
 * avoid overflow, underflow, and catastrophic cancellation.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_functions/ora_stats_agg.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include <math.h>

#include "fmgr.h"
#include "libpq/pqformat.h"
#include "utils/builtins.h"
#include "utils/float.h"
#include "utils/memutils.h"
#include "varatt.h"

/*
 * Internal aggregate transition state for higher-order central moments:
 *   n             - count of non-NULL input values
 *   scale_exp     - power-of-2 exponent such that scaled inputs satisfy
 *                   |x * 2^(-scale_exp)| <= 1.0
 *   has_scale     - true once at least one finite non-zero value set scale_exp
 *   has_nonfinite - true if any input was NaN/Infinity or moments overflowed
 *   m1            - running arithmetic mean of scaled inputs
 *   m2, m3, m4    - running sums of 2nd, 3rd, and 4th central powers (scaled)
 */
typedef struct OraStatsAggState
{
	int64		n;
	int32		scale_exp;
	bool		has_scale;
	bool		has_nonfinite;
	float8		m1;
	float8		m2;
	float8		m3;
	float8		m4;
}			OraStatsAggState;

PG_FUNCTION_INFO_V1(ora_stats_agg_transfn);
PG_FUNCTION_INFO_V1(ora_stats_agg_combine);
PG_FUNCTION_INFO_V1(ora_stats_agg_serialize);
PG_FUNCTION_INFO_V1(ora_stats_agg_deserialize);
PG_FUNCTION_INFO_V1(ora_skewness_pop_finalfn);
PG_FUNCTION_INFO_V1(ora_skewness_samp_finalfn);
PG_FUNCTION_INFO_V1(ora_kurtosis_pop_finalfn);
PG_FUNCTION_INFO_V1(ora_kurtosis_samp_finalfn);

static inline float8
normalize_zero(float8 val)
{
	if (val == 0.0)
		return 0.0;
	return val;
}

static inline bool
moments_are_nonfinite(const OraStatsAggState * state)
{
	return isnan(state->m1) || isinf(state->m1) ||
		isnan(state->m2) || isinf(state->m2) ||
		isnan(state->m3) || isinf(state->m3) ||
		isnan(state->m4) || isinf(state->m4);
}

/*
 * Rescale accumulated moments when increasing scale_exp by de > 0:
 * each input is divided by 2^de, so m_k scales by 2^(-k * de).
 */
static inline void
rescale_moments(float8 *m1, float8 *m2, float8 *m3, float8 *m4, int32 de)
{
	*m1 = ldexp(*m1, -de);
	*m2 = ldexp(*m2, -2 * de);
	*m3 = ldexp(*m3, -3 * de);
	*m4 = ldexp(*m4, -4 * de);
}

/*
 * ora_stats_agg_transfn
 *
 * Shared transition function for SKEWNESS_POP, SKEWNESS_SAMP, KURTOSIS_POP,
 * and KURTOSIS_SAMP.  Ignores NULL inputs and updates power-of-2 scaled
 * central moments using Pebay's one-pass recurrence.
 */
Datum
ora_stats_agg_transfn(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext;
	OraStatsAggState *state;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "ora_stats_agg_transfn called in non-aggregate context");

	state = PG_ARGISNULL(0) ? NULL : (OraStatsAggState *) PG_GETARG_POINTER(0);

	if (!PG_ARGISNULL(1))
	{
		float8		x = PG_GETARG_FLOAT8(1);

		if (state == NULL)
			state = (OraStatsAggState *) MemoryContextAllocZero(aggcontext,
																sizeof(OraStatsAggState));

		if (isnan(x) || isinf(x))
		{
			state->has_nonfinite = true;
			state->n++;
		}
		else if (state->has_nonfinite)
		{
			state->n++;
		}
		else
		{
			float8		sx;
			float8		n1 = (float8) state->n;
			float8		n;
			float8		delta;
			float8		delta_n;
			float8		delta_n2;
			float8		term1;

			if (x == 0.0)
			{
				sx = 0.0;
			}
			else
			{
				int			x_exp;

				(void) frexp(x, &x_exp);
				if (!state->has_scale)
				{
					/*
					 * All previous inputs (if any) were 0.0, so m1..m4 are
					 * 0.0 and require no rescaling.
					 */
					state->scale_exp = (int32) x_exp;
					state->has_scale = true;
				}
				else if ((int32) x_exp > state->scale_exp)
				{
					int32		de = (int32) x_exp - state->scale_exp;

					rescale_moments(&state->m1, &state->m2,
									&state->m3, &state->m4, de);
					state->scale_exp = (int32) x_exp;
				}
				sx = ldexp(x, -state->scale_exp);
			}

			state->n++;
			n = (float8) state->n;

			delta = sx - state->m1;
			delta_n = delta / n;
			delta_n2 = delta_n * delta_n;
			term1 = delta * delta_n * n1;

			state->m1 += delta_n;
			state->m4 += term1 * delta_n2 * (n * n - 3.0 * n + 3.0) +
				6.0 * delta_n2 * state->m2 -
				4.0 * delta_n * state->m3;
			state->m3 += term1 * delta_n * (n - 2.0) -
				3.0 * delta_n * state->m2;
			state->m2 += term1;

			if (moments_are_nonfinite(state))
				state->has_nonfinite = true;
		}
	}

	if (state == NULL)
		PG_RETURN_NULL();

	PG_RETURN_POINTER(state);
}

/*
 * ora_stats_agg_combine
 *
 * Parallel aggregate combine function using Pebay's pairwise central-moment
 * combination formulas after aligning both states to their maximum scale_exp.
 */
Datum
ora_stats_agg_combine(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext;
	OraStatsAggState *state1;
	OraStatsAggState *state2;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "ora_stats_agg_combine called in non-aggregate context");

	state1 = PG_ARGISNULL(0) ? NULL : (OraStatsAggState *) PG_GETARG_POINTER(0);
	state2 = PG_ARGISNULL(1) ? NULL : (OraStatsAggState *) PG_GETARG_POINTER(1);

	if (state2 == NULL)
	{
		if (state1 == NULL)
			PG_RETURN_NULL();
		PG_RETURN_POINTER(state1);
	}

	if (state1 == NULL)
	{
		state1 = (OraStatsAggState *) MemoryContextAlloc(aggcontext,
														 sizeof(OraStatsAggState));
		memcpy(state1, state2, sizeof(OraStatsAggState));
		PG_RETURN_POINTER(state1);
	}

	if (state2->n == 0)
		PG_RETURN_POINTER(state1);

	if (state1->n == 0)
	{
		memcpy(state1, state2, sizeof(OraStatsAggState));
		PG_RETURN_POINTER(state1);
	}

	if (state1->has_nonfinite || state2->has_nonfinite)
	{
		state1->n += state2->n;
		state1->has_nonfinite = true;
		PG_RETURN_POINTER(state1);
	}

	{
		float8		na = (float8) state1->n;
		float8		nb = (float8) state2->n;
		float8		n = na + nb;
		float8		a1 = state1->m1;
		float8		a2 = state1->m2;
		float8		a3 = state1->m3;
		float8		a4 = state1->m4;
		float8		b1 = state2->m1;
		float8		b2 = state2->m2;
		float8		b3 = state2->m3;
		float8		b4 = state2->m4;
		int32		target_exp = 0;
		bool		has_scale = false;
		float8		delta;
		float8		delta_n;
		float8		delta_n2;
		float8		m1;
		float8		m2;
		float8		m3;
		float8		m4;

		if (state1->has_scale && state2->has_scale)
		{
			has_scale = true;
			target_exp = Max(state1->scale_exp, state2->scale_exp);
			if (state1->scale_exp < target_exp)
				rescale_moments(&a1, &a2, &a3, &a4,
								target_exp - state1->scale_exp);
			if (state2->scale_exp < target_exp)
				rescale_moments(&b1, &b2, &b3, &b4,
								target_exp - state2->scale_exp);
		}
		else if (state1->has_scale)
		{
			has_scale = true;
			target_exp = state1->scale_exp;
		}
		else if (state2->has_scale)
		{
			has_scale = true;
			target_exp = state2->scale_exp;
		}

		delta = b1 - a1;
		delta_n = delta / n;
		delta_n2 = delta_n * delta_n;

		m1 = a1 + nb * delta_n;
		m2 = a2 + b2 + delta * delta_n * na * nb;
		m3 = a3 + b3 +
			delta * delta_n2 * na * nb * (na - nb) +
			3.0 * delta_n * (na * b2 - nb * a2);
		m4 = a4 + b4 +
			delta * delta_n * delta_n2 * na * nb * (na * na - na * nb + nb * nb) +
			6.0 * delta_n2 * (na * na * b2 + nb * nb * a2) +
			4.0 * delta_n * (na * b3 - nb * a3);

		state1->n += state2->n;
		state1->scale_exp = target_exp;
		state1->has_scale = has_scale;
		state1->m1 = m1;
		state1->m2 = m2;
		state1->m3 = m3;
		state1->m4 = m4;

		if (moments_are_nonfinite(state1))
			state1->has_nonfinite = true;
	}

	PG_RETURN_POINTER(state1);
}

/*
 * ora_stats_agg_serialize
 *
 * Serialize OraStatsAggState into bytea for parallel worker transfer.
 */
Datum
ora_stats_agg_serialize(PG_FUNCTION_ARGS)
{
	OraStatsAggState *state;
	StringInfoData buf;

	if (!AggCheckCallContext(fcinfo, NULL))
		elog(ERROR, "ora_stats_agg_serialize called in non-aggregate context");

	state = (OraStatsAggState *) PG_GETARG_POINTER(0);

	pq_begintypsend(&buf);
	pq_sendint64(&buf, state->n);
	pq_sendint32(&buf, (uint32) state->scale_exp);
	pq_sendbyte(&buf, state->has_scale ? 1 : 0);
	pq_sendbyte(&buf, state->has_nonfinite ? 1 : 0);
	pq_sendfloat8(&buf, state->m1);
	pq_sendfloat8(&buf, state->m2);
	pq_sendfloat8(&buf, state->m3);
	pq_sendfloat8(&buf, state->m4);

	PG_RETURN_BYTEA_P(pq_endtypsend(&buf));
}

/*
 * ora_stats_agg_deserialize
 *
 * Deserialize bytea back into OraStatsAggState in CurrentMemoryContext.
 */
Datum
ora_stats_agg_deserialize(PG_FUNCTION_ARGS)
{
	bytea	   *sstate;
	StringInfoData buf;
	OraStatsAggState *result;

	if (!AggCheckCallContext(fcinfo, NULL))
		elog(ERROR, "ora_stats_agg_deserialize called in non-aggregate context");

	sstate = PG_GETARG_BYTEA_PP(0);
	initReadOnlyStringInfo(&buf, VARDATA_ANY(sstate), VARSIZE_ANY_EXHDR(sstate));

	result = palloc0_object(OraStatsAggState);
	result->n = pq_getmsgint64(&buf);
	result->scale_exp = (int32) pq_getmsgint(&buf, 4);
	result->has_scale = (pq_getmsgbyte(&buf) != 0);
	result->has_nonfinite = (pq_getmsgbyte(&buf) != 0);
	result->m1 = pq_getmsgfloat8(&buf);
	result->m2 = pq_getmsgfloat8(&buf);
	result->m3 = pq_getmsgfloat8(&buf);
	result->m4 = pq_getmsgfloat8(&buf);
	pq_getmsgend(&buf);

	PG_FREE_IF_COPY(sstate, 0);

	PG_RETURN_POINTER(result);
}

/*
 * ora_skewness_pop_finalfn
 *
 * Population skewness:
 *   g1 = sqrt(n) * ((M3 / M2) / sqrt(M2))
 *
 * Returns NULL when no non-NULL rows were seen or when variance is zero
 * (for n >= 3); returns 0 when 1 or 2 non-NULL rows were seen (Oracle rule).
 */
Datum
ora_skewness_pop_finalfn(PG_FUNCTION_ARGS)
{
	OraStatsAggState *state;
	float8		sqrt_m2;
	float8		ratio3;
	float8		result;

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	state = (OraStatsAggState *) PG_GETARG_POINTER(0);
	if (state->n == 0)
		PG_RETURN_NULL();

	if (state->has_nonfinite)
		PG_RETURN_FLOAT8(get_float8_nan());

	if (state->n < 3)
		PG_RETURN_FLOAT8(0.0);

	if (state->m2 <= 0.0)
		PG_RETURN_NULL();

	sqrt_m2 = sqrt(state->m2);
	if (sqrt_m2 == 0.0)
		PG_RETURN_NULL();

	ratio3 = (state->m3 / state->m2) / sqrt_m2;
	result = sqrt((float8) state->n) * ratio3;
	PG_RETURN_FLOAT8(normalize_zero(result));
}

/*
 * ora_skewness_samp_finalfn
 *
 * Sample skewness (adjusted Fisher-Pearson standardized moment coefficient):
 *   G1 = (n * sqrt(n - 1) / (n - 2)) * ((M3 / M2) / sqrt(M2))
 *
 * Returns NULL when no non-NULL rows were seen or when variance is zero
 * (for n >= 3); returns 0 when 1 or 2 non-NULL rows were seen (Oracle rule).
 */
Datum
ora_skewness_samp_finalfn(PG_FUNCTION_ARGS)
{
	OraStatsAggState *state;
	float8		n;
	float8		sqrt_m2;
	float8		ratio3;
	float8		result;

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	state = (OraStatsAggState *) PG_GETARG_POINTER(0);
	if (state->n == 0)
		PG_RETURN_NULL();

	if (state->has_nonfinite)
		PG_RETURN_FLOAT8(get_float8_nan());

	if (state->n < 3)
		PG_RETURN_FLOAT8(0.0);

	if (state->m2 <= 0.0)
		PG_RETURN_NULL();

	sqrt_m2 = sqrt(state->m2);
	if (sqrt_m2 == 0.0)
		PG_RETURN_NULL();

	n = (float8) state->n;
	ratio3 = (state->m3 / state->m2) / sqrt_m2;
	result = ((n * sqrt(n - 1.0)) / (n - 2.0)) * ratio3;
	PG_RETURN_FLOAT8(normalize_zero(result));
}

/*
 * ora_kurtosis_pop_finalfn
 *
 * Population excess kurtosis:
 *   g2 = n * ((M4 / M2) / M2) - 3
 *
 * Returns NULL when no non-NULL rows were seen or when variance is zero
 * (for n >= 4); returns 0 when fewer than 4 non-NULL rows were seen
 * (Oracle 21c rule).
 */
Datum
ora_kurtosis_pop_finalfn(PG_FUNCTION_ARGS)
{
	OraStatsAggState *state;
	float8		ratio4;
	float8		result;

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	state = (OraStatsAggState *) PG_GETARG_POINTER(0);
	if (state->n == 0)
		PG_RETURN_NULL();

	if (state->has_nonfinite)
		PG_RETURN_FLOAT8(get_float8_nan());

	if (state->n < 4)
		PG_RETURN_FLOAT8(0.0);

	if (state->m2 <= 0.0)
		PG_RETURN_NULL();

	ratio4 = (state->m4 / state->m2) / state->m2;
	result = (float8) state->n * ratio4 - 3.0;
	PG_RETURN_FLOAT8(normalize_zero(result));
}

/*
 * ora_kurtosis_samp_finalfn
 *
 * Sample excess kurtosis (G2):
 *   G2 = (n * (n + 1) * (n - 1) / ((n - 2) * (n - 3))) * ((M4 / M2) / M2)
 *        - 3 * (n - 1)^2 / ((n - 2) * (n - 3))
 *
 * Returns NULL when no non-NULL rows were seen or when variance is zero
 * (for n >= 4); returns 0 when fewer than 4 non-NULL rows were seen
 * (Oracle 21c rule).
 */
Datum
ora_kurtosis_samp_finalfn(PG_FUNCTION_ARGS)
{
	OraStatsAggState *state;
	float8		n;
	float8		ratio4;
	float8		dof_denom;
	float8		result;

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	state = (OraStatsAggState *) PG_GETARG_POINTER(0);
	if (state->n == 0)
		PG_RETURN_NULL();

	if (state->has_nonfinite)
		PG_RETURN_FLOAT8(get_float8_nan());

	if (state->n < 4)
		PG_RETURN_FLOAT8(0.0);

	if (state->m2 <= 0.0)
		PG_RETURN_NULL();

	n = (float8) state->n;
	ratio4 = (state->m4 / state->m2) / state->m2;
	dof_denom = (n - 2.0) * (n - 3.0);
	result = ((n * (n + 1.0) * (n - 1.0)) / dof_denom) * ratio4 -
		(3.0 * (n - 1.0) * (n - 1.0)) / dof_denom;
	PG_RETURN_FLOAT8(normalize_zero(result));
}
