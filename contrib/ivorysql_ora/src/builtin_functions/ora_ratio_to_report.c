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
 * ora_ratio_to_report.c
 *
 * Oracle-compatible RATIO_TO_REPORT(expr) OVER ([PARTITION BY ...]) analytic
 * window function.
 *
 * Computes the exact ratio of the current row's value to the sum of all
 * non-NULL values across the entire window partition using arbitrary-precision
 * Numeric arithmetic (sys.number), avoiding float8 overflow, underflow, and
 * catastrophic cancellation.  Returns NULL if the current row is NULL, if all
 * partition values are NULL, or if the partition sum is zero, matching Oracle
 * semantics.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_functions/ora_ratio_to_report.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "fmgr.h"
#include "miscadmin.h"
#include "nodes/parsenodes.h"
#include "nodes/supportnodes.h"
#include "utils/builtins.h"
#include "utils/memutils.h"
#include "utils/numeric.h"
#include "windowapi.h"

/*
 * Partition-local cache for RATIO_TO_REPORT.
 * total (when non-NULL) is allocated in the partition memory context owning
 * this struct, so it persists across all rows of the partition and is freed
 * automatically when the partition finishes.
 */
typedef struct RatioToReportCtx
{
	bool		computed;
	bool		has_value;
	bool		is_zero;
	Numeric		total;
}			RatioToReportCtx;

PG_FUNCTION_INFO_V1(ora_ratio_to_report);
PG_FUNCTION_INFO_V1(ora_ratio_to_report_support);

/*
 * ora_ratio_to_report
 *
 * Window function computing expr / SUM(expr) OVER (PARTITION BY ...) in
 * arbitrary-precision Oracle NUMBER arithmetic.
 */
Datum
ora_ratio_to_report(PG_FUNCTION_ARGS)
{
	WindowObject winobj = PG_WINDOW_OBJECT();
	RatioToReportCtx *ctx;
	int64		curpos;
	bool		cur_isnull = true;
	Numeric		cur_num = NULL;
	bool		cur_copied = false;
	Datum		result;

	if (!WindowObjectIsValid(winobj))
		elog(ERROR, "ratio_to_report must be called as a window function");

	WinCheckAndInitializeNullTreatment(winobj, false, fcinfo);

	curpos = WinGetCurrentPosition(winobj);
	ctx = (RatioToReportCtx *)
		WinGetPartitionLocalMemory(winobj, sizeof(RatioToReportCtx));

	if (!ctx->computed)
	{
		int64		nrows = WinGetPartitionRowCount(winobj);
		int64		pos;
		Numeric		acc = NULL;
		MemoryContext caller_cxt = CurrentMemoryContext;
		MemoryContext scan_cxt;

		if (nrows > PG_INT32_MAX)
			ereport(ERROR,
					(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
					 errmsg("partition size exceeds maximum supported by ratio_to_report")));

		scan_cxt = AllocSetContextCreate(caller_cxt,
										 "ratio_to_report scan",
										 ALLOCSET_DEFAULT_SIZES);

		for (pos = 0; pos < nrows; pos++)
		{
			bool		isnull;
			bool		isout;
			Datum		val;

			CHECK_FOR_INTERRUPTS();

			MemoryContextSwitchTo(scan_cxt);
			val = WinGetFuncArgInPartition(winobj, 0, (int) pos,
										   WINDOW_SEEK_HEAD, false,
										   &isnull, &isout);
			MemoryContextSwitchTo(caller_cxt);
			if (isout)
			{
				MemoryContextReset(scan_cxt);
				break;
			}

			if (pos == curpos)
			{
				cur_isnull = isnull;
				if (!isnull)
				{
					/*
					 * Copy into caller_cxt before scan_cxt is reset and
					 * before subsequent WinGetFuncArgInPartition calls
					 * overwrite the partition tuple slot.
					 */
					cur_num = DatumGetNumericCopy(val);
					cur_copied = true;
				}
			}

			if (!isnull)
			{
				ctx->has_value = true;

				if (acc == NULL)
				{
					acc = DatumGetNumericCopy(val);
				}
				else
				{
					Numeric		vnum;
					Numeric		next;

					/*
					 * Detoast val in scan_cxt so any temporary copy is
					 * reclaimed by MemoryContextReset(scan_cxt) below.
					 */
					MemoryContextSwitchTo(scan_cxt);
					vnum = DatumGetNumeric(val);
					MemoryContextSwitchTo(caller_cxt);

					next = DatumGetNumeric(DirectFunctionCall2(numeric_add,
															   NumericGetDatum(acc),
															   NumericGetDatum(vnum)));
					pfree(acc);
					acc = next;
				}
			}

			MemoryContextReset(scan_cxt);
		}

		MemoryContextDelete(scan_cxt);

		if (acc != NULL)
		{
			if (!numeric_is_nan(acc) && !numeric_is_inf(acc))
			{
				Numeric		zero = int64_to_numeric(0);
				int32		cmp = DatumGetInt32(DirectFunctionCall2(numeric_cmp,
																	NumericGetDatum(acc),
																	NumericGetDatum(zero)));

				pfree(zero);
				if (cmp == 0)
					ctx->is_zero = true;
			}

			if (!ctx->is_zero)
			{
				MemoryContext partcxt = GetMemoryChunkContext(ctx);
				MemoryContext oldcxt = MemoryContextSwitchTo(partcxt);

				ctx->total = DatumGetNumericCopy(NumericGetDatum(acc));
				MemoryContextSwitchTo(oldcxt);
			}

			pfree(acc);
		}

		ctx->computed = true;
	}
	else
	{
		Datum		val = WinGetFuncArgCurrent(winobj, 0, &cur_isnull);

		if (!cur_isnull)
		{
			cur_num = DatumGetNumeric(val);
			cur_copied = ((Pointer) cur_num != DatumGetPointer(val));
		}
	}

	/*
	 * Advance mark position monotonically so processed rows can be discarded
	 * from the partition tuplestore.
	 */
	WinSetMarkPosition(winobj, curpos);

	if (cur_isnull || !ctx->has_value || ctx->is_zero || ctx->total == NULL)
	{
		if (cur_copied && cur_num != NULL)
			pfree(cur_num);
		PG_RETURN_NULL();
	}

	result = DirectFunctionCall2(numeric_div,
								 NumericGetDatum(cur_num),
								 NumericGetDatum(ctx->total));

	if (cur_copied && cur_num != NULL)
		pfree(cur_num);

	return result;
}

/*
 * ora_ratio_to_report_support
 *
 * Planner support function for RATIO_TO_REPORT.  Because RATIO_TO_REPORT
 * always operates over the full partition regardless of frame options,
 * rewrite the window frame to ROWS to avoid unnecessary peer-row checks.
 */
Datum
ora_ratio_to_report_support(PG_FUNCTION_ARGS)
{
	Node	   *rawreq = (Node *) PG_GETARG_POINTER(0);

	if (IsA(rawreq, SupportRequestOptimizeWindowClause))
	{
		SupportRequestOptimizeWindowClause *req = (SupportRequestOptimizeWindowClause *) rawreq;

		req->frameOptions = (FRAMEOPTION_NONDEFAULT |
							 FRAMEOPTION_ROWS |
							 FRAMEOPTION_START_UNBOUNDED_PRECEDING |
							 FRAMEOPTION_END_CURRENT_ROW);
		PG_RETURN_POINTER(req);
	}

	PG_RETURN_POINTER(NULL);
}
