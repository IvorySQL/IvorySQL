/*
 * pg_get_functiondef_mul.c
 *     The implementation of pg_get_functiondef(oid, oid, ...)
 */
#include "postgres.h"

#include "catalog/pg_type_d.h"
#include "fmgr.h"
#include "funcapi.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/elog.h"

/*
 * Store the function's information
 */
typedef struct FunctionInfoData *FunctionInfo;
struct FunctionInfoData
{
	TupleDesc	result_desc;	/* the tuple's description */
	AttInMetadata *result_tuple_meta;	/* the tuple's attribute */
	Oid		   *oids;			/* user input */
	int			cursor;			/* the current index of the oids[] */
	int			count;			/* How many tuples will return? */
};

static char *
get_functiondef_cstring(Oid funcoid)
{
	LOCAL_FCINFO(locfcinfo, 1);
	Datum		result;

	InitFunctionCallInfoData(*locfcinfo, NULL, 1, InvalidOid, NULL, NULL);
	locfcinfo->args[0].value = ObjectIdGetDatum(funcoid);
	locfcinfo->args[0].isnull = false;

	result = pg_get_functiondef(locfcinfo);
	if (locfcinfo->isnull)
		return pstrdup("");

	return TextDatumGetCString(result);
}

PG_FUNCTION_INFO_V1(pg_get_functiondef_mul);

Datum
pg_get_functiondef_mul(PG_FUNCTION_ARGS)
{
	FuncCallContext *funcctx = NULL;
	FunctionInfo info = NULL;

	/* First Call */
	if (SRF_IS_FIRSTCALL())
	{
		ArrayType  *oids_array;
		Datum	   *oids;
		int			count;
		TupleDesc	tuple_desc;
		MemoryContext old_context;

		funcctx = SRF_FIRSTCALL_INIT();

		if (PG_ARGISNULL(0) || PG_ARGISNULL(1))
			SRF_RETURN_DONE(funcctx);

		old_context = MemoryContextSwitchTo(funcctx->multi_call_memory_ctx);

		/* If can't return composite type, end the work */
		if (get_call_result_type(fcinfo, NULL, &tuple_desc) != TYPEFUNC_COMPOSITE)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("function returning non-composite called in context that cannot accept type non-composite")));

		info = (FunctionInfo) palloc0(sizeof(struct FunctionInfoData));
		funcctx->user_fctx = info;

		info->result_tuple_meta = TupleDescGetAttInMetadata(tuple_desc);
		info->result_desc = tuple_desc;

		MemoryContextSwitchTo(old_context);

		/* Get user input, store to oids[] */
		oids_array = PG_GETARG_ARRAYTYPE_P(1);
		deconstruct_array_builtin(oids_array, OIDOID, &oids, NULL, &count);

		old_context = MemoryContextSwitchTo(funcctx->multi_call_memory_ctx);
		info->oids = (Oid *) palloc((count + 1) * sizeof(Oid));
		MemoryContextSwitchTo(old_context);

		info->oids[0] = PG_GETARG_OID(0);
		for (int i = 1; i <= count; i++)
			info->oids[i] = DatumGetObjectId(oids[i - 1]);
		info->count = count + 1;
		info->cursor = 0;
	}

	funcctx = SRF_PERCALL_SETUP();
	info = (FunctionInfo) (funcctx->user_fctx);

	/* If cursor >= count, all tuples have been returned */
	if (info->cursor >= info->count)
		SRF_RETURN_DONE(funcctx);
	else
	{
		char	   *tuple_values[2];
		char		oid_buf[32];
		HeapTuple	tuple;
		Datum		tuple_return;

		snprintf(oid_buf, sizeof(oid_buf), "%u", info->oids[info->cursor]);
		tuple_values[0] = oid_buf;
		tuple_values[1] = get_functiondef_cstring(info->oids[info->cursor]);

		tuple = BuildTupleFromCStrings(info->result_tuple_meta, tuple_values);
		info->cursor += 1;
		tuple_return = HeapTupleGetDatum(tuple);

		pfree(tuple_values[1]);
		SRF_RETURN_NEXT(funcctx, tuple_return);
	}
}
