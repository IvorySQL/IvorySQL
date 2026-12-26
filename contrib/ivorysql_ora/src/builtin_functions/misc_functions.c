/*-------------------------------------------------------------------------
 * Copyright 2025 IvorySQL Global Development Team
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
 * misc_functions.c
 *
 * This file contains the implementation of Oracle's
 * datatype-independent built-in functions.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_functions/misc_functions.c
 *
 * add the file for Oracle's built-in data types
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "access/detoast.h"
#include "access/tupdesc.h"
#include "executor/executor.h"
#include "fmgr.h"
#include "lib/stringinfo.h"
#include "miscadmin.h"
#include "parser/parse_oper.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/formatting.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/numeric.h"
#include "utils/tuplesort.h"
#include "utils/tuplestore.h"
#include "varatt.h"

PG_FUNCTION_INFO_V1(uid);
PG_FUNCTION_INFO_V1(stragg_transfn);
PG_FUNCTION_INFO_V1(ora_vsize);
PG_FUNCTION_INFO_V1(stats_mode_transfn);
PG_FUNCTION_INFO_V1(stats_mode_finalfn);


/*
 * ora_vsize
 *
 * Oracle-compatible VSIZE function.
 * Returns the number of bytes in the internal representation of the
 * argument.  NULL input yields NULL (the function is declared STRICT).
 *
 * For varlena types the logical (decompressed) data size is returned,
 * excluding the varlena header, so that VSIZE('abc') is 3, matching
 * Oracle's behavior for character data.  For fixed-width types the
 * type's storage width is returned.
 */
Datum
ora_vsize(PG_FUNCTION_ARGS)
{
	Datum		value = PG_GETARG_DATUM(0);
	int32		result;
	int			typlen;

	/* On first call, get the input type's typlen, and save at *fn_extra */
	if (fcinfo->flinfo->fn_extra == NULL)
	{
		/* Lookup the datatype of the supplied argument */
		Oid			argtypeid = get_fn_expr_argtype(fcinfo->flinfo, 0);

		typlen = get_typlen(argtypeid);
		if (typlen == 0)		/* should not happen */
			elog(ERROR, "cache lookup failed for type %u", argtypeid);

		fcinfo->flinfo->fn_extra = MemoryContextAlloc(fcinfo->flinfo->fn_mcxt,
													  sizeof(int));
		*((int *) fcinfo->flinfo->fn_extra) = typlen;
	}
	else
		typlen = *((int *) fcinfo->flinfo->fn_extra);

	if (typlen == -1)
	{
		/*
		 * varlena type.  toast_raw_datum_size() normalizes 1-byte/4-byte
		 * headers, compression and external (toasted) storage to the logical
		 * (decompressed) size using the 4-byte header convention, so
		 * subtracting VARHDRSZ yields the payload byte count in every case --
		 * the same pattern octet_length() uses.
		 */
		result = toast_raw_datum_size(value) - VARHDRSZ;
	}
	else if (typlen == -2)
	{
		/* cstring */
		result = strlen(DatumGetCString(value)) + 1;
	}
	else
	{
		/* ordinary fixed-width type */
		result = typlen;
	}

	PG_RETURN_INT32(result);
}


Datum
uid(PG_FUNCTION_ARGS)
{
	PG_RETURN_UINT32(GetUserId());
}

/*
 * stragg_transfn
 *
 * Transition function for Oracle-compatible STRAGG aggregate.
 * Concatenates non-null text values with ',' as separator.
 * Uses the same StringInfo state layout as string_agg_transfn so that
 * string_agg_finalfn and string_agg_combine can be reused directly.
 *
 * State layout (mirrors string_agg internal state):
 *   data   = "," + val1 + "," + val2 + ...
 *   cursor = 1  (length of the leading delimiter to strip in finalfn)
 */
Datum
stragg_transfn(PG_FUNCTION_ARGS)
{
	StringInfo	state;
	MemoryContext aggcontext;
	MemoryContext oldcontext;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "stragg_transfn called in non-aggregate context");

	state = PG_ARGISNULL(0) ? NULL : (StringInfo) PG_GETARG_POINTER(0);

	/* Skip NULL input values */
	if (!PG_ARGISNULL(1))
	{
		text	   *value = PG_GETARG_TEXT_PP(1);

		if (state == NULL)
		{
			oldcontext = MemoryContextSwitchTo(aggcontext);
			state = makeStringInfo();
			MemoryContextSwitchTo(oldcontext);

			/* Prepend delimiter so finalfn can strip it uniformly */
			appendStringInfoChar(state, ',');
			state->cursor = 1;	/* length of "," */
		}
		else
		{
			appendStringInfoChar(state, ',');
		}

		appendBinaryStringInfo(state, VARDATA_ANY(value), VARSIZE_ANY_EXHDR(value));
	}

	if (state)
		PG_RETURN_POINTER(state);
	PG_RETURN_NULL();
}

/* Reusable input storage for window aggregation. */
typedef struct StatsModeWindow
{
	Tuplestorestate *store;
	TupleDesc	tupdesc;
}			StatsModeWindow;

/* Per-group state for STATS_MODE. */
typedef struct StatsModeState
{
	TupleDesc	tupdesc;
	TupleTableSlot *inputslot;
	int16		typlen;
	Tuplesortstate *sortstate;
	StatsModeWindow *window;
	Oid			argtype;
	Oid			ltop;
	Oid			eqop;
	bool		typbyval;
	bool		sort_done;
}			StatsModeState;

/*
 * Build the single-column descriptor used by the tuple sorter
 * and window tuplestore.
 */
static TupleDesc
stats_mode_create_tupdesc(Oid argtype)
{
	TupleDesc	tupdesc;

	tupdesc = CreateTemplateTupleDesc(1);
	TupleDescInitEntry(tupdesc, 1, NULL, argtype, -1, 0);
	TupleDescFinalize(tupdesc);

	return tupdesc;
}

/*
 * Use datum sorting for pass-by-value types.  For pass-by-reference
 * types, sort single-column tuples so that the copied payload is
 * included in tuplesort's memory accounting.
 */
static Tuplesortstate *
stats_mode_begin_sort(StatsModeState * state, Oid collation, int sortopt)
{
	AttrNumber	attnum = 1;
	bool		nullsfirst = false;

	if (state->typbyval)
		return tuplesort_begin_datum(state->argtype,
									 state->ltop,
									 collation,
									 false,
									 work_mem,
									 NULL,
									 sortopt);

	return tuplesort_begin_heap(state->tupdesc,
								1,
								&attnum,
								&state->ltop,
								&collation,
								&nullsfirst,
								work_mem,
								NULL,
								sortopt);
}

/*
 * Release tuplesort resources when the aggregate group is finished.
 */
static void
stats_mode_shutdown(Datum arg)
{
	StatsModeState *state = (StatsModeState *) DatumGetPointer(arg);

	if (state->inputslot != NULL)
	{
		ExecDropSingleTupleTableSlot(state->inputslot);
		state->inputslot = NULL;
	}

	if (state->sortstate != NULL)
	{
		tuplesort_end(state->sortstate);
		state->sortstate = NULL;
	}
}

/*
 * Release the window tuplestore at executor shutdown.
 */
static void
stats_mode_window_shutdown(Datum arg)
{
	StatsModeWindow *window = (StatsModeWindow *) DatumGetPointer(arg);

	if (window->store != NULL)
	{
		tuplestore_end(window->store);
		window->store = NULL;
	}
}

/*
 * Keep one reusable tuplestore per window aggregate.
 * A new aggregate state marks the start of a new frame or partition.
 */
static StatsModeWindow *
stats_mode_window_init(FunctionCallInfo fcinfo, Oid argtype)
{
	StatsModeWindow *window;
	WindowAggState *winstate;
	MemoryContext oldcontext;

	winstate = (WindowAggState *) fcinfo->context;
	window = (StatsModeWindow *) fcinfo->flinfo->fn_extra;

	oldcontext = MemoryContextSwitchTo(fcinfo->flinfo->fn_mcxt);

	if (window == NULL)
	{
		window = palloc0(sizeof(StatsModeWindow));
		window->tupdesc = stats_mode_create_tupdesc(argtype);

		fcinfo->flinfo->fn_extra = window;
	}

	if (window->store == NULL)
	{
		window->store = tuplestore_begin_heap(false, false, work_mem);

		RegisterExprContextCallback(winstate->ss.ps.ps_ExprContext,
									stats_mode_window_shutdown,
									PointerGetDatum(window));
	}
	else
		tuplestore_clear(window->store);

	MemoryContextSwitchTo(oldcontext);

	return window;
}

/*
 * Accumulate non-null input values for STATS_MODE.
 */
Datum
stats_mode_transfn(PG_FUNCTION_ARGS)
{
	StatsModeState *state;
	MemoryContext aggcontext;
	MemoryContext oldcontext;
	int			callcontext;

	callcontext = AggCheckCallContext(fcinfo, &aggcontext);

	if (!callcontext)
		elog(ERROR, "stats_mode_transfn requires an aggregate context");

	state = PG_ARGISNULL(0) ? NULL :
		(StatsModeState *) PG_GETARG_POINTER(0);

	/* Ignore NULL inputs without allocating a sort state. */
	if (PG_ARGISNULL(1))
	{
		if (state != NULL)
			PG_RETURN_POINTER(state);

		PG_RETURN_NULL();
	}

	if (state == NULL)
	{
		Oid			argtype;
		Oid			ltop;
		Oid			eqop;

		argtype = get_fn_expr_argtype(fcinfo->flinfo, 1);

		if (!OidIsValid(argtype))
			elog(ERROR, "could not determine STATS_MODE input type");

		get_sort_group_operators(argtype, true, true, false,
								 &ltop, &eqop, NULL, NULL);

		oldcontext = MemoryContextSwitchTo(aggcontext);

		state = palloc0(sizeof(StatsModeState));
		state->argtype = argtype;
		state->ltop = ltop;
		state->eqop = eqop;
		get_typlenbyval(argtype, &state->typlen,
						&state->typbyval);

		if (callcontext == AGG_CONTEXT_WINDOW)
		{
			state->window = stats_mode_window_init(fcinfo, argtype);
			state->tupdesc = state->window->tupdesc;
		}
		else
		{
			if (!state->typbyval)
			{
				state->tupdesc = stats_mode_create_tupdesc(argtype);

				state->inputslot =
					MakeSingleTupleTableSlot(state->tupdesc,
											 &TTSOpsVirtual);
			}

			state->sortstate =
				stats_mode_begin_sort(state, PG_GET_COLLATION(),
									  TUPLESORT_RANDOMACCESS);

			AggRegisterCallback(fcinfo, stats_mode_shutdown,
								PointerGetDatum(state));
		}

		MemoryContextSwitchTo(oldcontext);
	}

	if (state->window != NULL)
	{
		Datum		value = PG_GETARG_DATUM(1);
		bool		isnull = false;

		tuplestore_putvalues(state->window->store,
							 state->window->tupdesc,
							 &value, &isnull);
	}
	else if (state->typbyval)
		tuplesort_putdatum(state->sortstate,
						   PG_GETARG_DATUM(1), false);
	else
	{
		TupleTableSlot *slot = state->inputslot;

		ExecClearTuple(slot);
		slot->tts_values[0] = PG_GETARG_DATUM(1);
		slot->tts_isnull[0] = false;
		ExecStoreVirtualTuple(slot);

		tuplesort_puttupleslot(state->sortstate, slot);
		ExecClearTuple(slot);
	}

	PG_RETURN_POINTER(state);
}

/*
 * Sort the current window without consuming its transition state.
 * Further rows may be added after the final function returns.
 */
static Tuplesortstate *
stats_mode_window_sort(StatsModeState * state, Oid collation)
{
	StatsModeWindow *window = state->window;
	Tuplesortstate *sortstate;
	TupleTableSlot *slot;

	sortstate = stats_mode_begin_sort(state, collation,
									  TUPLESORT_NONE);

	slot = MakeSingleTupleTableSlot(window->tupdesc,
									&TTSOpsMinimalTuple);

	tuplestore_rescan(window->store);

	while (tuplestore_gettupleslot(window->store, true, false, slot))
	{
		bool		isnull;
		Datum		value;

		CHECK_FOR_INTERRUPTS();

		if (state->typbyval)
		{
			value = slot_getattr(slot, 1, &isnull);

			if (!isnull)
				tuplesort_putdatum(sortstate, value, false);
		}
		else
			tuplesort_puttupleslot(sortstate, slot);

		ExecClearTuple(slot);
	}

	ExecDropSingleTupleTableSlot(slot);
	tuplesort_performsort(sortstate);

	return sortstate;
}

/*
 * Return the most frequent non-null value.
 * For equal frequencies, retain the first value in sort order.
 */
Datum
stats_mode_finalfn(PG_FUNCTION_ARGS)
{
	StatsModeState *state;
	FmgrInfo	equalfn;
	Tuplesortstate *sortstate;
	TupleTableSlot *outputslot = NULL;
	Datum		val;
	Datum		last_val = (Datum) 0;
	Datum		mode_val = (Datum) 0;
	int64		last_freq = 0;
	int64		mode_freq = 0;
	bool		isnull;
	bool		last_is_mode = false;
	bool		shouldfree;

	if (!AggCheckCallContext(fcinfo, NULL))
		elog(ERROR, "stats_mode_finalfn called in non-aggregate context");

	/* Empty input or all-NULL input. */
	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	state = (StatsModeState *) PG_GETARG_POINTER(0);
	shouldfree = !state->typbyval;

	fmgr_info(get_opcode(state->eqop), &equalfn);

	/* Window aggregates must leave the input store writable. */
	if (state->window != NULL)
		sortstate = stats_mode_window_sort(state, PG_GET_COLLATION());
	else
	{
		sortstate = state->sortstate;

		if (!state->sort_done)
		{
			tuplesort_performsort(sortstate);
			state->sort_done = true;
		}
		else
			tuplesort_rescan(sortstate);
	}

	if (!state->typbyval)
		outputslot = MakeSingleTupleTableSlot(state->tupdesc,
											  &TTSOpsMinimalTuple);

	/* Scan sorted values and count consecutive equal values. */
	for (;;)
	{
		CHECK_FOR_INTERRUPTS();

		if (state->typbyval)
		{
			if (!tuplesort_getdatum(sortstate, true, true,
									&val, &isnull, NULL))
				break;

			if (isnull)
				continue;
		}
		else
		{
			if (!tuplesort_gettupleslot(sortstate, true, false,
										outputslot, NULL))
				break;

			val = slot_getattr(outputslot, 1, &isnull);

			if (!isnull)
				val = datumCopy(val, false, state->typlen);

			ExecClearTuple(outputslot);

			if (isnull)
				continue;
		}

		if (last_freq == 0)
		{
			/* The first value is initially the mode. */
			mode_val = last_val = val;
			mode_freq = last_freq = 1;
			last_is_mode = true;
		}
		else if (DatumGetBool(FunctionCall2Coll(&equalfn,
												PG_GET_COLLATION(),
												val, last_val)))
		{
			/* Another occurrence of the current value. */
			if (last_is_mode)
				mode_freq++;
			else if (++last_freq > mode_freq)
			{
				if (shouldfree)
					pfree(DatumGetPointer(mode_val));

				mode_val = last_val;
				mode_freq = last_freq;
				last_is_mode = true;
			}

			if (shouldfree)
				pfree(DatumGetPointer(val));
		}
		else
		{
			/* Start counting a new distinct value. */
			if (shouldfree && !last_is_mode)
				pfree(DatumGetPointer(last_val));

			last_val = val;
			last_freq = 1;
			last_is_mode = false;
		}
	}

	if (outputslot != NULL)
		ExecDropSingleTupleTableSlot(outputslot);

	if (state->window != NULL)
		tuplesort_end(sortstate);

	if (last_freq == 0)
		PG_RETURN_NULL();

	if (shouldfree && !last_is_mode)
		pfree(DatumGetPointer(last_val));

	PG_RETURN_DATUM(mode_val);
}
