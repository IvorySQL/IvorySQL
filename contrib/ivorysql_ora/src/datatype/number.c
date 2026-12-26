/*-------------------------------------------------------------------------
 *
 * number.c
 *    Output and aggregate support for Oracle's NUMBER data type.
 *
 * Copyright (c) 2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *    contrib/ivorysql_ora/src/datatype/number.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "fmgr.h"
#include "utils/fmgrprotos.h"
#include "utils/numeric.h"

PG_FUNCTION_INFO_V1(ora_number_out);
PG_FUNCTION_INFO_V1(ora_number_variance);
PG_FUNCTION_INFO_V1(ora_number_stddev);

/*
 * NUMBER's scale constrains input rounding, but should not force trailing
 * fractional zeros in its default text representation.  Normalize a copy for
 * output so the stored value, typmod and PostgreSQL numeric output are intact.
 * numeric_trim_scale also preserves the existing handling of special values.
 */
Datum
ora_number_out(PG_FUNCTION_ARGS)
{
	Datum		normalized;
	char	   *result;

	normalized = DirectFunctionCall1(numeric_trim_scale, PG_GETARG_DATUM(0));
	result = DatumGetCString(DirectFunctionCall1(numeric_out, normalized));
	pfree(DatumGetPointer(normalized));

	PG_RETURN_CSTRING(result);
}

/*
 * Oracle VARIANCE and STDDEV use the sample statistic, except that a
 * single finite observation gives zero.  A NULL sample result can also
 * mean an empty group or moving frame.  In that case the population
 * variance distinguishes zero observations (NULL) from one (zero)
 * without exposing the backend's private numeric transition state.
 */
static Datum
number_stat_final(FunctionCallInfo fcinfo, PGFunction sample)
{
	Datum		result = sample(fcinfo);

	if (!fcinfo->isnull)
		return result;

	fcinfo->isnull = false;
	result = numeric_var_pop(fcinfo);

	/* Preserve the previous NULL for a lone NaN or infinity. */
	if (fcinfo->isnull || numeric_is_nan(DatumGetNumeric(result)))
		PG_RETURN_NULL();

	return result;
}

Datum
ora_number_variance(PG_FUNCTION_ARGS)
{
	return number_stat_final(fcinfo, numeric_var_samp);
}

Datum
ora_number_stddev(PG_FUNCTION_ARGS)
{
	return number_stat_final(fcinfo, numeric_stddev_samp);
}
