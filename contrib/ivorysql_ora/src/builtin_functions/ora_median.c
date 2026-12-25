/*-------------------------------------------------------------------------
 * Copyright 2026 IvorySQL Global Development Team
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *	http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 *
 * ora_median.c
 *
 * Transition function for the sys.median aggregate family.
 *
 * The aggregate state is a one-dimensional array of the element type and the
 * transition appends one element per row.  The append is implemented here
 * instead of wrapping pg_catalog.array_append in an SQL function so that the
 * expanded-array state is appended in place: an SQL wrapper hands the state
 * to the built-in as a copied argument, which turns every row into a full
 * array copy.
 *
 * One C function backs the sys.number, sys.binary_float and sys.binary_double
 * variants: the element handling is identical for all of them and the SQL
 * declarations carry the concrete state and element types.  Concrete
 * signatures also keep the aggregates out of the opr_sanity checks that flag
 * polymorphic transition functions.
 *
 * The function is declared STRICT, so a NULL element never reaches this code;
 * the aggregate skips NULL inputs the standard strict-transition way.
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "common/int.h"
#include "utils/array.h"
#include "utils/expandeddatum.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"

PG_FUNCTION_INFO_V1(ora_median_transfn);

Datum
ora_median_transfn(PG_FUNCTION_ARGS)
{
	ArrayMetaState *my_extra;
	ExpandedArrayHeader *eah;
	Datum		newelem;
	Datum		result;
	int			indx;
	MemoryContext resultcxt;

	/* First time through: create the datatype cache struct */
	my_extra = (ArrayMetaState *) fcinfo->flinfo->fn_extra;
	if (my_extra == NULL)
	{
		my_extra = (ArrayMetaState *)
			MemoryContextAlloc(fcinfo->flinfo->fn_mcxt,
							   sizeof(ArrayMetaState));
		my_extra->element_type = InvalidOid;
		fcinfo->flinfo->fn_extra = my_extra;
	}

	/* Defensive; as a STRICT transition function this is never taken */
	if (PG_ARGISNULL(1))
		PG_RETURN_DATUM(PG_GETARG_DATUM(0));
	newelem = PG_GETARG_DATUM(1);

	/*
	 * When called as an aggregate transition function, allocate the
	 * expanded state in the aggregate state context so it survives until
	 * the final function runs without extra copies.
	 */
	if (!AggCheckCallContext(fcinfo, &resultcxt))
		resultcxt = CurrentMemoryContext;

	{
		MemoryContext oldcxt = MemoryContextSwitchTo(resultcxt);

		eah = PG_GETARG_EXPANDED_ARRAYX(0, my_extra);
		MemoryContextSwitchTo(oldcxt);
	}

	if (eah->ndims == 1)
	{
		/*
		 * Append newelem: the index of the added element is at
		 * lbound[0] + dims[0].
		 */
		if (pg_add_s32_overflow(eah->lbound[0], eah->dims[0], &indx))
			ereport(ERROR,
					(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
					 errmsg("integer out of range")));
	}
	else if (eah->ndims == 0)
		indx = 1;
	else
		ereport(ERROR,
				(errcode(ERRCODE_DATA_EXCEPTION),
				 errmsg("argument must be empty or one-dimensional array")));

	result = array_set_element(EOHPGetRWDatum(&eah->hdr),
							   1, &indx, newelem, false,
							   -1, my_extra->typlen, my_extra->typbyval, my_extra->typalign);

	PG_RETURN_DATUM(result);
}
