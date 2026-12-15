/*-------------------------------------------------------------------------
 *
 * pl_exec.c		- Executor for the PL/iSQL
 *			  procedural language
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 * Portions Copyright (c) 1996-2026, PostgreSQL Global Development Group
 * Portions Copyright (c) 1994, Regents of the University of California
 *
 *
 * IDENTIFICATION
 *	  src/pl/plisql/src/pl_exec.c
 *
 * add the file for requirement "SQL PARSER"
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include <ctype.h>

#include "access/detoast.h"
#include "access/htup_details.h"
#include "access/transam.h"
#include "access/tupconvert.h"
#include "catalog/pg_package.h"
#include "catalog/pg_proc.h"
#include "catalog/pg_type.h"
#include "commands/defrem.h"
#include "executor/execExpr.h"
#include "executor/spi.h"
#include "executor/tstoreReceiver.h"
#include "funcapi.h"
#include "mb/stringinfo_mb.h"
#include "miscadmin.h"
#include "nodes/nodeFuncs.h"
#include "nodes/supportnodes.h"
#include "optimizer/optimizer.h"
#include "parser/parse_coerce.h"
#include "parser/parse_type.h"
#include "parser/scansup.h"
#include "plisql.h"
#include "pl_subproc_function.h"
#include "pl_package.h"
#include "pl_exception_type.h"
#include "pl_autonomous.h"
#include "storage/proc.h"
#include "tcop/cmdtag.h"
#include "tcop/pquery.h"
#include "tcop/tcopprot.h"
#include "tcop/utility.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/fmgroids.h"
#include "utils/hsearch.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/ora_compatible.h"
#include "utils/rel.h"
#include "utils/snapmgr.h"
#include "utils/syscache.h"
#include "utils/typcache.h"
#include "parser/parse_param.h"

/*
 * All plisql function executions within a single transaction share the same
 * executor EState for evaluating "simple" expressions.  Each function call
 * creates its own "eval_econtext" ExprContext within this estate for
 * per-evaluation workspace.  eval_econtext is freed at normal function exit,
 * and the EState is freed at transaction end (in case of error, we assume
 * that the abort mechanisms clean it all up).  Furthermore, any exception
 * block within a function has to have its own eval_econtext separate from
 * the containing function's, so that we can clean up ExprContext callbacks
 * properly at subtransaction exit.  We maintain a stack that tracks the
 * individual econtexts so that we can clean up correctly at subxact exit.
 *
 * This arrangement is a bit tedious to maintain, but it's worth the trouble
 * so that we don't have to re-prepare simple expressions on each trip through
 * a function.  (We assume the case to optimize is many repetitions of a
 * function within a transaction.)
 *
 * However, there's no value in trying to amortize simple expression setup
 * across multiple executions of a DO block (inline code block), since there
 * can never be any.  If we use the shared EState for a DO block, the expr
 * state trees are effectively leaked till end of transaction, and that can
 * add up if the user keeps on submitting DO blocks.  Therefore, each DO block
 * has its own simple-expression EState, which is cleaned up at exit from
 * plisql_inline_handler().  DO blocks still use the simple_econtext_stack,
 * though, so that subxact abort cleanup does the right thing.
 *
 * (However, if a DO block executes COMMIT or ROLLBACK, then exec_stmt_commit
 * or exec_stmt_rollback will unlink it from the DO's simple-expression EState
 * and create a new shared EState that will be used thenceforth.  The original
 * EState will be cleaned up when we get back to plisql_inline_handler.  This
 * is a bit ugly, but it isn't worth doing better, since scenarios like this
 * can't result in indefinite accumulation of state trees.)
 */
typedef struct SimpleEcontextStackEntry
{
	ExprContext *stack_econtext;	/* a stacked econtext */
	SubTransactionId xact_subxid;	/* ID for current subxact */
	struct SimpleEcontextStackEntry *next;	/* next stack entry up */
} SimpleEcontextStackEntry;

static EState *shared_simple_eval_estate = NULL;
static SimpleEcontextStackEntry *simple_econtext_stack = NULL;

/*
 * In addition to the shared simple-eval EState, we have a shared resource
 * owner that holds refcounts on the CachedPlans for any "simple" expressions
 * we have evaluated in the current transaction.  This allows us to avoid
 * continually grabbing and releasing a plan refcount when a simple expression
 * is used over and over.  (DO blocks use their own resowner, in exactly the
 * same way described above for shared_simple_eval_estate.)
 */
static ResourceOwner shared_simple_eval_resowner = NULL;

/*
 * Pointer to the estate currently handling an exception. This is used by
 * DBMS_UTILITY.FORMAT_ERROR_BACKTRACE to access the exception context from
 * within the exception handler, even when nested function calls occur.
 */
static PLiSQL_execstate *exception_handling_estate = NULL;

/*
 * Memory management within a plisql function generally works with three
 * contexts:
 *
 * 1. Function-call-lifespan data, such as variable values, is kept in the
 * "main" context, a/k/a the "SPI Proc" context established by SPI_connect().
 * This is usually the CurrentMemoryContext while running code in this module
 * (which is not good, because careless coding can easily cause
 * function-lifespan memory leaks, but we live with it for now).
 *
 * 2. Some statement-execution routines need statement-lifespan workspace.
 * A suitable context is created on-demand by get_stmt_mcontext(), and must
 * be reset at the end of the requesting routine.  Error recovery will clean
 * it up automatically.  Nested statements requiring statement-lifespan
 * workspace will result in a stack of such contexts, see push_stmt_mcontext().
 *
 * 3. We use the eval_econtext's per-tuple memory context for expression
 * evaluation, and as a general-purpose workspace for short-lived allocations.
 * Such allocations usually aren't explicitly freed, but are left to be
 * cleaned up by a context reset, typically done by exec_eval_cleanup().
 *
 * These macros are for use in making short-lived allocations:
 */
#define get_eval_mcontext(estate) \
	((estate)->eval_econtext->ecxt_per_tuple_memory)
#define eval_mcontext_alloc(estate, sz) \
	MemoryContextAlloc(get_eval_mcontext(estate), sz)
#define eval_mcontext_alloc0(estate, sz) \
	MemoryContextAllocZero(get_eval_mcontext(estate), sz)

/*
 * We use two session-wide hash tables for caching cast information.
 *
 * cast_expr_hash entries (of type plisql_CastExprHashEntry) hold compiled
 * expression trees for casts.  These survive for the life of the session and
 * are shared across all PL/pgSQL functions and DO blocks.  At some point it
 * might be worth invalidating them after pg_cast changes, but for the moment
 * we don't bother.
 *
 * There is a separate hash table shared_cast_hash (with entries of type
 * plisql_CastHashEntry) containing evaluation state trees for these
 * expressions, which are managed in the same way as simple expressions
 * (i.e., we assume cast expressions are always simple).
 *
 * As with simple expressions, DO blocks don't use the shared_cast_hash table
 * but must have their own evaluation state trees.  This isn't ideal, but we
 * don't want to deal with multiple simple_eval_estates within a DO block.
 */
typedef struct					/* lookup key for cast info */
{
	/* NB: we assume this struct contains no padding bytes */
	Oid			srctype;		/* source type for cast */
	Oid			dsttype;		/* destination type for cast */
	int32		srctypmod;		/* source typmod for cast */
	int32		dsttypmod;		/* destination typmod for cast */
}			plisql_CastHashKey;

typedef struct					/* cast_expr_hash table entry */
{
	plisql_CastHashKey key;		/* hash key --- MUST BE FIRST */
	Expr	   *cast_expr;		/* cast expression, or NULL if no-op cast */
	CachedExpression *cast_cexpr;	/* cached expression backing the above */
}			plisql_CastExprHashEntry;

typedef struct					/* cast_hash table entry */
{
	plisql_CastHashKey key;		/* hash key --- MUST BE FIRST */
	plisql_CastExprHashEntry *cast_centry;	/* link to matching expr entry */
	/* ExprState is valid only when cast_lxid matches current LXID */
	ExprState  *cast_exprstate; /* expression's eval tree */
	bool		cast_in_use;	/* true while we're executing eval tree */
	LocalTransactionId cast_lxid;
}			plisql_CastHashEntry;

static HTAB *cast_expr_hash = NULL;
static HTAB *shared_cast_hash = NULL;

/*
 * LOOP_RC_PROCESSING encapsulates common logic for looping statements to
 * handle return/exit/continue result codes from the loop body statement(s).
 * It's meant to be used like this:
 *
 *		int rc = PLISQL_RC_OK;
 *		for (...)
 *		{
 *			...
 *			rc = exec_stmts(estate, stmt->body);
 *			LOOP_RC_PROCESSING(stmt->label, break);
 *			...
 *		}
 *		return rc;
 *
 * If execution of the loop should terminate, LOOP_RC_PROCESSING will execute
 * "exit_action" (typically a "break" or "goto"), after updating "rc" to the
 * value the current statement should return.  If execution should continue,
 * LOOP_RC_PROCESSING will do nothing except reset "rc" to PLISQL_RC_OK.
 *
 * estate and rc are implicit arguments to the macro.
 * estate->exitlabel is examined and possibly updated.
 */
#define LOOP_RC_PROCESSING(looplabel, exit_action) \
	if (rc == PLISQL_RC_RETURN) \
	{ \
		/* RETURN, so propagate RC_RETURN out */ \
		exit_action; \
	} \
	else if (rc == PLISQL_RC_EXIT) \
	{ \
		if (estate->exitlabel == NULL) \
		{ \
			/* unlabeled EXIT terminates this loop */ \
			rc = PLISQL_RC_OK; \
			exit_action; \
		} \
		else if ((looplabel) != NULL && \
				 strcmp(looplabel, estate->exitlabel) == 0) \
		{ \
			/* labeled EXIT matching this loop, so terminate loop */ \
			estate->exitlabel = NULL; \
			rc = PLISQL_RC_OK; \
			exit_action; \
		} \
		else \
		{ \
			/* non-matching labeled EXIT, propagate RC_EXIT out */ \
			exit_action; \
		} \
	} \
	else if (rc == PLISQL_RC_CONTINUE) \
	{ \
		if (estate->exitlabel == NULL) \
		{ \
			/* unlabeled CONTINUE matches this loop, so continue in loop */ \
			rc = PLISQL_RC_OK; \
		} \
		else if ((looplabel) != NULL && \
				 strcmp(looplabel, estate->exitlabel) == 0) \
		{ \
			/* labeled CONTINUE matching this loop, so continue in loop */ \
			estate->exitlabel = NULL; \
			rc = PLISQL_RC_OK; \
		} \
		else \
		{ \
			/* non-matching labeled CONTINUE, propagate RC_CONTINUE out */ \
			exit_action; \
		} \
	} \
	else \
		Assert(rc == PLISQL_RC_OK)

/* State struct for count_param_references */
typedef struct count_param_references_context
{
	int			paramid;
	int			count;
	Param	   *last_param;
} count_param_references_context;


/************************************************************
 * Local function forward declarations
 ************************************************************/
static void coerce_function_result_tuple(PLiSQL_execstate * estate,
										 TupleDesc tupdesc);
static void plisql_exec_error_callback(void *arg);
static void plisql_execsql_error_callback(void *arg);
static void copy_plisql_datums(PLiSQL_execstate * estate,
							   PLiSQL_function * func);
static void plisql_fulfill_promise(PLiSQL_execstate * estate,
								   PLiSQL_var * var);
static MemoryContext get_stmt_mcontext(PLiSQL_execstate * estate);
static void push_stmt_mcontext(PLiSQL_execstate * estate);
static void pop_stmt_mcontext(PLiSQL_execstate * estate);

static int	exec_toplevel_block(PLiSQL_execstate * estate,
								PLiSQL_stmt_block * block);
static int	exec_stmt_block(PLiSQL_execstate * estate,
							PLiSQL_stmt_block * block);
static int	exec_stmts(PLiSQL_execstate * estate,
					   List *stmts);
static int	exec_stmt_assign(PLiSQL_execstate * estate,
							 PLiSQL_stmt_assign * stmt);
static int	exec_stmt_coll_assign(PLiSQL_execstate * estate,
								  PLiSQL_stmt_coll_assign * stmt);
static int	exec_stmt_coll_method(PLiSQL_execstate * estate,
								  PLiSQL_stmt_coll_method * stmt);
static int	exec_stmt_coll_copy(PLiSQL_execstate * estate,
								PLiSQL_stmt_coll_copy * stmt);
static int	exec_stmt_perform(PLiSQL_execstate * estate,
							  PLiSQL_stmt_perform * stmt);
static int	exec_stmt_call(PLiSQL_execstate * estate,
						   PLiSQL_stmt_call * stmt);
static int	exec_stmt_getdiag(PLiSQL_execstate * estate,
							  PLiSQL_stmt_getdiag * stmt);
static int	exec_stmt_if(PLiSQL_execstate * estate,
						 PLiSQL_stmt_if * stmt);
static int	exec_stmt_case(PLiSQL_execstate * estate,
						   PLiSQL_stmt_case * stmt);
static int	exec_stmt_loop(PLiSQL_execstate * estate,
						   PLiSQL_stmt_loop * stmt);
static int	exec_stmt_while(PLiSQL_execstate * estate,
							PLiSQL_stmt_while * stmt);
static int	exec_stmt_fori(PLiSQL_execstate * estate,
						   PLiSQL_stmt_fori * stmt);
static int	exec_stmt_fors(PLiSQL_execstate * estate,
						   PLiSQL_stmt_fors * stmt);
static int	exec_stmt_forc(PLiSQL_execstate * estate,
						   PLiSQL_stmt_forc * stmt);
static int	exec_stmt_foreach_a(PLiSQL_execstate * estate,
								PLiSQL_stmt_foreach_a * stmt);
static int	exec_stmt_open(PLiSQL_execstate * estate,
						   PLiSQL_stmt_open * stmt);
static int	exec_stmt_fetch(PLiSQL_execstate * estate,
							PLiSQL_stmt_fetch * stmt);
static int	exec_stmt_close(PLiSQL_execstate * estate,
							PLiSQL_stmt_close * stmt);
static int	exec_stmt_exit(PLiSQL_execstate * estate,
						   PLiSQL_stmt_exit * stmt);
static int	exec_stmt_return(PLiSQL_execstate * estate,
							 PLiSQL_stmt_return * stmt);
static int	exec_stmt_return_next(PLiSQL_execstate * estate,
								  PLiSQL_stmt_return_next * stmt);
static int	exec_stmt_return_query(PLiSQL_execstate * estate,
								   PLiSQL_stmt_return_query * stmt);
static int	exec_stmt_raise(PLiSQL_execstate * estate,
							PLiSQL_stmt_raise * stmt);
static int	exec_stmt_assert(PLiSQL_execstate * estate,
							 PLiSQL_stmt_assert * stmt);
static int	exec_stmt_execsql(PLiSQL_execstate * estate,
							  PLiSQL_stmt_execsql * stmt);
static int	exec_stmt_dynexecute(PLiSQL_execstate * estate,
								 PLiSQL_stmt_dynexecute * stmt);
static int	exec_stmt_dynfors(PLiSQL_execstate * estate,
							  PLiSQL_stmt_dynfors * stmt);
static int	exec_stmt_commit(PLiSQL_execstate * estate,
							 PLiSQL_stmt_commit * stmt);
static int	exec_stmt_rollback(PLiSQL_execstate * estate,
							   PLiSQL_stmt_rollback * stmt);
static void exec_transaction(bool is_commit, bool chain);

static void plisql_estate_setup(PLiSQL_execstate * estate,
								PLiSQL_function * func,
								ReturnSetInfo *rsi,
								EState *simple_eval_estate,
								ResourceOwner simple_eval_resowner);
static void exec_eval_cleanup(PLiSQL_execstate * estate);

static void exec_prepare_plan(PLiSQL_execstate * estate,
							  PLiSQL_expr * expr, int cursorOptions);
static void exec_simple_check_plan(PLiSQL_execstate * estate, PLiSQL_expr * expr);
static void exec_save_simple_expr(PLiSQL_expr * expr, CachedPlan *cplan);
static void exec_check_rw_parameter(PLiSQL_expr * expr, int paramid);
static bool count_param_references(Node *node,
								   count_param_references_context *context);
static void exec_check_assignable(PLiSQL_execstate * estate, int dno);
static bool exec_eval_simple_expr(PLiSQL_execstate * estate,
								  PLiSQL_expr * expr,
								  Datum *result,
								  bool *isNull,
								  Oid *rettype,
								  int32 *rettypmod);

static void exec_assign_expr(PLiSQL_execstate * estate,
							 PLiSQL_datum * target,
							 PLiSQL_expr * expr);
static void exec_assign_c_string(PLiSQL_execstate * estate,
								 PLiSQL_datum * target,
								 const char *str);
static void exec_assign_value(PLiSQL_execstate * estate,
							  PLiSQL_datum * target,
							  Datum value, bool isNull,
							  Oid valtype, int32 valtypmod);
static void exec_eval_datum(PLiSQL_execstate * estate,
							PLiSQL_datum * datum,
							Oid *typeid,
							int32 *typetypmod,
							Datum *value,
							bool *isnull);
static int	exec_eval_integer(PLiSQL_execstate * estate,
							  PLiSQL_expr * expr,
							  bool *isNull);
static bool exec_eval_boolean(PLiSQL_execstate * estate,
							  PLiSQL_expr * expr,
							  bool *isNull);
static Datum exec_eval_expr(PLiSQL_execstate * estate,
							PLiSQL_expr * expr,
							bool *isNull,
							Oid *rettype,
							int32 *rettypmod);
static int	exec_run_select(PLiSQL_execstate * estate,
							PLiSQL_expr * expr, long maxtuples, Portal *portalP);
static int	exec_for_query(PLiSQL_execstate * estate, PLiSQL_stmt_forq * stmt,
						   Portal portal, bool prefetch_ok);
static ParamListInfo setup_param_list(PLiSQL_execstate * estate,
									  PLiSQL_expr * expr);
static Portal exec_open_cursor_query(PLiSQL_execstate *estate, PLiSQL_expr *query,
									 const char *name, int options);
static ParamExternData *plisql_param_fetch(ParamListInfo params,
										   int paramid, bool speculative,
										   ParamExternData *prm);
static void plisql_param_compile(ParamListInfo params, Param *param,
								 ExprState *state,
								 Datum *resv, bool *resnull);
static void plisql_param_eval_var_check(ExprState *state, ExprEvalStep *op,
										ExprContext *econtext);
static void plisql_param_eval_var_transfer(ExprState *state, ExprEvalStep *op,
										   ExprContext *econtext);
static void plisql_param_eval_var(ExprState *state, ExprEvalStep *op,
								  ExprContext *econtext);
static void plisql_param_eval_collection(ExprState *state, ExprEvalStep *op,
										 ExprContext *econtext);
static void plisql_param_eval_collection_flat_copy(ExprState *state, ExprEvalStep *op,
												   ExprContext *econtext);
static bool plisql_func_is_user_defined(Oid funcid, void *context);
static bool plisql_expr_may_run_user_code(Node *node, void *context);
static void plisql_param_eval_collection_flat(ExprState *state, ExprEvalStep *op,
											  ExprContext *econtext);
static void plisql_param_eval_var_ro(ExprState *state, ExprEvalStep *op,
									 ExprContext *econtext);
static void plisql_param_eval_recfield(ExprState *state, ExprEvalStep *op,
									   ExprContext *econtext);
static void plisql_param_eval_generic(ExprState *state, ExprEvalStep *op,
									  ExprContext *econtext);
static void plisql_param_eval_generic_ro(ExprState *state, ExprEvalStep *op,
										 ExprContext *econtext);
static void exec_move_row(PLiSQL_execstate * estate,
						  PLiSQL_variable * target,
						  HeapTuple tup, TupleDesc tupdesc);
static void revalidate_rectypeid(PLiSQL_rec * rec);
static ExpandedRecordHeader *make_expanded_record_for_rec(PLiSQL_execstate * estate,
														  PLiSQL_rec * rec,
														  TupleDesc srctupdesc,
														  ExpandedRecordHeader *srcerh);
static void exec_move_row_from_fields(PLiSQL_execstate * estate,
									  PLiSQL_variable * target,
									  ExpandedRecordHeader *newerh,
									  Datum *values, bool *nulls,
									  TupleDesc tupdesc);
static bool compatible_tupdescs(TupleDesc src_tupdesc, TupleDesc dst_tupdesc);
static HeapTuple make_tuple_from_row(PLiSQL_execstate * estate,
									 PLiSQL_row * row,
									 TupleDesc tupdesc);
static TupleDesc deconstruct_composite_datum(Datum value,
											 HeapTupleData *tmptup);
static void exec_move_row_from_datum(PLiSQL_execstate * estate,
									 PLiSQL_variable * target,
									 Datum value);
static void instantiate_empty_record_variable(PLiSQL_execstate * estate,
											  PLiSQL_rec * rec);
static char *convert_value_to_string(PLiSQL_execstate * estate,
									 Datum value, Oid valtype);
static inline Datum exec_cast_value(PLiSQL_execstate * estate,
									Datum value, bool *isnull,
									Oid valtype, int32 valtypmod,
									Oid reqtype, int32 reqtypmod);
static Datum do_cast_value(PLiSQL_execstate * estate,
						   Datum value, bool *isnull,
						   Oid valtype, int32 valtypmod,
						   Oid reqtype, int32 reqtypmod);
static plisql_CastHashEntry * get_cast_hashentry(PLiSQL_execstate * estate,
												 Oid srctype, int32 srctypmod,
												 Oid dsttype, int32 dsttypmod);
static void exec_init_tuple_store(PLiSQL_execstate * estate);
static void exec_set_found(PLiSQL_execstate * estate, bool state);
static void plisql_create_econtext(PLiSQL_execstate * estate);
static void plisql_destroy_econtext(PLiSQL_execstate * estate);
static void assign_simple_var(PLiSQL_execstate * estate, PLiSQL_var * var,
							  Datum newvalue, bool isnull, bool freeable);
static void plisql_var_collection_flatten_sql(PLiSQL_execstate * estate,
											  PLiSQL_var * var);
static void plisql_var_collection_assign(PLiSQL_execstate * estate,
										 PLiSQL_var * var,
										 PLiSQL_expanded_collection * coll);
static PLiSQL_expanded_collection *plisql_var_collection_import(PLiSQL_execstate * estate,
																PLiSQL_var * var,
																Datum value,
																bool isnull);
static void assign_text_var(PLiSQL_execstate * estate, PLiSQL_var * var,
							const char *str);
static void assign_record_var(PLiSQL_execstate * estate, PLiSQL_rec * rec,
							  ExpandedRecordHeader *erh);
static ParamListInfo exec_eval_using_params(PLiSQL_execstate * estate,
											List *params);
static Portal exec_dynquery_with_params(PLiSQL_execstate * estate,
										PLiSQL_expr * dynquery, List *params,
										const char *portalname, int cursorOptions);
static char *format_expr_params(PLiSQL_execstate * estate,
								const PLiSQL_expr * expr);
static char *format_preparedparamsdata(PLiSQL_execstate * estate,
									   ParamListInfo paramLI);
static PLiSQL_variable * make_callstmt_target(PLiSQL_execstate * estate,
											  PLiSQL_expr * expr);
static void plisql_out_param_setup(void *s);
static void plisql_out_param(ExprState *state, ExprEvalStep *op);

static void plisql_anonymous_return_out_parameter(PLiSQL_execstate * estate, PLiSQL_function * func);



/**
 * Execute a PL/iSQL function or anonymous DO block and produce its return Datum.
 *
 * Sets up execution state, initializes local datums from the function definition
 * and call arguments, executes the top-level PL/iSQL block (including support
 * for autonomous transactions and set-returning results), coerces the return
 * value to the declared result type as required, handles OUT/INOUT parameters
 * for anonymous blocks, and performs necessary cleanup of evaluation contexts
 * and temporary state.
 *
 * @param func The PLiSQL_function descriptor to execute.
 * @param fcinfo Call context and argument/return storage (FunctionCallInfo).
 *               Must be non-NULL for executable calls.
 * @param simple_eval_estate Optional EState to use for simple-expression
 *               evaluation; pass NULL to use the session-shared evaluator.
 * @param simple_eval_resowner Optional ResourceOwner associated with
 *               simple_eval_estate; pass NULL when using the shared evaluator.
 * @param procedure_resowner Optional ResourceOwner that will survive for the
 *               duration of non-atomic CALL/DO execution; may be NULL.
 * @param atomic True when execution should be treated as atomic (no persistent
 *               procedure-level resources are retained).
 *
 * @returns The Datum holding the function's return value. The nullness of the
 *          result is indicated by fcinfo->isnull.
 */
Datum
plisql_exec_function(PLiSQL_function * func, FunctionCallInfo fcinfo,
					 EState *simple_eval_estate,
					 ResourceOwner simple_eval_resowner,
					 ResourceOwner procedure_resowner,
					 bool atomic)
{
	PLiSQL_execstate estate;
	ErrorContextCallback plerrcontext;
	int			i;
	int			rc;

	char		function_from;
	bool		anonymous_have_outparam = false;

	/* fcinfo must be non-NULL for executable calls */
	Assert(fcinfo != NULL);

	function_from = plisql_function_from(fcinfo);

	/*
	 * Setup the execution state
	 */
	plisql_estate_setup(&estate, func, (ReturnSetInfo *) fcinfo->resultinfo,
						simple_eval_estate, simple_eval_resowner);
	estate.procedure_resowner = procedure_resowner;
	estate.atomic = atomic;

	/*
	 * Setup error traceback support for ereport()
	 */
	plerrcontext.callback = plisql_exec_error_callback;
	plerrcontext.arg = &estate;
	plerrcontext.previous = error_context_stack;
	error_context_stack = &plerrcontext;

	/*
	 * Make local execution copies of all the datums
	 */
	estate.err_text = gettext_noop("during initialization of execution state");
	copy_plisql_datums(&estate, func);

	/* The variables in the package are directly from func */
	if (func->item != NULL)
	{
		for (i = 0; i < estate.ndatums; i++)
			estate.datums[i] = func->datums[i];
	}

	if (function_from == FUNC_FROM_SUBPROCFUNC &&
		func->item == NULL)
		plisql_init_subprocfunc_globalvar(&estate, fcinfo);

	/*
	 * Store the actual call argument values into the appropriate variables
	 */
	estate.err_text = gettext_noop("while storing call arguments into local variables");
	for (i = 0; i < func->fn_nargs; i++)
	{
		int			n = func->fn_argvarnos[i];

		switch (estate.datums[n]->dtype)
		{
			case PLISQL_DTYPE_VAR:
				{
					PLiSQL_var *var = (PLiSQL_var *) estate.datums[n];

					if (var->info != PROARGMODE_OUT)
					{
						/*
						 * SITE 1 OF THE STORAGE MIGRATION.  A collection
						 * argument becomes this variable's own expanded
						 * collection immediately, rather than being left as
						 * a bare elem[] for some later read to import.  It
						 * has to happen before the expanded-object
						 * heuristics below, which would otherwise force the
						 * value into an expanded ARRAY -- a representation
						 * the collection path must never be handed.
						 *
						 * The value is copied rather than commandeered even
						 * when it arrives as a R/W expanded object: the
						 * argument may be the caller's own variable, and a
						 * collection argument is passed by value.
						 */
						if (var->datatype->tbltype != NULL)
						{
							PLiSQL_expanded_collection *coll;

							coll = plisql_var_collection_import(&estate, var,
																fcinfo->args[i].value,
																fcinfo->args[i].isnull);
							plisql_var_collection_assign(&estate, var, coll);
							break;	/* out of the switch: nothing below
									 * applies to a collection */
						}

						assign_simple_var(&estate, var,
										  fcinfo->args[i].value,
										  fcinfo->args[i].isnull,
										  false);

						/*
						 * If it's a varlena type, check to see if we received
						 * a R/W expanded-object pointer.  If so, we can
						 * commandeer the object rather than having to copy
						 * it.  If passed a R/O expanded pointer, just keep it
						 * as the value of the variable for the moment.  (We
						 * can change it to R/W if the variable gets modified,
						 * but that may very well never happen.)
						 *
						 * Also, force any flat array value to be stored in
						 * expanded form in our local variable, in hopes of
						 * improving efficiency of uses of the variable. (This
						 * is a hack, really: why only arrays? Need more
						 * thought about which cases are likely to win.  See
						 * also typisarray-specific heuristic in
						 * exec_assign_value.)
						 */
						if (!var->isnull && var->datatype->typlen == -1)
						{
							if (VARATT_IS_EXTERNAL_EXPANDED_RW(DatumGetPointer(var->value)))
							{
								/* take ownership of R/W object */
								assign_simple_var(&estate, var,
												  TransferExpandedObject(var->value,
																		 plisql_get_relevantContext(var->pkgoid,
																									estate.datum_context)),
												  false,
												  true);
							}
							else if (VARATT_IS_EXTERNAL_EXPANDED_RO(DatumGetPointer(var->value)))
							{
								/*
								 * R/O pointer, keep it as-is until assigned
								 * to
								 */
							}
							else if (var->datatype->typisarray)
							{
								/* flat array, so force to expanded form */
								assign_simple_var(&estate, var,
												  expand_array(var->value,
															   plisql_get_relevantContext(var->pkgoid,
																						  estate.datum_context),
															   NULL),
												  false,
												  true);
							}
						}
					}
				}
				break;

			case PLISQL_DTYPE_REC:
				{
					PLiSQL_rec *rec = (PLiSQL_rec *) estate.datums[n];

					if (rec->info != PROARGMODE_OUT)
					{
						if (!fcinfo->args[i].isnull)
						{
							/* Assign row value from composite datum */
							exec_move_row_from_datum(&estate,
													 (PLiSQL_variable *) rec,
													 fcinfo->args[i].value);
						}
						else
						{
							/* If arg is null, set variable to null */
							exec_move_row(&estate, (PLiSQL_variable *) rec,
										  NULL, NULL);
						}

						/* clean up after exec_move_row() */
						exec_eval_cleanup(&estate);
					}
				}
				break;

			default:
				/* Anything else should not be an argument variable */
				elog(ERROR, "unrecognized dtype: %d", func->datums[i]->dtype);
		}
	}

	estate.err_text = gettext_noop("during function entry");

	/*
	 * Initialize the magic variable FOUND to false. For subprocedures and
	 * package routines, FOUND is inherited from the caller.
	 */
	if (function_from != FUNC_FROM_SUBPROCFUNC &&
		function_from != FUNC_FROM_PACKAGE)
		exec_set_found(&estate, false);

	/*
	 * Let the instrumentation plugin peek at this function
	 */
	if (*plisql_plugin_ptr && (*plisql_plugin_ptr)->func_beg)
		((*plisql_plugin_ptr)->func_beg) (&estate, func);

	/*
	 * If this is an autonomous transaction function, delegate to dblink.
	 * Skip if we're already inside an autonomous transaction (prevents recursion).
	 * Also skip if we're being called during procedure compilation/validation.
	 */
	if (func->fn_is_autonomous &&
		!plisql_inside_autonomous_transaction &&
		fcinfo != NULL &&
		fcinfo->flinfo != NULL &&
		fcinfo->flinfo->fn_oid == func->fn_oid)  /* Real call, not validation */
	{
		Datum result;

		result = plisql_exec_autonomous_function(func, fcinfo,
												 simple_eval_estate,
												 simple_eval_resowner);

		/* Let the instrumentation plugin see function end */
		if (*plisql_plugin_ptr && (*plisql_plugin_ptr)->func_end)
			((*plisql_plugin_ptr)->func_end) (&estate, func);

		/* Clean up and return */
		plisql_destroy_econtext(&estate);
		exec_eval_cleanup(&estate);
		error_context_stack = plerrcontext.previous;
		return result;
	}

	/*
	 * Now call the toplevel block of statements
	 */
	estate.err_text = NULL;
	rc = exec_toplevel_block(&estate, func->action);
	if (rc != PLISQL_RC_RETURN)
	{
		estate.err_text = NULL;
		ereport(ERROR,
				(errcode(ERRCODE_S_R_E_FUNCTION_EXECUTED_NO_RETURN_STATEMENT),
				 errmsg("control reached end of function without RETURN")));
	}

	if (function_from == FUNC_FROM_SUBPROCFUNC)
		plisql_assign_out_subprocfunc_globalvar(&estate, fcinfo);

	/*
	 * Anonymous block has out parameters
	 */
	if (func->fn_prokind == PROKIND_ANONYMOUS_BLOCK &&
		func->fn_nargs > 0)
	{
		plisql_anonymous_return_out_parameter(&estate, func);
		anonymous_have_outparam = true;
	}

	/*
	 * We got a return value - process it
	 */
	estate.err_text = gettext_noop("while casting return value to function's return type");

	fcinfo->isnull = estate.retisnull;

	if (estate.retisset)
	{
		ReturnSetInfo *rsi = estate.rsi;

		/* Check caller can handle a set result */
		if (!rsi || !IsA(rsi, ReturnSetInfo))
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("set-valued function called in context that cannot accept a set")));

		if (!(rsi->allowedModes & SFRM_Materialize))
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("materialize mode required, but it is not allowed in this context")));

		rsi->returnMode = SFRM_Materialize;

		/* If we produced any tuples, send back the result */
		if (estate.tuple_store)
		{
			MemoryContext oldcxt;

			rsi->setResult = estate.tuple_store;
			oldcxt = MemoryContextSwitchTo(estate.tuple_store_cxt);
			rsi->setDesc = CreateTupleDescCopy(estate.tuple_store_desc);
			MemoryContextSwitchTo(oldcxt);
		}
		estate.retval = (Datum) 0;
		fcinfo->isnull = true;
	}
	else if (!estate.retisnull)
	{
		/*
		 * Cast result value to function's declared result type, and copy it
		 * out to the upper executor memory context.  We must treat tuple
		 * results specially in order to deal with cases like rowtypes
		 * involving dropped columns.
		 */
		if (estate.retistuple)
		{
			if (!anonymous_have_outparam)
			{
				/* Don't need coercion if rowtype is known to match */
				if (func->fn_rettype == estate.rettype &&
					func->fn_rettype != RECORDOID)
				{
					/*
					 * Copy the tuple result into upper executor memory
					 * context. However, if we have a R/W expanded datum, we
					 * can just transfer its ownership out to the upper
					 * context.
					 */
					if (estate.retpkgvar)
						estate.retval = package_datumTransfer(estate.retval,
															  false,
															  -1,
															  estate.retisnull);
					else
						estate.retval = SPI_datumTransfer(estate.retval,
														  false,
														  -1);
				}
				else
				{
					/*
					 * Need to look up the expected result type.  XXX would be
					 * better to cache the tupdesc instead of repeating
					 * get_call_result_type(), but the only easy place to save
					 * it is in the PLiSQL_function struct, and that's too
					 * long-lived: composite types could change during the
					 * existence of a PLiSQL_function.
					 */
					Oid			resultTypeId;
					TupleDesc	tupdesc;

					switch (get_call_result_type(fcinfo, &resultTypeId, &tupdesc))
					{
						case TYPEFUNC_COMPOSITE:
							/* got the expected result rowtype, now coerce it */
							coerce_function_result_tuple(&estate, tupdesc);
							break;
						case TYPEFUNC_COMPOSITE_DOMAIN:
							/* got the expected result rowtype, now coerce it */
							coerce_function_result_tuple(&estate, tupdesc);
							/* and check domain constraints */
							/* XXX allowing caching here would be good, too */
							domain_check(estate.retval, false, resultTypeId,
										 NULL, NULL);
							break;
						case TYPEFUNC_RECORD:

							/*
							 * Failed to determine actual type of RECORD.  We
							 * could raise an error here, but what this means
							 * in practice is that the caller is expecting any
							 * old generic rowtype, so we don't really need to
							 * be restrictive.  Pass back the generated result
							 * as-is.
							 */
							if (estate.retpkgvar)
								estate.retval = package_datumTransfer(estate.retval,
																	  false,
																	  -1,
																	  estate.retisnull);
							else
								estate.retval = SPI_datumTransfer(estate.retval,
																  false,
																  -1);
							break;
						default:
							/* shouldn't get here if retistuple is true ... */
							elog(ERROR, "return type must be a row type");
							break;
					}
				}
			}
			else
			{
				estate.rettype = RECORDOID;
				coerce_function_result_tuple(&estate, estate.tuple_store_desc);
			}
		}
		else
		{
			/* Scalar case: use exec_cast_value */
			estate.retval = exec_cast_value(&estate,
											estate.retval,
											&fcinfo->isnull,
											estate.rettype,
											-1,
											func->fn_rettype,
											-1);

			/*
			 * If the function's return type isn't by value, copy the value
			 * into upper executor memory context.  However, if we have a R/W
			 * expanded datum, we can just transfer its ownership out to the
			 * upper executor context.
			 */
			if (!fcinfo->isnull && !func->fn_retbyval)
			{
				if (estate.retpkgvar)
					estate.retval = package_datumTransfer(estate.retval,
														  false,
														  func->fn_rettyplen,
														  estate.retisnull);
				else
					estate.retval = SPI_datumTransfer(estate.retval,
													  false,
													  func->fn_rettyplen);
			}

		}
	}
	else
	{
		/*
		 * We're returning a NULL, which normally requires no conversion work
		 * regardless of datatypes.  But, if we are casting it to a domain
		 * return type, we'd better check that the domain's constraints pass.
		 */
		if (func->fn_retisdomain)
			estate.retval = exec_cast_value(&estate,
											estate.retval,
											&fcinfo->isnull,
											estate.rettype,
											-1,
											func->fn_rettype,
											-1);
	}

	estate.err_text = gettext_noop("during function exit");

	/*
	 * Let the instrumentation plugin peek at this function
	 */
	if (*plisql_plugin_ptr && (*plisql_plugin_ptr)->func_end)
		((*plisql_plugin_ptr)->func_end) (&estate, func);

	/* Clean up any leftover temporary memory */
	plisql_destroy_econtext(&estate);
	exec_eval_cleanup(&estate);
	/* stmt_mcontext will be destroyed when function's main context is */

	/*
	 * Pop the error context stack
	 */
	error_context_stack = plerrcontext.previous;

	if (anonymous_have_outparam)
	{
		for (i = 0; i < func->fn_nargs; i++)
		{
			int			n = func->fn_argvarnos[i];

			switch (estate.datums[n]->dtype)
			{
				case PLISQL_DTYPE_VAR:
					{
						PLiSQL_var *var = (PLiSQL_var *) estate.datums[n];

						fcinfo->args[i].value = var->value;
						fcinfo->args[i].isnull = var->isnull;
					}
					break;
				case PLISQL_DTYPE_ROW:
					fcinfo->args[i].isnull = false;
					break;
				case PLISQL_DTYPE_EXCEPTION:

					/* Exception variables cannot be used here */

					elog(ERROR, "exception variables cannot be used in this context");

					break;


				default:
					elog(ERROR, "unrecognized dtype: %d", func->datums[i]->dtype);
			}
		}
	}

	/*
	 * Return the function's result
	 */
	return estate.retval;
}

/*
 * Helper for plisql_exec_function: coerce composite result to the specified
 * tuple descriptor, and copy it out to upper executor memory.  This is split
 * out mostly for cosmetic reasons --- the logic would be very deeply nested
 * otherwise.
 *
 * estate->retval is updated in-place.
 */
static void
coerce_function_result_tuple(PLiSQL_execstate * estate, TupleDesc tupdesc)
{
	HeapTuple	rettup;
	TupleDesc	retdesc;
	TupleConversionMap *tupmap;

	/* We assume exec_stmt_return verified that result is composite */
	Assert(type_is_rowtype(estate->rettype));

	/* We can special-case expanded records for speed */
	if (VARATT_IS_EXTERNAL_EXPANDED(DatumGetPointer(estate->retval)))
	{
		ExpandedRecordHeader *erh = (ExpandedRecordHeader *) DatumGetEOHP(estate->retval);

		Assert(erh->er_magic == ER_MAGIC);

		/* Extract record's TupleDesc */
		retdesc = expanded_record_get_tupdesc(erh);

		/* check rowtype compatibility */
		tupmap = convert_tuples_by_position(retdesc,
											tupdesc,
											gettext_noop("returned record type does not match expected record type"));

		/* it might need conversion */
		if (tupmap)
		{
			rettup = expanded_record_get_tuple(erh);
			Assert(rettup);
			rettup = execute_attr_map_tuple(rettup, tupmap);

			/*
			 * Copy tuple to upper executor memory, as a tuple Datum.  Make
			 * sure it is labeled with the caller-supplied tuple type.
			 */
			estate->retval = PointerGetDatum(SPI_returntuple(rettup, tupdesc));
			/* no need to free map, we're about to return anyway */
		}
		else if (!(tupdesc->tdtypeid == erh->er_decltypeid ||
				   (tupdesc->tdtypeid == RECORDOID &&
					!ExpandedRecordIsDomain(erh))))
		{
			/*
			 * The expanded record has the right physical tupdesc, but the
			 * wrong type ID.  (Typically, the expanded record is RECORDOID
			 * but the function is declared to return a named composite type.
			 * As in exec_move_row_from_datum, we don't allow returning a
			 * composite-domain record from a function declared to return
			 * RECORD.)  So we must flatten the record to a tuple datum and
			 * overwrite its type fields with the right thing.  spi.c doesn't
			 * provide any easy way to deal with this case, so we end up
			 * duplicating the guts of datumCopy() :-(
			 */
			Size		resultsize;
			HeapTupleHeader tuphdr;

			resultsize = EOH_get_flat_size(&erh->hdr);
			tuphdr = (HeapTupleHeader) SPI_palloc(resultsize);
			EOH_flatten_into(&erh->hdr, tuphdr, resultsize);
			HeapTupleHeaderSetTypeId(tuphdr, tupdesc->tdtypeid);
			HeapTupleHeaderSetTypMod(tuphdr, tupdesc->tdtypmod);
			estate->retval = PointerGetDatum(tuphdr);
		}
		else
		{
			/*
			 * We need only copy result into upper executor memory context.
			 * However, if we have a R/W expanded datum, we can just transfer
			 * its ownership out to the upper executor context.
			 */
			if (estate->retpkgvar)
				estate->retval = package_datumTransfer(estate->retval,
													   false,
													   -1,
													   estate->retisnull);
			else
				estate->retval = SPI_datumTransfer(estate->retval,
												   false,
												   -1);
		}
	}
	else
	{
		/* Convert composite datum to a HeapTuple and TupleDesc */
		HeapTupleData tmptup;

		retdesc = deconstruct_composite_datum(estate->retval, &tmptup);
		rettup = &tmptup;

		/* check rowtype compatibility */
		tupmap = convert_tuples_by_position(retdesc,
											tupdesc,
											gettext_noop("returned record type does not match expected record type"));

		/* it might need conversion */
		if (tupmap)
			rettup = execute_attr_map_tuple(rettup, tupmap);

		/*
		 * Copy tuple to upper executor memory, as a tuple Datum.  Make sure
		 * it is labeled with the caller-supplied tuple type.
		 */
		estate->retval = PointerGetDatum(SPI_returntuple(rettup, tupdesc));

		/* no need to free map, we're about to return anyway */

		ReleaseTupleDesc(retdesc);
	}
}


/* ----------
 * plisql_exec_trigger		Called by the call handler for
 *				trigger execution.
 * ----------
 */
HeapTuple
plisql_exec_trigger(PLiSQL_function * func,
					TriggerData *trigdata)
{
	PLiSQL_execstate estate;
	ErrorContextCallback plerrcontext;
	int			rc;
	TupleDesc	tupdesc;
	PLiSQL_rec *rec_new,
			   *rec_old;
	HeapTuple	rettup;

	/*
	 * Setup the execution state
	 */
	plisql_estate_setup(&estate, func, NULL, NULL, NULL);
	estate.trigdata = trigdata;

	/*
	 * Setup error traceback support for ereport()
	 */
	plerrcontext.callback = plisql_exec_error_callback;
	plerrcontext.arg = &estate;
	plerrcontext.previous = error_context_stack;
	error_context_stack = &plerrcontext;

	/*
	 * Make local execution copies of all the datums
	 */
	estate.err_text = gettext_noop("during initialization of execution state");
	copy_plisql_datums(&estate, func);

	/*
	 * Put the OLD and NEW tuples into record variables
	 *
	 * We set up expanded records for both variables even though only one may
	 * have a value.  This allows record references to succeed in functions
	 * that are used for multiple trigger types.  For example, we might have a
	 * test like "if (TG_OP = 'INSERT' and NEW.foo = 'xyz')", which should
	 * work regardless of the current trigger type.  If a value is actually
	 * fetched from an unsupplied tuple, it will read as NULL.
	 */
	tupdesc = RelationGetDescr(trigdata->tg_relation);

	rec_new = (PLiSQL_rec *) (estate.datums[func->new_varno]);
	rec_old = (PLiSQL_rec *) (estate.datums[func->old_varno]);

	rec_new->erh = make_expanded_record_from_tupdesc(tupdesc,
													 estate.datum_context);
	rec_old->erh = make_expanded_record_from_exprecord(rec_new->erh,
													   estate.datum_context);

	if (!TRIGGER_FIRED_FOR_ROW(trigdata->tg_event))
	{
		/*
		 * Per-statement triggers don't use OLD/NEW variables
		 */
	}
	else if (TRIGGER_FIRED_BY_INSERT(trigdata->tg_event))
	{
		expanded_record_set_tuple(rec_new->erh, trigdata->tg_trigtuple,
								  false, false);
	}
	else if (TRIGGER_FIRED_BY_UPDATE(trigdata->tg_event))
	{
		expanded_record_set_tuple(rec_new->erh, trigdata->tg_newtuple,
								  false, false);
		expanded_record_set_tuple(rec_old->erh, trigdata->tg_trigtuple,
								  false, false);

		/*
		 * In BEFORE trigger, stored generated columns are not computed yet,
		 * so make them null in the NEW row.  (Only needed in UPDATE branch;
		 * in the INSERT case, they are already null, but in UPDATE, the field
		 * still contains the old value.)  Alternatively, we could construct a
		 * whole new row structure without the generated columns, but this way
		 * seems more efficient and potentially less confusing.
		 */
		if (tupdesc->constr && tupdesc->constr->has_generated_stored &&
			TRIGGER_FIRED_BEFORE(trigdata->tg_event))
		{
			for (int i = 0; i < tupdesc->natts; i++)
				if (TupleDescAttr(tupdesc, i)->attgenerated == ATTRIBUTE_GENERATED_STORED)
					expanded_record_set_field_internal(rec_new->erh,
													   i + 1,
													   (Datum) 0,
													   true,	/* isnull */
													   false, false);
		}
	}
	else if (TRIGGER_FIRED_BY_DELETE(trigdata->tg_event))
	{
		expanded_record_set_tuple(rec_old->erh, trigdata->tg_trigtuple,
								  false, false);
	}
	else
		elog(ERROR, "unrecognized trigger action: not INSERT, DELETE, or UPDATE");

	/* Make transition tables visible to this SPI connection */
	rc = SPI_register_trigger_data(trigdata);
	Assert(rc >= 0);

	estate.err_text = gettext_noop("during function entry");

	/*
	 * Set the magic variable FOUND to false
	 */
	exec_set_found(&estate, false);

	/*
	 * Let the instrumentation plugin peek at this function
	 */
	if (*plisql_plugin_ptr && (*plisql_plugin_ptr)->func_beg)
		((*plisql_plugin_ptr)->func_beg) (&estate, func);

	/*
	 * Now call the toplevel block of statements
	 */
	estate.err_text = NULL;
	rc = exec_toplevel_block(&estate, func->action);
	if (rc != PLISQL_RC_RETURN)
	{
		estate.err_text = NULL;
		ereport(ERROR,
				(errcode(ERRCODE_S_R_E_FUNCTION_EXECUTED_NO_RETURN_STATEMENT),
				 errmsg("control reached end of trigger procedure without RETURN")));
	}

	estate.err_text = gettext_noop("during function exit");

	if (estate.retisset)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("trigger procedure cannot return a set")));

	/*
	 * Check that the returned tuple structure has the same attributes, the
	 * relation that fired the trigger has. A per-statement trigger always
	 * needs to return NULL, so we ignore any return value the function itself
	 * produces (XXX: is this a good idea?)
	 *
	 * XXX This way it is possible, that the trigger returns a tuple where
	 * attributes don't have the correct atttypmod's length. It's up to the
	 * trigger's programmer to ensure that this doesn't happen. Jan
	 */
	if (estate.retisnull || !TRIGGER_FIRED_FOR_ROW(trigdata->tg_event))
		rettup = NULL;
	else
	{
		TupleDesc	retdesc;
		TupleConversionMap *tupmap;

		/* We assume exec_stmt_return verified that result is composite */
		Assert(type_is_rowtype(estate.rettype));

		/* We can special-case expanded records for speed */
		if (VARATT_IS_EXTERNAL_EXPANDED(DatumGetPointer(estate.retval)))
		{
			ExpandedRecordHeader *erh = (ExpandedRecordHeader *) DatumGetEOHP(estate.retval);

			Assert(erh->er_magic == ER_MAGIC);

			/* Extract HeapTuple and TupleDesc */
			rettup = expanded_record_get_tuple(erh);
			Assert(rettup);
			retdesc = expanded_record_get_tupdesc(erh);

			if (retdesc != RelationGetDescr(trigdata->tg_relation))
			{
				/* check rowtype compatibility */
				tupmap = convert_tuples_by_position(retdesc,
													RelationGetDescr(trigdata->tg_relation),
													gettext_noop("returned row structure does not match the structure of the triggering table"));
				/* it might need conversion */
				if (tupmap)
					rettup = execute_attr_map_tuple(rettup, tupmap);
				/* no need to free map, we're about to return anyway */
			}

			/*
			 * Copy tuple to upper executor memory.  But if user just did
			 * "return new" or "return old" without changing anything, there's
			 * no need to copy; we can return the original tuple (which will
			 * save a few cycles in trigger.c as well as here).
			 */
			if (rettup != trigdata->tg_newtuple &&
				rettup != trigdata->tg_trigtuple)
				rettup = SPI_copytuple(rettup);
		}
		else
		{
			/* Convert composite datum to a HeapTuple and TupleDesc */
			HeapTupleData tmptup;

			retdesc = deconstruct_composite_datum(estate.retval, &tmptup);
			rettup = &tmptup;

			/* check rowtype compatibility */
			tupmap = convert_tuples_by_position(retdesc,
												RelationGetDescr(trigdata->tg_relation),
												gettext_noop("returned row structure does not match the structure of the triggering table"));
			/* it might need conversion */
			if (tupmap)
				rettup = execute_attr_map_tuple(rettup, tupmap);

			ReleaseTupleDesc(retdesc);
			/* no need to free map, we're about to return anyway */

			/* Copy tuple to upper executor memory */
			rettup = SPI_copytuple(rettup);
		}
	}

	/*
	 * Let the instrumentation plugin peek at this function
	 */
	if (*plisql_plugin_ptr && (*plisql_plugin_ptr)->func_end)
		((*plisql_plugin_ptr)->func_end) (&estate, func);

	/* Clean up any leftover temporary memory */
	plisql_destroy_econtext(&estate);
	exec_eval_cleanup(&estate);
	/* stmt_mcontext will be destroyed when function's main context is */

	/*
	 * Pop the error context stack
	 */
	error_context_stack = plerrcontext.previous;

	/*
	 * Return the trigger's result
	 */
	return rettup;
}

/* ----------
 * plisql_exec_event_trigger		Called by the call handler for
 *				event trigger execution.
 * ----------
 */
void
plisql_exec_event_trigger(PLiSQL_function * func, EventTriggerData *trigdata)
{
	PLiSQL_execstate estate;
	ErrorContextCallback plerrcontext;
	int			rc;

	/*
	 * Setup the execution state
	 */
	plisql_estate_setup(&estate, func, NULL, NULL, NULL);
	estate.evtrigdata = trigdata;

	/*
	 * Setup error traceback support for ereport()
	 */
	plerrcontext.callback = plisql_exec_error_callback;
	plerrcontext.arg = &estate;
	plerrcontext.previous = error_context_stack;
	error_context_stack = &plerrcontext;

	/*
	 * Make local execution copies of all the datums
	 */
	estate.err_text = gettext_noop("during initialization of execution state");
	copy_plisql_datums(&estate, func);

	/*
	 * Let the instrumentation plugin peek at this function
	 */
	if (*plisql_plugin_ptr && (*plisql_plugin_ptr)->func_beg)
		((*plisql_plugin_ptr)->func_beg) (&estate, func);

	/*
	 * Now call the toplevel block of statements
	 */
	estate.err_text = NULL;
	rc = exec_toplevel_block(&estate, func->action);
	if (rc != PLISQL_RC_RETURN)
	{
		estate.err_text = NULL;
		ereport(ERROR,
				(errcode(ERRCODE_S_R_E_FUNCTION_EXECUTED_NO_RETURN_STATEMENT),
				 errmsg("control reached end of trigger procedure without RETURN")));
	}

	estate.err_text = gettext_noop("during function exit");

	/*
	 * Let the instrumentation plugin peek at this function
	 */
	if (*plisql_plugin_ptr && (*plisql_plugin_ptr)->func_end)
		((*plisql_plugin_ptr)->func_end) (&estate, func);

	/* Clean up any leftover temporary memory */
	plisql_destroy_econtext(&estate);
	exec_eval_cleanup(&estate);
	/* stmt_mcontext will be destroyed when function's main context is */

	/*
	 * Pop the error context stack
	 */
	error_context_stack = plerrcontext.previous;
}

/*
 * If func belongs to a package, return its package-qualified name for use in
 * error context messages.  Package members are rendered as
 * "schema"."package".funcname, while the package initialization block is
 * rendered as just "schema"."package".  Otherwise return NULL.
 *
 * A package member's fn_signature is only ever the bare routine name (see
 * quote_qualified_identifier(NULL, funcname) in
 * plisql_build_subproc_function_internal()), because nothing else about the
 * package is known at parse time of that string. But the compiler already
 * resolved and attached the owning package's PackageCacheItem to the
 * function (func->item, set in pl_subproc_function.c), so we can look the
 * package up by oid here instead of ever needing to search package body
 * source text for a matching declaration. Callers that walk
 * PG_EXCEPTION_CONTEXT (e.g. contrib/pg_owa_util's who_called_me) benefit
 * directly: the package identity is now in the text they already parse.
 */
static char *
plisql_package_qualified_signature(PLiSQL_function *func)
{
	HeapTuple	pkgTup;
	Form_pg_package pkgStruct;
	char	   *nspname;
	char	   *pkgqual;
	char	   *result;

	if (func->item == NULL)
		return NULL;

	pkgTup = SearchSysCache1(PKGOID, ObjectIdGetDatum(func->item->pkey));
	if (!HeapTupleIsValid(pkgTup))
		return NULL;			/* package concurrently dropped; fall back */

	pkgStruct = (Form_pg_package) GETSTRUCT(pkgTup);
	nspname = get_namespace_name(pkgStruct->pkgnamespace);
	if (nspname == NULL)
	{
		ReleaseSysCache(pkgTup);
		return NULL;			/* namespace concurrently dropped */
	}

	pkgqual = quote_qualified_identifier(nspname, NameStr(pkgStruct->pkgname));
	ReleaseSysCache(pkgTup);
	pfree(nspname);

	/* The package initialization block is represented by package->source. */
	if (func == &((PLiSQL_package *) func->item->source)->source)
		result = pstrdup(pkgqual);
	else
		result = psprintf("%s.%s", pkgqual, func->fn_signature);
	pfree(pkgqual);

	return result;
}

/*
 * error context callback to let us supply a call-stack traceback
 */
static void
plisql_exec_error_callback(void *arg)
{
	PLiSQL_execstate *estate = (PLiSQL_execstate *) arg;
	int			err_lineno;
	char	   *funcname;
	char	   *qualified_funcname;

	/*
	 * If err_var is set, report the variable's declaration line number.
	 * Otherwise, if err_stmt is set, report the err_stmt's line number.  When
	 * err_stmt is not set, we're in function entry/exit, or some such place
	 * not attached to a specific line number.
	 */
	if (estate->err_var != NULL)
		err_lineno = estate->err_var->lineno;
	else if (estate->err_stmt != NULL)
		err_lineno = estate->err_stmt->lineno;
	else
		err_lineno = 0;

	/*
	 * qualified_funcname, when non-NULL, is a fresh palloc'd string we own
	 * and must free below; the fn_signature fallback is borrowed from the
	 * long-lived function cache and must never be freed.
	 */
	qualified_funcname = plisql_package_qualified_signature(estate->func);
	funcname = qualified_funcname != NULL ? qualified_funcname : estate->func->fn_signature;

	if (estate->err_text != NULL)
	{
		/*
		 * We don't expend the cycles to run gettext() on err_text unless we
		 * actually need it.  Therefore, places that set up err_text should
		 * use gettext_noop() to ensure the strings get recorded in the
		 * message dictionary.
		 *
		 * If both err_text and err_stmt are set, use the err_text as
		 * description, but report the err_stmt's line number.  When err_stmt
		 * is not set, we're in function entry/exit, or some such place not
		 * attached to a specific line number.
		 */
		if (err_lineno > 0)
		{
			/*
			 * translator: last %s is a phrase such as "during statement block
			 * local variable initialization"
			 */
			errcontext("PL/iSQL function %s line %d %s",
					   funcname,
					   err_lineno,
					   _(estate->err_text));
		}
		else
		{
			/*
			 * translator: last %s is a phrase such as "while storing call
			 * arguments into local variables"
			 */
			errcontext("PL/iSQL function %s %s",
					   funcname,
					   _(estate->err_text));
		}
	}
	else if (estate->err_stmt != NULL)
	{
		/* translator: last %s is a plisql statement type name */
		errcontext("PL/iSQL function %s line %d at %s",
				   funcname,
				   err_lineno,
				   plisql_stmt_typename(estate->err_stmt));
	}
	else
		errcontext("PL/iSQL function %s",
				   funcname);

	if (qualified_funcname != NULL)
		pfree(qualified_funcname);
}

/*
 * error context callback used for "SELECT simple-expr INTO var"
 *
 * This should match the behavior of spi.c's _SPI_error_callback(),
 * so that the construct still reports errors the same as it did
 * before we optimized it with the simple-expression code path.
 */
static void
plisql_execsql_error_callback(void *arg)
{
	PLiSQL_expr *expr = (PLiSQL_expr *) arg;
	const char *query = expr->query;
	int			syntaxerrposition;

	/*
	 * If there is a syntax error position, convert to internal syntax error;
	 * otherwise treat the query as an item of context stack
	 */
	syntaxerrposition = geterrposition();
	if (syntaxerrposition > 0)
	{
		errposition(0);
		internalerrposition(syntaxerrposition);
		internalerrquery(query);
	}
	else
	{
		errcontext("SQL statement \"%s\"", query);
	}
}


/* ----------
 * Support function for initializing local execution variables
 * ----------
 */
static void
copy_plisql_datums(PLiSQL_execstate * estate,
				   PLiSQL_function * func)
{
	int			ndatums = estate->ndatums;
	PLiSQL_datum **indatums;
	PLiSQL_datum **outdatums;
	char	   *workspace;
	char	   *ws_next;
	int			i;

	/* Allocate local datum-pointer array */
	estate->datums = palloc_array(PLiSQL_datum *, ndatums);

	/*
	 * To reduce palloc overhead, we make a single palloc request for all the
	 * space needed for locally-instantiated datums.
	 */
	workspace = palloc(func->copiable_size);
	ws_next = workspace;

	/* Fill datum-pointer array, copying datums into workspace as needed */
	indatums = func->datums;
	outdatums = estate->datums;
	for (i = 0; i < ndatums; i++)
	{
		PLiSQL_datum *indatum = indatums[i];
		PLiSQL_datum *outdatum;

		/* This must agree with plisql_finish_datums on what is copiable */
		switch (indatum->dtype)
		{
			case PLISQL_DTYPE_VAR:
			case PLISQL_DTYPE_PROMISE:
				outdatum = (PLiSQL_datum *) ws_next;
				memcpy(outdatum, indatum, sizeof(PLiSQL_var));

				/*
				 * The copy must not inherit a collection pointer: memcpy
				 * would leave two PLiSQL_var structs pointing at one
				 * expanded collection, and whichever was assigned to first
				 * would free an object the other still holds.  A local
				 * collection variable starts each execution with no
				 * representation and builds one on first assignment.
				 * Package variables are shared by reference rather than
				 * copied (see the func->item path in plisql_exec_function),
				 * so their objects stay owned by the package context and do
				 * not come through here.
				 */
				((PLiSQL_var *) outdatum)->collection = NULL;
				((PLiSQL_var *) outdatum)->collection_flat_valid = false;
				ws_next += MAXALIGN(sizeof(PLiSQL_var));
				break;

			case PLISQL_DTYPE_REC:
				outdatum = (PLiSQL_datum *) ws_next;
				memcpy(outdatum, indatum, sizeof(PLiSQL_rec));
				ws_next += MAXALIGN(sizeof(PLiSQL_rec));
				break;

			case PLISQL_DTYPE_ROW:
			case PLISQL_DTYPE_RECFIELD:

				/*
				 * These datum records are read-only at runtime, so no need to
				 * copy them (well, RECFIELD contains cached data, but we'd
				 * just as soon centralize the caching anyway).
				 */
				outdatum = indatum;
				break;

			case PLISQL_DTYPE_PACKAGE_DATUM:

				/*
				 * package is a reference, so we don't copy it
				 */
				outdatum = indatum;
				break;

			case PLISQL_DTYPE_EXCEPTION:
				/*
				 * Exception variables - nothing to do
				 */
				outdatum = indatum;
				break;



			default:
				elog(ERROR, "unrecognized dtype: %d", indatum->dtype);
				outdatum = NULL;	/* keep compiler quiet */
				break;
		}

		outdatums[i] = outdatum;
	}

	Assert(ws_next == workspace + func->copiable_size);
}

/*
 * If the variable has an armed "promise", compute the promised value
 * and assign it to the variable.
 * The assignment automatically disarms the promise.
 */
static void
plisql_fulfill_promise(PLiSQL_execstate * estate,
					   PLiSQL_var * var)
{
	MemoryContext oldcontext;

	if (var->promise == PLISQL_PROMISE_NONE)
		return;					/* nothing to do */

	/*
	 * This will typically be invoked in a short-lived context such as the
	 * mcontext.  We must create variable values in the estate's datum
	 * context.  This quick-and-dirty solution risks leaking some additional
	 * cruft there, but since any one promise is honored at most once per
	 * function call, it's probably not worth being more careful.
	 */
	oldcontext = MemoryContextSwitchTo(estate->datum_context);

	switch (var->promise)
	{
		case PLISQL_PROMISE_TG_NAME:
			if (estate->trigdata == NULL)
				elog(ERROR, "trigger promise is not in a trigger function");
			assign_simple_var(estate, var,
							  DirectFunctionCall1(namein,
												  CStringGetDatum(estate->trigdata->tg_trigger->tgname)),
							  false, true);
			break;

		case PLISQL_PROMISE_TG_WHEN:
			if (estate->trigdata == NULL)
				elog(ERROR, "trigger promise is not in a trigger function");
			if (TRIGGER_FIRED_BEFORE(estate->trigdata->tg_event))
				assign_text_var(estate, var, "BEFORE");
			else if (TRIGGER_FIRED_AFTER(estate->trigdata->tg_event))
				assign_text_var(estate, var, "AFTER");
			else if (TRIGGER_FIRED_INSTEAD(estate->trigdata->tg_event))
				assign_text_var(estate, var, "INSTEAD OF");
			else
				elog(ERROR, "unrecognized trigger execution time: not BEFORE, AFTER, or INSTEAD OF");
			break;

		case PLISQL_PROMISE_TG_LEVEL:
			if (estate->trigdata == NULL)
				elog(ERROR, "trigger promise is not in a trigger function");
			if (TRIGGER_FIRED_FOR_ROW(estate->trigdata->tg_event))
				assign_text_var(estate, var, "ROW");
			else if (TRIGGER_FIRED_FOR_STATEMENT(estate->trigdata->tg_event))
				assign_text_var(estate, var, "STATEMENT");
			else
				elog(ERROR, "unrecognized trigger event type: not ROW or STATEMENT");
			break;

		case PLISQL_PROMISE_TG_OP:
			if (estate->trigdata == NULL)
				elog(ERROR, "trigger promise is not in a trigger function");
			if (TRIGGER_FIRED_BY_INSERT(estate->trigdata->tg_event))
				assign_text_var(estate, var, "INSERT");
			else if (TRIGGER_FIRED_BY_UPDATE(estate->trigdata->tg_event))
				assign_text_var(estate, var, "UPDATE");
			else if (TRIGGER_FIRED_BY_DELETE(estate->trigdata->tg_event))
				assign_text_var(estate, var, "DELETE");
			else if (TRIGGER_FIRED_BY_TRUNCATE(estate->trigdata->tg_event))
				assign_text_var(estate, var, "TRUNCATE");
			else
				elog(ERROR, "unrecognized trigger action: not INSERT, DELETE, UPDATE, or TRUNCATE");
			break;

		case PLISQL_PROMISE_TG_RELID:
			if (estate->trigdata == NULL)
				elog(ERROR, "trigger promise is not in a trigger function");
			assign_simple_var(estate, var,
							  ObjectIdGetDatum(estate->trigdata->tg_relation->rd_id),
							  false, false);
			break;

		case PLISQL_PROMISE_TG_TABLE_NAME:
			if (estate->trigdata == NULL)
				elog(ERROR, "trigger promise is not in a trigger function");
			assign_simple_var(estate, var,
							  DirectFunctionCall1(namein,
												  CStringGetDatum(RelationGetRelationName(estate->trigdata->tg_relation))),
							  false, true);
			break;

		case PLISQL_PROMISE_TG_TABLE_SCHEMA:
			if (estate->trigdata == NULL)
				elog(ERROR, "trigger promise is not in a trigger function");
			assign_simple_var(estate, var,
							  DirectFunctionCall1(namein,
												  CStringGetDatum(get_namespace_name(RelationGetNamespace(estate->trigdata->tg_relation)))),
							  false, true);
			break;

		case PLISQL_PROMISE_TG_NARGS:
			if (estate->trigdata == NULL)
				elog(ERROR, "trigger promise is not in a trigger function");
			assign_simple_var(estate, var,
							  Int16GetDatum(estate->trigdata->tg_trigger->tgnargs),
							  false, false);
			break;

		case PLISQL_PROMISE_TG_ARGV:
			if (estate->trigdata == NULL)
				elog(ERROR, "trigger promise is not in a trigger function");
			if (estate->trigdata->tg_trigger->tgnargs > 0)
			{
				/*
				 * For historical reasons, tg_argv[] subscripts start at zero
				 * not one.  So we can't use construct_array().
				 */
				int			nelems = estate->trigdata->tg_trigger->tgnargs;
				Datum	   *elems;
				int			dims[1];
				int			lbs[1];
				int			i;

				elems = palloc_array(Datum, nelems);
				for (i = 0; i < nelems; i++)
					elems[i] = CStringGetTextDatum(estate->trigdata->tg_trigger->tgargs[i]);
				dims[0] = nelems;
				lbs[0] = 0;

				assign_simple_var(estate, var,
								  PointerGetDatum(construct_md_array(elems, NULL,
																	 1, dims, lbs,
																	 TEXTOID,
																	 -1, false, TYPALIGN_INT)),
								  false, true);
			}
			else
			{
				assign_simple_var(estate, var, (Datum) 0, true, false);
			}
			break;

		case PLISQL_PROMISE_TG_EVENT:
			if (estate->evtrigdata == NULL)
				elog(ERROR, "event trigger promise is not in an event trigger function");
			assign_text_var(estate, var, estate->evtrigdata->event);
			break;

		case PLISQL_PROMISE_TG_TAG:
			if (estate->evtrigdata == NULL)
				elog(ERROR, "event trigger promise is not in an event trigger function");
			assign_text_var(estate, var, GetCommandTagName(estate->evtrigdata->tag));
			break;

		default:
			elog(ERROR, "unrecognized promise type: %d", var->promise);
	}

	MemoryContextSwitchTo(oldcontext);
}

/*
 * Create a memory context for statement-lifespan variables, if we don't
 * have one already.  It will be a child of stmt_mcontext_parent, which is
 * either the function's main context or a pushed-down outer stmt_mcontext.
 */
static MemoryContext
get_stmt_mcontext(PLiSQL_execstate * estate)
{
	if (estate->stmt_mcontext == NULL)
	{
		estate->stmt_mcontext =
			AllocSetContextCreate(estate->stmt_mcontext_parent,
								  "PLiSQL per-statement data",
								  ALLOCSET_DEFAULT_SIZES);
	}
	return estate->stmt_mcontext;
}

/*
 * Push down the current stmt_mcontext so that called statements won't use it.
 * This is needed by statements that have statement-lifespan data and need to
 * preserve it across some inner statements.  The caller should eventually do
 * pop_stmt_mcontext().
 */
static void
push_stmt_mcontext(PLiSQL_execstate * estate)
{
	/* Should have done get_stmt_mcontext() first */
	Assert(estate->stmt_mcontext != NULL);
	/* Assert we've not messed up the stack linkage */
	Assert(MemoryContextGetParent(estate->stmt_mcontext) == estate->stmt_mcontext_parent);
	/* Push it down to become the parent of any nested stmt mcontext */
	estate->stmt_mcontext_parent = estate->stmt_mcontext;
	/* And make it not available for use directly */
	estate->stmt_mcontext = NULL;
}

/*
 * Undo push_stmt_mcontext().  We assume this is done just before or after
 * resetting the caller's stmt_mcontext; since that action will also delete
 * any child contexts, there's no need to explicitly delete whatever context
 * might currently be estate->stmt_mcontext.
 */
static void
pop_stmt_mcontext(PLiSQL_execstate * estate)
{
	/* We need only pop the stack */
	estate->stmt_mcontext = estate->stmt_mcontext_parent;
	estate->stmt_mcontext_parent = MemoryContextGetParent(estate->stmt_mcontext);
}


/*
 * Subroutine for exec_stmt_block: does any condition in the condition list
 * match the current exception?
 */
static bool
exception_matches_conditions(ErrorData *edata, PLiSQL_condition * cond)
{
	for (; cond != NULL; cond = cond->next)
	{
		int			sqlerrstate = cond->sqlerrstate;

		/*
		 * OTHERS matches everything *except* query-canceled and
		 * assert-failure.  If you're foolish enough, you can match those
		 * explicitly.
		 */
		if (sqlerrstate == PLISQL_OTHERS)
		{
			if (edata->sqlerrcode != ERRCODE_QUERY_CANCELED &&
				edata->sqlerrcode != ERRCODE_ASSERT_FAILURE)
				return true;
		}
		/* Exact match? */
		else if (edata->sqlerrcode == sqlerrstate)
			return true;
		/* Category match? */
		else if (ERRCODE_IS_CATEGORY(sqlerrstate) &&
				 ERRCODE_TO_CATEGORY(edata->sqlerrcode) == sqlerrstate)
			return true;
	}
	return false;
}


/* ----------
 * exec_toplevel_block			Execute the toplevel block
 *
 * This is intentionally equivalent to executing exec_stmts() with a
 * list consisting of the one statement.  One tiny difference is that
 * we do not bother to save the entry value of estate->err_stmt;
 * that's assumed to be NULL.
 * ----------
 */
static int
exec_toplevel_block(PLiSQL_execstate * estate, PLiSQL_stmt_block * block)
{
	int			rc;

	estate->err_stmt = (PLiSQL_stmt *) block;

	/* Let the plugin know that we are about to execute this statement */
	if (*plisql_plugin_ptr && (*plisql_plugin_ptr)->stmt_beg)
		((*plisql_plugin_ptr)->stmt_beg) (estate, (PLiSQL_stmt *) block);

	CHECK_FOR_INTERRUPTS();

	rc = exec_stmt_block(estate, block);

	/* Let the plugin know that we have finished executing this statement */
	if (*plisql_plugin_ptr && (*plisql_plugin_ptr)->stmt_end)
		((*plisql_plugin_ptr)->stmt_end) (estate, (PLiSQL_stmt *) block);

	estate->err_stmt = NULL;

	return rc;
}


/* ----------
 * exec_stmt_block			Execute a block of statements
 * ----------
 */
static int
exec_stmt_block(PLiSQL_execstate * estate, PLiSQL_stmt_block * block)
{
	volatile int rc = -1;
	int			i;

	/*
	 * First initialize all variables declared in this block
	 */
	estate->err_text = gettext_noop("during statement block local variable initialization");

	for (i = 0; i < block->n_initvars; i++)
	{
		int			n = block->initvarnos[i];
		PLiSQL_datum *datum = estate->datums[n];

		/*
		 * The set of dtypes handled here must match plisql_add_initdatums().
		 *
		 * Note that we currently don't support promise datums within blocks,
		 * only at a function's outermost scope, so we needn't handle those
		 * here.
		 *
		 * Since RECFIELD isn't a supported case either, it's okay to cast the
		 * PLiSQL_datum to PLiSQL_variable.
		 */
		estate->err_var = (PLiSQL_variable *) datum;

		switch (datum->dtype)
		{
			case PLISQL_DTYPE_VAR:
				{
					PLiSQL_var *var = (PLiSQL_var *) datum;

					/*
					 * Free any old value, in case re-entering block, and
					 * initialize to NULL
					 */
					assign_simple_var(estate, var, (Datum) 0, true, false);

					if (var->default_val == NULL)
					{
						/*
						 * If needed, give the datatype a chance to reject
						 * NULLs, by assigning a NULL to the variable.  We
						 * claim the value is of type UNKNOWN, not the var's
						 * datatype, else coercion will be skipped.
						 */
						if (var->datatype->typtype == TYPTYPE_DOMAIN)
							exec_assign_value(estate,
											  (PLiSQL_datum *) var,
											  (Datum) 0,
											  true,
											  UNKNOWNOID,
											  -1);

						/* parser should have rejected NOT NULL */
						Assert(!var->notnull);
					}
					else
					{
						exec_assign_expr(estate, (PLiSQL_datum *) var,
										 var->default_val);
					}
				}
				break;

			case PLISQL_DTYPE_REC:
				{
					PLiSQL_rec *rec = (PLiSQL_rec *) datum;

					/*
					 * Deletion of any existing object will be handled during
					 * the assignments below, and in some cases it's more
					 * efficient for us not to get rid of it beforehand.
					 */
					if (rec->default_val == NULL)
					{
						/*
						 * If needed, give the datatype a chance to reject
						 * NULLs, by assigning a NULL to the variable.
						 */
						exec_move_row(estate, (PLiSQL_variable *) rec,
									  NULL, NULL);

						/* parser should have rejected NOT NULL */
						Assert(!rec->notnull);
					}
					else
					{
						exec_assign_expr(estate, (PLiSQL_datum *) rec,
										 rec->default_val);
					}
				}
				break;

			case PLISQL_DTYPE_PACKAGE_DATUM:
				/* package'var doesn't need init */
				break;

			case PLISQL_DTYPE_EXCEPTION:
				/*
				 * Exception variables - nothing to do
				 */
				break;



			default:
				elog(ERROR, "unrecognized dtype: %d", datum->dtype);
		}
	}

	estate->err_var = NULL;

	pop_oraparam_stack(block->ora_param_stack_top_level, block->ora_param_stack_cur_level);

	if (block->exceptions)
	{
		/*
		 * Execute the statements in the block's body inside a sub-transaction
		 */
		MemoryContext oldcontext = CurrentMemoryContext;
		ResourceOwner oldowner = CurrentResourceOwner;
		ExprContext *old_eval_econtext = estate->eval_econtext;
		ErrorData  *save_cur_error = estate->cur_error;
		PLiSQL_execstate *save_exception_handling_estate = exception_handling_estate;
		MemoryContext stmt_mcontext;

		estate->err_text = gettext_noop("during statement block entry");

		/*
		 * We will need a stmt_mcontext to hold the error data if an error
		 * occurs.  It seems best to force it to exist before entering the
		 * subtransaction, so that we reduce the risk of out-of-memory during
		 * error recovery, and because this greatly simplifies restoring the
		 * stmt_mcontext stack to the correct state after an error.  We can
		 * ameliorate the cost of this by allowing the called statements to
		 * use this mcontext too; so we don't push it down here.
		 */
		stmt_mcontext = get_stmt_mcontext(estate);

		BeginInternalSubTransaction(NULL);
		/* Want to run statements inside function's memory context */
		MemoryContextSwitchTo(oldcontext);

		PG_TRY();
		{
			/*
			 * We need to run the block's statements with a new eval_econtext
			 * that belongs to the current subtransaction; if we try to use
			 * the outer econtext then ExprContext shutdown callbacks will be
			 * called at the wrong times.
			 */
			plisql_create_econtext(estate);

			estate->err_text = NULL;

			/* Run the block's statements */
			rc = exec_stmts(estate, block->body);

			estate->err_text = gettext_noop("during statement block exit");

			/*
			 * If the block ended with RETURN, we may need to copy the return
			 * value out of the subtransaction eval_context.  We can avoid a
			 * physical copy if the value happens to be a R/W expanded object.
			 */
			if (rc == PLISQL_RC_RETURN &&
				!estate->retisset &&
				!estate->retisnull)
			{
				int16		resTypLen;
				bool		resTypByVal;

				get_typlenbyval(estate->rettype, &resTypLen, &resTypByVal);
				estate->retval = datumTransfer(estate->retval,
											   resTypByVal, resTypLen);
			}

			/* Commit the inner transaction, return to outer xact context */
			ReleaseCurrentSubTransaction();
			MemoryContextSwitchTo(oldcontext);
			CurrentResourceOwner = oldowner;

			/* Assert that the stmt_mcontext stack is unchanged */
			Assert(stmt_mcontext == estate->stmt_mcontext);

			/*
			 * Revert to outer eval_econtext.  (The inner one was
			 * automatically cleaned up during subxact exit.)
			 */
			estate->eval_econtext = old_eval_econtext;
		}
		PG_CATCH();
		{
			ErrorData  *edata;
			ListCell   *e;

			pop_oraparam_stack(block->ora_param_stack_top_level, block->ora_param_stack_cur_level);

			estate->err_text = gettext_noop("during exception cleanup");

			/* Save error info in our stmt_mcontext */
			MemoryContextSwitchTo(stmt_mcontext);
			edata = CopyErrorData();
			FlushErrorState();

			/* Abort the inner transaction */
			RollbackAndReleaseCurrentSubTransaction();
			MemoryContextSwitchTo(oldcontext);
			CurrentResourceOwner = oldowner;

			/*
			 * Set up the stmt_mcontext stack as though we had restored our
			 * previous state and then done push_stmt_mcontext().  The push is
			 * needed so that statements in the exception handler won't
			 * clobber the error data that's in our stmt_mcontext.
			 */
			estate->stmt_mcontext_parent = stmt_mcontext;
			estate->stmt_mcontext = NULL;

			/*
			 * Now we can delete any nested stmt_mcontexts that might have
			 * been created as children of ours.  (Note: we do not immediately
			 * release any statement-lifespan data that might have been left
			 * behind in stmt_mcontext itself.  We could attempt that by doing
			 * a MemoryContextReset on it before collecting the error data
			 * above, but it seems too risky to do any significant amount of
			 * work before collecting the error.)
			 */
			MemoryContextDeleteChildren(stmt_mcontext);

			/* Revert to outer eval_econtext */
			estate->eval_econtext = old_eval_econtext;

			/*
			 * Must clean up the econtext too.  However, any tuple table made
			 * in the subxact will have been thrown away by SPI during subxact
			 * abort, so we don't need to (and mustn't try to) free the
			 * eval_tuptable.
			 */
			estate->eval_tuptable = NULL;
			exec_eval_cleanup(estate);

			/* Look for a matching exception handler */
			foreach(e, block->exceptions->exc_list)
			{
				PLiSQL_exception *exception = (PLiSQL_exception *) lfirst(e);

				if (exception_matches_conditions(edata, exception->conditions))
				{
					/*
					 * Initialize the magic SQLSTATE and SQLERRM variables for
					 * the exception block; this also frees values from any
					 * prior use of the same exception. We needn't do this
					 * until we have found a matching exception.
					 */
					PLiSQL_var *state_var;
					PLiSQL_var *errm_var;

					state_var = (PLiSQL_var *)
						estate->datums[block->exceptions->sqlstate_varno];
					errm_var = (PLiSQL_var *)
						estate->datums[block->exceptions->sqlerrm_varno];

					assign_text_var(estate, state_var,
									unpack_sql_state(edata->sqlerrcode));
					assign_text_var(estate, errm_var, edata->message);

					/*
					 * Also set up cur_error so the error data is accessible
					 * inside the handler.
					 */
					estate->cur_error = edata;

					estate->err_text = NULL;

					/*
					 * Set exception_handling_estate so that functions called
					 * from within the exception handler (like DBMS_UTILITY
					 * package functions) can access the exception context.
					 */
					exception_handling_estate = estate;

					rc = exec_stmts(estate, exception->action);

					/*
					 * Restore exception_handling_estate after handler execution.
					 */
					exception_handling_estate = save_exception_handling_estate;

					break;
				}
			}

			/*
			 * Restore previous state of cur_error, whether or not we executed
			 * a handler.  This is needed in case an error got thrown from
			 * some inner block's exception handler.
			 */
			estate->cur_error = save_cur_error;

			/* If no match found, re-throw the error */
			if (e == NULL)
				ReThrowError(edata);

			/* Restore stmt_mcontext stack and release the error data */
			pop_stmt_mcontext(estate);
			MemoryContextReset(stmt_mcontext);
		}
		PG_END_TRY();

		Assert(save_cur_error == estate->cur_error);
	}
	else
	{
		/*
		 * Just execute the statements in the block's body
		 */
		estate->err_text = NULL;

		rc = exec_stmts(estate, block->body);
	}

	estate->err_text = NULL;

	/*
	 * Handle the return code.  This is intentionally different from
	 * LOOP_RC_PROCESSING(): CONTINUE never matches a block, and EXIT matches
	 * a block only if there is a label match.
	 */
	switch (rc)
	{
		case PLISQL_RC_OK:
		case PLISQL_RC_RETURN:
		case PLISQL_RC_CONTINUE:
			return rc;

		case PLISQL_RC_EXIT:
			if (estate->exitlabel == NULL)
				return PLISQL_RC_EXIT;
			if (block->label == NULL)
				return PLISQL_RC_EXIT;
			if (strcmp(block->label, estate->exitlabel) != 0)
				return PLISQL_RC_EXIT;
			estate->exitlabel = NULL;
			return PLISQL_RC_OK;

		default:
			elog(ERROR, "unrecognized rc: %d", rc);
	}

	return PLISQL_RC_OK;
}


/* ----------
 * exec_stmts			Iterate over a list of statements
 *				as long as their return code is OK
 * ----------
 */
static int
exec_stmts(PLiSQL_execstate * estate, List *stmts)
{
	PLiSQL_stmt *save_estmt = estate->err_stmt;
	ListCell   *s;

	if (stmts == NIL)
	{
		/*
		 * Ensure we do a CHECK_FOR_INTERRUPTS() even though there is no
		 * statement.  This prevents hangup in a tight loop if, for instance,
		 * there is a LOOP construct with an empty body.
		 */
		CHECK_FOR_INTERRUPTS();
		return PLISQL_RC_OK;
	}

	foreach(s, stmts)
	{
		PLiSQL_stmt *stmt = (PLiSQL_stmt *) lfirst(s);
		int			rc;

		estate->err_stmt = stmt;

		/* Let the plugin know that we are about to execute this statement */
		if (*plisql_plugin_ptr && (*plisql_plugin_ptr)->stmt_beg)
			((*plisql_plugin_ptr)->stmt_beg) (estate, stmt);

		CHECK_FOR_INTERRUPTS();

		switch (stmt->cmd_type)
		{
			case PLISQL_STMT_BLOCK:
				rc = exec_stmt_block(estate, (PLiSQL_stmt_block *) stmt);
				break;

			case PLISQL_STMT_ASSIGN:
				rc = exec_stmt_assign(estate, (PLiSQL_stmt_assign *) stmt);
				break;

			case PLISQL_STMT_COLL_ASSIGN:
				rc = exec_stmt_coll_assign(estate, (PLiSQL_stmt_coll_assign *) stmt);
				break;

			case PLISQL_STMT_COLL_METHOD:
				rc = exec_stmt_coll_method(estate, (PLiSQL_stmt_coll_method *) stmt);
				break;

			case PLISQL_STMT_COLL_COPY:
				rc = exec_stmt_coll_copy(estate, (PLiSQL_stmt_coll_copy *) stmt);
				break;

			case PLISQL_STMT_PERFORM:
				rc = exec_stmt_perform(estate, (PLiSQL_stmt_perform *) stmt);
				break;

			case PLISQL_STMT_CALL:
				rc = exec_stmt_call(estate, (PLiSQL_stmt_call *) stmt);
				break;

			case PLISQL_STMT_GETDIAG:
				rc = exec_stmt_getdiag(estate, (PLiSQL_stmt_getdiag *) stmt);
				break;

			case PLISQL_STMT_IF:
				rc = exec_stmt_if(estate, (PLiSQL_stmt_if *) stmt);
				break;

			case PLISQL_STMT_CASE:
				rc = exec_stmt_case(estate, (PLiSQL_stmt_case *) stmt);
				break;

			case PLISQL_STMT_LOOP:
				rc = exec_stmt_loop(estate, (PLiSQL_stmt_loop *) stmt);
				break;

			case PLISQL_STMT_WHILE:
				rc = exec_stmt_while(estate, (PLiSQL_stmt_while *) stmt);
				break;

			case PLISQL_STMT_FORI:
				rc = exec_stmt_fori(estate, (PLiSQL_stmt_fori *) stmt);
				break;

			case PLISQL_STMT_FORS:
				rc = exec_stmt_fors(estate, (PLiSQL_stmt_fors *) stmt);
				break;

			case PLISQL_STMT_FORC:
				rc = exec_stmt_forc(estate, (PLiSQL_stmt_forc *) stmt);
				break;

			case PLISQL_STMT_FOREACH_A:
				rc = exec_stmt_foreach_a(estate, (PLiSQL_stmt_foreach_a *) stmt);
				break;

			case PLISQL_STMT_EXIT:
				rc = exec_stmt_exit(estate, (PLiSQL_stmt_exit *) stmt);
				break;

			case PLISQL_STMT_RETURN:
				rc = exec_stmt_return(estate, (PLiSQL_stmt_return *) stmt);
				break;

			case PLISQL_STMT_RETURN_NEXT:
				rc = exec_stmt_return_next(estate, (PLiSQL_stmt_return_next *) stmt);
				break;

			case PLISQL_STMT_RETURN_QUERY:
				rc = exec_stmt_return_query(estate, (PLiSQL_stmt_return_query *) stmt);
				break;

			case PLISQL_STMT_RAISE:
				rc = exec_stmt_raise(estate, (PLiSQL_stmt_raise *) stmt);
				break;

			case PLISQL_STMT_ASSERT:
				rc = exec_stmt_assert(estate, (PLiSQL_stmt_assert *) stmt);
				break;

			case PLISQL_STMT_EXECSQL:
				rc = exec_stmt_execsql(estate, (PLiSQL_stmt_execsql *) stmt);
				break;

			case PLISQL_STMT_DYNEXECUTE:
				rc = exec_stmt_dynexecute(estate, (PLiSQL_stmt_dynexecute *) stmt);
				break;

			case PLISQL_STMT_DYNFORS:
				rc = exec_stmt_dynfors(estate, (PLiSQL_stmt_dynfors *) stmt);
				break;

			case PLISQL_STMT_OPEN:
				rc = exec_stmt_open(estate, (PLiSQL_stmt_open *) stmt);
				break;

			case PLISQL_STMT_FETCH:
				rc = exec_stmt_fetch(estate, (PLiSQL_stmt_fetch *) stmt);
				break;

			case PLISQL_STMT_CLOSE:
				rc = exec_stmt_close(estate, (PLiSQL_stmt_close *) stmt);
				break;

			case PLISQL_STMT_COMMIT:
				rc = exec_stmt_commit(estate, (PLiSQL_stmt_commit *) stmt);
				break;

			case PLISQL_STMT_ROLLBACK:
				rc = exec_stmt_rollback(estate, (PLiSQL_stmt_rollback *) stmt);
				break;

			default:
				/* point err_stmt to parent, since this one seems corrupt */
				estate->err_stmt = save_estmt;
				elog(ERROR, "unrecognized cmd_type: %d", stmt->cmd_type);
				rc = -1;		/* keep compiler quiet */
		}

		/* Let the plugin know that we have finished executing this statement */
		if (*plisql_plugin_ptr && (*plisql_plugin_ptr)->stmt_end)
			((*plisql_plugin_ptr)->stmt_end) (estate, stmt);

		if (rc != PLISQL_RC_OK)
		{
			estate->err_stmt = save_estmt;
			return rc;
		}
	}							/* end of loop over statements */

	estate->err_stmt = save_estmt;
	return PLISQL_RC_OK;
}


/* ----------
 * exec_stmt_assign			Evaluate an expression and
 *					put the result into a variable.
 * ----------
 */
static int
exec_stmt_assign(PLiSQL_execstate * estate, PLiSQL_stmt_assign * stmt)
{
	Assert(stmt->varno >= 0);

	exec_assign_expr(estate, estate->datums[stmt->varno], stmt->expr);

	return PLISQL_RC_OK;
}

/*
 * Convert a composite value to the row shape of a collection whose element
 * type is an anonymous record ("TYPE ... IS RECORD"), identified by RECORDOID
 * plus a blessed typmod.  exec_cast_value() cannot do this: a record
 * variable reports RECORD with whatever typmod its own value carries (often
 * -1), and with the typmods differing it would fall back to I/O conversion,
 * which anonymous records don't support.  Instead match the fields by
 * position and cast each one to the element's field type -- a record
 * variable takes on the column types of whatever row was last assigned to
 * it (SELECT ... INTO, say), so those need not match exactly.  The result
 * is formed with the element's own tupdesc, which stamps the element's
 * (type, typmod) into its header: readers find the row shape through that.
 *
 * The result is allocated in the eval memory context.
 */
static Datum
coerce_to_coll_record_elem(PLiSQL_execstate * estate, Datum value,
						   int32 elemtypmod)
{
	MemoryContext oldcxt = MemoryContextSwitchTo(get_eval_mcontext(estate));
	TupleDesc	srcdesc;
	TupleDesc	elemdesc;
	HeapTupleData tmptup;
	HeapTuple	srctup;
	Datum	   *srcvalues;
	bool	   *srcnulls;
	Datum	   *values;
	bool	   *nulls;
	int			nsrcfields = 0;
	int			srcatt = 0;
	bool		release_src = false;

	if (VARATT_IS_EXTERNAL_EXPANDED(DatumGetPointer(value)))
	{
		ExpandedRecordHeader *erh = (ExpandedRecordHeader *) DatumGetEOHP(value);

		srcdesc = expanded_record_get_tupdesc(erh);
		srctup = expanded_record_get_tuple(erh);
	}
	else
	{
		srcdesc = deconstruct_composite_datum(value, &tmptup);
		release_src = true;
		srctup = &tmptup;
	}

	elemdesc = lookup_rowtype_tupdesc(RECORDOID, elemtypmod);

	/*
	 * The source may be a table row with dropped columns; the element, an
	 * anonymous record, never has any.
	 */
	for (int i = 0; i < srcdesc->natts; i++)
		if (!TupleDescAttr(srcdesc, i)->attisdropped)
			nsrcfields++;
	if (nsrcfields != elemdesc->natts)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("record value does not match the collection element type"),
				 errdetail("The record has %d fields, but the element type has %d.",
						   nsrcfields, elemdesc->natts)));

	srcvalues = palloc_array(Datum, srcdesc->natts);
	srcnulls = palloc_array(bool, srcdesc->natts);
	heap_deform_tuple(srctup, srcdesc, srcvalues, srcnulls);

	values = palloc_array(Datum, elemdesc->natts);
	nulls = palloc_array(bool, elemdesc->natts);

	for (int i = 0; i < elemdesc->natts; i++)
	{
		Form_pg_attribute attr = TupleDescAttr(elemdesc, i);
		Form_pg_attribute srcattr;

		Assert(!attr->attisdropped);
		while (TupleDescAttr(srcdesc, srcatt)->attisdropped)
			srcatt++;
		srcattr = TupleDescAttr(srcdesc, srcatt);

		nulls[i] = srcnulls[srcatt];
		values[i] = exec_cast_value(estate, srcvalues[srcatt], &nulls[i],
									srcattr->atttypid, srcattr->atttypmod,
									attr->atttypid, attr->atttypmod);
		srcatt++;
	}

	value = HeapTupleGetDatum(heap_form_tuple(elemdesc, values, nulls));

	ReleaseTupleDesc(elemdesc);
	if (release_src)
		ReleaseTupleDesc(srcdesc);
	MemoryContextSwitchTo(oldcxt);

	return value;
}

/* ----------
 * exec_stmt_coll_assign		"coll(i) := value"
 *
 * Writes one element through the collection runtime instead of building a
 * whole new elem[] and storing it.  That is what makes a fill loop linear
 * rather than quadratic, and it is also the only form that can leave holes
 * intact, since a dense array cannot represent them.
 * ----------
 */
static int
exec_stmt_coll_assign(PLiSQL_execstate * estate, PLiSQL_stmt_coll_assign * stmt)
{
	PLiSQL_var *var = (PLiSQL_var *) estate->datums[stmt->varno];
	PLiSQL_coll_meta meta;
	int32		idx;
	Datum		value;
	bool		isnull;
	Oid			valtype;
	int32		valtypmod;
	TupleDesc	elemdesc = NULL;
	int			fieldidx = -1;

	Assert(var->dtype == PLISQL_DTYPE_VAR || var->dtype == PLISQL_DTYPE_PROMISE);
	Assert(var->datatype->tbltype != NULL);

	idx = exec_eval_integer(estate, stmt->idx, &isnull);
	if (isnull)
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("collection subscript must not be null")));

	value = exec_eval_expr(estate, stmt->val, &isnull, &valtype, &valtypmod);

	plisql_coll_meta_from_tbltype(var->datatype->tbltype, &meta);

	/*
	 * Oracle's error order: uninitialized first, then an out-of-range or
	 * over-limit subscript, and only then "beyond count".  These two checks
	 * must run before the value is coerced below: neither depends on the
	 * coerced value, and running them first is what makes "v(1) := bogus"
	 * on an uninitialized or out-of-range v report the uninitialized/
	 * subscript error rather than a coercion failure.
	 */
	plisql_collection_check_initialized(var->collection, "coll(i) := ...");
	plisql_collection_check_subscript(&meta, idx);

	/*
	 * Coerce to the declared element type before the collection is touched.
	 * A failed coercion must leave the collection exactly as it was, which
	 * is why this happens here and not inside the runtime.
	 */
	if (stmt->fieldname == NULL)
	{
		if (meta.elemtypoid == RECORDOID && !isnull &&
			type_is_rowtype(valtype) && valtypmod != meta.elemtypmod)
			value = coerce_to_coll_record_elem(estate, value, meta.elemtypmod);
		else
			value = exec_cast_value(estate, value, &isnull,
									valtype, valtypmod,
									meta.elemtypoid, meta.elemtypmod);
	}
	else
	{
		/*
		 * "coll(i).field := value".  The row shape comes from the declared
		 * element type, which for a "TYPE ... IS RECORD" element is RECORDOID
		 * plus the blessed typmod recorded at compile time; every stored
		 * element tuple carries that same (type, typmod) in its header.
		 */
		Form_pg_attribute attr;

		elemdesc = lookup_rowtype_tupdesc_noerror(meta.elemtypoid,
												  meta.elemtypmod, true);
		if (elemdesc == NULL)
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("cannot assign to field \"%s\" of an element of collection \"%s\" because its element type %s is not a composite type",
							stmt->fieldname, var->refname,
							format_type_be(meta.elemtypoid))));

		for (int i = 0; i < elemdesc->natts; i++)
		{
			attr = TupleDescAttr(elemdesc, i);
			if (!attr->attisdropped &&
				strcmp(NameStr(attr->attname), stmt->fieldname) == 0)
			{
				fieldidx = i;
				break;
			}
		}
		if (fieldidx < 0)
			ereport(ERROR,
					(errcode(ERRCODE_UNDEFINED_COLUMN),
					 errmsg("element of collection \"%s\" has no field \"%s\"",
							var->refname, stmt->fieldname)));

		attr = TupleDescAttr(elemdesc, fieldidx);
		value = exec_cast_value(estate, value, &isnull,
								valtype, valtypmod,
								attr->atttypid, attr->atttypmod);
	}

	/*
	 * A nested table or VARRAY cannot be grown by assigning to a subscript it
	 * does not have -- Oracle raises ORA-06533 and requires EXTEND first.
	 *
	 * This tightens the previous behavior, which let "t(5) := 500" on a
	 * three-element collection silently pad the array out with NULLs.  That
	 * was an artifact of the dense array representation rather than a
	 * decision, and keeping it now would be worse than it was then: over
	 * sparse storage it creates a genuine hole at 4, which the still
	 * array-backed EXTEND/TRIM adapters would later densify away, silently
	 * renumbering every subscript after it.  Refusing is both what Oracle
	 * does and the only answer here that cannot quietly corrupt subscripts.
	 *
	 * The runtime's set() keeps its ability to create an entry at any valid
	 * subscript -- that is the general facility, and associative arrays will
	 * need it.  The restriction belongs to this collection kind, so it lives
	 * here.
	 */
	if (!plisql_collection_exists(var->collection, idx))
	{
		/*
		 * A deleted slot and a never-allocated one are both absent, but they
		 * call for different advice.  EXTEND appends after the collection's
		 * allocated range -- deleted elements included -- so it can never
		 * make a deleted subscript assignable again; suggesting it there
		 * would send the reader after something that cannot work.
		 */
		if (plisql_collection_was_deleted(var->collection, idx))
			ereport(ERROR,
					(errcode(ERRCODE_ARRAY_SUBSCRIPT_ERROR),
					 errmsg("cannot assign to deleted element %d of collection \"%s\"",
							idx, var->refname),
					 errdetail("The element at that subscript was removed by DELETE and its subscript cannot be reused.")));

		ereport(ERROR,
				(errcode(ERRCODE_ARRAY_SUBSCRIPT_ERROR),
				 errmsg("subscript %d is beyond the count of collection \"%s\"",
						idx, var->refname),
				 errdetail("The collection has %d element(s).",
						   plisql_collection_count(var->collection)),
				 errhint("Use EXTEND to add elements before assigning to them.")));
	}

	if (elemdesc != NULL)
	{
		/*
		 * Rebuild the element with just this field replaced.  An element
		 * that is NULL as a whole (fresh from EXTEND, say) starts from all
		 * fields NULL, as an Oracle record element does.
		 */
		MemoryContext oldcxt = MemoryContextSwitchTo(get_eval_mcontext(estate));
		Datum	   *values = palloc_array(Datum, elemdesc->natts);
		bool	   *nulls = palloc_array(bool, elemdesc->natts);
		bool		elemnull;
		Datum		elem;
		HeapTuple	tup;

		elem = plisql_collection_get(var->collection, idx, &elemnull);
		if (elemnull)
			memset(nulls, true, elemdesc->natts * sizeof(bool));
		else
		{
			HeapTupleHeader td = DatumGetHeapTupleHeader(elem);
			HeapTupleData tmptup;

			tmptup.t_len = HeapTupleHeaderGetDatumLength(td);
			ItemPointerSetInvalid(&(tmptup.t_self));
			tmptup.t_tableOid = InvalidOid;
			tmptup.t_data = td;
			heap_deform_tuple(&tmptup, elemdesc, values, nulls);
		}

		values[fieldidx] = value;
		nulls[fieldidx] = isnull;
		tup = heap_form_tuple(elemdesc, values, nulls);
		value = HeapTupleGetDatum(tup);
		isnull = false;

		MemoryContextSwitchTo(oldcxt);
		ReleaseTupleDesc(elemdesc);
	}

	plisql_collection_set(var->collection, idx, value, isnull);

	/*
	 * The elem[] cache in var->value no longer reflects the collection.
	 * Leaving it to exec_eval_datum() to rebuild on demand is the whole
	 * point: refreshing it here would restore the per-element densification
	 * this statement exists to avoid.
	 */
	var->collection_flat_valid = false;

	exec_eval_cleanup(estate);

	return PLISQL_RC_OK;
}

/* ----------
 * exec_stmt_coll_method		EXTEND, TRIM and DELETE() as statements
 *
 * Calls the runtime directly on the variable's own collection.  That is what
 * makes EXTEND amortized O(1) instead of O(n) -- the previous route mutated
 * a copy and densified it back into elem[] on every call -- and it is what
 * lets holes survive a mutation at all.
 *
 * Failure atomicity comes from the runtime rather than from copying: each of
 * these operations validates everything it can before it touches the
 * collection, and the mutation that follows cannot fail except by running
 * out of memory while growing the entry vector, which happens before the
 * size changes.  So there is no window in which a raised error leaves the
 * collection half-updated.
 * ----------
 */
static int
exec_stmt_coll_method(PLiSQL_execstate * estate, PLiSQL_stmt_coll_method * stmt)
{
	PLiSQL_var *var = (PLiSQL_var *) estate->datums[stmt->varno];
	int32		n = 1;
	bool		isnull;

	Assert(var->dtype == PLISQL_DTYPE_VAR || var->dtype == PLISQL_DTYPE_PROMISE);
	Assert(var->datatype->tbltype != NULL);

	if (stmt->arg != NULL)
	{
		n = exec_eval_integer(estate, stmt->arg, &isnull);
		if (isnull)
		{
			/*
			 * Oracle spells these differently -- a count for EXTEND/TRIM, a
			 * subscript for DELETE -- and the message says which, because
			 * "count must not be null" against a DELETE(i) would send the
			 * reader looking for the wrong thing.
			 */
			if (stmt->method == PLISQL_COLL_METHOD_DELETE_AT)
				ereport(ERROR,
						(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
						 errmsg("DELETE index must not be null")));
			ereport(ERROR,
					(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
					 errmsg("%s count must not be null",
							stmt->method == PLISQL_COLL_METHOD_EXTEND ?
							"EXTEND" : "TRIM")));
		}
	}

	switch (stmt->method)
	{
		case PLISQL_COLL_METHOD_EXTEND:
			plisql_collection_extend(var->collection, n);
			break;
		case PLISQL_COLL_METHOD_TRIM:
			plisql_collection_trim(var->collection, n);
			break;
		case PLISQL_COLL_METHOD_DELETE_ALL:
			plisql_collection_delete_all(var->collection);
			break;
		case PLISQL_COLL_METHOD_DELETE_AT:
			plisql_collection_delete(var->collection, n);
			break;
	}

	/* See exec_stmt_coll_assign(): the elem[] cache is refreshed on demand. */
	var->collection_flat_valid = false;

	exec_eval_cleanup(estate);

	return PLISQL_RC_OK;
}

/* ----------
 * exec_stmt_coll_copy		"target := source" between collection variables
 *
 * Copies the collection itself rather than routing the value through its
 * SQL form, so holes survive.  See PLiSQL_stmt_coll_copy.
 * ----------
 */
static int
exec_stmt_coll_copy(PLiSQL_execstate * estate, PLiSQL_stmt_coll_copy * stmt)
{
	PLiSQL_var *target = (PLiSQL_var *) estate->datums[stmt->varno];
	PLiSQL_var *src = (PLiSQL_var *) estate->datums[stmt->srcvarno];
	PLiSQL_expanded_collection *coll;

	Assert(target->datatype->tbltype != NULL);
	Assert(src->datatype->tbltype != NULL);

	if (src->isnull)
	{
		if (target->notnull)
			ereport(ERROR,
					(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
					 errmsg("null value cannot be assigned to variable \"%s\" declared NOT NULL",
							target->refname)));
		plisql_var_collection_assign(estate, target, NULL);
		return PLISQL_RC_OK;
	}

	/*
	 * Copy before installing.  plisql_var_collection_assign() frees the
	 * target's old collection last, but the copy has to be taken while the
	 * source is still intact -- and for "t := t" the source IS the old
	 * target.
	 */
	/*
	 * src->isnull was already handled above, so per the contract on
	 * PLiSQL_var.collection this must be non-NULL.  An Assert alone would
	 * compile out in a release build and leave plisql_collection_copy() to
	 * dereference a NULL collection's meta field, so check explicitly.
	 */
	if (src->collection == NULL)
		elog(ERROR, "collection variable \"%s\" has no collection representation",
			 src->refname);
	coll = plisql_collection_copy(src->collection,
								  plisql_get_relevantContext(target->pkgoid,
															 estate->datum_context));

	plisql_var_collection_assign(estate, target, coll);

	return PLISQL_RC_OK;
}

/* ----------
 * exec_stmt_perform		Evaluate query and discard result (but set
 *							FOUND depending on whether at least one row
 *							was returned).
 * ----------
 */
static int
exec_stmt_perform(PLiSQL_execstate * estate, PLiSQL_stmt_perform * stmt)
{
	PLiSQL_expr *expr = stmt->expr;

	(void) exec_run_select(estate, expr, 0, NULL);
	exec_set_found(estate, (estate->eval_processed != 0));
	exec_eval_cleanup(estate);

	return PLISQL_RC_OK;
}

/*
 * exec_stmt_call
 *
 * NOTE: this is used for both CALL and DO statements.
 */
static int
exec_stmt_call(PLiSQL_execstate * estate, PLiSQL_stmt_call * stmt)
{
	PLiSQL_expr *expr = stmt->expr;
	LocalTransactionId before_lxid;
	LocalTransactionId after_lxid;
	ParamListInfo paramLI;
	SPIExecuteOptions options;
	int			rc;

	/*
	 * The grammar can't conveniently set expr->func while building the parse
	 * tree, so make sure it's set before parser hooks need it.
	 */
	expr->func = estate->func;

	/*
	 * Make a plan if we don't have one already.
	 */
	if (expr->plan == NULL)
		exec_prepare_plan(estate, expr, 0);

	/*
	 * A CALL or DO can never be a simple expression.
	 */
	Assert(!expr->expr_simple_expr);

	/*
	 * Also construct a DTYPE_ROW datum representing the plisql variables
	 * associated with the procedure's output arguments.  Then we can use
	 * exec_move_row() to do the assignments.
	 */
	if (stmt->is_call && stmt->target == NULL)
		stmt->target = make_callstmt_target(estate, expr);

	paramLI = setup_param_list(estate, expr);

	before_lxid = MyProc->vxid.lxid;

	/*
	 * If we have a procedure-lifespan resowner, use that to hold the refcount
	 * for the plan.  This avoids refcount leakage complaints if the called
	 * procedure ends the current transaction.
	 *
	 * Also, tell SPI to allow non-atomic execution.
	 */
	memset(&options, 0, sizeof(options));
	options.params = paramLI;
	options.read_only = estate->readonly_func;
	options.allow_nonatomic = true;
	options.owner = estate->procedure_resowner;

	rc = SPI_execute_plan_extended(expr->plan, &options);

	if (rc < 0)
		elog(ERROR, "SPI_execute_plan_extended failed executing query \"%s\": %s",
			 expr->query, SPI_result_code_string(rc));

	after_lxid = MyProc->vxid.lxid;

	if (before_lxid != after_lxid)
	{
		/*
		 * If we are in a new transaction after the call, we need to build new
		 * simple-expression infrastructure.
		 */
		estate->simple_eval_estate = NULL;
		estate->simple_eval_resowner = NULL;
		plisql_create_econtext(estate);
	}

	/*
	 * Check result rowcount; if there's one row, assign procedure's output
	 * values back to the appropriate variables.
	 */
	if (SPI_processed == 1)
	{
		SPITupleTable *tuptab = SPI_tuptable;

		if (!stmt->is_call)
			elog(ERROR, "DO statement returned a row");

		exec_move_row(estate, stmt->target, tuptab->vals[0], tuptab->tupdesc);
	}
	else if (SPI_processed > 1)
		elog(ERROR, "procedure call returned more than one row");

	exec_eval_cleanup(estate);
	SPI_freetuptable(SPI_tuptable);

	return PLISQL_RC_OK;
}

/*
 * We construct a DTYPE_ROW datum representing the plisql variables
 * associated with the procedure's output arguments.  Then we can use
 * exec_move_row() to do the assignments.
 */
static PLiSQL_variable *
make_callstmt_target(PLiSQL_execstate * estate, PLiSQL_expr * expr)
{
	CachedPlan *cplan;
	PlannedStmt *pstmt;
	CallStmt   *stmt;
	FuncExpr   *funcexpr;
	HeapTuple	func_tuple;
	Oid		   *argtypes;
	char	  **argnames;
	char	   *argmodes;
	int			numargs;
	MemoryContext oldcontext;
	PLiSQL_row *row;
	int			nfields;
	int			i;

	/* Use eval_mcontext for any cruft accumulated here */
	oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));

	/*
	 * Get the parsed CallStmt, and look up the called procedure.  We use
	 * SPI_plan_get_cached_plan to cover the edge case where expr->plan is
	 * already stale and needs to be updated.
	 */
	cplan = SPI_plan_get_cached_plan(expr->plan);
	if (cplan == NULL || list_length(cplan->stmt_list) != 1)
		elog(ERROR, "query for CALL statement is not a CallStmt");
	pstmt = linitial_node(PlannedStmt, cplan->stmt_list);
	stmt = (CallStmt *) pstmt->utilityStmt;
	if (stmt == NULL || !IsA(stmt, CallStmt))
		elog(ERROR, "query for CALL statement is not a CallStmt");

	funcexpr = stmt->funcexpr;

	if (FUNC_EXPR_FROM_PG_PROC(funcexpr->function_from))
	{
		func_tuple = SearchSysCache1(PROCOID,
									 ObjectIdGetDatum(funcexpr->funcid));
		if (!HeapTupleIsValid(func_tuple))
			elog(ERROR, "cache lookup failed for function %u",
				 funcexpr->funcid);

		/*
		 * Get the argument names and modes, so that we can deliver on-point
		 * error messages when something is wrong.
		 */
		numargs = get_func_arg_info(func_tuple, &argtypes, &argnames, &argmodes);
		ReleaseSysCache(func_tuple);
	}
	else
		numargs = get_subprocfunc_arg_info(funcexpr, &argtypes, &argnames, &argmodes);

	/*
	 * Begin constructing row Datum; keep it in fn_cxt so it's adequately
	 * long-lived.
	 */
	MemoryContextSwitchTo(estate->func->fn_cxt);

	row = palloc0_object(PLiSQL_row);
	row->dtype = PLISQL_DTYPE_ROW;
	row->refname = "(unnamed row)";
	row->lineno = -1;
	row->varnos = palloc_array(int, numargs);

	MemoryContextSwitchTo(get_eval_mcontext(estate));

	/*
	 * Examine procedure's argument list.  Each output arg position should be
	 * an unadorned plisql variable (Datum), which we can insert into the row
	 * Datum.
	 */
	nfields = 0;
	for (i = 0; i < numargs; i++)
	{
		if (argmodes &&
			(argmodes[i] == PROARGMODE_INOUT ||
			 argmodes[i] == PROARGMODE_OUT))
		{
			Node	   *n = list_nth(stmt->outargs, nfields);

			/*
			 * I'm not sure if this is a bug, so I'm only temporarily
			 * fixing it for scenarios that I care about.
			 */
			if (estate->func && estate->func->do_from_call &&
				strcmp(estate->func->fn_signature, "inline_code_block") == 0)
				n = ParseParamVariable(n);

			if (IsA(n, Param))
			{
				Param	   *param = (Param *) n;
				int			dno;

				/* paramid is offset by 1 (see make_datum_param()) */
				dno = param->paramid - 1;
				/* must check assignability now, because grammar can't */
				exec_check_assignable(estate, dno);
				row->varnos[nfields++] = dno;
			}
			else
			{
				/* report error using parameter name, if available */
				if (argnames && argnames[i] && argnames[i][0])
					ereport(ERROR,
							(errcode(ERRCODE_SYNTAX_ERROR),
							 errmsg("procedure parameter \"%s\" is an output parameter but corresponding argument is not writable",
									argnames[i])));
				else
					ereport(ERROR,
							(errcode(ERRCODE_SYNTAX_ERROR),
							 errmsg("procedure parameter %d is an output parameter but corresponding argument is not writable",
									i + 1)));
			}
		}
	}

	Assert(nfields == list_length(stmt->outargs));

	row->nfields = nfields;

	ReleaseCachedPlan(cplan, CurrentResourceOwner);

	MemoryContextSwitchTo(oldcontext);

	return (PLiSQL_variable *) row;
}

/* ----------
 * exec_stmt_getdiag					Put internal PG information into
 *										specified variables.
 * ----------
 */
static int
exec_stmt_getdiag(PLiSQL_execstate * estate, PLiSQL_stmt_getdiag * stmt)
{
	ListCell   *lc;

	/*
	 * GET STACKED DIAGNOSTICS is only valid inside an exception handler.
	 *
	 * Note: we trust the grammar to have disallowed the relevant item kinds
	 * if not is_stacked, otherwise we'd dump core below.
	 */
	if (stmt->is_stacked && estate->cur_error == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_STACKED_DIAGNOSTICS_ACCESSED_WITHOUT_ACTIVE_HANDLER),
				 errmsg("GET STACKED DIAGNOSTICS cannot be used outside an exception handler")));

	foreach(lc, stmt->diag_items)
	{
		PLiSQL_diag_item *diag_item = (PLiSQL_diag_item *) lfirst(lc);
		PLiSQL_datum *var;

		var = plisql_get_datum(estate, estate->datums[diag_item->target]);

		switch (diag_item->kind)
		{
			case PLISQL_GETDIAG_ROW_COUNT:
				exec_assign_value(estate, var,
								  UInt64GetDatum(estate->eval_processed),
								  false, INT8OID, -1);
				break;

			case PLISQL_GETDIAG_ROUTINE_OID:
				exec_assign_value(estate, var,
								  ObjectIdGetDatum(estate->func->fn_oid),
								  false, OIDOID, -1);
				break;

			case PLISQL_GETDIAG_ERROR_CONTEXT:
				exec_assign_c_string(estate, var,
									 estate->cur_error->context);
				break;

			case PLISQL_GETDIAG_ERROR_DETAIL:
				exec_assign_c_string(estate, var,
									 estate->cur_error->detail);
				break;

			case PLISQL_GETDIAG_ERROR_HINT:
				exec_assign_c_string(estate, var,
									 estate->cur_error->hint);
				break;

			case PLISQL_GETDIAG_RETURNED_SQLSTATE:
				exec_assign_c_string(estate, var,
									 unpack_sql_state(estate->cur_error->sqlerrcode));
				break;

			case PLISQL_GETDIAG_COLUMN_NAME:
				exec_assign_c_string(estate, var,
									 estate->cur_error->column_name);
				break;

			case PLISQL_GETDIAG_CONSTRAINT_NAME:
				exec_assign_c_string(estate, var,
									 estate->cur_error->constraint_name);
				break;

			case PLISQL_GETDIAG_DATATYPE_NAME:
				exec_assign_c_string(estate, var,
									 estate->cur_error->datatype_name);
				break;

			case PLISQL_GETDIAG_MESSAGE_TEXT:
				exec_assign_c_string(estate, var,
									 estate->cur_error->message);
				break;

			case PLISQL_GETDIAG_TABLE_NAME:
				exec_assign_c_string(estate, var,
									 estate->cur_error->table_name);
				break;

			case PLISQL_GETDIAG_SCHEMA_NAME:
				exec_assign_c_string(estate, var,
									 estate->cur_error->schema_name);
				break;

			case PLISQL_GETDIAG_CONTEXT:
				{
					char	   *contextstackstr;
					MemoryContext oldcontext;

					/* Use eval_mcontext for short-lived string */
					oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));
					contextstackstr = GetErrorContextStack();
					MemoryContextSwitchTo(oldcontext);

					exec_assign_c_string(estate, var, contextstackstr);
				}
				break;

			default:
				elog(ERROR, "unrecognized diagnostic item kind: %d",
					 diag_item->kind);
		}
	}

	exec_eval_cleanup(estate);

	return PLISQL_RC_OK;
}

/* ----------
 * exec_stmt_if				Evaluate a bool expression and
 *					execute the true or false body
 *					conditionally.
 * ----------
 */
static int
exec_stmt_if(PLiSQL_execstate * estate, PLiSQL_stmt_if * stmt)
{
	bool		value;
	bool		isnull;
	ListCell   *lc;

	value = exec_eval_boolean(estate, stmt->cond, &isnull);
	exec_eval_cleanup(estate);
	if (!isnull && value)
		return exec_stmts(estate, stmt->then_body);

	foreach(lc, stmt->elsif_list)
	{
		PLiSQL_if_elsif *elif = (PLiSQL_if_elsif *) lfirst(lc);

		value = exec_eval_boolean(estate, elif->cond, &isnull);
		exec_eval_cleanup(estate);
		if (!isnull && value)
			return exec_stmts(estate, elif->stmts);
	}

	return exec_stmts(estate, stmt->else_body);
}


/*-----------
 * exec_stmt_case
 *-----------
 */
static int
exec_stmt_case(PLiSQL_execstate * estate, PLiSQL_stmt_case * stmt)
{
	PLiSQL_var *t_var = NULL;
	bool		isnull;
	ListCell   *l;

	if (stmt->t_expr != NULL)
	{
		/* simple case */
		Datum		t_val;
		Oid			t_typoid;
		int32		t_typmod;

		t_val = exec_eval_expr(estate, stmt->t_expr,
							   &isnull, &t_typoid, &t_typmod);

		t_var = (PLiSQL_var *) plisql_get_datum(estate, estate->datums[stmt->t_varno]);

		/*
		 * When expected datatype is different from real, change it. Note that
		 * what we're modifying here is an execution copy of the datum, so
		 * this doesn't affect the originally stored function parse tree. (In
		 * theory, if the expression datatype keeps changing during execution,
		 * this could cause a function-lifespan memory leak.  Doesn't seem
		 * worth worrying about though.)
		 */
		if (t_var->datatype->typoid != t_typoid ||
			t_var->datatype->atttypmod != t_typmod)
		{
			MemoryContext oldctx = NULL;

			/*
			 * package'var doesn't use plisql_copy_datum, 
			 * so we should switch its function memory context.
			 * maybe save origin datatype, but no place
			 * to store it and when to recover, 
			 * we must not free its origin datatype, maybe it
			 * is referenced by other place like user defined type.
			 */
			if (OidIsValid(t_var->pkgoid))
			{
				oldctx = MemoryContextSwitchTo(plisql_get_relevantContext(t_var->pkgoid,
																		  CurrentMemoryContext));
			}

			t_var->datatype = plisql_build_datatype(t_typoid,
													t_typmod,
													estate->func->fn_input_collation,
													NULL);
			if (oldctx != NULL)
				MemoryContextSwitchTo(oldctx);
		}

		/* now we can assign to the variable */
		exec_assign_value(estate,
						  (PLiSQL_datum *) t_var,
						  t_val,
						  isnull,
						  t_typoid,
						  t_typmod);

		exec_eval_cleanup(estate);
	}

	/* Now search for a successful WHEN clause */
	foreach(l, stmt->case_when_list)
	{
		PLiSQL_case_when *cwt = (PLiSQL_case_when *) lfirst(l);
		bool		value;

		value = exec_eval_boolean(estate, cwt->expr, &isnull);
		exec_eval_cleanup(estate);
		if (!isnull && value)
		{
			/* Found it */

			/* We can now discard any value we had for the temp variable */
			if (t_var != NULL)
				assign_simple_var(estate, t_var, (Datum) 0, true, false);

			/* Evaluate the statement(s), and we're done */
			return exec_stmts(estate, cwt->stmts);
		}
	}

	/* We can now discard any value we had for the temp variable */
	if (t_var != NULL)
		assign_simple_var(estate, t_var, (Datum) 0, true, false);

	/* SQL2003 mandates this error if there was no ELSE clause */
	if (!stmt->have_else)
		ereport(ERROR,
				(errcode(ERRCODE_CASE_NOT_FOUND),
				 errmsg("case not found"),
				 errhint("CASE statement is missing ELSE part.")));

	/* Evaluate the ELSE statements, and we're done */
	return exec_stmts(estate, stmt->else_stmts);
}


/* ----------
 * exec_stmt_loop			Loop over statements until
 *					an exit occurs.
 * ----------
 */
static int
exec_stmt_loop(PLiSQL_execstate * estate, PLiSQL_stmt_loop * stmt)
{
	int			rc = PLISQL_RC_OK;

	for (;;)
	{
		rc = exec_stmts(estate, stmt->body);

		LOOP_RC_PROCESSING(stmt->label, break);
	}

	return rc;
}


/* ----------
 * exec_stmt_while			Loop over statements as long
 *					as an expression evaluates to
 *					true or an exit occurs.
 * ----------
 */
static int
exec_stmt_while(PLiSQL_execstate * estate, PLiSQL_stmt_while * stmt)
{
	int			rc = PLISQL_RC_OK;

	for (;;)
	{
		bool		value;
		bool		isnull;

		value = exec_eval_boolean(estate, stmt->cond, &isnull);
		exec_eval_cleanup(estate);

		if (isnull || !value)
			break;

		rc = exec_stmts(estate, stmt->body);

		LOOP_RC_PROCESSING(stmt->label, break);
	}

	return rc;
}


/* ----------
 * exec_stmt_fori			Iterate an integer variable
 *					from a lower to an upper value
 *					incrementing or decrementing by the BY value
 * ----------
 */
static int
exec_stmt_fori(PLiSQL_execstate * estate, PLiSQL_stmt_fori * stmt)
{
	PLiSQL_var *var;
	Datum		value;
	bool		isnull;
	Oid			valtype;
	int32		valtypmod;
	int32		loop_value;
	int32		end_value;
	int32		step_value;
	bool		found = false;
	int			rc = PLISQL_RC_OK;

	var = (PLiSQL_var *) plisql_get_datum(estate, estate->datums[stmt->var->dno]);

	/*
	 * Get the value of the lower bound
	 */
	value = exec_eval_expr(estate, stmt->lower,
						   &isnull, &valtype, &valtypmod);
	value = exec_cast_value(estate, value, &isnull,
							valtype, valtypmod,
							var->datatype->typoid,
							var->datatype->atttypmod);
	if (isnull)
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("lower bound of FOR loop cannot be null")));
	loop_value = DatumGetInt32(value);
	exec_eval_cleanup(estate);

	/*
	 * Get the value of the upper bound
	 */
	value = exec_eval_expr(estate, stmt->upper,
						   &isnull, &valtype, &valtypmod);
	value = exec_cast_value(estate, value, &isnull,
							valtype, valtypmod,
							var->datatype->typoid,
							var->datatype->atttypmod);
	if (isnull)
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("upper bound of FOR loop cannot be null")));
	end_value = DatumGetInt32(value);
	exec_eval_cleanup(estate);

	/*
	 * Get the step value
	 */
	if (stmt->step)
	{
		value = exec_eval_expr(estate, stmt->step,
							   &isnull, &valtype, &valtypmod);
		value = exec_cast_value(estate, value, &isnull,
								valtype, valtypmod,
								var->datatype->typoid,
								var->datatype->atttypmod);
		if (isnull)
			ereport(ERROR,
					(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
					 errmsg("BY value of FOR loop cannot be null")));
		step_value = DatumGetInt32(value);
		exec_eval_cleanup(estate);
		if (step_value <= 0)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("BY value of FOR loop must be greater than zero")));
	}
	else
		step_value = 1;

	/*
	 * Now do the loop
	 */
	for (;;)
	{
		/*
		 * Check against upper bound
		 */
		if (stmt->reverse)
		{
			if (loop_value < end_value)
				break;
		}
		else
		{
			if (loop_value > end_value)
				break;
		}

		found = true;			/* looped at least once */

		/*
		 * Assign current value to loop var
		 */
		assign_simple_var(estate, var, Int32GetDatum(loop_value), false, false);

		/*
		 * Execute the statements
		 */
		rc = exec_stmts(estate, stmt->body);

		LOOP_RC_PROCESSING(stmt->label, break);

		/*
		 * Increase/decrease loop value, unless it would overflow, in which
		 * case exit the loop.
		 */
		if (stmt->reverse)
		{
			if (loop_value < (PG_INT32_MIN + step_value))
				break;
			loop_value -= step_value;
		}
		else
		{
			if (loop_value > (PG_INT32_MAX - step_value))
				break;
			loop_value += step_value;
		}
	}

	/*
	 * Set the FOUND variable to indicate the result of executing the loop
	 * (namely, whether we looped one or more times). This must be set here so
	 * that it does not interfere with the value of the FOUND variable inside
	 * the loop processing itself.
	 */
	exec_set_found(estate, found);

	return rc;
}


/* ----------
 * exec_stmt_fors			Execute a query, assign each
 *					tuple to a record or row and
 *					execute a group of statements
 *					for it.
 * ----------
 */
static int
exec_stmt_fors(PLiSQL_execstate * estate, PLiSQL_stmt_fors * stmt)
{
	Portal		portal;
	int			rc;

	/*
	 * Open the implicit cursor for the statement using exec_run_select
	 */
	exec_run_select(estate, stmt->query, 0, &portal);

	/*
	 * Execute the loop
	 */
	rc = exec_for_query(estate, (PLiSQL_stmt_forq *) stmt, portal, true);

	/*
	 * Close the implicit cursor
	 */
	SPI_cursor_close(portal);

	return rc;
}


/* ----------
 * exec_stmt_forc			Execute a loop for each row from a cursor.
 * ----------
 */
static int
exec_stmt_forc(PLiSQL_execstate * estate, PLiSQL_stmt_forc * stmt)
{
	PLiSQL_var *curvar;
	MemoryContext stmt_mcontext = NULL;
	char	   *curname = NULL;
	Portal		portal;
	int			rc;

	/* ----------
	 * Get the cursor variable and if it has an assigned name, check
	 * that it's not in use currently.
	 * ----------
	 */
	curvar = (PLiSQL_var *) plisql_get_datum(estate, estate->datums[stmt->curvar]);
	if (!curvar->isnull)
	{
		MemoryContext oldcontext;

		/* We only need stmt_mcontext to hold the cursor name string */
		stmt_mcontext = get_stmt_mcontext(estate);
		oldcontext = MemoryContextSwitchTo(stmt_mcontext);
		curname = TextDatumGetCString(curvar->value);
		MemoryContextSwitchTo(oldcontext);

		if (SPI_cursor_find(curname) != NULL)
			ereport(ERROR,
					(errcode(ERRCODE_DUPLICATE_CURSOR),
					 errmsg("cursor \"%s\" already in use", curname)));
	}

	/* ----------
	 * Open the cursor just like an OPEN command
	 *
	 * Note: parser should already have checked that statement supplies
	 * args iff cursor needs them, but we check again to be safe.
	 * ----------
	 */
	if (stmt->argquery != NULL)
	{
		/* ----------
		 * OPEN CURSOR with args.  We fake a SELECT ... INTO ...
		 * statement to evaluate the args and put 'em into the
		 * internal row.
		 * ----------
		 */
		PLiSQL_stmt_execsql set_args;

		if (curvar->cursor_explicit_argrow < 0)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("arguments given for cursor without arguments")));

		memset(&set_args, 0, sizeof(set_args));
		set_args.cmd_type = PLISQL_STMT_EXECSQL;
		set_args.lineno = stmt->lineno;
		set_args.sqlstmt = stmt->argquery;
		set_args.into = true;
		/* XXX historically this has not been STRICT */
		if (OidIsValid(curvar->pkgoid))
			set_args.target = (PLiSQL_variable *)
				get_package_datum_bydno(estate, curvar->pkgoid,
										curvar->cursor_explicit_argrow);
		else
			set_args.target = (PLiSQL_variable *)
				(estate->datums[curvar->cursor_explicit_argrow]);

		if (exec_stmt_execsql(estate, &set_args) != PLISQL_RC_OK)
			elog(ERROR, "open cursor failed during argument processing");
	}
	else
	{
		if (curvar->cursor_explicit_argrow >= 0)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("arguments required for cursor")));
	}

	portal = exec_open_cursor_query(estate, curvar->cursor_explicit_expr,
									curname, curvar->cursor_options);

	/*
	 * If cursor variable was NULL, store the generated portal name in it
	 */
	if (curname == NULL)
	{
		exec_check_assignable(estate, stmt->curvar);
		assign_text_var(estate, curvar, portal->name);
	}

	/*
	 * Clean up before entering exec_for_query
	 */
	exec_eval_cleanup(estate);
	if (stmt_mcontext)
		MemoryContextReset(stmt_mcontext);

	/*
	 * Execute the loop.  We can't prefetch because the cursor is accessible
	 * to the user, for instance via UPDATE WHERE CURRENT OF within the loop.
	 */
	rc = exec_for_query(estate, (PLiSQL_stmt_forq *) stmt, portal, false);

	/* ----------
	 * Close portal, and restore cursor variable if it was initially NULL.
	 * ----------
	 */
	SPI_cursor_close(portal);

	if (curname == NULL)
		assign_simple_var(estate, curvar, (Datum) 0, true, false);

	return rc;
}


/* ----------
 * exec_stmt_foreach_a			Loop over elements or slices of an array
 *
 * When looping over elements, the loop variable is the same type that the
 * array stores (eg: integer), when looping through slices, the loop variable
 * is an array of size and dimensions to match the size of the slice.
 * ----------
 */
static int
exec_stmt_foreach_a(PLiSQL_execstate * estate, PLiSQL_stmt_foreach_a * stmt)
{
	ArrayType  *arr;
	Oid			arrtype;
	int32		arrtypmod;
	PLiSQL_datum *loop_var;
	Oid			loop_var_elem_type;
	bool		found = false;
	int			rc = PLISQL_RC_OK;
	MemoryContext stmt_mcontext;
	MemoryContext oldcontext;
	ArrayIterator array_iterator;
	Oid			iterator_result_type;
	int32		iterator_result_typmod;
	Datum		value;
	bool		isnull;

	/* get the value of the array expression */
	value = exec_eval_expr(estate, stmt->expr, &isnull, &arrtype, &arrtypmod);
	if (isnull)
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("FOREACH expression must not be null")));

	/*
	 * Do as much as possible of the code below in stmt_mcontext, to avoid any
	 * leaks from called subroutines.  We need a private stmt_mcontext since
	 * we'll be calling arbitrary statement code.
	 */
	stmt_mcontext = get_stmt_mcontext(estate);
	push_stmt_mcontext(estate);
	oldcontext = MemoryContextSwitchTo(stmt_mcontext);

	/* check the type of the expression - must be an array */
	if (!OidIsValid(get_element_type(arrtype)))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("FOREACH expression must yield an array, not type %s",
						format_type_be(arrtype))));

	/*
	 * We must copy the array into stmt_mcontext, else it will disappear in
	 * exec_eval_cleanup.  This is annoying, but cleanup will certainly happen
	 * while running the loop body, so we have little choice.
	 */
	arr = DatumGetArrayTypePCopy(value);

	/* Clean up any leftover temporary memory */
	exec_eval_cleanup(estate);

	/* Slice dimension must be less than or equal to array dimension */
	if (stmt->slice < 0 || stmt->slice > ARR_NDIM(arr))
		ereport(ERROR,
				(errcode(ERRCODE_ARRAY_SUBSCRIPT_ERROR),
				 errmsg("slice dimension (%d) is out of the valid range 0..%d",
						stmt->slice, ARR_NDIM(arr))));

	/* Set up the loop variable and see if it is of an array type */
	loop_var = plisql_get_datum(estate, estate->datums[stmt->varno]);
	if (loop_var->dtype == PLISQL_DTYPE_REC ||
		loop_var->dtype == PLISQL_DTYPE_ROW)
	{
		/*
		 * Record/row variable is certainly not of array type, and might not
		 * be initialized at all yet, so don't try to get its type
		 */
		loop_var_elem_type = InvalidOid;
	}
	else
		loop_var_elem_type = get_element_type(plisql_exec_get_datum_type(estate,
																		 loop_var));

	/*
	 * Sanity-check the loop variable type.  We don't try very hard here, and
	 * should not be too picky since it's possible that exec_assign_value can
	 * coerce values of different types.  But it seems worthwhile to complain
	 * if the array-ness of the loop variable is not right.
	 */
	if (stmt->slice > 0 && loop_var_elem_type == InvalidOid)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("FOREACH ... SLICE loop variable must be of an array type")));
	if (stmt->slice == 0 && loop_var_elem_type != InvalidOid)
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("FOREACH loop variable must not be of an array type")));

	/* Create an iterator to step through the array */
	array_iterator = array_create_iterator(arr, stmt->slice, NULL);

	/* Identify iterator result type */
	if (stmt->slice > 0)
	{
		/* When slicing, nominal type of result is same as array type */
		iterator_result_type = arrtype;
		iterator_result_typmod = arrtypmod;
	}
	else
	{
		/* Without slicing, results are individual array elements */
		iterator_result_type = ARR_ELEMTYPE(arr);
		iterator_result_typmod = arrtypmod;
	}

	/* Iterate over the array elements or slices */
	while (array_iterate(array_iterator, &value, &isnull))
	{
		found = true;			/* looped at least once */

		/* exec_assign_value and exec_stmts must run in the main context */
		MemoryContextSwitchTo(oldcontext);

		/* Assign current element/slice to the loop variable */
		exec_assign_value(estate, loop_var, value, isnull,
						  iterator_result_type, iterator_result_typmod);

		/* In slice case, value is temporary; must free it to avoid leakage */
		if (stmt->slice > 0)
			pfree(DatumGetPointer(value));

		/*
		 * Execute the statements
		 */
		rc = exec_stmts(estate, stmt->body);

		LOOP_RC_PROCESSING(stmt->label, break);

		MemoryContextSwitchTo(stmt_mcontext);
	}

	/* Restore memory context state */
	MemoryContextSwitchTo(oldcontext);
	pop_stmt_mcontext(estate);

	/* Release temporary memory, including the array value */
	MemoryContextReset(stmt_mcontext);

	/*
	 * Set the FOUND variable to indicate the result of executing the loop
	 * (namely, whether we looped one or more times). This must be set here so
	 * that it does not interfere with the value of the FOUND variable inside
	 * the loop processing itself.
	 */
	exec_set_found(estate, found);

	return rc;
}


/* ----------
 * exec_stmt_exit			Implements EXIT and CONTINUE
 *
 * This begins the process of exiting / restarting a loop.
 * ----------
 */
static int
exec_stmt_exit(PLiSQL_execstate * estate, PLiSQL_stmt_exit * stmt)
{
	/*
	 * If the exit / continue has a condition, evaluate it
	 */
	if (stmt->cond != NULL)
	{
		bool		value;
		bool		isnull;

		value = exec_eval_boolean(estate, stmt->cond, &isnull);
		exec_eval_cleanup(estate);
		if (isnull || value == false)
			return PLISQL_RC_OK;
	}

	estate->exitlabel = stmt->label;
	if (stmt->is_exit)
		return PLISQL_RC_EXIT;
	else
		return PLISQL_RC_CONTINUE;
}


/* ----------
 * exec_stmt_return			Evaluate an expression and start
 *					returning from the function.
 *
 * Note: The result may be in the eval_mcontext.  Therefore, we must not
 * do exec_eval_cleanup while unwinding the control stack.
 * ----------
 */
static int
exec_stmt_return(PLiSQL_execstate * estate, PLiSQL_stmt_return * stmt)
{
	/*
	 * If processing a set-returning PL/iSQL function, the final RETURN
	 * indicates that the function is finished producing tuples.  The rest of
	 * the work will be done at the top level.
	 */
	if (estate->retisset)
		return PLISQL_RC_RETURN;

	/* initialize for null result */
	estate->retval = (Datum) 0;
	estate->retisnull = true;
	estate->rettype = InvalidOid;
	estate->retpkgvar = false;

	/*
	 * Special case path when the RETURN expression is a simple variable
	 * reference; in particular, this path is always taken in functions with
	 * one or more OUT parameters.
	 *
	 * This special case is especially efficient for returning variables that
	 * have R/W expanded values: we can put the R/W pointer directly into
	 * estate->retval, leading to transferring the value to the caller's
	 * context cheaply.  If we went through exec_eval_expr we'd end up with a
	 * R/O pointer.  It's okay to skip MakeExpandedObjectReadOnly here since
	 * we know we won't need the variable's value within the function anymore.
	 */
	if (stmt->retvarno >= 0)
	{
		PLiSQL_datum *retvar;

		/*
		 * maybe a package var
		 */
		retvar = plisql_get_datum(estate, estate->datums[stmt->retvarno]);
		estate->retpkgvar = (OidIsValid(retvar->pkgoid));

		if (estate->func &&
			stmt->retvarno == estate->func->fn_ret_vardno)
		{
			/*
			 * assign stmt->expr expression value to the function returned
			 * variable
			 */
			exec_assign_expr(estate, retvar, stmt->expr);

			/* the return stmt is constructed combinding all OUT parameters and function return value */
			return exec_stmt_return(estate, (PLiSQL_stmt_return *)
									llast(estate->func->action->body));
		}

		/*
		 * When compile a function with out arguments and the return type is
		 * not VOIDOID, build a RETURN statement which combines all OUT
		 * parameters and function return value, and put it as the last
		 * statement of function body. If there is no explicit RETURN statement
		 * in function body, raise error.
		 */
		if (estate->func &&
			stmt->retvarno != estate->func->fn_ret_vardno &&
			estate->func->fn_no_return)
		{
			estate->err_text = NULL;
			ereport(ERROR,
					(errcode(ERRCODE_S_R_E_FUNCTION_EXECUTED_NO_RETURN_STATEMENT),
					 errmsg("Function returned without value")));
		}

		switch (retvar->dtype)
		{
			case PLISQL_DTYPE_PROMISE:
				/* fulfill promise if needed, then handle like regular var */
				plisql_fulfill_promise(estate, (PLiSQL_var *) retvar);

				pg_fallthrough;

			case PLISQL_DTYPE_VAR:
				{
					PLiSQL_var *var = (PLiSQL_var *) retvar;

					/*
					 * A collection variable's storage holds an expanded
					 * COLLECTION, but the declared result type is elem[], so
					 * the value must be flattened before it leaves as a
					 * SQL-visible result.  Handing the expanded object out
					 * raw makes array code read it as an ExpandedArrayHeader.
					 *
					 * This is the RETURN half of the same two-path contract
					 * the Param sites implement; it is here rather than
					 * deferred because migrating storage (site 2) is what
					 * makes it reachable.
					 */
					/*
					 * The declared result type is elem[], so a collection
					 * variable returns its densified cache.  Make it current
					 * first: indexed assignment leaves it stale deliberately.
					 */
					plisql_var_collection_flatten_sql(estate, var);

					estate->retval = var->value;
					estate->retisnull = var->isnull;
					estate->rettype = var->datatype->typoid;

					/*
					 * A PLiSQL_var could not be of composite type, so
					 * conversion must fail if retistuple.  We throw a custom
					 * error mainly for consistency with historical behavior.
					 * For the same reason, we don't throw error if the result
					 * is NULL.  (Note that plisql_exec_trigger assumes that
					 * any non-null result has been verified to be composite.)
					 */
					if (estate->retistuple && !estate->retisnull)
						ereport(ERROR,
								(errcode(ERRCODE_DATATYPE_MISMATCH),
								 errmsg("cannot return non-composite value from function returning composite type")));
				}
				break;

			case PLISQL_DTYPE_ROW:
			case PLISQL_DTYPE_REC:
				{
					/* exec_eval_datum can handle these cases */
					int32		rettypmod;

					exec_eval_datum(estate,
									retvar,
									&estate->rettype,
									&rettypmod,
									&estate->retval,
									&estate->retisnull);
				}
				break;

			/*
			 * there may return a package.var.id, handle it specially.
			 */
			case PLISQL_DTYPE_RECFIELD:
				{
					int32		rettypmod;

					exec_eval_datum(estate,
									retvar,
									&estate->rettype,
									&rettypmod,
									&estate->retval,
									&estate->retisnull);
				}
				break;

			case PLISQL_DTYPE_EXCEPTION:
				/*
				 * Exception variables - nothing to do
				 */
				break;



			default:
				elog(ERROR, "unrecognized dtype: %d", retvar->dtype);
		}

		return PLISQL_RC_RETURN;
	}

	if (stmt->expr != NULL)
	{
		int32		rettypmod;

		estate->retval = exec_eval_expr(estate, stmt->expr,
										&(estate->retisnull),
										&(estate->rettype),
										&rettypmod);

		/*
		 * As in the DTYPE_VAR case above, throw a custom error if a non-null,
		 * non-composite value is returned in a function returning tuple.
		 */
		if (estate->retistuple && !estate->retisnull &&
			!type_is_rowtype(estate->rettype))
			ereport(ERROR,
					(errcode(ERRCODE_DATATYPE_MISMATCH),
					 errmsg("cannot return non-composite value from function returning composite type")));

		return PLISQL_RC_RETURN;
	}

	/*
	 * Special hack for function returning VOID: instead of NULL, return a
	 * non-null VOID value.  This is of dubious importance but is kept for
	 * backwards compatibility.  We don't do it for procedures, though.
	 */
	if (estate->fn_rettype == VOIDOID &&
		estate->func->fn_prokind != PROKIND_PROCEDURE)
	{
		estate->retval = (Datum) 0;
		estate->retisnull = false;
		estate->rettype = VOIDOID;
	}

	return PLISQL_RC_RETURN;
}

/* ----------
 * exec_stmt_return_next		Evaluate an expression and add it to the
 *								list of tuples returned by the current
 *								SRF.
 * ----------
 */
static int
exec_stmt_return_next(PLiSQL_execstate * estate,
					  PLiSQL_stmt_return_next * stmt)
{
	TupleDesc	tupdesc;
	int			natts;
	HeapTuple	tuple;
	MemoryContext oldcontext;

	if (!estate->retisset)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("cannot use RETURN NEXT in a non-SETOF function")));

	if (estate->tuple_store == NULL)
		exec_init_tuple_store(estate);

	/* tuple_store_desc will be filled by exec_init_tuple_store */
	tupdesc = estate->tuple_store_desc;
	natts = tupdesc->natts;

	/*
	 * Special case path when the RETURN NEXT expression is a simple variable
	 * reference; in particular, this path is always taken in functions with
	 * one or more OUT parameters.
	 *
	 * Unlike exec_stmt_return, there's no special win here for R/W expanded
	 * values, since they'll have to get flattened to go into the tuplestore.
	 * Indeed, we'd better make them R/O to avoid any risk of the casting step
	 * changing them in-place.
	 */
	if (stmt->retvarno >= 0)
	{
		PLiSQL_datum *retvar;

		retvar = plisql_get_datum(estate, estate->datums[stmt->retvarno]);

		switch (retvar->dtype)
		{
			case PLISQL_DTYPE_PROMISE:
				/* fulfill promise if needed, then handle like regular var */
				plisql_fulfill_promise(estate, (PLiSQL_var *) retvar);

				pg_fallthrough;

			case PLISQL_DTYPE_VAR:
				{
					PLiSQL_var *var = (PLiSQL_var *) retvar;
					Datum		retval;
					bool		isNull;
					Form_pg_attribute attr;

					/*
					 * Reads var->value directly, so a collection variable's
					 * elem[] cache has to be current first -- indexed
					 * assignment leaves it stale on purpose.
					 */
					plisql_var_collection_flatten_sql(estate, var);

					retval = var->value;
					isNull = var->isnull;

					if (natts != 1)
						ereport(ERROR,
								(errcode(ERRCODE_DATATYPE_MISMATCH),
								 errmsg("wrong result type supplied in RETURN NEXT")));

					/* let's be very paranoid about the cast step */
					retval = MakeExpandedObjectReadOnly(retval,
														isNull,
														var->datatype->typlen);

					/* coerce type if needed */
					attr = TupleDescAttr(tupdesc, 0);
					retval = exec_cast_value(estate,
											 retval,
											 &isNull,
											 var->datatype->typoid,
											 var->datatype->atttypmod,
											 attr->atttypid,
											 attr->atttypmod);

					tuplestore_putvalues(estate->tuple_store, tupdesc,
										 &retval, &isNull);
				}
				break;

			case PLISQL_DTYPE_REC:
				{
					PLiSQL_rec *rec = (PLiSQL_rec *) retvar;
					TupleDesc	rec_tupdesc;
					TupleConversionMap *tupmap;

					/* If rec is null, try to convert it to a row of nulls */
					if (rec->erh == NULL)
						instantiate_empty_record_variable(estate, rec);
					if (ExpandedRecordIsEmpty(rec->erh))
						deconstruct_expanded_record(rec->erh);

					/* Use eval_mcontext for tuple conversion work */
					oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));
					rec_tupdesc = expanded_record_get_tupdesc(rec->erh);
					tupmap = convert_tuples_by_position(rec_tupdesc,
														tupdesc,
														gettext_noop("wrong record type supplied in RETURN NEXT"));
					tuple = expanded_record_get_tuple(rec->erh);
					if (tupmap)
						tuple = execute_attr_map_tuple(tuple, tupmap);
					tuplestore_puttuple(estate->tuple_store, tuple);
					MemoryContextSwitchTo(oldcontext);
				}
				break;

			case PLISQL_DTYPE_ROW:
				{
					PLiSQL_row *row = (PLiSQL_row *) retvar;

					/* We get here if there are multiple OUT parameters */

					/* Use eval_mcontext for tuple conversion work */
					oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));
					tuple = make_tuple_from_row(estate, row, tupdesc);
					if (tuple == NULL)	/* should not happen */
						ereport(ERROR,
								(errcode(ERRCODE_DATATYPE_MISMATCH),
								 errmsg("wrong record type supplied in RETURN NEXT")));
					tuplestore_puttuple(estate->tuple_store, tuple);
					MemoryContextSwitchTo(oldcontext);
				}
				break;

			case PLISQL_DTYPE_PACKAGE_DATUM:
				elog(ERROR, "doesn't support");
				break;

			case PLISQL_DTYPE_EXCEPTION:
				/*
				 * Exception variables - nothing to do
				 */
				break;



			default:
				elog(ERROR, "unrecognized dtype: %d", retvar->dtype);
				break;
		}
	}
	else if (stmt->expr)
	{
		Datum		retval;
		bool		isNull;
		Oid			rettype;
		int32		rettypmod;

		retval = exec_eval_expr(estate,
								stmt->expr,
								&isNull,
								&rettype,
								&rettypmod);

		if (estate->retistuple)
		{
			/* Expression should be of RECORD or composite type */
			if (!isNull)
			{
				HeapTupleData tmptup;
				TupleDesc	retvaldesc;
				TupleConversionMap *tupmap;

				if (!type_is_rowtype(rettype))
					ereport(ERROR,
							(errcode(ERRCODE_DATATYPE_MISMATCH),
							 errmsg("cannot return non-composite value from function returning composite type")));

				/* Use eval_mcontext for tuple conversion work */
				oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));
				retvaldesc = deconstruct_composite_datum(retval, &tmptup);
				tuple = &tmptup;
				tupmap = convert_tuples_by_position(retvaldesc, tupdesc,
													gettext_noop("returned record type does not match expected record type"));
				if (tupmap)
					tuple = execute_attr_map_tuple(tuple, tupmap);
				tuplestore_puttuple(estate->tuple_store, tuple);
				ReleaseTupleDesc(retvaldesc);
				MemoryContextSwitchTo(oldcontext);
			}
			else
			{
				/* Composite NULL --- store a row of nulls */
				Datum	   *nulldatums;
				bool	   *nullflags;

				nulldatums = (Datum *)
					eval_mcontext_alloc0(estate, natts * sizeof(Datum));
				nullflags = (bool *)
					eval_mcontext_alloc(estate, natts * sizeof(bool));
				memset(nullflags, true, natts * sizeof(bool));
				tuplestore_putvalues(estate->tuple_store, tupdesc,
									 nulldatums, nullflags);
			}
		}
		else
		{
			Form_pg_attribute attr;

			/* Simple scalar result */
			if (natts != 1)
				ereport(ERROR,
						(errcode(ERRCODE_DATATYPE_MISMATCH),
						 errmsg("wrong result type supplied in RETURN NEXT")));

			/* coerce type if needed */
			attr = TupleDescAttr(tupdesc, 0);
			retval = exec_cast_value(estate,
									 retval,
									 &isNull,
									 rettype,
									 rettypmod,
									 attr->atttypid,
									 attr->atttypmod);

			tuplestore_putvalues(estate->tuple_store, tupdesc,
								 &retval, &isNull);
		}
	}
	else
	{
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("RETURN NEXT must have a parameter")));
	}

	exec_eval_cleanup(estate);

	return PLISQL_RC_OK;
}

/* ----------
 * exec_stmt_return_query		Evaluate a query and add it to the
 *								list of tuples returned by the current
 *								SRF.
 * ----------
 */
static int
exec_stmt_return_query(PLiSQL_execstate * estate,
					   PLiSQL_stmt_return_query * stmt)
{
	int64		tcount;
	DestReceiver *treceiver;
	int			rc;
	uint64		processed;
	MemoryContext stmt_mcontext = get_stmt_mcontext(estate);
	MemoryContext oldcontext;

	if (!estate->retisset)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("cannot use RETURN QUERY in a non-SETOF function")));

	if (estate->tuple_store == NULL)
		exec_init_tuple_store(estate);
	/* There might be some tuples in the tuplestore already */
	tcount = tuplestore_tuple_count(estate->tuple_store);

	/*
	 * Set up DestReceiver to transfer results directly to tuplestore,
	 * converting rowtype if necessary.  DestReceiver lives in mcontext.
	 */
	oldcontext = MemoryContextSwitchTo(stmt_mcontext);
	treceiver = CreateDestReceiver(DestTuplestore);
	SetTuplestoreDestReceiverParams(treceiver,
									estate->tuple_store,
									estate->tuple_store_cxt,
									false,
									estate->tuple_store_desc,
									gettext_noop("structure of query does not match function result type"));
	MemoryContextSwitchTo(oldcontext);

	if (stmt->query != NULL)
	{
		/* static query */
		PLiSQL_expr *expr = stmt->query;
		ParamListInfo paramLI;
		SPIExecuteOptions options;

		/*
		 * On the first call for this expression generate the plan.
		 */
		if (expr->plan == NULL)
			exec_prepare_plan(estate, expr, CURSOR_OPT_PARALLEL_OK);

		/*
		 * Set up ParamListInfo to pass to executor
		 */
		paramLI = setup_param_list(estate, expr);

		/*
		 * Execute the query
		 */
		memset(&options, 0, sizeof(options));
		options.params = paramLI;
		options.read_only = estate->readonly_func;
		options.must_return_tuples = true;
		options.dest = treceiver;

		rc = SPI_execute_plan_extended(expr->plan, &options);
		if (rc < 0)
			elog(ERROR, "SPI_execute_plan_extended failed executing query \"%s\": %s",
				 expr->query, SPI_result_code_string(rc));
	}
	else
	{
		/* RETURN QUERY EXECUTE */
		Datum		query;
		bool		isnull;
		Oid			restype;
		int32		restypmod;
		char	   *querystr;
		SPIExecuteOptions options;

		/*
		 * Evaluate the string expression after the EXECUTE keyword. Its
		 * result is the querystring we have to execute.
		 */
		Assert(stmt->dynquery != NULL);
		query = exec_eval_expr(estate, stmt->dynquery,
							   &isnull, &restype, &restypmod);
		if (isnull)
			ereport(ERROR,
					(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
					 errmsg("query string argument of EXECUTE is null")));

		/* Get the C-String representation */
		querystr = convert_value_to_string(estate, query, restype);

		/* copy it into the stmt_mcontext before we clean up */
		querystr = MemoryContextStrdup(stmt_mcontext, querystr);

		exec_eval_cleanup(estate);

		forward_oraparam_stack();

		/* Execute query, passing params if necessary */
		memset(&options, 0, sizeof(options));
		options.params = exec_eval_using_params(estate,
												stmt->params);
		options.read_only = estate->readonly_func;
		options.must_return_tuples = true;
		options.dest = treceiver;

		rc = SPI_execute_extended(querystr, &options);
		if (rc < 0)
			elog(ERROR, "SPI_execute_extended failed executing query \"%s\": %s",
				 querystr, SPI_result_code_string(rc));

		backward_oraparam_stack();
	}

	/* Clean up */
	treceiver->rDestroy(treceiver);
	exec_eval_cleanup(estate);
	MemoryContextReset(stmt_mcontext);

	/* Count how many tuples we got */
	processed = tuplestore_tuple_count(estate->tuple_store) - tcount;

	estate->eval_processed = processed;
	exec_set_found(estate, processed != 0);

	return PLISQL_RC_OK;
}

static void
exec_init_tuple_store(PLiSQL_execstate * estate)
{
	ReturnSetInfo *rsi = estate->rsi;
	MemoryContext oldcxt;
	ResourceOwner oldowner;

	/*
	 * Check caller can handle a set result in the way we want
	 */
	if (!rsi || !IsA(rsi, ReturnSetInfo))
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("set-valued function called in context that cannot accept a set")));

	if (!(rsi->allowedModes & SFRM_Materialize) ||
		rsi->expectedDesc == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("materialize mode required, but it is not allowed in this context")));

	/*
	 * Switch to the right memory context and resource owner for storing the
	 * tuplestore for return set. If we're within a subtransaction opened for
	 * an exception-block, for example, we must still create the tuplestore in
	 * the resource owner that was active when this function was entered, and
	 * not in the subtransaction resource owner.
	 */
	oldcxt = MemoryContextSwitchTo(estate->tuple_store_cxt);
	oldowner = CurrentResourceOwner;
	CurrentResourceOwner = estate->tuple_store_owner;

	estate->tuple_store =
		tuplestore_begin_heap(rsi->allowedModes & SFRM_Materialize_Random,
							  false, work_mem);

	CurrentResourceOwner = oldowner;
	MemoryContextSwitchTo(oldcxt);

	estate->tuple_store_desc = rsi->expectedDesc;
}

#define SET_RAISE_OPTION_TEXT(opt, name) \
do { \
	if (opt) \
		ereport(ERROR, \
				(errcode(ERRCODE_SYNTAX_ERROR), \
				 errmsg("RAISE option already specified: %s", \
						name))); \
	opt = MemoryContextStrdup(stmt_mcontext, extval); \
} while (0)

/* ----------
 * exec_stmt_raise			Build a message and throw it with elog()
 * ----------
 */
static int
exec_stmt_raise(PLiSQL_execstate * estate, PLiSQL_stmt_raise * stmt)
{
	int			err_code = 0;
	char	   *condname = NULL;
	char	   *err_message = NULL;
	char	   *err_detail = NULL;
	char	   *err_hint = NULL;
	char	   *err_column = NULL;
	char	   *err_constraint = NULL;
	char	   *err_datatype = NULL;
	char	   *err_table = NULL;
	char	   *err_schema = NULL;
	MemoryContext stmt_mcontext;
	ListCell   *lc;

	/* RAISE with no parameters: re-throw current exception */
	if (stmt->condname == NULL && stmt->message == NULL &&
		stmt->options == NIL && stmt->exception_var == NULL)
	{
		if (estate->cur_error != NULL)
			ReThrowError(estate->cur_error);
		/* oops, we're not inside a handler */
		ereport(ERROR,
				(errcode(ERRCODE_STACKED_DIAGNOSTICS_ACCESSED_WITHOUT_ACTIVE_HANDLER),
				 errmsg("RAISE without parameters cannot be used outside an exception handler")));
	}

	/* We'll need to accumulate the various strings in stmt_mcontext */
	stmt_mcontext = get_stmt_mcontext(estate);

	/* Check for user-defined exception variable */
	if (stmt->exception_var)
	{
		PLiSQL_exception_var *exc = stmt->exception_var;

		/* Use the exception's sqlcode */
		err_code = exc->sqlcode;
		condname = MemoryContextStrdup(stmt_mcontext, exc->refname);

		/* If no custom message, use Oracle default */
		if (!stmt->message && stmt->options == NIL)
			err_message = MemoryContextStrdup(stmt_mcontext,
												 "User-Defined Exception");
	}
	else if (stmt->condname)
	{
		err_code = plisql_recognize_err_condition(stmt->condname, true);
		condname = MemoryContextStrdup(stmt_mcontext, stmt->condname);
	}

	if (stmt->message)
	{
		StringInfoData ds;
		ListCell   *current_param;
		char	   *cp;
		MemoryContext oldcontext;

		/* build string in stmt_mcontext */
		oldcontext = MemoryContextSwitchTo(stmt_mcontext);
		initStringInfo(&ds);
		MemoryContextSwitchTo(oldcontext);

		current_param = list_head(stmt->params);

		for (cp = stmt->message; *cp; cp++)
		{
			/*
			 * Occurrences of a single % are replaced by the next parameter's
			 * external representation. Double %'s are converted to one %.
			 */
			if (cp[0] == '%')
			{
				Oid			paramtypeid;
				int32		paramtypmod;
				Datum		paramvalue;
				bool		paramisnull;
				char	   *extval;

				if (cp[1] == '%')
				{
					appendStringInfoChar(&ds, '%');
					cp++;
					continue;
				}

				/* should have been checked at compile time */
				if (current_param == NULL)
					elog(ERROR, "unexpected RAISE parameter list length");

				paramvalue = exec_eval_expr(estate,
											(PLiSQL_expr *) lfirst(current_param),
											&paramisnull,
											&paramtypeid,
											&paramtypmod);

				if (paramisnull)
					extval = "<NULL>";
				else
					extval = convert_value_to_string(estate,
													 paramvalue,
													 paramtypeid);
				appendStringInfoString(&ds, extval);
				current_param = lnext(stmt->params, current_param);
				exec_eval_cleanup(estate);
			}
			else
				appendStringInfoChar(&ds, cp[0]);
		}

		/* should have been checked at compile time */
		if (current_param != NULL)
			elog(ERROR, "unexpected RAISE parameter list length");

		err_message = ds.data;
	}

	foreach(lc, stmt->options)
	{
		PLiSQL_raise_option *opt = (PLiSQL_raise_option *) lfirst(lc);
		Datum		optionvalue;
		bool		optionisnull;
		Oid			optiontypeid;
		int32		optiontypmod;
		char	   *extval;

		optionvalue = exec_eval_expr(estate, opt->expr,
									 &optionisnull,
									 &optiontypeid,
									 &optiontypmod);
		if (optionisnull)
			ereport(ERROR,
					(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
					 errmsg("RAISE statement option cannot be null")));

		extval = convert_value_to_string(estate, optionvalue, optiontypeid);

		switch (opt->opt_type)
		{
			case PLISQL_RAISEOPTION_ERRCODE:
				if (err_code)
					ereport(ERROR,
							(errcode(ERRCODE_SYNTAX_ERROR),
							 errmsg("RAISE option already specified: %s",
									"ERRCODE")));
				err_code = plisql_recognize_err_condition(extval, true);
				condname = MemoryContextStrdup(stmt_mcontext, extval);
				break;
			case PLISQL_RAISEOPTION_MESSAGE:
				SET_RAISE_OPTION_TEXT(err_message, "MESSAGE");
				break;
			case PLISQL_RAISEOPTION_DETAIL:
				SET_RAISE_OPTION_TEXT(err_detail, "DETAIL");
				break;
			case PLISQL_RAISEOPTION_HINT:
				SET_RAISE_OPTION_TEXT(err_hint, "HINT");
				break;
			case PLISQL_RAISEOPTION_COLUMN:
				SET_RAISE_OPTION_TEXT(err_column, "COLUMN");
				break;
			case PLISQL_RAISEOPTION_CONSTRAINT:
				SET_RAISE_OPTION_TEXT(err_constraint, "CONSTRAINT");
				break;
			case PLISQL_RAISEOPTION_DATATYPE:
				SET_RAISE_OPTION_TEXT(err_datatype, "DATATYPE");
				break;
			case PLISQL_RAISEOPTION_TABLE:
				SET_RAISE_OPTION_TEXT(err_table, "TABLE");
				break;
			case PLISQL_RAISEOPTION_SCHEMA:
				SET_RAISE_OPTION_TEXT(err_schema, "SCHEMA");
				break;
			default:
				elog(ERROR, "unrecognized raise option: %d", opt->opt_type);
		}

		exec_eval_cleanup(estate);
	}

	/* Default code if nothing specified */
	if (err_code == 0 && stmt->elog_level >= ERROR)
		err_code = ERRCODE_RAISE_EXCEPTION;

	/* Default error message if nothing specified */
	if (err_message == NULL)
	{
		if (condname)
		{
			err_message = condname;
			condname = NULL;
		}
		else
			err_message = MemoryContextStrdup(stmt_mcontext,
											  unpack_sql_state(err_code));
	}

	/*
	 * Throw the error (may or may not come back)
	 */
	ereport(stmt->elog_level,
			(err_code ? errcode(err_code) : 0,
			 errmsg_internal("%s", err_message),
			 (err_detail != NULL) ? errdetail_internal("%s", err_detail) : 0,
			 (err_hint != NULL) ? errhint("%s", err_hint) : 0,
			 (err_column != NULL) ?
			 err_generic_string(PG_DIAG_COLUMN_NAME, err_column) : 0,
			 (err_constraint != NULL) ?
			 err_generic_string(PG_DIAG_CONSTRAINT_NAME, err_constraint) : 0,
			 (err_datatype != NULL) ?
			 err_generic_string(PG_DIAG_DATATYPE_NAME, err_datatype) : 0,
			 (err_table != NULL) ?
			 err_generic_string(PG_DIAG_TABLE_NAME, err_table) : 0,
			 (err_schema != NULL) ?
			 err_generic_string(PG_DIAG_SCHEMA_NAME, err_schema) : 0));

	/* Clean up transient strings */
	MemoryContextReset(stmt_mcontext);

	return PLISQL_RC_OK;
}

/* ----------
 * exec_stmt_assert			Assert statement
 * ----------
 */
static int
exec_stmt_assert(PLiSQL_execstate * estate, PLiSQL_stmt_assert * stmt)
{
	bool		value;
	bool		isnull;

	/* do nothing when asserts are not enabled */
	if (!plisql_check_asserts)
		return PLISQL_RC_OK;

	value = exec_eval_boolean(estate, stmt->cond, &isnull);
	exec_eval_cleanup(estate);

	if (isnull || !value)
	{
		char	   *message = NULL;

		if (stmt->message != NULL)
		{
			Datum		val;
			Oid			typeid;
			int32		typmod;

			val = exec_eval_expr(estate, stmt->message,
								 &isnull, &typeid, &typmod);
			if (!isnull)
				message = convert_value_to_string(estate, val, typeid);
			/* we mustn't do exec_eval_cleanup here */
		}

		ereport(ERROR,
				(errcode(ERRCODE_ASSERT_FAILURE),
				 message ? errmsg_internal("%s", message) :
				 errmsg("assertion failed")));
	}

	return PLISQL_RC_OK;
}

/* ----------
 * Initialize a mostly empty execution state
 * ----------
 */
static void
plisql_estate_setup(PLiSQL_execstate * estate,
					PLiSQL_function * func,
					ReturnSetInfo *rsi,
					EState *simple_eval_estate,
					ResourceOwner simple_eval_resowner)
{
	HASHCTL		ctl;

	/* this link will be restored at exit from plisql_call_handler */
	func->cur_estate = estate;

	estate->func = func;
	estate->trigdata = NULL;
	estate->evtrigdata = NULL;

	estate->retval = (Datum) 0;
	estate->retisnull = true;
	estate->rettype = InvalidOid;

	estate->retpkgvar = false;

	estate->fn_rettype = func->fn_rettype;
	estate->retistuple = func->fn_retistuple;
	estate->retisset = func->fn_retset;

	estate->readonly_func = func->fn_readonly;
	estate->atomic = true;

	estate->exitlabel = NULL;
	estate->cur_error = NULL;

	estate->tuple_store = NULL;
	estate->tuple_store_desc = NULL;
	if (rsi)
	{
		estate->tuple_store_cxt = rsi->econtext->ecxt_per_query_memory;
		estate->tuple_store_owner = CurrentResourceOwner;
	}
	else
	{
		estate->tuple_store_cxt = NULL;
		estate->tuple_store_owner = NULL;
	}
	estate->rsi = rsi;

	estate->found_varno = func->found_varno;
	estate->ndatums = func->ndatums;
	estate->datums = NULL;
	/* the datums array will be filled by copy_plisql_datums() */
	estate->datum_context = CurrentMemoryContext;

	/* initialize our ParamListInfo with appropriate hook functions */
	estate->paramLI = makeParamList(0);
	estate->paramLI->paramFetch = plisql_param_fetch;
	estate->paramLI->paramFetchArg = estate;
	estate->paramLI->paramCompile = plisql_param_compile;
	estate->paramLI->paramCompileArg = NULL;	/* not needed */
	estate->paramLI->parserSetup = (ParserSetupHook) plisql_parser_setup;
	estate->paramLI->parserSetupArg = NULL; /* filled during use */
	estate->paramLI->numParams = estate->ndatums;
	estate->paramLI->outparamSetup = (OutParamSetupHook) plisql_out_param_setup;
	estate->paramLI->paramnames = NULL;


	/* Create the session-wide cast-expression hash if we didn't already */
	if (cast_expr_hash == NULL)
	{
		ctl.keysize = sizeof(plisql_CastHashKey);
		ctl.entrysize = sizeof(plisql_CastExprHashEntry);
		cast_expr_hash = hash_create("PLiSQL cast expressions",
									 16,	/* start small and extend */
									 &ctl,
									 HASH_ELEM | HASH_BLOBS);
	}

	/* set up for use of appropriate simple-expression EState and cast hash */
	if (simple_eval_estate)
	{
		estate->simple_eval_estate = simple_eval_estate;
		/* Private cast hash just lives in function's main context */
		ctl.keysize = sizeof(plisql_CastHashKey);
		ctl.entrysize = sizeof(plisql_CastHashEntry);
		ctl.hcxt = CurrentMemoryContext;
		estate->cast_hash = hash_create("PLiSQL private cast cache",
										16, /* start small and extend */
										&ctl,
										HASH_ELEM | HASH_BLOBS | HASH_CONTEXT);
	}
	else
	{
		estate->simple_eval_estate = shared_simple_eval_estate;
		/* Create the session-wide cast-info hash table if we didn't already */
		if (shared_cast_hash == NULL)
		{
			ctl.keysize = sizeof(plisql_CastHashKey);
			ctl.entrysize = sizeof(plisql_CastHashEntry);
			shared_cast_hash = hash_create("PLiSQL cast cache",
										   16,	/* start small and extend */
										   &ctl,
										   HASH_ELEM | HASH_BLOBS);
		}
		estate->cast_hash = shared_cast_hash;
	}
	/* likewise for the simple-expression resource owner */
	if (simple_eval_resowner)
		estate->simple_eval_resowner = simple_eval_resowner;
	else
		estate->simple_eval_resowner = shared_simple_eval_resowner;

	/* if there's a procedure resowner, it'll be filled in later */
	estate->procedure_resowner = NULL;

	/*
	 * We start with no stmt_mcontext; one will be created only if needed.
	 * That context will be a direct child of the function's main execution
	 * context.  Additional stmt_mcontexts might be created as children of it.
	 */
	estate->stmt_mcontext = NULL;
	estate->stmt_mcontext_parent = CurrentMemoryContext;

	estate->eval_tuptable = NULL;
	estate->eval_processed = 0;
	estate->eval_econtext = NULL;

	estate->err_stmt = NULL;
	estate->err_var = NULL;
	estate->err_text = NULL;

	estate->plugin_info = NULL;

	/*
	 * Create an EState and ExprContext for evaluation of simple expressions.
	 */
	plisql_create_econtext(estate);

	/*
	 * Let the plugin, if any, see this function before we initialize local
	 * PL/iSQL variables.  Note that we also give the plugin a few function
	 * pointers, so it can call back into PL/iSQL for doing things like
	 * variable assignments and stack traces.
	 */
	if (*plisql_plugin_ptr)
	{
		(*plisql_plugin_ptr)->error_callback = plisql_exec_error_callback;
		(*plisql_plugin_ptr)->assign_expr = exec_assign_expr;
		(*plisql_plugin_ptr)->assign_value = exec_assign_value;
		(*plisql_plugin_ptr)->eval_datum = exec_eval_datum;
		(*plisql_plugin_ptr)->cast_value = exec_cast_value;

		if ((*plisql_plugin_ptr)->func_setup)
			((*plisql_plugin_ptr)->func_setup) (estate, func);
	}
}

/* ----------
 * Release temporary memory used by expression/subselect evaluation
 *
 * NB: the result of the evaluation is no longer valid after this is done,
 * unless it is a pass-by-value datatype.
 * ----------
 */
static void
exec_eval_cleanup(PLiSQL_execstate * estate)
{
	/* Clear result of a full SPI_execute */
	if (estate->eval_tuptable != NULL)
		SPI_freetuptable(estate->eval_tuptable);
	estate->eval_tuptable = NULL;

	/*
	 * Clear result of exec_eval_simple_expr (but keep the econtext).  This
	 * also clears any short-lived allocations done via get_eval_mcontext.
	 */
	if (estate->eval_econtext != NULL)
		ResetExprContext(estate->eval_econtext);
}


/* ----------
 * Generate a prepared plan
 *
 * CAUTION: it is possible for this function to throw an error after it has
 * built a SPIPlan and saved it in expr->plan.  Therefore, be wary of doing
 * additional things contingent on expr->plan being NULL.  That is, given
 * code like
 *
 *	if (query->plan == NULL)
 *	{
 *		// okay to put setup code here
 *		exec_prepare_plan(estate, query, ...);
 *		// NOT okay to put more logic here
 *	}
 *
 * extra steps at the end are unsafe because they will not be executed when
 * re-executing the calling statement, if exec_prepare_plan failed the first
 * time.  This is annoyingly error-prone, but the alternatives are worse.
 * ----------
 */
static void
exec_prepare_plan(PLiSQL_execstate * estate,
				  PLiSQL_expr * expr, int cursorOptions)
{
	SPIPlanPtr	plan;
	SPIPrepareOptions options;

	/*
	 * Generate and save the plan
	 */
	memset(&options, 0, sizeof(options));
	options.parserSetup = (ParserSetupHook) plisql_parser_setup;
	options.parserSetupArg = expr;
	options.parseMode = expr->parseMode;
	options.cursorOptions = cursorOptions;
	plan = SPI_prepare_extended(expr->query, &options);
	if (plan == NULL)
		elog(ERROR, "SPI_prepare_extended failed for \"%s\": %s",
			 expr->query, SPI_result_code_string(SPI_result));

	SPI_keepplan(plan);
	expr->plan = plan;

	/* Check to see if it's a simple expression */
	exec_simple_check_plan(estate, expr);
}


/* ----------
 * exec_stmt_execsql			Execute an SQL statement (possibly with INTO).
 *
 * Note: some callers rely on this not touching stmt_mcontext.  If it ever
 * needs to use that, fix those callers to push/pop stmt_mcontext.
 * ----------
 */
static int
exec_stmt_execsql(PLiSQL_execstate * estate,
				  PLiSQL_stmt_execsql * stmt)
{
	ParamListInfo paramLI;
	long		tcount;
	int			rc;
	PLiSQL_expr *expr = stmt->sqlstmt;
	int			too_many_rows_level = 0;
	bool		package_arg_row = stmt->into &&
		stmt->target->dtype == PLISQL_DTYPE_ROW &&
		OidIsValid(stmt->target->pkgoid);

	if (plisql_extra_errors & PLISQL_XCHECK_TOOMANYROWS)
		too_many_rows_level = ERROR;
	else if (plisql_extra_warnings & PLISQL_XCHECK_TOOMANYROWS)
		too_many_rows_level = WARNING;

	/*
	 * On the first call for this statement generate the plan, and detect
	 * whether the statement is INSERT/UPDATE/DELETE/MERGE
	 */
	if (expr->plan == NULL)
		exec_prepare_plan(estate, expr, CURSOR_OPT_PARALLEL_OK);

	if (!stmt->mod_stmt_set)
	{
		ListCell   *l;

		stmt->mod_stmt = false;
		foreach(l, SPI_plan_get_plan_sources(expr->plan))
		{
			CachedPlanSource *plansource = (CachedPlanSource *) lfirst(l);

			/*
			 * We could look at the raw_parse_tree, but it seems simpler to
			 * check the command tag.  Note we should *not* look at the Query
			 * tree(s), since those are the result of rewriting and could be
			 * stale, or could have been transmogrified into something else
			 * entirely.
			 */

			if (plansource->commandTag == CMDTAG_INSERT ||
				plansource->commandTag == CMDTAG_UPDATE ||
				plansource->commandTag == CMDTAG_DELETE ||
				plansource->commandTag == CMDTAG_MERGE)
			{
				stmt->mod_stmt = true;
				break;
			}
		}
		stmt->mod_stmt_set = true;
	}

	/*
	 * Some users write "SELECT expr INTO var" instead of "var := expr".  If
	 * the expression is simple and the INTO target is a single variable, we
	 * can bypass SPI and call ExecEvalExpr() directly.  (exec_eval_expr would
	 * actually work for non-simple expressions too, but such an expression
	 * might return more or less than one row, complicating matters greatly.
	 * The potential performance win is small if it's non-simple, and any
	 * errors we might issue would likely look different, so avoid using this
	 * code path for non-simple cases.)  A package cursor's argument row
	 * uses the package's datum indexes, so it also needs the general path.
	 */
	if (expr->expr_simple_expr && stmt->into && !package_arg_row)
	{
		PLiSQL_datum *target = estate->datums[stmt->target->dno];

		if (target->dtype == PLISQL_DTYPE_ROW)
		{
			PLiSQL_row *row = (PLiSQL_row *) target;

			if (row->nfields == 1)
			{
				ErrorContextCallback plerrcontext;
				Datum		value;
				bool		isnull;
				Oid			valtype;
				int32		valtypmod;

				/*
				 * Setup error traceback support for ereport().  This is so
				 * that error reports for the expression will look similar
				 * whether or not we take this code path.
				 */
				plerrcontext.callback = plisql_execsql_error_callback;
				plerrcontext.arg = expr;
				plerrcontext.previous = error_context_stack;
				error_context_stack = &plerrcontext;

				/* If first time through, create a plan for this expression */
				if (expr->plan == NULL)
					exec_prepare_plan(estate, expr, 0);

				/* And evaluate the expression */
				value = exec_eval_expr(estate, expr,
									   &isnull, &valtype, &valtypmod);

				/*
				 * Pop the error context stack: the code below would not use
				 * SPI's error handling during the assignment step.
				 */
				error_context_stack = plerrcontext.previous;

				/* Assign the result to the INTO target */
				exec_assign_value(estate, estate->datums[row->varnos[0]],
								  value, isnull, valtype, valtypmod);
				exec_eval_cleanup(estate);

				/*
				 * We must duplicate the other effects of the code below, as
				 * well.  We know that exactly one row was returned, so it
				 * doesn't matter whether the INTO was STRICT or not.
				 */
				exec_set_found(estate, true);
				estate->eval_processed = 1;

				return PLISQL_RC_OK;
			}
		}
	}

	/*
	 * Set up ParamListInfo to pass to executor
	 */
	paramLI = setup_param_list(estate, expr);

	/*
	 * If we have INTO, then we only need one row back ... but if we have INTO
	 * STRICT or extra check too_many_rows, ask for two rows, so that we can
	 * verify the statement returns only one.  INSERT/UPDATE/DELETE/MERGE are
	 * always treated strictly. Without INTO, just run the statement to
	 * completion (tcount = 0).
	 *
	 * We could just ask for two rows always when using INTO, but there are
	 * some cases where demanding the extra row costs significant time, eg by
	 * forcing completion of a sequential scan.  So don't do it unless we need
	 * to enforce strictness.
	 */
	if (stmt->into)
	{
		if (stmt->strict || stmt->mod_stmt || too_many_rows_level)
			tcount = 2;
		else
			tcount = 1;
	}
	else
		tcount = 0;

	/*
	 * Execute the plan
	 */
	rc = SPI_execute_plan_with_paramlist(expr->plan, paramLI,
										 estate->readonly_func, tcount);

	/*
	 * Check for error, and set FOUND if appropriate (for historical reasons
	 * we set FOUND only for certain query types).  Also Assert that we
	 * identified the statement type the same as SPI did.
	 */
	switch (rc)
	{
		case SPI_OK_SELECT:
			Assert(!stmt->mod_stmt);
			exec_set_found(estate, (SPI_processed != 0));
			break;

		case SPI_OK_INSERT:
		case SPI_OK_UPDATE:
		case SPI_OK_DELETE:
		case SPI_OK_MERGE:
		case SPI_OK_INSERT_RETURNING:
		case SPI_OK_UPDATE_RETURNING:
		case SPI_OK_DELETE_RETURNING:
		case SPI_OK_MERGE_RETURNING:
			Assert(stmt->mod_stmt);
			exec_set_found(estate, (SPI_processed != 0));
			break;

		case SPI_OK_SELINTO:
		case SPI_OK_UTILITY:
			Assert(!stmt->mod_stmt);
			break;

		case SPI_OK_REWRITTEN:

			/*
			 * The command was rewritten into another kind of command. It's
			 * not clear what FOUND would mean in that case (and SPI doesn't
			 * return the row count either), so just set it to false.  Note
			 * that we can't assert anything about mod_stmt here.
			 */
			exec_set_found(estate, false);
			break;

			/* Some SPI errors deserve specific error messages */
		case SPI_ERROR_COPY:
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("cannot COPY to/from client in PL/iSQL")));
			break;

		case SPI_ERROR_TRANSACTION:
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("unsupported transaction command in PL/iSQL")));
			break;

		default:
			elog(ERROR, "SPI_execute_plan_with_paramlist failed executing query \"%s\": %s",
				 expr->query, SPI_result_code_string(rc));
			break;
	}

	/* All variants should save result info for GET DIAGNOSTICS */
	estate->eval_processed = SPI_processed;

	/* Process INTO if present */
	if (stmt->into)
	{
		SPITupleTable *tuptab = SPI_tuptable;
		uint64		n = SPI_processed;
		PLiSQL_variable *target;

		/* If the statement did not return a tuple table, complain */
		if (tuptab == NULL)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("INTO used with a command that cannot return data")));

		/* A package cursor's argument row has already been resolved by OPEN. */
		if (package_arg_row)
			target = stmt->target;
		else
			target = (PLiSQL_variable *) plisql_get_datum(estate, estate->datums[stmt->target->dno]);

		/*
		 * If SELECT ... INTO specified STRICT, and the query didn't find
		 * exactly one row, throw an error.  If STRICT was not specified, then
		 * allow the query to find any number of rows.
		 */
		if (n == 0)
		{
			if (stmt->strict)
			{
				char	   *errdetail;

				if (estate->func->print_strict_params)
					errdetail = format_expr_params(estate, expr);
				else
					errdetail = NULL;

				ereport(ERROR,
						(errcode(ERRCODE_NO_DATA_FOUND),
						 errmsg("query returned no rows"),
						 errdetail ? errdetail_internal("parameters: %s", errdetail) : 0));
			}
			/* set the target to NULL(s) */
			exec_move_row(estate, target, NULL, tuptab->tupdesc);
		}
		else
		{
			if (n > 1 && (stmt->strict || stmt->mod_stmt || too_many_rows_level))
			{
				char	   *errdetail;
				int			errlevel;

				if (estate->func->print_strict_params)
					errdetail = format_expr_params(estate, expr);
				else
					errdetail = NULL;

				errlevel = (stmt->strict || stmt->mod_stmt) ? ERROR : too_many_rows_level;

				ereport(errlevel,
						(errcode(ERRCODE_TOO_MANY_ROWS),
						 errmsg("query returned more than one row"),
						 errdetail ? errdetail_internal("parameters: %s", errdetail) : 0,
						 errhint("Make sure the query returns a single row, or use LIMIT 1.")));
			}
			/* Put the first result row into the target */
			exec_move_row(estate, target, tuptab->vals[0], tuptab->tupdesc);
		}

		/* Clean up */
		exec_eval_cleanup(estate);
		SPI_freetuptable(SPI_tuptable);
	}
	else
	{
		/* If the statement returned a tuple table, complain */
		if (SPI_tuptable != NULL)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("query has no destination for result data"),
					 (rc == SPI_OK_SELECT) ? errhint("If you want to discard the results of a SELECT, use PERFORM instead.") : 0));
	}

	return PLISQL_RC_OK;
}


/* ----------
 * exec_stmt_dynexecute			Execute a dynamic SQL query
 *					(possibly with INTO).
 * ----------
 */
static int
exec_stmt_dynexecute(PLiSQL_execstate * estate,
					 PLiSQL_stmt_dynexecute * stmt)
{
	Datum		query;
	bool		isnull;
	Oid			restype;
	int32		restypmod;
	char	   *querystr;
	int			exec_res;
	ParamListInfo paramLI;
	SPIExecuteOptions options;
	MemoryContext stmt_mcontext = get_stmt_mcontext(estate);

	/*
	 * First we evaluate the string expression after the EXECUTE keyword. Its
	 * result is the querystring we have to execute.
	 */
	query = exec_eval_expr(estate, stmt->query, &isnull, &restype, &restypmod);
	if (isnull)
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("query string argument of EXECUTE is null")));

	/* Get the C-String representation */
	querystr = convert_value_to_string(estate, query, restype);

	/* copy it into the stmt_mcontext before we clean up */
	querystr = MemoryContextStrdup(stmt_mcontext, querystr);

	exec_eval_cleanup(estate);

	/*
	 * Execute the query without preparing a saved plan.
	 */
	paramLI = exec_eval_using_params(estate, stmt->params);

	memset(&options, 0, sizeof(options));
	options.params = paramLI;
	options.read_only = estate->readonly_func;

	forward_oraparam_stack();
	set_ParseDynSql(true);
	set_parseDynDoStmt(true);
	set_haspgparam(false);

	exec_res = SPI_execute_extended(querystr, &options);

	backward_oraparam_stack();

	switch (exec_res)
	{
		case SPI_OK_SELECT:
		case SPI_OK_INSERT:
		case SPI_OK_UPDATE:
		case SPI_OK_DELETE:
		case SPI_OK_MERGE:
		case SPI_OK_INSERT_RETURNING:
		case SPI_OK_UPDATE_RETURNING:
		case SPI_OK_DELETE_RETURNING:
		case SPI_OK_MERGE_RETURNING:
		case SPI_OK_UTILITY:
		case SPI_OK_REWRITTEN:
			break;

		case 0:

			/*
			 * Also allow a zero return, which implies the querystring
			 * contained no commands.
			 */
			break;

		case SPI_OK_SELINTO:

			/*
			 * We want to disallow SELECT INTO for now, because its behavior
			 * is not consistent with SELECT INTO in a normal plisql context.
			 * (We need to reimplement EXECUTE to parse the string as a plisql
			 * command, not just feed it to SPI_execute.)  This is not a
			 * functional limitation because CREATE TABLE AS is allowed.
			 */
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("EXECUTE of SELECT ... INTO is not implemented"),
					 errhint("You might want to use EXECUTE ... INTO or EXECUTE CREATE TABLE ... AS instead.")));
			break;

			/* Some SPI errors deserve specific error messages */
		case SPI_ERROR_COPY:
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("cannot COPY to/from client in PL/iSQL")));
			break;

		case SPI_ERROR_TRANSACTION:
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("EXECUTE of transaction commands is not implemented")));
			break;

		default:
			elog(ERROR, "SPI_execute_extended failed executing query \"%s\": %s",
				 querystr, SPI_result_code_string(exec_res));
			break;
	}

	/* Save result info for GET DIAGNOSTICS */
	estate->eval_processed = SPI_processed;

	/* Process INTO if present */
	if (stmt->into)
	{
		SPITupleTable *tuptab = SPI_tuptable;
		uint64		n = SPI_processed;
		PLiSQL_variable *target;

		/* If the statement did not return a tuple table, complain */
		if (tuptab == NULL)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("INTO used with a command that cannot return data")));

		/* Fetch target's datum entry */
		target = (PLiSQL_variable *) plisql_get_datum(estate,
													  estate->datums[stmt->target->dno]);

		/*
		 * If SELECT ... INTO specified STRICT, and the query didn't find
		 * exactly one row, throw an error.  If STRICT was not specified, then
		 * allow the query to find any number of rows.
		 */
		if (n == 0)
		{
			if (stmt->strict)
			{
				char	   *errdetail;

				if (estate->func->print_strict_params)
					errdetail = format_preparedparamsdata(estate, paramLI);
				else
					errdetail = NULL;

				ereport(ERROR,
						(errcode(ERRCODE_NO_DATA_FOUND),
						 errmsg("query returned no rows"),
						 errdetail ? errdetail_internal("parameters: %s", errdetail) : 0));
			}
			/* set the target to NULL(s) */
			exec_move_row(estate, target, NULL, tuptab->tupdesc);
		}
		else
		{
			if (n > 1 && stmt->strict)
			{
				char	   *errdetail;

				if (estate->func->print_strict_params)
					errdetail = format_preparedparamsdata(estate, paramLI);
				else
					errdetail = NULL;

				ereport(ERROR,
						(errcode(ERRCODE_TOO_MANY_ROWS),
						 errmsg("query returned more than one row"),
						 errdetail ? errdetail_internal("parameters: %s", errdetail) : 0));
			}

			/* Put the first result row into the target */
			exec_move_row(estate, target, tuptab->vals[0], tuptab->tupdesc);
		}
		/* clean up after exec_move_row() */
		exec_eval_cleanup(estate);
	}
	else
	{
		/*
		 * It might be a good idea to raise an error if the query returned
		 * tuples that are being ignored, but historically we have not done
		 * that.
		 */
	}

	/* Release any result from SPI_execute, as well as transient data */
	SPI_freetuptable(SPI_tuptable);
	MemoryContextReset(stmt_mcontext);

	return PLISQL_RC_OK;
}


/* ----------
 * exec_stmt_dynfors			Execute a dynamic query, assign each
 *					tuple to a record or row and
 *					execute a group of statements
 *					for it.
 * ----------
 */
static int
exec_stmt_dynfors(PLiSQL_execstate * estate, PLiSQL_stmt_dynfors * stmt)
{
	Portal		portal;
	int			rc;

	forward_oraparam_stack();

	portal = exec_dynquery_with_params(estate, stmt->query, stmt->params,
									   NULL, CURSOR_OPT_NO_SCROLL);
	backward_oraparam_stack();

	/*
	 * Execute the loop
	 */
	rc = exec_for_query(estate, (PLiSQL_stmt_forq *) stmt, portal, true);

	/*
	 * Close the implicit cursor
	 */
	SPI_cursor_close(portal);

	return rc;
}


/* ----------
 * exec_stmt_open			Execute an OPEN cursor statement
 * ----------
 */
static int
exec_stmt_open(PLiSQL_execstate * estate, PLiSQL_stmt_open * stmt)
{
	PLiSQL_var *curvar;
	MemoryContext stmt_mcontext = NULL;
	char	   *curname = NULL;
	PLiSQL_expr *query;
	Portal		portal;
	int			cursor_options;

	/* ----------
	 * Get the cursor variable and if it has an assigned name, check
	 * that it's not in use currently.
	 * ----------
	 */
	curvar = (PLiSQL_var *) plisql_get_datum(estate, estate->datums[stmt->curvar]);
	if (!curvar->isnull)
	{
		MemoryContext oldcontext;

		/* We only need stmt_mcontext to hold the cursor name string */
		stmt_mcontext = get_stmt_mcontext(estate);
		oldcontext = MemoryContextSwitchTo(stmt_mcontext);
		curname = TextDatumGetCString(curvar->value);
		MemoryContextSwitchTo(oldcontext);

		if (SPI_cursor_find(curname) != NULL)
			ereport(ERROR,
					(errcode(ERRCODE_DUPLICATE_CURSOR),
					 errmsg("cursor \"%s\" already in use", curname)));
	}

	/* ----------
	 * Process the OPEN according to it's type.
	 * ----------
	 */
	if (stmt->query != NULL)
	{
		/* ----------
		 * This is an OPEN refcursor FOR SELECT ...
		 *
		 * We just make sure the query is planned. The real work is
		 * done downstairs.
		 * ----------
		 */
		query = stmt->query;
		cursor_options = stmt->cursor_options;
	}
	else if (stmt->dynquery != NULL)
	{
		/* ----------
		 * This is an OPEN refcursor FOR EXECUTE ...
		 * ----------
		 */
		forward_oraparam_stack();

		portal = exec_dynquery_with_params(estate,
										   stmt->dynquery,
										   stmt->params,
										   curname,
										   stmt->cursor_options);
		backward_oraparam_stack();

		/*
		 * If cursor variable was NULL, store the generated portal name in it.
		 * Note: exec_dynquery_with_params already reset the stmt_mcontext, so
		 * curname is a dangling pointer here; but testing it for nullness is
		 * OK.
		 */
		if (curname == NULL)
		{
			exec_check_assignable(estate, stmt->curvar);
			assign_text_var(estate, curvar, portal->name);
		}

		return PLISQL_RC_OK;
	}
	else
	{
		/* ----------
		 * This is an OPEN cursor
		 *
		 * Note: parser should already have checked that statement supplies
		 * args iff cursor needs them, but we check again to be safe.
		 * ----------
		 */
		if (stmt->argquery != NULL)
		{
			/* ----------
			 * OPEN CURSOR with args.  We fake a SELECT ... INTO ...
			 * statement to evaluate the args and put 'em into the
			 * internal row.
			 * ----------
			 */
			PLiSQL_stmt_execsql set_args;

			if (curvar->cursor_explicit_argrow < 0)
				ereport(ERROR,
						(errcode(ERRCODE_SYNTAX_ERROR),
						 errmsg("arguments given for cursor without arguments")));

			memset(&set_args, 0, sizeof(set_args));
			set_args.cmd_type = PLISQL_STMT_EXECSQL;
			set_args.lineno = stmt->lineno;
			set_args.sqlstmt = stmt->argquery;
			set_args.into = true;
			/* XXX historically this has not been STRICT */
			if (OidIsValid(curvar->pkgoid))
				set_args.target = (PLiSQL_variable *) get_package_datum_bydno(estate,
																			  curvar->pkgoid,
																			  curvar->cursor_explicit_argrow);
			else
				set_args.target = (PLiSQL_variable *)
					(estate->datums[curvar->cursor_explicit_argrow]);

			if (exec_stmt_execsql(estate, &set_args) != PLISQL_RC_OK)
				elog(ERROR, "open cursor failed during argument processing");
		}
		else
		{
			if (curvar->cursor_explicit_argrow >= 0)
				ereport(ERROR,
						(errcode(ERRCODE_SYNTAX_ERROR),
						 errmsg("arguments required for cursor")));
		}

		query = curvar->cursor_explicit_expr;
		cursor_options = curvar->cursor_options;
	}

	portal = exec_open_cursor_query(estate, query, curname, cursor_options);

	/*
	 * If cursor variable was NULL, store the generated portal name in it,
	 * after verifying it's okay to assign to.
	 */
	if (curname == NULL)
	{
		exec_check_assignable(estate, stmt->curvar);
		assign_text_var(estate, curvar, portal->name);
	}

	/*
	 * package global cursor var should be holdable
	 */
	if (is_package_global_var(curvar))
		portal->cursorOptions = portal->cursorOptions | CURSOR_OPT_HOLD;

	/* If we had any transient data, clean it up */
	exec_eval_cleanup(estate);
	if (stmt_mcontext)
		MemoryContextReset(stmt_mcontext);

	return PLISQL_RC_OK;
}


/* Plan and bind a cursor query in the scope where it was declared. */
static Portal
exec_open_cursor_query(PLiSQL_execstate *estate, PLiSQL_expr *query,
					   const char *name, int options)
{
	PLiSQL_function *func = query->func;
	PLiSQL_execstate *saved_estate = func->cur_estate;
	PLiSQL_execstate package_estate;
	ParamListInfoData package_params;
	bool		package_cursor = func != estate->func && func->item != NULL;
	Portal		portal;

	if (package_cursor)
	{
		package_estate = *estate;
		package_estate.func = func;
		package_estate.datums = func->datums;
		package_estate.ndatums = func->ndatums;
		package_params = *estate->paramLI;
		package_params.paramFetchArg = &package_estate;
		package_params.numParams = package_estate.ndatums;
		package_estate.paramLI = &package_params;
		estate = &package_estate;
		func->cur_estate = estate;
	}

	PG_TRY();
	{
		ParamListInfo paramLI;

		if (query->plan == NULL)
			exec_prepare_plan(estate, query, options);
		paramLI = setup_param_list(estate, query);
		/* SPI copies the argument values into the new portal. */
		portal = SPI_cursor_open_with_paramlist(name, query->plan, paramLI,
											   estate->readonly_func);
	}
	PG_FINALLY();
	{
		if (package_cursor)
			func->cur_estate = saved_estate;
	}
	PG_END_TRY();

	if (portal == NULL)
		elog(ERROR, "could not open cursor: %s",
			 SPI_result_code_string(SPI_result));
	return portal;
}


/* ----------
 * exec_stmt_fetch			Fetch from a cursor into a target, or just
 *							move the current position of the cursor
 * ----------
 */
static int
exec_stmt_fetch(PLiSQL_execstate * estate, PLiSQL_stmt_fetch * stmt)
{
	PLiSQL_var *curvar;
	long		how_many = stmt->how_many;
	SPITupleTable *tuptab;
	Portal		portal;
	char	   *curname;
	uint64		n;
	MemoryContext oldcontext;

	/* ----------
	 * Get the portal of the cursor by name
	 * ----------
	 */
	curvar = (PLiSQL_var *) plisql_get_datum(estate, estate->datums[stmt->curvar]);

	if (curvar->isnull)
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("cursor variable \"%s\" is null", curvar->refname)));

	/* Use eval_mcontext for short-lived string */
	oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));
	curname = TextDatumGetCString(curvar->value);
	MemoryContextSwitchTo(oldcontext);

	portal = SPI_cursor_find(curname);
	if (portal == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_CURSOR),
				 errmsg("cursor \"%s\" does not exist", curname)));

	/* Calculate position for FETCH_RELATIVE or FETCH_ABSOLUTE */
	if (stmt->expr)
	{
		bool		isnull;

		/* XXX should be doing this in LONG not INT width */
		how_many = exec_eval_integer(estate, stmt->expr, &isnull);

		if (isnull)
			ereport(ERROR,
					(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
					 errmsg("relative or absolute cursor position is null")));

		exec_eval_cleanup(estate);
	}

	if (!stmt->is_move)
	{
		PLiSQL_variable *target;

		/* ----------
		 * Fetch 1 tuple from the cursor
		 * ----------
		 */
		SPI_scroll_cursor_fetch(portal, stmt->direction, how_many);
		tuptab = SPI_tuptable;
		n = SPI_processed;

		/* ----------
		 * Set the target appropriately.
		 * ----------
		 */
		target = (PLiSQL_variable *) plisql_get_datum(estate,
													  estate->datums[stmt->target->dno]);

		if (n == 0)
			exec_move_row(estate, target, NULL, tuptab->tupdesc);
		else
			exec_move_row(estate, target, tuptab->vals[0], tuptab->tupdesc);

		exec_eval_cleanup(estate);
		SPI_freetuptable(tuptab);
	}
	else
	{
		/* Move the cursor */
		SPI_scroll_cursor_move(portal, stmt->direction, how_many);
		n = SPI_processed;
	}

	/* Set the ROW_COUNT and the global FOUND variable appropriately. */
	estate->eval_processed = n;
	exec_set_found(estate, n != 0);

	return PLISQL_RC_OK;
}

/* ----------
 * exec_stmt_close			Close a cursor
 * ----------
 */
static int
exec_stmt_close(PLiSQL_execstate * estate, PLiSQL_stmt_close * stmt)
{
	PLiSQL_var *curvar;
	Portal		portal;
	char	   *curname;
	MemoryContext oldcontext;

	/* ----------
	 * Get the portal of the cursor by name
	 * ----------
	 */
	curvar = (PLiSQL_var *) plisql_get_datum(estate,
											 estate->datums[stmt->curvar]);

	if (curvar->isnull)
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("cursor variable \"%s\" is null", curvar->refname)));

	/* Use eval_mcontext for short-lived string */
	oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));
	curname = TextDatumGetCString(curvar->value);
	MemoryContextSwitchTo(oldcontext);

	portal = SPI_cursor_find(curname);
	if (portal == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_CURSOR),
				 errmsg("cursor \"%s\" does not exist", curname)));

	/* ----------
	 * And close it.
	 * ----------
	 */
	SPI_cursor_close(portal);

	return PLISQL_RC_OK;
}

/*
 * exec_stmt_commit
 *
 * Commit the transaction.
 */
static int
exec_stmt_commit(PLiSQL_execstate * estate, PLiSQL_stmt_commit * stmt)
{
	exec_transaction(true, stmt->chain);

	/*
	 * We need to build new simple-expression infrastructure, since the old
	 * data structures are gone.
	 */
	estate->simple_eval_estate = NULL;
	estate->simple_eval_resowner = NULL;
	plisql_create_econtext(estate);

	return PLISQL_RC_OK;
}

/*
 * exec_stmt_rollback
 *
 * Abort the transaction.
 */
static int
exec_stmt_rollback(PLiSQL_execstate * estate, PLiSQL_stmt_rollback * stmt)
{
	exec_transaction(false, stmt->chain);

	/*
	 * We need to build new simple-expression infrastructure, since the old
	 * data structures are gone.
	 */
	estate->simple_eval_estate = NULL;
	estate->simple_eval_resowner = NULL;
	plisql_create_econtext(estate);

	return PLISQL_RC_OK;
}

/*
 * End the current transaction while preserving an Oracle security-definer
 * procedure's effective user.  A transaction must start with an empty
 * security context, so temporarily restore the outer user and then reinstate
 * the procedure owner after SPI has started the next transaction.
 *
 * We decide whether to save/restore the user from the security context flag
 * alone.  Checking compatible_db here would be unsafe: it is a GUC that can
 * be changed inside the procedure (for example by EXECUTE 'SET
 * ivorysql.compatible_mode = ...'), so a transaction control statement that
 * runs after such a change would skip the restore and commit with a non-empty
 * security context, crashing the backend.  SECURITY_LOCAL_USERID_CHANGE is
 * stable for the whole call, exactly matching how definer procedures are
 * entered (see SetUserIdAndSecContext in pl_package.c and friends).
 */
static void
exec_transaction(bool is_commit, bool chain)
{
	Oid			save_userid;
	int			save_sec_context;
	bool		restore_user;

	GetUserIdAndSecContext(&save_userid, &save_sec_context);
	restore_user = (save_sec_context & SECURITY_LOCAL_USERID_CHANGE) != 0;

	if (restore_user)
		SetUserIdAndSecContext(GetOuterUserId(), 0);

	PG_TRY();
	{
		if (is_commit)
		{
			if (chain)
				SPI_commit_and_chain();
			else
				SPI_commit();
		}
		else
		{
			if (chain)
				SPI_rollback_and_chain();
			else
				SPI_rollback();
		}
	}
	PG_CATCH();
	{
		if (restore_user)
			SetUserIdAndSecContext(save_userid, save_sec_context);
		PG_RE_THROW();
	}
	PG_END_TRY();

	if (restore_user)
		SetUserIdAndSecContext(save_userid, save_sec_context);
}

/* ----------
 * exec_assign_expr			Put an expression's result into a variable.
 * ----------
 */
static void
exec_assign_expr(PLiSQL_execstate * estate, PLiSQL_datum * target,
				 PLiSQL_expr * expr)
{
	Datum		value;
	bool		isnull;
	Oid			valtype;
	int32		valtypmod;

	/*
	 * If first time through, create a plan for this expression.
	 */
	if (expr->plan == NULL)
		exec_prepare_plan(estate, expr, 0);

	value = exec_eval_expr(estate, expr, &isnull, &valtype, &valtypmod);
	exec_assign_value(estate, target, value, isnull, valtype, valtypmod);
	exec_eval_cleanup(estate);
}


/* ----------
 * exec_assign_c_string		Put a C string into a text variable.
 *
 * We take a NULL pointer as signifying empty string, not SQL null.
 *
 * As with the underlying exec_assign_value, caller is expected to do
 * exec_eval_cleanup later.
 * ----------
 */
static void
exec_assign_c_string(PLiSQL_execstate * estate, PLiSQL_datum * target,
					 const char *str)
{
	text	   *value;
	MemoryContext oldcontext;

	/* Use eval_mcontext for short-lived text value */
	oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));
	if (str != NULL)
		value = cstring_to_text(str);
	else
		value = cstring_to_text("");
	MemoryContextSwitchTo(oldcontext);

	exec_assign_value(estate, target, PointerGetDatum(value), false,
					  TEXTOID, -1);
}


/* ----------
 * exec_assign_value			Put a value into a target datum
 *
 * Note: in some code paths, this will leak memory in the eval_mcontext;
 * we assume that will be cleaned up later by exec_eval_cleanup.  We cannot
 * call exec_eval_cleanup here for fear of destroying the input Datum value.
 * ----------
 */
static void
exec_assign_value(PLiSQL_execstate * estate,
				  PLiSQL_datum * target,
				  Datum value, bool isNull,
				  Oid valtype, int32 valtypmod)
{
	switch (target->dtype)
	{
		case PLISQL_DTYPE_VAR:
		case PLISQL_DTYPE_PROMISE:
			{
				/*
				 * Target is a variable
				 */
				PLiSQL_var *var = (PLiSQL_var *) target;
				Datum		newvalue;
				PLiSQL_expanded_collection *coll;

				newvalue = exec_cast_value(estate,
										   value,
										   &isNull,
										   valtype,
										   valtypmod,
										   var->datatype->typoid,
										   var->datatype->atttypmod);

				if (isNull && var->notnull)
					ereport(ERROR,
							(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
							 errmsg("null value cannot be assigned to variable \"%s\" declared NOT NULL",
									var->refname)));

				/*
				 * If type is by-reference, copy the new value (which is
				 * probably in the eval_mcontext) into the procedure's main
				 * memory context.  But if it's a read/write reference to an
				 * expanded object, no physical copy needs to happen; at most
				 * we need to reparent the object's memory context.
				 *
				 * If it's an array, we force the value to be stored in R/W
				 * expanded form.  This wins if the function later does, say,
				 * a lot of array subscripting operations on the variable, and
				 * otherwise might lose.  We might need to use a different
				 * heuristic, but it's too soon to tell.  Also, are there
				 * cases where it'd be useful to force non-array values into
				 * expanded form?
				 */
				if (var->datatype->tbltype != NULL)
				{
					/*
					 * SITE 2 OF THE STORAGE MIGRATION.  The authoritative
					 * value of a collection variable is its expanded
					 * collection, so import here instead of falling through
					 * to the array/datumTransfer logic below, which would
					 * install the incoming elem[] as the value itself.
					 *
					 * The earlier attempt at this site stored the expanded
					 * collection in var->value and broke the OUT-parameter
					 * path, which packs var->value into a tuple and got the
					 * internal flat form ("subscript -1 is outside the valid
					 * range"), not an ea_magic assertion.  What is different
					 * now is that var->value keeps holding a valid elem[] --
					 * the collection's densified form -- so that path, and
					 * every other direct reader, is untouched.  See the
					 * contract on PLiSQL_var.collection.
					 *
					 * Import before assigning: newvalue may be derived from
					 * this same variable, and from_datum() copies rather
					 * than adopts, so the source has to still be alive.
					 *
					 * COST.  Every assignment now imports the incoming
					 * elem[] and densifies the result, which measured at
					 * roughly 2x on a loop of "t.extend(); t(i) := i"
					 * (8000 iterations: 3.0s before, 6.2s after).  The
					 * quadratic shape of that loop is unchanged and
					 * pre-existing -- both numbers scale 4x per doubling --
					 * because indexed assignment still rebuilds the whole
					 * array each time.  Both costs go away together when
					 * indexed assignment mutates the collection in place
					 * instead of round-tripping through elem[]; until then
					 * this is a constant factor on a path that is already
					 * the wrong complexity.
					 */
					coll = plisql_var_collection_import(estate, var,
														newvalue, isNull);
					plisql_var_collection_assign(estate, var, coll);
					break;
				}

				if (!var->datatype->typbyval && !isNull)

				{
					if (var->datatype->typisarray &&
						!VARATT_IS_EXTERNAL_EXPANDED_RW(DatumGetPointer(newvalue)))
					{
						MemoryContext mc;

						mc = plisql_get_relevantContext(var->pkgoid, estate->datum_context);

						/* array and not already R/W, so apply expand_array */
						newvalue = expand_array(newvalue,
												mc,
												NULL);
					}
					else
					{
						/* else transfer value if R/W, else just datumCopy */
						MemoryContext oldcxt = NULL;

						if (OidIsValid(var->pkgoid))
							oldcxt = MemoryContextSwitchTo(plisql_get_relevantContext(var->pkgoid, CurrentMemoryContext));
						newvalue = datumTransfer(newvalue,
												 false,
												 var->datatype->typlen);
						if (oldcxt != NULL)
							MemoryContextSwitchTo(oldcxt);
					}
				}

				/*
				 * Now free the old value, if any, and assign the new one. But
				 * skip the assignment if old and new values are the same.
				 * Note that for expanded objects, this test is necessary and
				 * cannot reliably be made any earlier; we have to be looking
				 * at the object's standard R/W pointer to be sure pointer
				 * equality is meaningful.
				 *
				 * Also, if it's a promise variable, we should disarm the
				 * promise in any case --- otherwise, assigning null to an
				 * armed promise variable would fail to disarm the promise.
				 */
				if (var->value != newvalue || var->isnull || isNull)
					assign_simple_var(estate, var, newvalue, isNull,
									  (!var->datatype->typbyval && !isNull));
				else
					var->promise = PLISQL_PROMISE_NONE;
				break;
			}

		case PLISQL_DTYPE_ROW:
			{
				/*
				 * Target is a row variable
				 */
				PLiSQL_row *row = (PLiSQL_row *) target;

				if (isNull)
				{
					/* If source is null, just assign nulls to the row */
					exec_move_row(estate, (PLiSQL_variable *) row,
								  NULL, NULL);
				}
				else
				{
					/* Source must be of RECORD or composite type */
					if (!type_is_rowtype(valtype))
						ereport(ERROR,
								(errcode(ERRCODE_DATATYPE_MISMATCH),
								 errmsg("cannot assign non-composite value to a row variable")));
					exec_move_row_from_datum(estate, (PLiSQL_variable *) row,
											 value);
				}
				break;
			}

		case PLISQL_DTYPE_REC:
			{
				/*
				 * Target is a record variable
				 */
				PLiSQL_rec *rec = (PLiSQL_rec *) target;

				if (isNull)
				{
					if (rec->notnull)
						ereport(ERROR,
								(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
								 errmsg("null value cannot be assigned to variable \"%s\" declared NOT NULL",
										rec->refname)));

					/* Set variable to a simple NULL */
					exec_move_row(estate, (PLiSQL_variable *) rec,
								  NULL, NULL);
				}
				else
				{
					/* Source must be of RECORD or composite type */
					if (!type_is_rowtype(valtype))
						ereport(ERROR,
								(errcode(ERRCODE_DATATYPE_MISMATCH),
								 errmsg("cannot assign non-composite value to a record variable")));
					exec_move_row_from_datum(estate, (PLiSQL_variable *) rec,
											 value);
				}
				break;
			}

		case PLISQL_DTYPE_RECFIELD:
			{
				/*
				 * Target is a field of a record
				 */
				PLiSQL_recfield *recfield = (PLiSQL_recfield *) target;
				PLiSQL_rec *rec;
				ExpandedRecordHeader *erh;

				if (OidIsValid(recfield->pkgoid))
					rec = (PLiSQL_rec *) get_package_datum_bydno(estate,
																 recfield->pkgoid,
																 recfield->recparentno);
				else
					rec = (PLiSQL_rec *) (estate->datums[recfield->recparentno]);
				erh = rec->erh;

				/*
				 * If record variable is NULL, instantiate it if it has a
				 * named composite type, else complain.  (This won't change
				 * the logical state of the record, but if we successfully
				 * assign below, the unassigned fields will all become NULLs.)
				 */
				if (erh == NULL)
				{
					instantiate_empty_record_variable(estate, rec);
					erh = rec->erh;
				}

				/*
				 * Look up the field's properties if we have not already, or
				 * if the tuple descriptor ID changed since last time.
				 */
				if (unlikely(recfield->rectupledescid != erh->er_tupdesc_id))
				{
					if (!expanded_record_lookup_field(erh,
													  recfield->fieldname,
													  &recfield->finfo))
						ereport(ERROR,
								(errcode(ERRCODE_UNDEFINED_COLUMN),
								 errmsg("record \"%s\" has no field \"%s\"",
										rec->refname, recfield->fieldname)));
					recfield->rectupledescid = erh->er_tupdesc_id;
				}

				/* We don't support assignments to system columns. */
				if (recfield->finfo.fnumber <= 0)
					ereport(ERROR,
							(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
							 errmsg("cannot assign to system column \"%s\"",
									recfield->fieldname)));

				/* Cast the new value to the right type, if needed. */
				value = exec_cast_value(estate,
										value,
										&isNull,
										valtype,
										valtypmod,
										recfield->finfo.ftypeid,
										recfield->finfo.ftypmod);

				/* And assign it. */
				expanded_record_set_field(erh, recfield->finfo.fnumber,
										  value, isNull, !estate->atomic);
				break;
			}

		case PLISQL_DTYPE_PACKAGE_DATUM:
			{
				target = plisql_get_datum(estate, target);

				exec_assign_value(estate,
								  target,
								  value, isNull,
								  valtype, valtypmod);
				break;
			}

		case PLISQL_DTYPE_EXCEPTION:
			/*
			 * Exception variables - nothing to do
			 */
			break;



		default:
			elog(ERROR, "unrecognized dtype: %d", target->dtype);
	}
}

/*
 * exec_eval_datum				Get current value of a PLiSQL_datum
 *
 * The type oid, typmod, value in Datum format, and null flag are returned.
 *
 * At present this doesn't handle PLiSQL_expr datums; that's not needed
 * because we never pass references to such datums to SPI.
 *
 * NOTE: the returned Datum points right at the stored value in the case of
 * pass-by-reference datatypes.  Generally callers should take care not to
 * modify the stored value.  Some callers intentionally manipulate variables
 * referenced by R/W expanded pointers, though; it is those callers'
 * responsibility that the results are semantically OK.
 *
 * In some cases we have to palloc a return value, and in such cases we put
 * it into the estate's eval_mcontext.
 */
static void
exec_eval_datum(PLiSQL_execstate * estate,
				PLiSQL_datum * datum,
				Oid *typeid,
				int32 *typetypmod,
				Datum *value,
				bool *isnull)
{
	MemoryContext oldcontext;

	switch (datum->dtype)
	{
		case PLISQL_DTYPE_PROMISE:
			/* fulfill promise if needed, then handle like regular var */
			plisql_fulfill_promise(estate, (PLiSQL_var *) datum);

			pg_fallthrough;

		case PLISQL_DTYPE_VAR:
			{
				PLiSQL_var *var = (PLiSQL_var *) datum;

				/*
				 * This is the widest of the value-flow boundaries: cursors,
				 * RAISE arguments, dynamic SQL, CALL and OUT-parameter
				 * copy-back all reach a variable's value through here, and
				 * every one of them expects the declared type.  So a
				 * collection variable's elem[] cache has to be current
				 * before it goes out.  The consumer set is open-ended, which
				 * is exactly why the collection is kept beside var->value
				 * rather than in it.
				 */
				plisql_var_collection_flatten_sql(estate, var);

				/*
				 * With argument binding migrated, every path that gives a
				 * collection variable a non-NULL value installs a collection
				 * for it, so the "plain array pending import" state should
				 * no longer be reachable.  This is what catches a new
				 * arrival path added without going through collection
				 * storage -- and it is an assertion rather than a lazy
				 * import because such a path would also have bypassed the
				 * declaration metadata that says what kind of collection
				 * this is.  An Assert alone would compile out in a release
				 * build and silently hand out var->value as an unimported
				 * plain array instead of the collection's current elem[]
				 * cache, so check explicitly rather than only in cassert
				 * builds.
				 */
				if (var->datatype->tbltype != NULL && !var->isnull &&
					var->collection == NULL)
					elog(ERROR, "collection variable \"%s\" has no collection representation",
						 var->refname);

				*typeid = var->datatype->typoid;
				*typetypmod = var->datatype->atttypmod;
				*value = var->value;
				*isnull = var->isnull;
				break;
			}

		case PLISQL_DTYPE_ROW:
			{
				PLiSQL_row *row = (PLiSQL_row *) datum;
				HeapTuple	tup;

				/* We get here if there are multiple OUT parameters */
				if (!row->rowtupdesc)	/* should not happen */
					elog(ERROR, "row variable has no tupdesc");
				/* Make sure we have a valid type/typmod setting */
				BlessTupleDesc(row->rowtupdesc);
				oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));
				tup = make_tuple_from_row(estate, row, row->rowtupdesc);
				if (tup == NULL)	/* should not happen */
					elog(ERROR, "row not compatible with its own tupdesc");
				*typeid = row->rowtupdesc->tdtypeid;
				*typetypmod = row->rowtupdesc->tdtypmod;
				*value = HeapTupleGetDatum(tup);
				*isnull = false;
				MemoryContextSwitchTo(oldcontext);
				break;
			}

		case PLISQL_DTYPE_REC:
			{
				PLiSQL_rec *rec = (PLiSQL_rec *) datum;

				if (rec->erh == NULL)
				{
					/* Treat uninstantiated record as a simple NULL */
					*value = (Datum) 0;
					*isnull = true;
					/* Report variable's declared type */
					*typeid = rec->rectypeid;
					*typetypmod = -1;
				}
				else
				{
					if (ExpandedRecordIsEmpty(rec->erh))
					{
						/* Empty record is also a NULL */
						*value = (Datum) 0;
						*isnull = true;
					}
					else
					{
						*value = ExpandedRecordGetDatum(rec->erh);
						*isnull = false;
					}
					if (rec->rectypeid != RECORDOID)
					{
						/* Report variable's declared type, if not RECORD */
						*typeid = rec->rectypeid;
						*typetypmod = -1;
					}
					else
					{
						/* Report record's actual type if declared RECORD */
						*typeid = rec->erh->er_typeid;
						*typetypmod = rec->erh->er_typmod;
					}
				}
				break;
			}

		case PLISQL_DTYPE_RECFIELD:
			{
				PLiSQL_recfield *recfield = (PLiSQL_recfield *) datum;
				PLiSQL_rec *rec;
				ExpandedRecordHeader *erh;

				if (OidIsValid(recfield->pkgoid))
					rec = (PLiSQL_rec *) get_package_datum_bydno(estate,
																 recfield->pkgoid,
																 recfield->recparentno);
				else
					rec = (PLiSQL_rec *) (estate->datums[recfield->recparentno]);
				erh = rec->erh;

				/*
				 * If record variable is NULL, instantiate it if it has a
				 * named composite type, else complain.  (This won't change
				 * the logical state of the record: it's still NULL.)
				 */
				if (erh == NULL)
				{
					instantiate_empty_record_variable(estate, rec);
					erh = rec->erh;
				}

				/*
				 * Look up the field's properties if we have not already, or
				 * if the tuple descriptor ID changed since last time.
				 */
				if (unlikely(recfield->rectupledescid != erh->er_tupdesc_id))
				{
					if (!expanded_record_lookup_field(erh,
													  recfield->fieldname,
													  &recfield->finfo))
						ereport(ERROR,
								(errcode(ERRCODE_UNDEFINED_COLUMN),
								 errmsg("record \"%s\" has no field \"%s\"",
										rec->refname, recfield->fieldname)));
					recfield->rectupledescid = erh->er_tupdesc_id;
				}

				/* Report type data. */
				*typeid = recfield->finfo.ftypeid;
				*typetypmod = recfield->finfo.ftypmod;

				/* And fetch the field value. */
				*value = expanded_record_get_field(erh,
												   recfield->finfo.fnumber,
												   isnull);
				break;
			}

		case PLISQL_DTYPE_PACKAGE_DATUM:
			{
				datum = plisql_get_datum(estate, datum);
				exec_eval_datum(estate,
								datum,
								typeid,
								typetypmod,
								value,
								isnull);
				break;
			}

		case PLISQL_DTYPE_EXCEPTION:
			/*
			 * Exception variables - nothing to do
			 */
			break;



		default:
			elog(ERROR, "unrecognized dtype: %d", datum->dtype);
	}
}

/*
 * plisql_exec_get_datum_type				Get datatype of a PLiSQL_datum
 *
 * This is the same logic as in exec_eval_datum, but we skip acquiring
 * the actual value of the variable.  Also, needn't support DTYPE_ROW.
 */
Oid
plisql_exec_get_datum_type(PLiSQL_execstate * estate,
						   PLiSQL_datum * datum)
{
	Oid			typeid = InvalidOid;;

	switch (datum->dtype)
	{
		case PLISQL_DTYPE_VAR:
		case PLISQL_DTYPE_PROMISE:
			{
				PLiSQL_var *var = (PLiSQL_var *) datum;

				typeid = var->datatype->typoid;
				break;
			}

		case PLISQL_DTYPE_REC:
			{
				PLiSQL_rec *rec = (PLiSQL_rec *) datum;

				if (rec->erh == NULL || rec->rectypeid != RECORDOID)
				{
					/* Report variable's declared type */
					typeid = rec->rectypeid;
				}
				else
				{
					/* Report record's actual type if declared RECORD */
					typeid = rec->erh->er_typeid;
				}
				break;
			}

		case PLISQL_DTYPE_RECFIELD:
			{
				PLiSQL_recfield *recfield = (PLiSQL_recfield *) datum;
				PLiSQL_rec *rec;

				if (OidIsValid(recfield->pkgoid))
					rec = (PLiSQL_rec *) get_package_datum_bydno(estate,
																 recfield->pkgoid,
																 recfield->recparentno);
				else
					rec = (PLiSQL_rec *) (estate->datums[recfield->recparentno]);

				/*
				 * If record variable is NULL, instantiate it if it has a
				 * named composite type, else complain.  (This won't change
				 * the logical state of the record: it's still NULL.)
				 */
				if (rec->erh == NULL)
					instantiate_empty_record_variable(estate, rec);

				/*
				 * Look up the field's properties if we have not already, or
				 * if the tuple descriptor ID changed since last time.
				 */
				if (unlikely(recfield->rectupledescid != rec->erh->er_tupdesc_id))
				{
					if (!expanded_record_lookup_field(rec->erh,
													  recfield->fieldname,
													  &recfield->finfo))
						ereport(ERROR,
								(errcode(ERRCODE_UNDEFINED_COLUMN),
								 errmsg("record \"%s\" has no field \"%s\"",
										rec->refname, recfield->fieldname)));
					recfield->rectupledescid = rec->erh->er_tupdesc_id;
				}

				typeid = recfield->finfo.ftypeid;
				break;
			}

		case PLISQL_DTYPE_PACKAGE_DATUM:
			{
				datum = plisql_get_datum(estate, datum);
				plisql_exec_get_datum_type(estate, datum);
				break;
			}

		case PLISQL_DTYPE_EXCEPTION:
			/*
			 * Exception variables - nothing to do
			 */
			break;



		default:
			elog(ERROR, "unrecognized dtype: %d", datum->dtype);
			typeid = InvalidOid;	/* keep compiler quiet */
			break;
	}

	return typeid;
}

/*
 * plisql_exec_get_datum_type_info			Get datatype etc of a PLiSQL_datum
 *
 * An extended version of plisql_exec_get_datum_type, which also retrieves the
 * typmod and collation of the datum.  Note however that we don't report the
 * possibly-mutable typmod of RECORD values, but say -1 always.
 */
void
plisql_exec_get_datum_type_info(PLiSQL_execstate * estate,
								PLiSQL_datum * datum,
								Oid *typeId, int32 *typMod, Oid *collation)
{
	switch (datum->dtype)
	{
		case PLISQL_DTYPE_VAR:
		case PLISQL_DTYPE_PROMISE:
			{
				PLiSQL_var *var = (PLiSQL_var *) datum;

				*typeId = var->datatype->typoid;
				*typMod = var->datatype->atttypmod;
				*collation = var->datatype->collation;
				break;
			}

		case PLISQL_DTYPE_REC:
			{
				PLiSQL_rec *rec = (PLiSQL_rec *) datum;

				if (rec->erh == NULL || rec->rectypeid != RECORDOID)
				{
					/* Report variable's declared type */
					*typeId = rec->rectypeid;
					*typMod = -1;
				}
				else
				{
					/* Report record's actual type if declared RECORD */
					*typeId = rec->erh->er_typeid;
					/* do NOT return the mutable typmod of a RECORD variable */
					*typMod = -1;
				}
				/* composite types are never collatable */
				*collation = InvalidOid;
				break;
			}

		case PLISQL_DTYPE_RECFIELD:
			{
				PLiSQL_recfield *recfield = (PLiSQL_recfield *) datum;
				PLiSQL_rec *rec;

				if (OidIsValid(recfield->pkgoid))
					rec = (PLiSQL_rec *) get_package_datum_bydno(estate,
																 recfield->pkgoid,
																 recfield->recparentno);
				else
					rec = (PLiSQL_rec *) (estate->datums[recfield->recparentno]);

				/*
				 * If record variable is NULL, instantiate it if it has a
				 * named composite type, else complain.  (This won't change
				 * the logical state of the record: it's still NULL.)
				 */
				if (rec->erh == NULL)
					instantiate_empty_record_variable(estate, rec);

				/*
				 * Look up the field's properties if we have not already, or
				 * if the tuple descriptor ID changed since last time.
				 */
				if (unlikely(recfield->rectupledescid != rec->erh->er_tupdesc_id))
				{
					if (!expanded_record_lookup_field(rec->erh,
													  recfield->fieldname,
													  &recfield->finfo))
						ereport(ERROR,
								(errcode(ERRCODE_UNDEFINED_COLUMN),
								 errmsg("record \"%s\" has no field \"%s\"",
										rec->refname, recfield->fieldname)));
					recfield->rectupledescid = rec->erh->er_tupdesc_id;
				}

				*typeId = recfield->finfo.ftypeid;
				*typMod = recfield->finfo.ftypmod;
				*collation = recfield->finfo.fcollation;
				break;
			}

		case PLISQL_DTYPE_PACKAGE_DATUM:
			{
				datum = plisql_get_datum(estate, datum);
				plisql_exec_get_datum_type_info(estate,
												datum,
												typeId, typMod, collation);
				break;
			}

		case PLISQL_DTYPE_EXCEPTION:
			/*
			 * Exception variables - nothing to do
			 */
			break;



		default:
			elog(ERROR, "unrecognized dtype: %d", datum->dtype);
			*typeId = InvalidOid;	/* keep compiler quiet */
			*typMod = -1;
			*collation = InvalidOid;
			break;
	}
}

/*
* plisql_assign_in_global_var is similar to
* exec_assign_value, we assign subproc global var
* with its parents'var
*/
void
plisql_assign_in_global_var(PLiSQL_execstate * estate,
							PLiSQL_execstate * parestate,
							int dno)
{
	Oid			typeid;
	int32		typetypmod;
	Datum		value;
	bool		isnull;

	Assert(dno < estate->ndatums);
	Assert(dno < parestate->ndatums);

	/* the dtype must be consistent */
	Assert(parestate->datums[dno]->dtype == estate->datums[dno]->dtype);

	Assert(parestate->datums[dno]->dtype != PLISQL_DTYPE_PACKAGE_DATUM);
	Assert(!OidIsValid(parestate->datums[dno]->pkgoid));

	/* get original value */
	exec_eval_datum(parestate, parestate->datums[dno],
					&typeid, &typetypmod,
					&value, &isnull);

	/*
	 * If it's a read/write expanded datum, convert reference to read-only.
	 * (There's little point in trying to optimize read/write parameters,
	 * given the cases in which this function is used.)
	 */
	if (parestate->datums[dno]->dtype == PLISQL_DTYPE_VAR)
		value = MakeExpandedObjectReadOnly(value,
							isnull,
							((PLiSQL_var *) parestate->datums[dno])->datatype->typlen);
	else if (parestate->datums[dno]->dtype == PLISQL_DTYPE_REC)
		value = MakeExpandedObjectReadOnly(value,
							isnull,
							-1);

	exec_assign_value(estate, estate->datums[dno],
					  value, isnull, typeid, typetypmod);
}

/*
* assign value from estate to parestate
*/
void
plisql_assign_out_global_var(PLiSQL_execstate * estate,
							 PLiSQL_execstate * parestate,
							 int dno, int spi_level)
{
	Oid			typeid;
	int32		typetypmod;
	Datum		value;
	bool		isnull;
	MemoryContext oldctx;

	Assert(dno < estate->ndatums);
	Assert(dno < parestate->ndatums);

	/* the dtype must be consistent */
	Assert(parestate->datums[dno]->dtype == estate->datums[dno]->dtype);
	Assert(parestate->datums[dno]->dtype != PLISQL_DTYPE_PACKAGE_DATUM);
	Assert(!OidIsValid(parestate->datums[dno]->pkgoid));

	/* get original value */
	exec_eval_datum(estate, estate->datums[dno],
					&typeid, &typetypmod,
					&value, &isnull);

	/*
	 * If it's a read/write expanded datum, convert reference to read-only.
	 * (There's little point in trying to optimize read/write parameters,
	 * given the cases in which this function is used.)
	 */
	if (estate->datums[dno]->dtype == PLISQL_DTYPE_VAR)
		value = MakeExpandedObjectReadOnly(value,
							isnull,
							((PLiSQL_var *) estate->datums[dno])->datatype->typlen);
 else if (estate->datums[dno]->dtype == PLISQL_DTYPE_REC)
	 value = MakeExpandedObjectReadOnly(value,
						isnull,
						-1);

	oldctx = MemoryContextSwitchTo(SPI_get_proccxt(spi_level));

	PG_TRY();
	{
		exec_assign_value(parestate, parestate->datums[dno], value, isnull, typeid, typetypmod);
	}
	PG_CATCH();
	{
		MemoryContextSwitchTo(oldctx);
		PG_RE_THROW();
	}
	PG_END_TRY();
	MemoryContextSwitchTo(oldctx);

	return;
}

/* ----------
 * exec_eval_integer		Evaluate an expression, coerce result to int4
 *
 * Note we do not do exec_eval_cleanup here; the caller must do it at
 * some later point.  (We do this because the caller may be holding the
 * results of other, pass-by-reference, expression evaluations, such as
 * an array value to be subscripted.)
 * ----------
 */
static int
exec_eval_integer(PLiSQL_execstate * estate,
				  PLiSQL_expr * expr,
				  bool *isNull)
{
	Datum		exprdatum;
	Oid			exprtypeid;
	int32		exprtypmod;

	exprdatum = exec_eval_expr(estate, expr, isNull, &exprtypeid, &exprtypmod);
	exprdatum = exec_cast_value(estate, exprdatum, isNull,
								exprtypeid, exprtypmod,
								INT4OID, -1);
	return DatumGetInt32(exprdatum);
}

/* ----------
 * exec_eval_boolean		Evaluate an expression, coerce result to bool
 *
 * Note we do not do exec_eval_cleanup here; the caller must do it at
 * some later point.
 * ----------
 */
static bool
exec_eval_boolean(PLiSQL_execstate * estate,
				  PLiSQL_expr * expr,
				  bool *isNull)
{
	Datum		exprdatum;
	Oid			exprtypeid;
	int32		exprtypmod;

	exprdatum = exec_eval_expr(estate, expr, isNull, &exprtypeid, &exprtypmod);
	exprdatum = exec_cast_value(estate, exprdatum, isNull,
								exprtypeid, exprtypmod,
								BOOLOID, -1);
	return DatumGetBool(exprdatum);
}

/* ----------
 * exec_eval_expr			Evaluate an expression and return
 *					the result Datum, along with data type/typmod.
 *
 * NOTE: caller must do exec_eval_cleanup when done with the Datum.
 * ----------
 */
static Datum
exec_eval_expr(PLiSQL_execstate * estate,
			   PLiSQL_expr * expr,
			   bool *isNull,
			   Oid *rettype,
			   int32 *rettypmod)
{
	Datum		result = 0;
	int			rc;
	Form_pg_attribute attr;

	/*
	 * If first time through, create a plan for this expression.
	 */
	if (expr->plan == NULL)
		exec_prepare_plan(estate, expr, CURSOR_OPT_PARALLEL_OK);

	/*
	 * If this is a simple expression, bypass SPI and use the executor
	 * directly
	 */
	if (exec_eval_simple_expr(estate, expr,
							  &result, isNull, rettype, rettypmod))
		return result;

	/*
	 * Else do it the hard way via exec_run_select
	 */
	rc = exec_run_select(estate, expr, 0, NULL);
	if (rc != SPI_OK_SELECT)
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("query did not return data"),
				 errcontext("query: %s", expr->query)));

	/*
	 * Check that the expression returns exactly one column...
	 */
	if (estate->eval_tuptable->tupdesc->natts != 1)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg_plural("query returned %d column",
							   "query returned %d columns",
							   estate->eval_tuptable->tupdesc->natts,
							   estate->eval_tuptable->tupdesc->natts),
				 errcontext("query: %s", expr->query)));

	/*
	 * ... and get the column's datatype.
	 */
	attr = TupleDescAttr(estate->eval_tuptable->tupdesc, 0);
	*rettype = attr->atttypid;
	*rettypmod = attr->atttypmod;

	/*
	 * If there are no rows selected, the result is a NULL of that type.
	 */
	if (estate->eval_processed == 0)
	{
		*isNull = true;
		return (Datum) 0;
	}

	/*
	 * Check that the expression returned no more than one row.
	 */
	if (estate->eval_processed != 1)
		ereport(ERROR,
				(errcode(ERRCODE_CARDINALITY_VIOLATION),
				 errmsg("query returned more than one row"),
				 errcontext("query: %s", expr->query)));

	/*
	 * Return the single result Datum.
	 */
	return SPI_getbinval(estate->eval_tuptable->vals[0],
						 estate->eval_tuptable->tupdesc, 1, isNull);
}


/* ----------
 * exec_run_select			Execute a select query
 * ----------
 */
static int
exec_run_select(PLiSQL_execstate * estate,
				PLiSQL_expr * expr, long maxtuples, Portal *portalP)
{
	ParamListInfo paramLI;
	int			rc;

	/*
	 * On the first call for this expression generate the plan.
	 *
	 * If we don't need to return a portal, then we're just going to execute
	 * the query immediately, which means it's OK to use a parallel plan, even
	 * if the number of rows being fetched is limited.  If we do need to
	 * return a portal (i.e., this is for a FOR loop), the user's code might
	 * invoke additional operations inside the FOR loop, making parallel query
	 * unsafe.  In any case, we don't expect any cursor operations to be done,
	 * so specify NO_SCROLL for efficiency and semantic safety.
	 */
	if (expr->plan == NULL)
	{
		int			cursorOptions = CURSOR_OPT_NO_SCROLL;

		if (portalP == NULL)
			cursorOptions |= CURSOR_OPT_PARALLEL_OK;
		exec_prepare_plan(estate, expr, cursorOptions);
	}

	/*
	 * Set up ParamListInfo to pass to executor
	 */
	paramLI = setup_param_list(estate, expr);

	/*
	 * If a portal was requested, put the query and paramlist into the portal
	 */
	if (portalP != NULL)
	{
		*portalP = SPI_cursor_open_with_paramlist(NULL, expr->plan,
												  paramLI,
												  estate->readonly_func);
		if (*portalP == NULL)
			elog(ERROR, "could not open implicit cursor for query \"%s\": %s",
				 expr->query, SPI_result_code_string(SPI_result));
		exec_eval_cleanup(estate);
		return SPI_OK_CURSOR;
	}

	/*
	 * Execute the query
	 */
	rc = SPI_execute_plan_with_paramlist(expr->plan, paramLI,
										 estate->readonly_func, maxtuples);
	if (rc != SPI_OK_SELECT)
	{
		/*
		 * SELECT INTO deserves a special error message, because "query is not
		 * a SELECT" is not very helpful in that case.
		 */
		if (rc == SPI_OK_SELINTO)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("query is SELECT INTO, but it should be plain SELECT"),
					 errcontext("query: %s", expr->query)));
		else
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("query is not a SELECT"),
					 errcontext("query: %s", expr->query)));
	}

	/* Save query results for eventual cleanup */
	Assert(estate->eval_tuptable == NULL);
	estate->eval_tuptable = SPI_tuptable;
	estate->eval_processed = SPI_processed;

	return rc;
}


/*
 * exec_for_query --- execute body of FOR loop for each row from a portal
 *
 * Used by exec_stmt_fors, exec_stmt_forc and exec_stmt_dynfors
 */
static int
exec_for_query(PLiSQL_execstate * estate, PLiSQL_stmt_forq * stmt,
			   Portal portal, bool prefetch_ok)
{
	PLiSQL_variable *var;
	SPITupleTable *tuptab;
	bool		found = false;
	int			rc = PLISQL_RC_OK;
	uint64		previous_id = INVALID_TUPLEDESC_IDENTIFIER;
	bool		tupdescs_match = true;
	uint64		n;

	/* Fetch loop variable's datum entry */
	var = (PLiSQL_variable *) plisql_get_datum(estate,
											   estate->datums[stmt->var->dno]);

	/*
	 * Make sure the portal doesn't get closed by the user statements we
	 * execute.
	 */
	PinPortal(portal);

	/*
	 * In a non-atomic context, we dare not prefetch, even if it would
	 * otherwise be safe.  Aside from any semantic hazards that that might
	 * create, if we prefetch toasted data and then the user commits the
	 * transaction, the toast references could turn into dangling pointers.
	 * (Rows we haven't yet fetched from the cursor are safe, because the
	 * PersistHoldablePortal mechanism handles this scenario.)
	 */
	if (!estate->atomic)
		prefetch_ok = false;

	/*
	 * Fetch the initial tuple(s).  If prefetching is allowed then we grab a
	 * few more rows to avoid multiple trips through executor startup
	 * overhead.
	 */
	SPI_cursor_fetch(portal, true, prefetch_ok ? 10 : 1);
	tuptab = SPI_tuptable;
	n = SPI_processed;

	/*
	 * If the query didn't return any rows, set the target to NULL and fall
	 * through with found = false.
	 */
	if (n == 0)
	{
		exec_move_row(estate, var, NULL, tuptab->tupdesc);
		exec_eval_cleanup(estate);
	}
	else
		found = true;			/* processed at least one tuple */

	/*
	 * Now do the loop
	 */
	while (n > 0)
	{
		uint64		i;

		for (i = 0; i < n; i++)
		{
			/*
			 * Assign the tuple to the target.  Here, because we know that all
			 * loop iterations should be assigning the same tupdesc, we can
			 * optimize away repeated creations of expanded records with
			 * identical tupdescs.  Testing for changes of er_tupdesc_id is
			 * reliable even if the loop body contains assignments that
			 * replace the target's value entirely, because it's assigned from
			 * a process-global counter.  The case where the tupdescs don't
			 * match could possibly be handled more efficiently than this
			 * coding does, but it's not clear extra effort is worthwhile.
			 */
			if (var->dtype == PLISQL_DTYPE_REC)
			{
				PLiSQL_rec *rec = (PLiSQL_rec *) var;

				if (rec->erh &&
					rec->erh->er_tupdesc_id == previous_id &&
					tupdescs_match)
				{
					/* Only need to assign a new tuple value */
					expanded_record_set_tuple(rec->erh, tuptab->vals[i],
											  true, !estate->atomic);
				}
				else
				{
					/*
					 * First time through, or var's tupdesc changed in loop,
					 * or we have to do it the hard way because type coercion
					 * is needed.
					 */
					exec_move_row(estate, var,
								  tuptab->vals[i], tuptab->tupdesc);

					/*
					 * Check to see if physical assignment is OK next time.
					 * Once the tupdesc comparison has failed once, we don't
					 * bother rechecking in subsequent loop iterations.
					 */
					if (tupdescs_match)
					{
						tupdescs_match =
							(rec->rectypeid == RECORDOID ||
							 rec->rectypeid == tuptab->tupdesc->tdtypeid ||
							 compatible_tupdescs(tuptab->tupdesc,
												 expanded_record_get_tupdesc(rec->erh)));
					}
					previous_id = rec->erh->er_tupdesc_id;
				}
			}
			else
				exec_move_row(estate, var, tuptab->vals[i], tuptab->tupdesc);

			exec_eval_cleanup(estate);

			/*
			 * Execute the statements
			 */
			rc = exec_stmts(estate, stmt->body);

			LOOP_RC_PROCESSING(stmt->label, goto loop_exit);
		}

		SPI_freetuptable(tuptab);

		/*
		 * Fetch more tuples.  If prefetching is allowed, grab 50 at a time.
		 */
		SPI_cursor_fetch(portal, true, prefetch_ok ? 50 : 1);
		tuptab = SPI_tuptable;
		n = SPI_processed;
	}

loop_exit:

	/*
	 * Release last group of tuples (if any)
	 */
	SPI_freetuptable(tuptab);

	UnpinPortal(portal);

	/*
	 * Set the FOUND variable to indicate the result of executing the loop
	 * (namely, whether we looped one or more times). This must be set last so
	 * that it does not interfere with the value of the FOUND variable inside
	 * the loop processing itself.
	 */
	exec_set_found(estate, found);

	return rc;
}


/* ----------
 * exec_eval_simple_expr -		Evaluate a simple expression returning
 *								a Datum by directly calling ExecEvalExpr().
 *
 * If successful, store results into *result, *isNull, *rettype, *rettypmod
 * and return true.  If the expression cannot be handled by simple evaluation,
 * return false.
 *
 * Because we only store one execution tree for a simple expression, we
 * can't handle recursion cases.  So, if we see the tree is already busy
 * with an evaluation in the current xact, we just return false and let the
 * caller run the expression the hard way.  (Other alternatives such as
 * creating a new tree for a recursive call either introduce memory leaks,
 * or add enough bookkeeping to be doubtful wins anyway.)  Another case that
 * is covered by the expr_simple_in_use test is where a previous execution
 * of the tree was aborted by an error: the tree may contain bogus state
 * so we dare not re-use it.
 *
 * It is possible that we'd need to replan a simple expression; for example,
 * someone might redefine a SQL function that had been inlined into the simple
 * expression.  That cannot cause a simple expression to become non-simple (or
 * vice versa), but we do have to handle replacing the expression tree.
 *
 * Note: if pass-by-reference, the result is in the eval_mcontext.
 * It will be freed when exec_eval_cleanup is done.
 * ----------
 */
static bool
exec_eval_simple_expr(PLiSQL_execstate * estate,
					  PLiSQL_expr * expr,
					  Datum *result,
					  bool *isNull,
					  Oid *rettype,
					  int32 *rettypmod)
{
	ExprContext *econtext = estate->eval_econtext;
	LocalTransactionId curlxid = MyProc->vxid.lxid;
	ParamListInfo paramLI;
	void	   *save_setup_arg;
	bool		need_snapshot;
	MemoryContext oldcontext;

	/*
	 * Forget it if expression wasn't simple before.
	 */
	if (expr->expr_simple_expr == NULL)
		return false;

	/*
	 * If expression is in use in current xact, don't touch it.
	 */
	if (unlikely(expr->expr_simple_in_use) &&
		expr->expr_simple_lxid == curlxid)
		return false;

	/*
	 * Ensure that there's a portal-level snapshot, in case this simple
	 * expression is the first thing evaluated after a COMMIT or ROLLBACK.
	 * We'd have to do this anyway before executing the expression, so we
	 * might as well do it now to ensure that any possible replanning doesn't
	 * need to take a new snapshot.
	 */
	EnsurePortalSnapshotExists();

	/*
	 * Check to see if the cached plan has been invalidated.  If not, and this
	 * is the first use in the current transaction, save a plan refcount in
	 * the simple-expression resowner.
	 */
	if (likely(CachedPlanIsSimplyValid(expr->expr_simple_plansource,
									   expr->expr_simple_plan,
									   (expr->expr_simple_plan_lxid != curlxid ?
										estate->simple_eval_resowner : NULL))))
	{
		/*
		 * It's still good, so just remember that we have a refcount on the
		 * plan in the current transaction.  (If we already had one, this
		 * assignment is a no-op.)
		 */
		expr->expr_simple_plan_lxid = curlxid;
	}
	else
	{
		/* Need to replan */
		CachedPlan *cplan;

		/*
		 * If we have a valid refcount on some previous version of the plan,
		 * release it, so we don't leak plans intra-transaction.
		 */
		if (expr->expr_simple_plan_lxid == curlxid)
			ReleaseCachedPlan(expr->expr_simple_plan,
							  estate->simple_eval_resowner);

		/*
		 * Reset to "not simple" to leave sane state (with no dangling
		 * pointers) in case we fail while replanning.  We'll need to
		 * re-determine simplicity and R/W optimizability anyway, since those
		 * could change with the new plan.  expr_simple_plansource can be left
		 * alone however, as that cannot move.
		 */
		expr->expr_simple_expr = NULL;
		expr->expr_rwopt = PLISQL_RWOPT_UNKNOWN;
		expr->expr_rw_param = NULL;
		expr->expr_simple_plan = NULL;
		expr->expr_simple_plan_lxid = InvalidLocalTransactionId;

		/* Do the replanning work in the eval_mcontext */
		oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));
		cplan = SPI_plan_get_cached_plan(expr->plan);
		MemoryContextSwitchTo(oldcontext);

		/*
		 * We can't get a failure here, because the number of
		 * CachedPlanSources in the SPI plan can't change from what
		 * exec_simple_check_plan saw; it's a property of the raw parsetree
		 * generated from the query text.
		 */
		Assert(cplan != NULL);

		/*
		 * This test probably wouldn't fail either, but if it does, cope by
		 * declaring the plan to be non-simple.  On success, we'll acquire a
		 * refcount on the new plan, stored in simple_eval_resowner.
		 */
		if (CachedPlanAllowsSimpleValidityCheck(expr->expr_simple_plansource,
												cplan,
												estate->simple_eval_resowner))
		{
			/* Remember that we have the refcount */
			expr->expr_simple_plan = cplan;
			expr->expr_simple_plan_lxid = curlxid;
		}
		else
		{
			/* Release SPI_plan_get_cached_plan's refcount */
			ReleaseCachedPlan(cplan, CurrentResourceOwner);
			/* Mark expression as non-simple, and fail */
			expr->expr_simple_expr = NULL;
			expr->expr_rw_param = NULL;
			return false;
		}

		/*
		 * SPI_plan_get_cached_plan acquired a plan refcount stored in the
		 * active resowner.  We don't need that anymore, so release it.
		 */
		ReleaseCachedPlan(cplan, CurrentResourceOwner);

		/* Extract desired scalar expression from cached plan */
		exec_save_simple_expr(expr, cplan);
	}

	/*
	 * Pass back previously-determined result type.
	 */
	*rettype = expr->expr_simple_type;
	*rettypmod = expr->expr_simple_typmod;

	/*
	 * Set up ParamListInfo to pass to executor.  For safety, save and restore
	 * estate->paramLI->parserSetupArg around our use of the param list.
	 */
	paramLI = estate->paramLI;
	save_setup_arg = paramLI->parserSetupArg;

	/*
	 * We can skip using setup_param_list() in favor of just doing this
	 * unconditionally, because there's no need for the optimization of
	 * possibly setting ecxt_param_list_info to NULL; we've already forced use
	 * of a generic plan.
	 */
	paramLI->parserSetupArg = expr;
	econtext->ecxt_param_list_info = paramLI;

	/*
	 * Prepare the expression for execution, if it's not been done already in
	 * the current transaction.  (This will be forced to happen if we called
	 * exec_save_simple_expr above.)
	 */
	if (unlikely(expr->expr_simple_lxid != curlxid))
	{
		oldcontext = MemoryContextSwitchTo(estate->simple_eval_estate->es_query_cxt);
		expr->expr_simple_state =
			ExecInitExprWithParams(expr->expr_simple_expr,
								   econtext->ecxt_param_list_info);
		expr->expr_simple_in_use = false;
		expr->expr_simple_lxid = curlxid;
		MemoryContextSwitchTo(oldcontext);
	}

	/*
	 * We have to do some of the things SPI_execute_plan would do, in
	 * particular push a new snapshot so that stable functions within the
	 * expression can see updates made so far by our own function.  However,
	 * we can skip doing that (and just invoke the expression with the same
	 * snapshot passed to our function) in some cases, which is useful because
	 * it's quite expensive relative to the cost of a simple expression.  We
	 * can skip it if the expression contains no stable or volatile functions;
	 * immutable functions shouldn't need to see our updates.  Also, if this
	 * is a read-only function, we haven't made any updates so again it's okay
	 * to skip.
	 */
	oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));
	need_snapshot = (expr->expr_simple_mutable && !estate->readonly_func);
	if (need_snapshot)
	{
		CommandCounterIncrement();
		PushActiveSnapshot(GetTransactionSnapshot());
	}

	/*
	 * Mark expression as busy for the duration of the ExecEvalExpr call.
	 */
	expr->expr_simple_in_use = true;

	/*
	 * Finally we can call the executor to evaluate the expression
	 */
	*result = ExecEvalExpr(expr->expr_simple_state,
						   econtext,
						   isNull);

	/* Assorted cleanup */
	expr->expr_simple_in_use = false;

	econtext->ecxt_param_list_info = NULL;

	paramLI->parserSetupArg = save_setup_arg;

	if (need_snapshot)
		PopActiveSnapshot();

	MemoryContextSwitchTo(oldcontext);

	/*
	 * That's it.
	 */
	return true;
}


/*
 * Create a ParamListInfo to pass to SPI
 *
 * We use a single ParamListInfo struct for all SPI calls made to evaluate
 * PLISQL_exprs in this estate.  It contains no per-param data, just hook
 * functions, so it's effectively read-only for SPI.
 *
 * An exception from pure read-only-ness is that the parserSetupArg points
 * to the specific PLiSQL_expr being evaluated.  This is not an issue for
 * statement-level callers, but lower-level callers must save and restore
 * estate->paramLI->parserSetupArg just in case there's an active evaluation
 * at an outer call level.  (A plausible alternative design would be to
 * create a ParamListInfo struct for each PLiSQL_expr, but for the moment
 * that seems like a waste of memory.)
 */
static ParamListInfo
setup_param_list(PLiSQL_execstate * estate, PLiSQL_expr * expr)
{
	ParamListInfo paramLI;

	/*
	 * We must have created the SPIPlan already (hence, query text has been
	 * parsed/analyzed at least once); else we cannot rely on expr->paramnos.
	 */
	Assert(expr->plan != NULL);

	/*
	 * We only need a ParamListInfo if the expression has parameters.
	 */
	if (!bms_is_empty(expr->paramnos))
	{
		/* Use the common ParamListInfo */
		paramLI = estate->paramLI;

		/*
		 * Set up link to active expr where the hook functions can find it.
		 * Callers must save and restore parserSetupArg if there is any chance
		 * that they are interrupting an active use of parameters.
		 */
		paramLI->parserSetupArg = expr;

		/*
		 * Also make sure this is set before parser hooks need it.  There is
		 * no need to save and restore, since the value is always correct once
		 * set.  (Should be set already, but let's make sure.)
		 */
		expr->func = estate->func;
	}
	else
	{
		/*
		 * Expression requires no parameters.  Be sure we represent this case
		 * as a NULL ParamListInfo, so that plancache.c knows there is no
		 * point in a custom plan.
		 */
		paramLI = NULL;
	}
	return paramLI;
}

/*
 * plisql_param_fetch		paramFetch callback for dynamic parameter fetch
 *
 * We always use the caller's workspace to construct the returned struct.
 *
 * Note: this is no longer used during query execution.  It is used during
 * planning (with speculative == true) and when the ParamListInfo we supply
 * to the executor is copied into a cursor portal or transferred to a
 * parallel child process.
 */
static ParamExternData *
plisql_param_fetch(ParamListInfo params,
				   int paramid, bool speculative,
				   ParamExternData *prm)
{
	int			dno;
	PLiSQL_execstate *estate;
	PLiSQL_expr *expr;
	PLiSQL_datum *datum;
	bool		ok = true;
	int32		prmtypmod;
	PLiSQL_package *package = NULL;

	/* paramid's are 1-based, but dnos are 0-based */
	dno = paramid - 1;
	Assert(dno >= 0 && dno < params->numParams);

	/* fetch back the hook data */
	estate = (PLiSQL_execstate *) params->paramFetchArg;
	expr = (PLiSQL_expr *) params->parserSetupArg;
	Assert(params->numParams == estate->ndatums);

	/* now we can access the target datum */
	datum = estate->datums[dno];

	/*
	 * Since copyParamList() or SerializeParamList() will try to materialize
	 * every single parameter slot, it's important to return a dummy param
	 * when asked for a datum that's not supposed to be used by this SQL
	 * expression.  Otherwise we risk failures in exec_eval_datum(), or
	 * copying a lot more data than necessary.
	 */
	if (!bms_is_member(dno, expr->paramnos))
		ok = false;

	/* maybe come from a package var */
	if (datum->dtype == PLISQL_DTYPE_PACKAGE_DATUM)
	{
		PLiSQL_pkg_datum *pkgdatum = (PLiSQL_pkg_datum *) datum;

		datum = plisql_get_datum(estate, datum);
		package = (PLiSQL_package *) pkgdatum->item->source;
	}

	/*
	 * If the access is speculative, we prefer to return no data rather than
	 * to fail in exec_eval_datum().  Check the likely failure cases.
	 */
	else if (speculative)
	{
		switch (datum->dtype)
		{
			case PLISQL_DTYPE_VAR:
			case PLISQL_DTYPE_PROMISE:
				/* always safe */
				break;

			case PLISQL_DTYPE_ROW:
				/* should be safe in all interesting cases */
				break;

			case PLISQL_DTYPE_REC:
				/* always safe (might return NULL, that's fine) */
				break;

			case PLISQL_DTYPE_RECFIELD:
				{
					PLiSQL_recfield *recfield = (PLiSQL_recfield *) datum;
					PLiSQL_rec *rec;

					/* maybe come from a package */
					if (package != NULL)
						rec = (PLiSQL_rec *) (package->source.datums[recfield->recparentno]);
					else
						rec = (PLiSQL_rec *) (estate->datums[recfield->recparentno]);

					/*
					 * If record variable is NULL, don't risk anything.
					 */
					if (rec->erh == NULL)
						ok = false;

					/*
					 * Look up the field's properties if we have not already,
					 * or if the tuple descriptor ID changed since last time.
					 */
					else if (unlikely(recfield->rectupledescid != rec->erh->er_tupdesc_id))
					{
						if (expanded_record_lookup_field(rec->erh,
														 recfield->fieldname,
														 &recfield->finfo))
							recfield->rectupledescid = rec->erh->er_tupdesc_id;
						else
							ok = false;
					}
					break;
				}

			default:
				ok = false;
				break;
		}
	}

	/* Return "no such parameter" if not ok */
	if (!ok)
	{
		prm->value = (Datum) 0;
		prm->isnull = true;
		prm->pflags = 0;
		prm->ptype = InvalidOid;
		return prm;
	}

	/* OK, evaluate the value and store into the return struct */
	exec_eval_datum(estate, datum,
					&prm->ptype, &prmtypmod,
					&prm->value, &prm->isnull);

	if (params->outparamSetup)
	{
		prm->pflags = 0;
	}
	else
	{
		/* always mark params as "const" for executor's purposes */
		prm->pflags = PARAM_FLAG_CONST;
	}

	/*
	 * If it's a read/write expanded datum, convert reference to read-only.
	 * (There's little point in trying to optimize read/write parameters,
	 * given the cases in which this function is used.)
	 */
	if (datum->dtype == PLISQL_DTYPE_VAR)
		prm->value = MakeExpandedObjectReadOnly(prm->value,
												prm->isnull,
												((PLiSQL_var *) datum)->datatype->typlen);
	else if (datum->dtype == PLISQL_DTYPE_REC)
		prm->value = MakeExpandedObjectReadOnly(prm->value,
												prm->isnull,
												-1);

	return prm;
}

/*
 * plisql_param_compile		paramCompile callback for plisql parameters
 */
static void
plisql_param_compile(ParamListInfo params, Param *param,
					 ExprState *state,
					 Datum *resv, bool *resnull)
{
	PLiSQL_execstate *estate;
	PLiSQL_expr *expr;
	int			dno;
	PLiSQL_datum *datum;
	ExprEvalStep scratch;

	/* fetch back the hook data */
	estate = (PLiSQL_execstate *) params->paramFetchArg;
	expr = (PLiSQL_expr *) params->parserSetupArg;

	/* paramid's are 1-based, but dnos are 0-based */
	dno = param->paramid - 1;
	Assert(dno >= 0 && dno < estate->ndatums);

	/* now we can access the target datum */
	datum = plisql_get_datum(estate, estate->datums[dno]);
	dno = datum->dno;

	scratch.opcode = EEOP_PARAM_CALLBACK;
	scratch.resvalue = resv;
	scratch.resnull = resnull;

	/*
	 * Select appropriate eval function.
	 *
	 * First, if this Param references the same varlena-type DTYPE_VAR datum
	 * that is the target of the assignment containing this simple expression,
	 * then it's possible we will be able to optimize handling of R/W expanded
	 * datums.  We don't want to do the work needed to determine that unless
	 * we actually see a R/W expanded datum at runtime, so install a checking
	 * function that will figure that out when needed.
	 *
	 * Otherwise, it seems worth special-casing DTYPE_VAR and DTYPE_RECFIELD
	 * for performance.  Also, we can determine in advance whether
	 * MakeExpandedObjectReadOnly() will be required.  Currently, only
	 * VAR/PROMISE and REC datums could contain read/write expanded objects.
	 */
	if (datum->dtype == PLISQL_DTYPE_VAR &&
		param->paramtype == PLISQL_COLLECTIONOID)
	{
		/*
		 * A collection-context Param (PLISQL_PARAM_COLLECTION_VALUE),
		 * delivering the variable's own collection to a collection-aware
		 * expression.
		 *
		 * THIS TEST MUST COME BEFORE THE DTYPE_VAR BRANCH BELOW, AND THAT
		 * ORDERING IS MANDATORY, NOT STYLISTIC.  The branch below selects
		 * plisql_param_eval_var_check/_ro/_transfer, all of which hand over
		 * the STORED value -- the variable's elem[] cache.  Delivering
		 * that to an expression whose Param is typed plisql_collection would
		 * let an adapter read an ExpandedArrayHeader as a collection: the
		 * same class of mis-cast that stopped the first cutover attempt,
		 * only in the opposite direction.  The ordering stops being
		 * load-bearing once storage holds expanded collections.
		 */
		scratch.d.cparam.paramfunc = plisql_param_eval_collection;
	}
	else if (datum->dtype == PLISQL_DTYPE_VAR &&
			 ((PLiSQL_var *) datum)->datatype->tbltype != NULL)
	{
		/*
		 * An ordinary elem[]-typed reference to a collection variable.  Its
		 * storage may hold an expanded collection, which array machinery
		 * must never receive, so it is flattened on the way into the
		 * expression.
		 *
		 * The flattened value belongs to the collection.  A package variable
		 * can be changed by any routine of its package, and a variable of a
		 * function with nested subprograms by a nested subprogram when it
		 * returns.  For those, copy the value unless the expression cannot
		 * run such code; only a simple expression is checked, any other is
		 * assumed to be able to.  A simple expression is treated as able to
		 * if it calls user-written code or any function that is not
		 * immutable: some built-in functions (query_to_xml(), cursor_to_xml(),
		 * table_to_xml()) run arbitrary SQL.  The user-code check comes
		 * first, because it stops at package and nested-subprogram calls,
		 * whose function OIDs are not pg_proc entries.
		 */
		PLiSQL_var *var = (PLiSQL_var *) datum;
		bool		can_change = OidIsValid(var->pkgoid) ||
			estate->func->nsubprocfuncs > 0;
		bool		is_simple = expr != NULL &&
			expr->expr_simple_expr != NULL &&
			state->expr == expr->expr_simple_expr;

		if (can_change &&
			(!is_simple ||
			 plisql_expr_may_run_user_code((Node *) expr->expr_simple_expr,
										   NULL) ||
			 contain_mutable_functions((Node *) expr->expr_simple_expr)))
			scratch.d.cparam.paramfunc = plisql_param_eval_collection_flat_copy;
		else
			scratch.d.cparam.paramfunc = plisql_param_eval_collection_flat;
	}
	else if (datum->dtype == PLISQL_DTYPE_VAR)
	{
		bool		isvarlena = (((PLiSQL_var *) datum)->datatype->typlen == -1);

		/*
		 * dno has just been rebound to the resolved datum's own dno, which
		 * for a package-qualified reference lives in the package's datum
		 * namespace, not the calling function's.  plisql_param_eval_var_check
		 * (below) indexes estate->datums[dno] directly without regard to
		 * pkgoid, so comparing this dno against expr->target_param (a dno in
		 * the calling function's namespace) is only meaningful when the
		 * datum isn't package-qualified; otherwise a coincidental numeric
		 * match causes it to read an unrelated local variable at runtime.
		 */
		if (isvarlena && dno == expr->target_param && expr->expr_simple_expr &&
			!OidIsValid(((PLiSQL_var *) datum)->pkgoid))
			scratch.d.cparam.paramfunc = plisql_param_eval_var_check;
		else if (isvarlena)
			scratch.d.cparam.paramfunc = plisql_param_eval_var_ro;
		else
			scratch.d.cparam.paramfunc = plisql_param_eval_var;
	}
	else if (datum->dtype == PLISQL_DTYPE_RECFIELD)
		scratch.d.cparam.paramfunc = plisql_param_eval_recfield;
	else if (datum->dtype == PLISQL_DTYPE_PROMISE)
	{
		if (((PLiSQL_var *) datum)->datatype->typlen == -1)
			scratch.d.cparam.paramfunc = plisql_param_eval_generic_ro;
		else
			scratch.d.cparam.paramfunc = plisql_param_eval_generic;
	}
	else if (datum->dtype == PLISQL_DTYPE_REC)
		scratch.d.cparam.paramfunc = plisql_param_eval_generic_ro;
	else
		scratch.d.cparam.paramfunc = plisql_param_eval_generic;

	/*
	 * Note: it's tempting to use paramarg to store the estate pointer and
	 * thereby save an indirection or two in the eval functions.  But that
	 * doesn't work because the compiled expression might be used with
	 * different estates for the same PL/pgSQL function.  Instead, store
	 * pointers to the PLiSQL_expr as well as this specific Param, to support
	 * plisql_param_eval_var_check().
	 */
	scratch.d.cparam.paramarg = expr;
	scratch.d.cparam.paramarg2 = param;
	scratch.d.cparam.paramid = param->paramid;
	scratch.d.cparam.paramtype = param->paramtype;
	scratch.d.cparam.pkgoid = datum->pkgoid;
	scratch.d.cparam.paramid = dno + 1;
	ExprEvalPushStep(state, &scratch);
}

/*
 * Safety checks shared by every "ordinary" (non-collection) DTYPE_VAR Param
 * evaluation variant below.  The second is the invariant the Param-type
 * check alone cannot express: an ordinary evaluation variant must never be
 * looking at collection-backed storage, because it passes the stored value
 * straight through to array machinery.  Both sides of the type check are
 * elem[] in that case, so only this catches it.
 */
static inline void
assert_ordinary_param_datum(PLiSQL_var * var, ExprEvalStep *op)
{
	Assert(var->datatype->typoid == op->d.cparam.paramtype);
	Assert(var->isnull || var->datatype->typlen != -1 ||
		   !DatumIsExpandedCollection(var->value));
}

/*
 * plisql_param_eval_var_check		evaluation of EEOP_PARAM_CALLBACK step
 *
 * This is specialized to the case of DTYPE_VAR variables for which
 * we may need to determine the applicability of a read/write optimization,
 * but we've not done that yet.  The work to determine applicability will
 * be done at most once (per construction of the PL/pgSQL function's cache
 * entry) when we first see that the target variable's old value is a R/W
 * expanded object.  If we never do see that, nothing is lost: the amount
 * of work done by this function in that case is just about the same as
 * what would be done by plisql_param_eval_var_ro, which is what we'd
 * have used otherwise.
 */
static void
plisql_param_eval_var_check(ExprState *state, ExprEvalStep *op,
							ExprContext *econtext)
{
	ParamListInfo params;
	PLiSQL_execstate *estate;
	int			dno = op->d.cparam.paramid - 1;
	PLiSQL_var *var;

	/* fetch back the hook data */
	params = econtext->ecxt_param_list_info;
	estate = (PLiSQL_execstate *) params->paramFetchArg;
	Assert(dno >= 0 && dno < estate->ndatums);

	/* now we can access the target datum */
	var = (PLiSQL_var *) estate->datums[dno];
	Assert(var->dtype == PLISQL_DTYPE_VAR);

	/*
	 * If the variable's current value is a R/W expanded object, it's time to
	 * decide whether/how to optimize the assignment.
	 */
	if (!var->isnull &&
		VARATT_IS_EXTERNAL_EXPANDED_RW(DatumGetPointer(var->value)))
	{
		PLiSQL_expr *expr = (PLiSQL_expr *) op->d.cparam.paramarg;
		Param	   *param = (Param *) op->d.cparam.paramarg2;

		/*
		 * We might have already figured this out while evaluating some other
		 * Param referencing the same variable, so check expr_rwopt first.
		 */
		if (expr->expr_rwopt == PLISQL_RWOPT_UNKNOWN)
			exec_check_rw_parameter(expr, op->d.cparam.paramid);

		/*
		 * Update the callback pointer to match what we decided to do, so that
		 * this function will not be called again.  Then pass off this
		 * execution to the newly-selected function.
		 */
		switch (expr->expr_rwopt)
		{
			case PLISQL_RWOPT_UNKNOWN:
				Assert(false);
				break;
			case PLISQL_RWOPT_NOPE:
				/* Force the value to read-only in all future executions */
				op->d.cparam.paramfunc = plisql_param_eval_var_ro;
				plisql_param_eval_var_ro(state, op, econtext);
				break;
			case PLISQL_RWOPT_TRANSFER:
				/* There can be only one matching Param in this case */
				Assert(param == expr->expr_rw_param);
				/* When the value is read/write, transfer to exec context */
				op->d.cparam.paramfunc = plisql_param_eval_var_transfer;
				plisql_param_eval_var_transfer(state, op, econtext);
				break;
			case PLISQL_RWOPT_INPLACE:
				if (param == expr->expr_rw_param)
				{
					/* When the value is read/write, deliver it as-is */
					op->d.cparam.paramfunc = plisql_param_eval_var;
					plisql_param_eval_var(state, op, econtext);
				}
				else
				{
					/* Not the optimizable reference, so force to read-only */
					op->d.cparam.paramfunc = plisql_param_eval_var_ro;
					plisql_param_eval_var_ro(state, op, econtext);
				}
				break;
		}
		return;
	}

	/*
	 * Otherwise, continue to postpone that decision, and execute an inlined
	 * version of exec_eval_datum().  Although this value could potentially
	 * need MakeExpandedObjectReadOnly, we know it doesn't right now.
	 */
	*op->resvalue = var->value;
	*op->resnull = var->isnull;

	assert_ordinary_param_datum(var, op);
}

/*
 * plisql_param_eval_var_transfer		evaluation of EEOP_PARAM_CALLBACK step
 *
 * This is specialized to the case of DTYPE_VAR variables for which
 * we have determined that a read/write expanded value can be handed off
 * into execution of the expression (and then possibly returned to our
 * function's ownership afterwards).  We have to test though, because the
 * variable might not contain a read/write expanded value during this
 * execution.
 */
/*
 * plisql_param_eval_collection_flat
 *
 * An ORDINARY (elem[]-typed) Param referencing a collection variable whose
 * storage now holds an expanded collection.  The stored object must never be
 * handed to array machinery, so it is flattened to a dense elem[] here.  This
 * is the "explicit flatten conversion" half of the two-path contract; without
 * it, migrating storage would make v[1], RAISE '%' and SQL function arguments
 * read an expanded collection as an ExpandedArrayHeader.
 *
 * Read-only by construction: nothing here mutates the collection.  It does
 * populate the object's cached flat value, which lives in the collection's
 * own context and is invalidated by any mutation -- that cache is the point,
 * so repeated ordinary reads do not re-densify.
 */
static void
plisql_param_eval_collection_flat(ExprState *state, ExprEvalStep *op,
								  ExprContext *econtext)
{
	ParamListInfo params;
	PLiSQL_execstate *estate;
	int			dno = op->d.cparam.paramid - 1;
	Oid			pkgoid = op->d.cparam.pkgoid;
	PLiSQL_var *var;

	params = econtext->ecxt_param_list_info;
	estate = (PLiSQL_execstate *) params->paramFetchArg;

	/* a package variable referenced from outside its package */
	if (OidIsValid(pkgoid))
		var = (PLiSQL_var *) get_package_datum_bydno(estate, pkgoid, dno);
	else
	{
		Assert(dno >= 0 && dno < estate->ndatums);
		var = (PLiSQL_var *) estate->datums[dno];
	}
	Assert(var->dtype == PLISQL_DTYPE_VAR);

	if (var->isnull)
	{
		*op->resvalue = (Datum) 0;
		*op->resnull = true;
		return;
	}

	/*
	 * An ordinary elem[] reference to a collection variable reads the
	 * densified cache, so make it current first -- indexed assignment leaves
	 * it stale deliberately, to keep a fill loop from re-densifying on every
	 * element.
	 */
	plisql_var_collection_flatten_sql(estate, var);

	*op->resvalue = MakeExpandedObjectReadOnly(var->value, var->isnull,
											   var->datatype->typlen);
	*op->resnull = var->isnull;

	Assert(var->datatype->typoid == op->d.cparam.paramtype);
}

/*
 * plisql_param_eval_collection_flat, then copy the result.
 *
 * The densified cache belongs to the collection, and any mutation frees it.
 * plisql_param_compile() selects this variant when the rest of the
 * expression can run code that mutates the variable while the expression
 * still holds the value.  The copy goes into CurrentMemoryContext, which the
 * caller of the expression evaluation has set to the context owning its
 * results.
 */
static void
plisql_param_eval_collection_flat_copy(ExprState *state, ExprEvalStep *op,
									   ExprContext *econtext)
{
	plisql_param_eval_collection_flat(state, op, econtext);

	if (!*op->resnull)
		*op->resvalue = datumCopy(*op->resvalue, false, -1);
}

/*
 * Can evaluating an expression run user-written code: a PL/iSQL package
 * routine or nested subprogram, a user-defined function or operator, or a
 * subquery?  Any of these can assign a package variable, and a nested
 * subprogram writes enclosing variables back when it returns.
 *
 * Objects created by initdb in Oracle mode have OIDs at or above
 * FirstNormalObjectId and count as user-defined here; that errs on the side
 * of copying.
 */
static bool
plisql_func_is_user_defined(Oid funcid, void *context)
{
	return funcid >= FirstNormalObjectId;
}

static bool
plisql_expr_may_run_user_code(Node *node, void *context)
{
	if (node == NULL)
		return false;

	if (IsA(node, FuncExpr) &&
		!FUNC_EXPR_FROM_PG_PROC(((FuncExpr *) node)->function_from))
		return true;

	if (check_functions_in_node(node, plisql_func_is_user_defined, NULL))
		return true;

	if (IsA(node, SubLink) || IsA(node, SubPlan) ||
		IsA(node, AlternativeSubPlan) || IsA(node, CoerceToDomain))
		return true;

	return expression_tree_walker(node, plisql_expr_may_run_user_code,
								  context);
}

static void
plisql_param_eval_collection(ExprState *state, ExprEvalStep *op,
							 ExprContext *econtext)
{
	ParamListInfo params;
	PLiSQL_execstate *estate;
	int			dno = op->d.cparam.paramid - 1;
	Oid			pkgoid = op->d.cparam.pkgoid;
	PLiSQL_var *var;

	params = econtext->ecxt_param_list_info;
	estate = (PLiSQL_execstate *) params->paramFetchArg;

	/* a package variable referenced from outside its package */
	if (OidIsValid(pkgoid))
		var = (PLiSQL_var *) get_package_datum_bydno(estate, pkgoid, dno);
	else
	{
		Assert(dno >= 0 && dno < estate->ndatums);
		var = (PLiSQL_var *) estate->datums[dno];
	}
	Assert(var->dtype == PLISQL_DTYPE_VAR);
	Assert(var->datatype->tbltype != NULL);

	/*
	 * An atomically NULL collection stays NULL: it is a different value from
	 * an initialized empty one, and manufacturing an object here would erase
	 * the distinction every collection method depends on.
	 */
	if (var->isnull)
	{
		*op->resvalue = (Datum) 0;
		*op->resnull = true;
		return;
	}

	/*
	 * Hand out the authoritative collection itself, read-only.
	 *
	 * Not the elem[] cache in var->value: that is densified, so a collection
	 * holding a hole would report the wrong subscripts through it -- after a
	 * DELETE(2) on three elements, LAST is 3, but the cache would say 2.
	 *
	 * And not a copy of it either, which is what this did while mutation
	 * still reached the collection through a Param.  Copying made every
	 * "t(i)" O(n) and so every loop over a collection quadratic.  Mutation
	 * is now a statement that calls the runtime directly
	 * (exec_stmt_coll_method, exec_stmt_coll_assign), so the only things
	 * left reading a collection Param are COUNT, EXISTS, FIRST, LAST and
	 * coll(i) -- all read-only.  Nothing can mutate through this pointer,
	 * which is also why the read/write gate that used to be here is gone:
	 * the authoritative collection is never handed out writable at all, so
	 * there is no way for a failed expression to leave it half-updated.
	 *
	 * The borrowed pointer outlives the expression -- the object belongs to
	 * the variable, not to the eval context -- so no lifetime question
	 * arises from not copying.
	 */
	*op->resvalue = plisql_collection_get_expanded_ro(var->collection,
													 op->resnull);
}

static void
plisql_param_eval_var_transfer(ExprState *state, ExprEvalStep *op,
							   ExprContext *econtext)
{
	ParamListInfo params;
	PLiSQL_execstate *estate;
	int			dno = op->d.cparam.paramid - 1;
	PLiSQL_var *var;

	/* fetch back the hook data */
	params = econtext->ecxt_param_list_info;
	estate = (PLiSQL_execstate *) params->paramFetchArg;
	Assert(dno >= 0 && dno < estate->ndatums);

	/* now we can access the target datum */
	var = (PLiSQL_var *) estate->datums[dno];
	Assert(var->dtype == PLISQL_DTYPE_VAR);

	/*
	 * If the variable's current value is a R/W expanded object, transfer its
	 * ownership into the expression execution context, then drop our own
	 * reference to the value by setting the variable to NULL.  That'll be
	 * overwritten (perhaps with this same object) when control comes back
	 * from the expression.
	 */
	if (!var->isnull &&
		VARATT_IS_EXTERNAL_EXPANDED_RW(DatumGetPointer(var->value)))
	{
		*op->resvalue = TransferExpandedObject(var->value,
											   get_eval_mcontext(estate));
		*op->resnull = false;

		var->value = (Datum) 0;
		var->isnull = true;
		var->freeval = false;

		/*
		 * The storage has been handed away wholesale, so no representation
		 * of it may survive here.  Unreachable for a migrated collection
		 * variable -- its value is a flat elem[], not an expanded R/W object
		 * -- but the invariant should hold by construction, not by argument.
		 */
		if (var->collection != NULL)
			plisql_var_collection_clear(var);
	}
	else
	{
		/*
		 * Otherwise we can pass the variable's value directly; we now know
		 * that MakeExpandedObjectReadOnly isn't needed.
		 */
		*op->resvalue = var->value;
		*op->resnull = var->isnull;
	}

	assert_ordinary_param_datum(var, op);
}

/*
 * plisql_param_eval_var		evaluation of EEOP_PARAM_CALLBACK step
 *
 * This is specialized to the case of DTYPE_VAR variables for which
 * we do not need to invoke MakeExpandedObjectReadOnly.
 */
static void
plisql_param_eval_var(ExprState *state, ExprEvalStep *op,
					  ExprContext *econtext)
{
	ParamListInfo params;
	PLiSQL_execstate *estate;
	int			dno = op->d.cparam.paramid - 1;
	PLiSQL_var *var;
	Oid			pkgoid = op->d.cparam.pkgoid;

	/* fetch back the hook data */
	params = econtext->ecxt_param_list_info;
	estate = (PLiSQL_execstate *) params->paramFetchArg;
	if (OidIsValid(pkgoid))
	{
		var = (PLiSQL_var *) get_package_datum_bydno(estate, pkgoid, dno);
	}
	else
	{
		Assert(dno >= 0 && dno < estate->ndatums);

		/* now we can access the target datum */
		var = (PLiSQL_var *) estate->datums[dno];
	}
	Assert(var->dtype == PLISQL_DTYPE_VAR);

	/* inlined version of exec_eval_datum() */
	*op->resvalue = var->value;
	*op->resnull = var->isnull;

	assert_ordinary_param_datum(var, op);
}

/*
 * plisql_param_eval_var_ro		evaluation of EEOP_PARAM_CALLBACK step
 *
 * This is specialized to the case of DTYPE_VAR variables for which
 * we need to invoke MakeExpandedObjectReadOnly.
 */
static void
plisql_param_eval_var_ro(ExprState *state, ExprEvalStep *op,
						 ExprContext *econtext)
{
	ParamListInfo params;
	PLiSQL_execstate *estate;
	int			dno = op->d.cparam.paramid - 1;
	PLiSQL_var *var;
	Oid			pkgoid = op->d.cparam.pkgoid;

	/* fetch back the hook data */
	params = econtext->ecxt_param_list_info;
	estate = (PLiSQL_execstate *) params->paramFetchArg;
	if (OidIsValid(pkgoid))
	{
		var = (PLiSQL_var *) get_package_datum_bydno(estate, pkgoid, dno);
	}
	else
	{
		Assert(dno >= 0 && dno < estate->ndatums);

		/* now we can access the target datum */
		var = (PLiSQL_var *) estate->datums[dno];
	}

	Assert(var->dtype == PLISQL_DTYPE_VAR);

	/*
	 * Inlined version of exec_eval_datum() ... and while we're at it, force
	 * expanded datums to read-only.
	 *
	 * IMPORTANT (Bug #1124 fix): For varlena types that are NOT expanded
	 * objects, we must make a copy of the value into the eval_mcontext,
	 * rather than just returning a pointer to the variable's storage. This is
	 * because nested function calls (a PL/iSQL feature) can happen during
	 * expression evaluation, and when they return, they copy back their global
	 * variables to the parent. This copy-back operation frees the parent's old
	 * variable storage, which would leave us with a dangling pointer if we had
	 * just returned var->value directly.
	 *
	 * For expanded objects (like composite types), we use
	 * MakeExpandedObjectReadOnly which handles them properly.
	 *
	 * By copying to eval_mcontext here, we ensure the value survives for the
	 * duration of the expression evaluation, even if the original variable
	 * storage is freed and reallocated.
	 */
	if (!var->isnull && var->datatype->typlen == -1 &&
		!VARATT_IS_EXTERNAL_EXPANDED(DatumGetPointer(var->value)))
	{
		/* Non-expanded varlena type - make a copy in eval_mcontext */
		MemoryContext oldcxt = MemoryContextSwitchTo(get_eval_mcontext(estate));
		*op->resvalue = datumCopy(var->value, false, -1);
		MemoryContextSwitchTo(oldcxt);
	}
	else
	{
		/* Expanded object, pass-by-value, or null - use standard handling */
		*op->resvalue = MakeExpandedObjectReadOnly(var->value,
												   var->isnull,
												   -1);
	}
	*op->resnull = var->isnull;

	assert_ordinary_param_datum(var, op);
}

/*
 * plisql_param_eval_recfield		evaluation of EEOP_PARAM_CALLBACK step
 *
 * This is specialized to the case of DTYPE_RECFIELD variables, for which
 * we never need to invoke MakeExpandedObjectReadOnly.
 */
static void
plisql_param_eval_recfield(ExprState *state, ExprEvalStep *op,
						   ExprContext *econtext)
{
	ParamListInfo params;
	PLiSQL_execstate *estate;
	int			dno = op->d.cparam.paramid - 1;
	PLiSQL_recfield *recfield;
	PLiSQL_rec *rec;
	ExpandedRecordHeader *erh;
	Oid			pkgoid = op->d.cparam.pkgoid;

	/* fetch back the hook data */
	params = econtext->ecxt_param_list_info;
	estate = (PLiSQL_execstate *) params->paramFetchArg;
	if (OidIsValid(pkgoid))
	{
		recfield = (PLiSQL_recfield *) get_package_datum_bydno(estate,
															   pkgoid, dno);
	}
	else
	{
		Assert(dno >= 0 && dno < estate->ndatums);

		/* now we can access the target datum */
		recfield = (PLiSQL_recfield *) estate->datums[dno];
	}

	Assert(recfield->dtype == PLISQL_DTYPE_RECFIELD);

	/* inline the relevant part of exec_eval_datum */
	if (OidIsValid(recfield->pkgoid))
		rec = (PLiSQL_rec *) get_package_datum_bydno(estate, pkgoid,
													 recfield->recparentno);
	else
		rec = (PLiSQL_rec *) (estate->datums[recfield->recparentno]);
	erh = rec->erh;

	/*
	 * If record variable is NULL, instantiate it if it has a named composite
	 * type, else complain.  (This won't change the logical state of the
	 * record: it's still NULL.)
	 */
	if (erh == NULL)
	{
		instantiate_empty_record_variable(estate, rec);
		erh = rec->erh;
	}

	/*
	 * Look up the field's properties if we have not already, or if the tuple
	 * descriptor ID changed since last time.
	 */
	if (unlikely(recfield->rectupledescid != erh->er_tupdesc_id))
	{
		if (!expanded_record_lookup_field(erh,
										  recfield->fieldname,
										  &recfield->finfo))
			ereport(ERROR,
					(errcode(ERRCODE_UNDEFINED_COLUMN),
					 errmsg("record \"%s\" has no field \"%s\"",
							rec->refname, recfield->fieldname)));
		recfield->rectupledescid = erh->er_tupdesc_id;
	}

	/* OK to fetch the field value. */
	*op->resvalue = expanded_record_get_field(erh,
											  recfield->finfo.fnumber,
											  op->resnull);

	/* safety check -- needed for, eg, record fields */
	if (unlikely(recfield->finfo.ftypeid != op->d.cparam.paramtype))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("type of parameter %d (%s) does not match that when preparing the plan (%s)",
						op->d.cparam.paramid,
						format_type_be(recfield->finfo.ftypeid),
						format_type_be(op->d.cparam.paramtype))));
}

/*
 * plisql_param_eval_generic		evaluation of EEOP_PARAM_CALLBACK step
 *
 * This handles all variable types, but assumes we do not need to invoke
 * MakeExpandedObjectReadOnly.
 */
static void
plisql_param_eval_generic(ExprState *state, ExprEvalStep *op,
						  ExprContext *econtext)
{
	ParamListInfo params;
	PLiSQL_execstate *estate;
	int			dno = op->d.cparam.paramid - 1;
	PLiSQL_datum *datum;
	Oid			datumtype;
	int32		datumtypmod;
	Oid			pkgoid = op->d.cparam.pkgoid;

	/* fetch back the hook data */
	params = econtext->ecxt_param_list_info;
	estate = (PLiSQL_execstate *) params->paramFetchArg;
	if (OidIsValid(pkgoid))
	{
		datum = get_package_datum_bydno(estate, pkgoid, dno);
	}
	else
	{
		Assert(dno >= 0 && dno < estate->ndatums);
		/* now we can access the target datum */
		datum = estate->datums[dno];
	}

	/* fetch datum's value */
	exec_eval_datum(estate, datum,
					&datumtype, &datumtypmod,
					op->resvalue, op->resnull);

	/* safety check -- needed for, eg, record fields */
	if (unlikely(datumtype != op->d.cparam.paramtype))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("type of parameter %d (%s) does not match that when preparing the plan (%s)",
						op->d.cparam.paramid,
						format_type_be(datumtype),
						format_type_be(op->d.cparam.paramtype))));
}

/*
 * plisql_param_eval_generic_ro	evaluation of EEOP_PARAM_CALLBACK step
 *
 * This handles all variable types, but assumes we need to invoke
 * MakeExpandedObjectReadOnly (hence, variable must be of a varlena type).
 */
static void
plisql_param_eval_generic_ro(ExprState *state, ExprEvalStep *op,
							 ExprContext *econtext)
{
	ParamListInfo params;
	PLiSQL_execstate *estate;
	int			dno = op->d.cparam.paramid - 1;
	PLiSQL_datum *datum;
	Oid			datumtype;
	int32		datumtypmod;
	Oid			pkgoid = op->d.cparam.pkgoid;

	/* fetch back the hook data */
	params = econtext->ecxt_param_list_info;
	estate = (PLiSQL_execstate *) params->paramFetchArg;
	if (OidIsValid(pkgoid))
	{
		datum = get_package_datum_bydno(estate, pkgoid, dno);
	}
	else
	{
		Assert(dno >= 0 && dno < estate->ndatums);
		/* now we can access the target datum */
		datum = estate->datums[dno];
	}

	/* fetch datum's value */
	exec_eval_datum(estate, datum,
					&datumtype, &datumtypmod,
					op->resvalue, op->resnull);

	/* safety check -- needed for, eg, record fields */
	if (unlikely(datumtype != op->d.cparam.paramtype))
		ereport(ERROR,
				(errcode(ERRCODE_DATATYPE_MISMATCH),
				 errmsg("type of parameter %d (%s) does not match that when preparing the plan (%s)",
						op->d.cparam.paramid,
						format_type_be(datumtype),
						format_type_be(op->d.cparam.paramtype))));

	/* force the value to read-only */
	*op->resvalue = MakeExpandedObjectReadOnly(*op->resvalue,
											   *op->resnull,
											   -1);
}


/*
 * exec_move_row			Move one tuple's values into a record or row
 *
 * tup and tupdesc may both be NULL if we're just assigning an indeterminate
 * composite NULL to the target.  Alternatively, can have tup be NULL and
 * tupdesc not NULL, in which case we assign a row of NULLs to the target.
 *
 * Since this uses the mcontext for workspace, caller should eventually call
 * exec_eval_cleanup to prevent long-term memory leaks.
 */
static void
exec_move_row(PLiSQL_execstate * estate,
			  PLiSQL_variable * target,
			  HeapTuple tup, TupleDesc tupdesc)
{
	ExpandedRecordHeader *newerh = NULL;

	/*
	 * If target is RECORD, we may be able to avoid field-by-field processing.
	 */
	if (target->dtype == PLISQL_DTYPE_REC)
	{
		PLiSQL_rec *rec = (PLiSQL_rec *) target;

		/*
		 * If we have no source tupdesc, just set the record variable to NULL.
		 * (If we have a source tupdesc but not a tuple, we'll set the
		 * variable to a row of nulls, instead.  This is odd perhaps, but
		 * backwards compatible.)
		 */
		if (tupdesc == NULL)
		{
			if (rec->datatype &&
				rec->datatype->typtype == TYPTYPE_DOMAIN)
			{
				/*
				 * If it's a composite domain, NULL might not be a legal
				 * value, so we instead need to make an empty expanded record
				 * and ensure that domain type checking gets done.  If there
				 * is already an expanded record, piggyback on its lookups.
				 */
				newerh = make_expanded_record_for_rec(estate, rec,
													  NULL, rec->erh);
				expanded_record_set_tuple(newerh, NULL, false, false);
				assign_record_var(estate, rec, newerh);
			}
			else
			{
				/* Just clear it to NULL */
				if (rec->erh)
					DeleteExpandedObject(ExpandedRecordGetDatum(rec->erh));
				rec->erh = NULL;
			}
			return;
		}

		/*
		 * Build a new expanded record with appropriate tupdesc.
		 */
		newerh = make_expanded_record_for_rec(estate, rec, tupdesc, NULL);

		/*
		 * If the rowtypes match, or if we have no tuple anyway, we can
		 * complete the assignment without field-by-field processing.
		 *
		 * The tests here are ordered more or less in order of cheapness.  We
		 * can easily detect it will work if the target is declared RECORD or
		 * has the same typeid as the source.  But when assigning from a query
		 * result, it's common to have a source tupdesc that's labeled RECORD
		 * but is actually physically compatible with a named-composite-type
		 * target, so it's worth spending extra cycles to check for that.
		 */
		if (rec->rectypeid == RECORDOID ||
			rec->rectypeid == tupdesc->tdtypeid ||
			!HeapTupleIsValid(tup) ||
			compatible_tupdescs(tupdesc, expanded_record_get_tupdesc(newerh)))
		{
			if (!HeapTupleIsValid(tup))
			{
				/* No data, so force the record into all-nulls state */
				deconstruct_expanded_record(newerh);
			}
			else
			{
				/* No coercion is needed, so just assign the row value */
				expanded_record_set_tuple(newerh, tup, true, !estate->atomic);
			}

			/* Complete the assignment */
			assign_record_var(estate, rec, newerh);

			return;
		}
	}

	/*
	 * Otherwise, deconstruct the tuple and do field-by-field assignment,
	 * using exec_move_row_from_fields.
	 */
	if (tupdesc && HeapTupleIsValid(tup))
	{
		int			td_natts = tupdesc->natts;
		Datum	   *values;
		bool	   *nulls;
		Datum		values_local[64];
		bool		nulls_local[64];

		/*
		 * Need workspace arrays.  If td_natts is small enough, use local
		 * arrays to save doing a palloc.  Even if it's not small, we can
		 * allocate both the Datum and isnull arrays in one palloc chunk.
		 */
		if (td_natts <= lengthof(values_local))
		{
			values = values_local;
			nulls = nulls_local;
		}
		else
		{
			char	   *chunk;

			chunk = eval_mcontext_alloc(estate,
										td_natts * (sizeof(Datum) + sizeof(bool)));
			values = (Datum *) chunk;
			nulls = (bool *) (chunk + td_natts * sizeof(Datum));
		}

		heap_deform_tuple(tup, tupdesc, values, nulls);

		exec_move_row_from_fields(estate, target, newerh,
								  values, nulls, tupdesc);
	}
	else
	{
		/*
		 * Assign all-nulls.
		 */
		exec_move_row_from_fields(estate, target, newerh,
								  NULL, NULL, NULL);
	}
}

/*
 * Verify that a PLiSQL_rec's rectypeid is up-to-date.
 */
static void
revalidate_rectypeid(PLiSQL_rec * rec)
{
	PLiSQL_type *typ = rec->datatype;
	TypeCacheEntry *typentry;

	if (rec->rectypeid == RECORDOID)
		return;					/* it's RECORD, so nothing to do */
	Assert(typ != NULL);
	if (typ->tcache &&
		typ->tcache->tupDesc_identifier == typ->tupdesc_id)
	{
		/*
		 * Although *typ is known up-to-date, it's possible that rectypeid
		 * isn't, because *rec is cloned during each function startup from a
		 * copy that we don't have a good way to update.  Hence, forcibly fix
		 * rectypeid before returning.
		 */
		rec->rectypeid = typ->typoid;
		return;
	}

	/*
	 * typcache entry has suffered invalidation, so re-look-up the type name
	 * if possible, and then recheck the type OID.  If we don't have a
	 * TypeName, then we just have to soldier on with the OID we've got.
	 */
	if (typ->origtypname != NULL)
	{
		/* this bit should match parse_datatype() in pl_gram.y */
		typenameTypeIdAndMod(NULL, typ->origtypname,
							 &typ->typoid,
							 &typ->atttypmod);
	}

	/* this bit should match build_datatype() in pl_comp.c */
	typentry = lookup_type_cache(typ->typoid,
								 TYPECACHE_TUPDESC |
								 TYPECACHE_DOMAIN_BASE_INFO);
	if (typentry->typtype == TYPTYPE_DOMAIN)
		typentry = lookup_type_cache(typentry->domainBaseType,
									 TYPECACHE_TUPDESC);
	if (typentry->tupDesc == NULL)
	{
		/*
		 * If we get here, user tried to replace a composite type with a
		 * non-composite one.  We're not gonna support that.
		 */
		ereport(ERROR,
				(errcode(ERRCODE_WRONG_OBJECT_TYPE),
				 errmsg("type %s is not composite",
						format_type_be(typ->typoid))));
	}

	/*
	 * Update tcache and tupdesc_id.  Since we don't support changing to a
	 * non-composite type, none of the rest of *typ needs to change.
	 */
	typ->tcache = typentry;
	typ->tupdesc_id = typentry->tupDesc_identifier;

	/*
	 * Update *rec, too.  (We'll deal with subsidiary RECFIELDs as needed.)
	 */
	rec->rectypeid = typ->typoid;
}

/*
 * Build an expanded record object suitable for assignment to "rec".
 *
 * Caller must supply either a source tuple descriptor or a source expanded
 * record (not both).  If the record variable has declared type RECORD,
 * it'll adopt the source's rowtype.  Even if it doesn't, we may be able to
 * piggyback on a source expanded record to save a typcache lookup.
 *
 * Caller must fill the object with data, then do assign_record_var().
 *
 * The new record is initially put into the mcontext, so it will be cleaned up
 * if we fail before reaching assign_record_var().
 */
static ExpandedRecordHeader *
make_expanded_record_for_rec(PLiSQL_execstate * estate,
							 PLiSQL_rec * rec,
							 TupleDesc srctupdesc,
							 ExpandedRecordHeader *srcerh)
{
	ExpandedRecordHeader *newerh;
	MemoryContext mcontext = get_eval_mcontext(estate);

	mcontext = plisql_get_relevantContext(rec->pkgoid, mcontext);

	if (rec->rectypeid != RECORDOID)
	{
		/*
		 * Make sure rec->rectypeid is up-to-date before using it.
		 */
		revalidate_rectypeid(rec);

		/*
		 * New record must be of desired type, but maybe srcerh has already
		 * done all the same lookups.
		 */
		if (srcerh && rec->rectypeid == srcerh->er_decltypeid)
			newerh = make_expanded_record_from_exprecord(srcerh,
														 mcontext);
		else
			newerh = make_expanded_record_from_typeid(rec->rectypeid, -1,
													  mcontext);
	}
	else
	{
		/*
		 * We'll adopt the input tupdesc.  We can still use
		 * make_expanded_record_from_exprecord, if srcerh isn't a composite
		 * domain.  (If it is, we effectively adopt its base type.)
		 */
		if (srcerh && !ExpandedRecordIsDomain(srcerh))
			newerh = make_expanded_record_from_exprecord(srcerh,
														 mcontext);
		else
		{
			if (!srctupdesc)
				srctupdesc = expanded_record_get_tupdesc(srcerh);
			newerh = make_expanded_record_from_tupdesc(srctupdesc,
													   mcontext);
		}
	}

	return newerh;
}

/*
 * exec_move_row_from_fields	Move arrays of field values into a record or row
 *
 * When assigning to a record, the caller must have already created a suitable
 * new expanded record object, newerh.  Pass NULL when assigning to a row.
 *
 * tupdesc describes the input row, which might have different column
 * types and/or different dropped-column positions than the target.
 * values/nulls/tupdesc can all be NULL if we just want to assign nulls to
 * all fields of the record or row.
 *
 * Since this uses the mcontext for workspace, caller should eventually call
 * exec_eval_cleanup to prevent long-term memory leaks.
 */
static void
exec_move_row_from_fields(PLiSQL_execstate * estate,
						  PLiSQL_variable * target,
						  ExpandedRecordHeader *newerh,
						  Datum *values, bool *nulls,
						  TupleDesc tupdesc)
{
	int			td_natts = tupdesc ? tupdesc->natts : 0;
	int			fnum;
	int			anum;
	int			strict_multiassignment_level = 0;

	HeapTupleHeader tuphd = NULL;
	Oid			tupType;
	int32		tupTypmod;
	TupleDesc	rowidtupdesc;
	HeapTupleData tuple;
	Datum	   *r_values = NULL;
	bool	   *r_nulls = NULL;
	bool		is_rowid_var = false;

	/*
	 * The extra check strict strict_multi_assignment can be active, only when
	 * input tupdesc is specified.
	 */
	if (tupdesc != NULL)
	{
		if (plisql_extra_errors & PLISQL_XCHECK_STRICTMULTIASSIGNMENT)
			strict_multiassignment_level = ERROR;
		else if (plisql_extra_warnings & PLISQL_XCHECK_STRICTMULTIASSIGNMENT)
			strict_multiassignment_level = WARNING;
	}

	/* Handle RECORD-target case */
	if (target->dtype == PLISQL_DTYPE_REC)
	{
		PLiSQL_rec *rec = (PLiSQL_rec *) target;
		TupleDesc	var_tupdesc;
		Datum		newvalues_local[64];
		bool		newnulls_local[64];

		Assert(newerh != NULL); /* caller must have built new object */

		var_tupdesc = expanded_record_get_tupdesc(newerh);

		if (compatible_db == ORA_PARSER && (rec->datatype->typoid == ROWIDOID ||
											rec->datatype->typoid == UROWIDOID))
		{
			is_rowid_var = true;

			for (int i = 0; i < tupdesc->natts; i++)
			{
				if (strcmp(NameStr(TupleDescAttr(tupdesc, i)->attname), "rowid") == 0)
					tuphd = DatumGetHeapTupleHeader(values[i]);
			}

			if (tuphd)
			{
				tupType = HeapTupleHeaderGetTypeId(tuphd);
				tupTypmod = HeapTupleHeaderGetTypMod(tuphd);
				rowidtupdesc = lookup_rowtype_tupdesc(tupType, tupTypmod);

				tuple.t_len = HeapTupleHeaderGetDatumLength(tuphd);
				ItemPointerSetInvalid(&(tuple.t_self));
				tuple.t_tableOid = InvalidOid;
				tuple.t_data = tuphd;

				r_values = (Datum *) palloc(rowidtupdesc->natts * sizeof(Datum));
				r_nulls = (bool *) palloc(rowidtupdesc->natts * sizeof(bool));

				heap_deform_tuple(&tuple, rowidtupdesc, r_values, r_nulls);
				ReleaseTupleDesc(rowidtupdesc);
			}
		}

		/*
		 * Coerce field values if needed.  This might involve dealing with
		 * different sets of dropped columns and/or coercing individual column
		 * types.  That's sort of a pain, but historically plisql has allowed
		 * it, so we preserve the behavior.  However, it's worth a quick check
		 * to see if the tupdescs are identical.  (Since expandedrecord.c
		 * prefers to use refcounted tupdescs from the typcache, expanded
		 * records with the same rowtype will have pointer-equal tupdescs.)
		 */
		if (var_tupdesc != tupdesc)
		{
			int			vtd_natts = var_tupdesc->natts;
			Datum	   *newvalues;
			bool	   *newnulls;

			/*
			 * Need workspace arrays.  If vtd_natts is small enough, use local
			 * arrays to save doing a palloc.  Even if it's not small, we can
			 * allocate both the Datum and isnull arrays in one palloc chunk.
			 */
			if (vtd_natts <= lengthof(newvalues_local))
			{
				newvalues = newvalues_local;
				newnulls = newnulls_local;
			}
			else
			{
				char	   *chunk;

				chunk = eval_mcontext_alloc(estate,
											vtd_natts * (sizeof(Datum) + sizeof(bool)));
				newvalues = (Datum *) chunk;
				newnulls = (bool *) (chunk + vtd_natts * sizeof(Datum));
			}

			/* Walk over destination columns */
			anum = 0;
			for (fnum = 0; fnum < vtd_natts; fnum++)
			{
				Form_pg_attribute attr = TupleDescAttr(var_tupdesc, fnum);
				Datum		value;
				bool		isnull;
				Oid			valtype;
				int32		valtypmod;

				if (attr->attisdropped)
				{
					/* expanded_record_set_fields should ignore this column */
					continue;	/* skip dropped column in record */
				}

				while (anum < td_natts &&
					   TupleDescAttr(tupdesc, anum)->attisdropped)
					anum++;		/* skip dropped column in tuple */

				if (is_rowid_var && anum < var_tupdesc->natts)
				{
					value = r_values[anum];
					isnull = r_nulls[anum];
					valtype = attr->atttypid;
					valtypmod = attr->atttypmod;

					anum++;
				}
				else if (anum < td_natts)
				{
					value = values[anum];
					isnull = nulls[anum];

					valtype = TupleDescAttr(tupdesc, anum)->atttypid;
					valtypmod = TupleDescAttr(tupdesc, anum)->atttypmod;

					anum++;
				}
				else
				{
					/* no source for destination column */
					value = (Datum) 0;
					isnull = true;
					valtype = UNKNOWNOID;
					valtypmod = -1;

					/* When source value is missing */
					if (strict_multiassignment_level)
						ereport(strict_multiassignment_level,
								(errcode(ERRCODE_DATATYPE_MISMATCH),
								 errmsg("number of source and target fields in assignment does not match"),
						/* translator: %s represents a name of an extra check */
								 errdetail("%s check of %s is active.",
										   "strict_multi_assignment",
										   strict_multiassignment_level == ERROR ? "extra_errors" :
										   "extra_warnings"),
								 errhint("Make sure the query returns the exact list of columns.")));
				}

				/* Cast the new value to the right type, if needed. */
				newvalues[fnum] = exec_cast_value(estate,
												  value,
												  &isnull,
												  valtype,
												  valtypmod,
												  attr->atttypid,
												  attr->atttypmod);
				newnulls[fnum] = isnull;
			}

			/*
			 * When strict_multiassignment extra check is active, then ensure
			 * there are no unassigned source attributes.
			 */
			if (strict_multiassignment_level && anum < td_natts)
			{
				/* skip dropped columns in the source descriptor */
				while (anum < td_natts &&
					   TupleDescAttr(tupdesc, anum)->attisdropped)
					anum++;

				if (anum < td_natts)
					ereport(strict_multiassignment_level,
							(errcode(ERRCODE_DATATYPE_MISMATCH),
							 errmsg("number of source and target fields in assignment does not match"),
					/* translator: %s represents a name of an extra check */
							 errdetail("%s check of %s is active.",
									   "strict_multi_assignment",
									   strict_multiassignment_level == ERROR ? "extra_errors" :
									   "extra_warnings"),
							 errhint("Make sure the query returns the exact list of columns.")));
			}

			values = newvalues;
			nulls = newnulls;

			if (r_values)
				pfree(r_values);
			if (r_nulls)
				pfree(r_nulls);
		}

		/* Insert the coerced field values into the new expanded record */
		expanded_record_set_fields(newerh, values, nulls, !estate->atomic);

		/* Complete the assignment */
		assign_record_var(estate, rec, newerh);

		return;
	}

	/* newerh should not have been passed in non-RECORD cases */
	Assert(newerh == NULL);

	/*
	 * For a row, we assign the individual field values to the variables the
	 * row points to.
	 *
	 * NOTE: both this code and the record code above silently ignore extra
	 * columns in the source and assume NULL for missing columns.  This is
	 * pretty dubious but it's the historical behavior.
	 *
	 * If we have no input data at all, we'll assign NULL to all columns of
	 * the row variable.
	 */
	if (target->dtype == PLISQL_DTYPE_ROW)
	{
		PLiSQL_row *row = (PLiSQL_row *) target;

		anum = 0;
		for (fnum = 0; fnum < row->nfields; fnum++)
		{
			PLiSQL_var *var;
			Datum		value;
			bool		isnull;
			Oid			valtype;
			int32		valtypmod;

			if (OidIsValid(row->pkgoid))
				var = (PLiSQL_var *) get_package_datum_bydno(estate, row->pkgoid,
																   row->varnos[fnum]);
			else
				var = (PLiSQL_var *) estate->datums[row->varnos[fnum]];

			while (anum < td_natts &&
				   TupleDescAttr(tupdesc, anum)->attisdropped)
				anum++;			/* skip dropped column in tuple */

			if (anum < td_natts)
			{
				value = values[anum];
				isnull = nulls[anum];
				valtype = TupleDescAttr(tupdesc, anum)->atttypid;
				valtypmod = TupleDescAttr(tupdesc, anum)->atttypmod;
				anum++;
			}
			else
			{
				/* no source for destination column */
				value = (Datum) 0;
				isnull = true;
				valtype = UNKNOWNOID;
				valtypmod = -1;

				if (strict_multiassignment_level)
					ereport(strict_multiassignment_level,
							(errcode(ERRCODE_DATATYPE_MISMATCH),
							 errmsg("number of source and target fields in assignment does not match"),
					/* translator: %s represents a name of an extra check */
							 errdetail("%s check of %s is active.",
									   "strict_multi_assignment",
									   strict_multiassignment_level == ERROR ? "extra_errors" :
									   "extra_warnings"),
							 errhint("Make sure the query returns the exact list of columns.")));
			}

			exec_assign_value(estate, (PLiSQL_datum *) var,
							  value, isnull, valtype, valtypmod);
		}

		/*
		 * When strict_multiassignment extra check is active, ensure there are
		 * no unassigned source attributes.
		 */
		if (strict_multiassignment_level && anum < td_natts)
		{
			while (anum < td_natts &&
				   TupleDescAttr(tupdesc, anum)->attisdropped)
				anum++;			/* skip dropped column in tuple */

			if (anum < td_natts)
				ereport(strict_multiassignment_level,
						(errcode(ERRCODE_DATATYPE_MISMATCH),
						 errmsg("number of source and target fields in assignment does not match"),
				/* translator: %s represents a name of an extra check */
						 errdetail("%s check of %s is active.",
								   "strict_multi_assignment",
								   strict_multiassignment_level == ERROR ? "extra_errors" :
								   "extra_warnings"),
						 errhint("Make sure the query returns the exact list of columns.")));
		}

		return;
	}

	elog(ERROR, "unsupported target type: %d", target->dtype);
}

/*
 * compatible_tupdescs: detect whether two tupdescs are physically compatible
 *
 * TRUE indicates that a tuple satisfying src_tupdesc can be used directly as
 * a value for a composite variable using dst_tupdesc.
 */
static bool
compatible_tupdescs(TupleDesc src_tupdesc, TupleDesc dst_tupdesc)
{
	int			i;

	/* Possibly we could allow src_tupdesc to have extra columns? */
	if (dst_tupdesc->natts != src_tupdesc->natts)
		return false;

	for (i = 0; i < dst_tupdesc->natts; i++)
	{
		Form_pg_attribute dattr = TupleDescAttr(dst_tupdesc, i);
		Form_pg_attribute sattr = TupleDescAttr(src_tupdesc, i);

		if (dattr->attisdropped != sattr->attisdropped)
			return false;
		if (!dattr->attisdropped)
		{
			/* Normal columns must match by type and typmod */
			if (dattr->atttypid != sattr->atttypid ||
				(dattr->atttypmod >= 0 &&
				 dattr->atttypmod != sattr->atttypmod))
				return false;
		}
		else
		{
			/* Dropped columns are OK as long as length/alignment match */
			if (dattr->attlen != sattr->attlen ||
				dattr->attalign != sattr->attalign)
				return false;
		}
	}
	return true;
}

/* ----------
 * make_tuple_from_row		Make a tuple from the values of a row object
 *
 * A NULL return indicates rowtype mismatch; caller must raise suitable error
 *
 * The result tuple is freshly palloc'd in caller's context.  Some junk
 * may be left behind in eval_mcontext, too.
 * ----------
 */
static HeapTuple
make_tuple_from_row(PLiSQL_execstate * estate,
					PLiSQL_row * row,
					TupleDesc tupdesc)
{
	int			natts = tupdesc->natts;
	HeapTuple	tuple;
	Datum	   *dvalues;
	bool	   *nulls;
	int			i;

	if (natts != row->nfields)
		return NULL;

	dvalues = (Datum *) eval_mcontext_alloc0(estate, natts * sizeof(Datum));
	nulls = (bool *) eval_mcontext_alloc(estate, natts * sizeof(bool));

	for (i = 0; i < natts; i++)
	{
		Oid			fieldtypeid;
		int32		fieldtypmod;

		if (TupleDescAttr(tupdesc, i)->attisdropped)
		{
			nulls[i] = true;	/* leave the column as null */
			continue;
		}

		exec_eval_datum(estate, estate->datums[row->varnos[i]],
						&fieldtypeid, &fieldtypmod,
						&dvalues[i], &nulls[i]);
		if (fieldtypeid != TupleDescAttr(tupdesc, i)->atttypid)
			return NULL;
		/* XXX should we insist on typmod match, too? */
	}

	tuple = heap_form_tuple(tupdesc, dvalues, nulls);

	return tuple;
}

/*
 * deconstruct_composite_datum		extract tuple+tupdesc from composite Datum
 *
 * The caller must supply a HeapTupleData variable, in which we set up a
 * tuple header pointing to the composite datum's body.  To make the tuple
 * value outlive that variable, caller would need to apply heap_copytuple...
 * but current callers only need a short-lived tuple value anyway.
 *
 * Returns a pointer to the TupleDesc of the datum's rowtype.
 * Caller is responsible for calling ReleaseTupleDesc when done with it.
 *
 * Note: it's caller's responsibility to be sure value is of composite type.
 * Also, best to call this in a short-lived context, as it might leak memory.
 */
static TupleDesc
deconstruct_composite_datum(Datum value, HeapTupleData *tmptup)
{
	HeapTupleHeader td;
	Oid			tupType;
	int32		tupTypmod;

	/* Get tuple body (note this could involve detoasting) */
	td = DatumGetHeapTupleHeader(value);

	/* Build a temporary HeapTuple control structure */
	tmptup->t_len = HeapTupleHeaderGetDatumLength(td);
	ItemPointerSetInvalid(&(tmptup->t_self));
	tmptup->t_tableOid = InvalidOid;
	tmptup->t_data = td;

	/* Extract rowtype info and find a tupdesc */
	tupType = HeapTupleHeaderGetTypeId(td);
	tupTypmod = HeapTupleHeaderGetTypMod(td);
	return lookup_rowtype_tupdesc(tupType, tupTypmod);
}

/*
 * exec_move_row_from_datum		Move a composite Datum into a record or row
 *
 * This is equivalent to deconstruct_composite_datum() followed by
 * exec_move_row(), but we can optimize things if the Datum is an
 * expanded-record reference.
 *
 * Note: it's caller's responsibility to be sure value is of composite type.
 */
static void
exec_move_row_from_datum(PLiSQL_execstate * estate,
						 PLiSQL_variable * target,
						 Datum value)
{
	/* Check to see if source is an expanded record */
	if (VARATT_IS_EXTERNAL_EXPANDED(DatumGetPointer(value)))
	{
		ExpandedRecordHeader *erh = (ExpandedRecordHeader *) DatumGetEOHP(value);
		ExpandedRecordHeader *newerh = NULL;

		Assert(erh->er_magic == ER_MAGIC);

		/* These cases apply if the target is record not row... */
		if (target->dtype == PLISQL_DTYPE_REC)
		{
			PLiSQL_rec *rec = (PLiSQL_rec *) target;

			/*
			 * If it's the same record already stored in the variable, do
			 * nothing.  This would happen only in silly cases like "r := r",
			 * but we need some check to avoid possibly freeing the variable's
			 * live value below.  Note that this applies even if what we have
			 * is a R/O pointer.
			 */
			if (erh == rec->erh)
				return;

			/*
			 * Make sure rec->rectypeid is up-to-date before using it.
			 */
			revalidate_rectypeid(rec);

			/*
			 * If we have a R/W pointer, we're allowed to just commandeer
			 * ownership of the expanded record.  If it's of the right type to
			 * put into the record variable, do that.  (Note we don't accept
			 * an expanded record of a composite-domain type as a RECORD
			 * value.  We'll treat it as the base composite type instead;
			 * compare logic in make_expanded_record_for_rec.)
			 */
			if (VARATT_IS_EXTERNAL_EXPANDED_RW(DatumGetPointer(value)) &&
				(rec->rectypeid == erh->er_decltypeid ||
				 (rec->rectypeid == RECORDOID &&
				  !ExpandedRecordIsDomain(erh))))
			{
				assign_record_var(estate, rec, erh);
				return;
			}

			/*
			 * If we already have an expanded record object in the target
			 * variable, and the source record contains a valid tuple
			 * representation with the right rowtype, then we can skip making
			 * a new expanded record and just assign the tuple with
			 * expanded_record_set_tuple.  (We can't do the equivalent if we
			 * have to do field-by-field assignment, since that wouldn't be
			 * atomic if there's an error.)  We consider that there's a
			 * rowtype match only if it's the same named composite type or
			 * same registered rowtype; checking for matches of anonymous
			 * rowtypes would be more expensive than this is worth.
			 */
			if (rec->erh &&
				(erh->flags & ER_FLAG_FVALUE_VALID) &&
				erh->er_typeid == rec->erh->er_typeid &&
				(erh->er_typeid != RECORDOID ||
				 (erh->er_typmod == rec->erh->er_typmod &&
				  erh->er_typmod >= 0)))
			{
				expanded_record_set_tuple(rec->erh, erh->fvalue,
										  true, !estate->atomic);
				return;
			}

			/*
			 * Otherwise we're gonna need a new expanded record object.  Make
			 * it here in hopes of piggybacking on the source object's
			 * previous typcache lookup.
			 */
			newerh = make_expanded_record_for_rec(estate, rec, NULL, erh);

			/*
			 * If the expanded record contains a valid tuple representation,
			 * and we don't need rowtype conversion, then just copying the
			 * tuple is probably faster than field-by-field processing.  (This
			 * isn't duplicative of the previous check, since here we will
			 * catch the case where the record variable was previously empty.)
			 */
			if ((erh->flags & ER_FLAG_FVALUE_VALID) &&
				(rec->rectypeid == RECORDOID ||
				 rec->rectypeid == erh->er_typeid))
			{
				expanded_record_set_tuple(newerh, erh->fvalue,
										  true, !estate->atomic);
				assign_record_var(estate, rec, newerh);
				return;
			}

			/*
			 * Need to special-case empty source record, else code below would
			 * leak newerh.
			 */
			if (ExpandedRecordIsEmpty(erh))
			{
				/* Set newerh to a row of NULLs */
				deconstruct_expanded_record(newerh);
				assign_record_var(estate, rec, newerh);
				return;
			}
		}						/* end of record-target-only cases */

		/*
		 * If the source expanded record is empty, we should treat that like a
		 * NULL tuple value.  (We're unlikely to see such a case, but we must
		 * check this; deconstruct_expanded_record would cause a change of
		 * logical state, which is not OK.)
		 */
		if (ExpandedRecordIsEmpty(erh))
		{
			exec_move_row(estate, target, NULL,
						  expanded_record_get_tupdesc(erh));
			return;
		}

		/*
		 * Otherwise, ensure that the source record is deconstructed, and
		 * assign from its field values.
		 */
		deconstruct_expanded_record(erh);
		exec_move_row_from_fields(estate, target, newerh,
								  erh->dvalues, erh->dnulls,
								  expanded_record_get_tupdesc(erh));
	}
	else
	{
		/*
		 * Nope, we've got a plain composite Datum.  Deconstruct it; but we
		 * don't use deconstruct_composite_datum(), because we may be able to
		 * skip calling lookup_rowtype_tupdesc().
		 */
		HeapTupleHeader td;
		HeapTupleData tmptup;
		Oid			tupType;
		int32		tupTypmod;
		TupleDesc	tupdesc;
		MemoryContext oldcontext;

		/* Ensure that any detoasted data winds up in the eval_mcontext */
		oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));
		/* Get tuple body (note this could involve detoasting) */
		td = DatumGetHeapTupleHeader(value);
		MemoryContextSwitchTo(oldcontext);

		/* Build a temporary HeapTuple control structure */
		tmptup.t_len = HeapTupleHeaderGetDatumLength(td);
		ItemPointerSetInvalid(&(tmptup.t_self));
		tmptup.t_tableOid = InvalidOid;
		tmptup.t_data = td;

		/* Extract rowtype info */
		tupType = HeapTupleHeaderGetTypeId(td);
		tupTypmod = HeapTupleHeaderGetTypMod(td);

		/* Now, if the target is record not row, maybe we can optimize ... */
		if (target->dtype == PLISQL_DTYPE_REC)
		{
			PLiSQL_rec *rec = (PLiSQL_rec *) target;

			/*
			 * If we already have an expanded record object in the target
			 * variable, and the source datum has a matching rowtype, then we
			 * can skip making a new expanded record and just assign the tuple
			 * with expanded_record_set_tuple.  We consider that there's a
			 * rowtype match only if it's the same named composite type or
			 * same registered rowtype.  (Checking to reject an anonymous
			 * rowtype here should be redundant, but let's be safe.)
			 */
			if (rec->erh &&
				tupType == rec->erh->er_typeid &&
				(tupType != RECORDOID ||
				 (tupTypmod == rec->erh->er_typmod &&
				  tupTypmod >= 0)))
			{
				expanded_record_set_tuple(rec->erh, &tmptup,
										  true, !estate->atomic);
				return;
			}

			/*
			 * If the source datum has a rowtype compatible with the target
			 * variable, just build a new expanded record and assign the tuple
			 * into it.  Using make_expanded_record_from_typeid() here saves
			 * one typcache lookup compared to the code below.
			 */
			if (rec->rectypeid == RECORDOID || rec->rectypeid == tupType)
			{
				ExpandedRecordHeader *newerh;
				MemoryContext mcontext = plisql_get_relevantContext(rec->pkgoid,
																	get_eval_mcontext(estate));

				newerh = make_expanded_record_from_typeid(tupType, tupTypmod,
														  mcontext);
				expanded_record_set_tuple(newerh, &tmptup,
										  true, !estate->atomic);
				assign_record_var(estate, rec, newerh);
				return;
			}

			/*
			 * Otherwise, we're going to need conversion, so fall through to
			 * do it the hard way.
			 */
		}

		/*
		 * ROW target, or unoptimizable RECORD target, so we have to expend a
		 * lookup to obtain the source datum's tupdesc.
		 */
		tupdesc = lookup_rowtype_tupdesc(tupType, tupTypmod);

		/* Do the move */
		exec_move_row(estate, target, &tmptup, tupdesc);

		/* Release tupdesc usage count */
		ReleaseTupleDesc(tupdesc);
	}
}

/*
 * If we have not created an expanded record to hold the record variable's
 * value, do so.  The expanded record will be "empty", so this does not
 * change the logical state of the record variable: it's still NULL.
 * However, now we'll have a tupdesc with which we can e.g. look up fields.
 */
static void
instantiate_empty_record_variable(PLiSQL_execstate * estate, PLiSQL_rec * rec)
{
	MemoryContext mc;

	Assert(rec->erh == NULL);	/* else caller error */

	/* If declared type is RECORD, check for a known structure via typmod */
	if (rec->rectypeid == RECORDOID)
	{
		if (rec->datatype != NULL && rec->datatype->atttypmod >= 0)
		{
			/*
			 * This record was declared as a package-defined record type whose
			 * structure was registered via BlessTupleDesc.  Look up the
			 * TupleDesc by typmod and use it to create the expanded record.
			 */
			TupleDesc	tupdesc;

			tupdesc = lookup_rowtype_tupdesc_noerror(RECORDOID,
													 rec->datatype->atttypmod,
													 true);
			if (tupdesc != NULL)
			{
				mc = plisql_get_relevantContext(rec->pkgoid, estate->datum_context);
				rec->erh = make_expanded_record_from_tupdesc(tupdesc, mc);
				ReleaseTupleDesc(tupdesc);
				return;
			}
		}
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("record \"%s\" is not assigned yet", rec->refname),
				 errdetail("The tuple structure of a not-yet-assigned record is indeterminate.")));
	}

	/* Make sure rec->rectypeid is up-to-date before using it */
	revalidate_rectypeid(rec);

	/* OK, do it */
	mc = plisql_get_relevantContext(rec->pkgoid, estate->datum_context);
	rec->erh = make_expanded_record_from_typeid(rec->rectypeid, -1,
												mc);
}

/* ----------
 * convert_value_to_string			Convert a non-null Datum to C string
 *
 * Note: the result is in the estate's eval_mcontext, and will be cleared
 * by the next exec_eval_cleanup() call.  The invoked output function might
 * leave additional cruft there as well, so just pfree'ing the result string
 * would not be enough to avoid memory leaks if we did not do it like this.
 * In most usages the Datum being passed in is also in that context (if
 * pass-by-reference) and so an exec_eval_cleanup() call is needed anyway.
 *
 * Note: not caching the conversion function lookup is bad for performance.
 * However, this function isn't currently used in any places where an extra
 * catalog lookup or two seems like a big deal.
 * ----------
 */
static char *
convert_value_to_string(PLiSQL_execstate * estate, Datum value, Oid valtype)
{
	char	   *result;
	MemoryContext oldcontext;
	Oid			typoutput;
	bool		typIsVarlena;

	oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));
	getTypeOutputInfo(valtype, &typoutput, &typIsVarlena);
	result = OidOutputFunctionCall(typoutput, value);
	MemoryContextSwitchTo(oldcontext);

	return result;
}

/* ----------
 * exec_cast_value			Cast a value if required
 *
 * Note that *isnull is an input and also an output parameter.  While it's
 * unlikely that a cast operation would produce null from non-null or vice
 * versa, that could happen in principle.
 *
 * Note: the estate's eval_mcontext is used for temporary storage, and may
 * also contain the result Datum if we have to do a conversion to a pass-
 * by-reference data type.  Be sure to do an exec_eval_cleanup() call when
 * done with the result.
 * ----------
 */
static inline Datum
exec_cast_value(PLiSQL_execstate * estate,
				Datum value, bool *isnull,
				Oid valtype, int32 valtypmod,
				Oid reqtype, int32 reqtypmod)
{
	/*
	 * If the type of the given value isn't what's requested, convert it.
	 */
	if (valtype != reqtype ||
		(valtypmod != reqtypmod && reqtypmod != -1))
	{
		/* We keep the slow path out-of-line. */
		value = do_cast_value(estate, value, isnull, valtype, valtypmod,
							  reqtype, reqtypmod);
	}

	return value;
}

/* ----------
 * do_cast_value			Slow path for exec_cast_value.
 * ----------
 */
static Datum
do_cast_value(PLiSQL_execstate * estate,
			  Datum value, bool *isnull,
			  Oid valtype, int32 valtypmod,
			  Oid reqtype, int32 reqtypmod)
{
	plisql_CastHashEntry *cast_entry;

	cast_entry = get_cast_hashentry(estate,
									valtype, valtypmod,
									reqtype, reqtypmod);
	if (cast_entry)
	{
		ExprContext *econtext = estate->eval_econtext;
		MemoryContext oldcontext;

		oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));

		econtext->caseValue_datum = value;
		econtext->caseValue_isNull = *isnull;

		cast_entry->cast_in_use = true;

		value = ExecEvalExpr(cast_entry->cast_exprstate, econtext,
							 isnull);

		cast_entry->cast_in_use = false;

		MemoryContextSwitchTo(oldcontext);
	}

	return value;
}

/* ----------
 * get_cast_hashentry			Look up how to perform a type cast
 *
 * Returns a plisql_CastHashEntry if an expression has to be evaluated,
 * or NULL if the cast is a mere no-op relabeling.  If there's work to be
 * done, the cast_exprstate field contains an expression evaluation tree
 * based on a CaseTestExpr input, and the cast_in_use field should be set
 * true while executing it.
 * ----------
 */
static plisql_CastHashEntry *
get_cast_hashentry(PLiSQL_execstate * estate,
				   Oid srctype, int32 srctypmod,
				   Oid dsttype, int32 dsttypmod)
{
	plisql_CastHashKey cast_key;
	plisql_CastHashEntry *cast_entry;
	plisql_CastExprHashEntry *expr_entry;
	bool		found;
	LocalTransactionId curlxid;
	MemoryContext oldcontext;

	/* Look for existing entry */
	cast_key.srctype = srctype;
	cast_key.dsttype = dsttype;
	cast_key.srctypmod = srctypmod;
	cast_key.dsttypmod = dsttypmod;
	cast_entry = (plisql_CastHashEntry *) hash_search(estate->cast_hash,
													  &cast_key,
													  HASH_ENTER, &found);
	if (!found)					/* initialize if new entry */
	{
		/* We need a second lookup to see if a cast_expr_hash entry exists */
		expr_entry = (plisql_CastExprHashEntry *) hash_search(cast_expr_hash,
															  &cast_key,
															  HASH_ENTER,
															  &found);
		if (!found)				/* initialize if new expr entry */
			expr_entry->cast_cexpr = NULL;

		cast_entry->cast_centry = expr_entry;
		cast_entry->cast_exprstate = NULL;
		cast_entry->cast_in_use = false;
		cast_entry->cast_lxid = InvalidLocalTransactionId;
	}
	else
	{
		/* Use always-valid link to avoid a second hash lookup */
		expr_entry = cast_entry->cast_centry;
	}

	if (expr_entry->cast_cexpr == NULL ||
		!expr_entry->cast_cexpr->is_valid)
	{
		/*
		 * We've not looked up this coercion before, or we have but the cached
		 * expression has been invalidated.
		 */
		Node	   *cast_expr;
		CachedExpression *cast_cexpr;
		CaseTestExpr *placeholder;

		/*
		 * Drop old cached expression if there is one.
		 */
		if (expr_entry->cast_cexpr)
		{
			FreeCachedExpression(expr_entry->cast_cexpr);
			expr_entry->cast_cexpr = NULL;
		}

		/*
		 * Since we could easily fail (no such coercion), construct a
		 * temporary coercion expression tree in the short-lived
		 * eval_mcontext, then if successful save it as a CachedExpression.
		 */
		oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));

		/*
		 * We use a CaseTestExpr as the base of the coercion tree, since it's
		 * very cheap to insert the source value for that.
		 */
		placeholder = makeNode(CaseTestExpr);
		placeholder->typeId = srctype;
		placeholder->typeMod = srctypmod;
		placeholder->collation = get_typcollation(srctype);

		/*
		 * Apply coercion.  We use the special coercion context
		 * COERCION_PLPGSQL to match plisql's historical behavior, namely that
		 * any cast not available at ASSIGNMENT level will be implemented as
		 * an I/O coercion.  (It's somewhat dubious that we prefer I/O
		 * coercion over cast pathways that exist at EXPLICIT level.  Changing
		 * that would cause assorted minor behavioral differences though, and
		 * a user who wants the explicit-cast behavior can always write an
		 * explicit cast.)
		 *
		 * If source type is UNKNOWN, coerce_to_target_type will fail (it only
		 * expects to see that for Const input nodes), so don't call it; we'll
		 * apply CoerceViaIO instead.  Likewise, it doesn't currently work for
		 * coercing RECORD to some other type, so skip for that too.
		 */
		if (srctype == UNKNOWNOID || srctype == RECORDOID)
			cast_expr = NULL;
		else
		{
			/*
			 * The SQL CALL statement compatible with Oracle is implicitly converted to
			 * DoStmt on the client side (libpq). According to the behavior of Oracle 21c,
			 * if the parameter type declared by the subprogram is the same as the datatype
			 * of the bind variable, the behavior of exceeding precision is truncated, 
			 * otherwise an error will be reported.
			 */
			if (estate->func &&
				estate->func->do_from_call &&
				strcmp(estate->func->fn_signature, "inline_code_block") == 0 &&
				(((srctype == ORACHARCHAROID || srctype == ORACHARBYTEOID) &&
				  (dsttype == ORACHARCHAROID || dsttype == ORACHARBYTEOID)) ||
				 ((srctype == ORAVARCHARCHAROID || srctype == ORAVARCHARBYTEOID) &&
				  (dsttype == ORAVARCHARCHAROID || dsttype == ORAVARCHARBYTEOID))))
				cast_expr = coerce_to_target_type(NULL,
												  (Node *) placeholder, srctype,
												  dsttype, dsttypmod,
												  COERCION_EXPLICIT,
												  COERCE_IMPLICIT_CAST,
												  -1);
			else
				cast_expr = coerce_to_target_type(NULL,
												  (Node *) placeholder, srctype,
												  dsttype, dsttypmod,
												  COERCION_PLPGSQL,
												  COERCE_IMPLICIT_CAST,
												  -1);
		}

		/*
		 * If there's no cast path according to the parser, fall back to using
		 * an I/O coercion; this is semantically dubious but matches plisql's
		 * historical behavior.  We would need something of the sort for
		 * UNKNOWN literals in any case.  (This is probably now only reachable
		 * in the case where srctype is UNKNOWN/RECORD.)
		 */
		if (cast_expr == NULL)
		{
			CoerceViaIO *iocoerce = makeNode(CoerceViaIO);

			iocoerce->arg = (Expr *) placeholder;
			iocoerce->resulttype = dsttype;
			iocoerce->resultcollid = InvalidOid;
			iocoerce->coerceformat = COERCE_IMPLICIT_CAST;
			iocoerce->location = -1;
			cast_expr = (Node *) iocoerce;
			if (dsttypmod != -1)
				cast_expr = coerce_to_target_type(NULL,
												  cast_expr, dsttype,
												  dsttype, dsttypmod,
												  COERCION_ASSIGNMENT,
												  COERCE_IMPLICIT_CAST,
												  -1);
		}

		/* Note: we don't bother labeling the expression tree with collation */

		/* Plan the expression and build a CachedExpression */
		cast_cexpr = GetCachedExpression(cast_expr);
		cast_expr = cast_cexpr->expr;

		/* Detect whether we have a no-op (RelabelType) coercion */
		if (IsA(cast_expr, RelabelType) &&
			((RelabelType *) cast_expr)->arg == (Expr *) placeholder)
			cast_expr = NULL;

		/* Now we can fill in the expression hashtable entry. */
		expr_entry->cast_cexpr = cast_cexpr;
		expr_entry->cast_expr = (Expr *) cast_expr;

		/* Be sure to reset the exprstate hashtable entry, too. */
		cast_entry->cast_exprstate = NULL;
		cast_entry->cast_in_use = false;
		cast_entry->cast_lxid = InvalidLocalTransactionId;

		MemoryContextSwitchTo(oldcontext);
	}

	/* Done if we have determined that this is a no-op cast. */
	if (expr_entry->cast_expr == NULL)
		return NULL;

	/*
	 * Prepare the expression for execution, if it's not been done already in
	 * the current transaction; also, if it's marked busy in the current
	 * transaction, abandon that expression tree and build a new one, so as to
	 * avoid potential problems with recursive cast expressions and failed
	 * executions.  (We will leak some memory intra-transaction if that
	 * happens a lot, but we don't expect it to.)  It's okay to update the
	 * hash table with the new tree because all plisql functions within a
	 * given transaction share the same simple_eval_estate.  (Well, regular
	 * functions do; DO blocks have private simple_eval_estates, and private
	 * cast hash tables to go with them.)
	 */
	curlxid = MyProc->vxid.lxid;
	if (cast_entry->cast_lxid != curlxid || cast_entry->cast_in_use)
	{
		oldcontext = MemoryContextSwitchTo(estate->simple_eval_estate->es_query_cxt);
		cast_entry->cast_exprstate = ExecInitExpr(expr_entry->cast_expr, NULL);
		cast_entry->cast_in_use = false;
		cast_entry->cast_lxid = curlxid;
		MemoryContextSwitchTo(oldcontext);
	}

	return cast_entry;
}


/* ----------
 * exec_simple_check_plan -		Check if a plan is simple enough to
 *								be evaluated by ExecEvalExpr() instead
 *								of SPI.
 *
 * Note: the refcount manipulations in this function assume that expr->plan
 * is a "saved" SPI plan.  That's a bit annoying from the caller's standpoint,
 * but it's otherwise difficult to avoid leaking the plan on failure.
 * ----------
 */
static void
exec_simple_check_plan(PLiSQL_execstate * estate, PLiSQL_expr * expr)
{
	List	   *plansources;
	CachedPlanSource *plansource;
	Query	   *query;
	CachedPlan *cplan;
	MemoryContext oldcontext;

	/*
	 * Initialize to "not simple", and reset R/W optimizability.
	 */
	expr->expr_simple_expr = NULL;
	expr->expr_rwopt = PLISQL_RWOPT_UNKNOWN;
	expr->expr_rw_param = NULL;

	/*
	 * Check the analyzed-and-rewritten form of the query to see if we will be
	 * able to treat it as a simple expression.  Since this function is only
	 * called immediately after creating the CachedPlanSource, we need not
	 * worry about the query being stale.
	 */

	/*
	 * We can only test queries that resulted in exactly one CachedPlanSource
	 */
	plansources = SPI_plan_get_plan_sources(expr->plan);
	if (list_length(plansources) != 1)
		return;
	plansource = (CachedPlanSource *) linitial(plansources);

	/*
	 * 1. There must be one single querytree.
	 */
	if (list_length(plansource->query_list) != 1)
		return;
	query = (Query *) linitial(plansource->query_list);

	/*
	 * 2. It must be a plain SELECT query without any input tables
	 */
	if (!IsA(query, Query))
		return;
	if (query->commandType != CMD_SELECT)
		return;
	if (query->rtable != NIL)
		return;

	/*
	 * 3. Can't have any subplans, aggregates, qual clauses either.  (These
	 * tests should generally match what inline_function() checks before
	 * inlining a SQL function; otherwise, inlining could change our
	 * conclusion about whether an expression is simple, which we don't want.)
	 */
	if (query->hasAggs ||
		query->hasWindowFuncs ||
		query->hasTargetSRFs ||
		query->hasSubLinks ||
		query->cteList ||
		query->jointree->fromlist ||
		query->jointree->quals ||
		query->groupClause ||
		query->groupingSets ||
		query->havingQual ||
		query->windowClause ||
		query->distinctClause ||
		query->sortClause ||
		query->limitOffset ||
		query->limitCount ||
		query->setOperations)
		return;

	/*
	 * 4. The query must have a single attribute as result
	 */
	if (list_length(query->targetList) != 1)
		return;

	/*
	 * OK, we can treat it as a simple plan.
	 *
	 * Get the generic plan for the query.  If replanning is needed, do that
	 * work in the eval_mcontext.  (Note that replanning could throw an error,
	 * in which case the expr is left marked "not simple", which is fine.)
	 */
	oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));
	cplan = SPI_plan_get_cached_plan(expr->plan);
	MemoryContextSwitchTo(oldcontext);

	/* Can't fail, because we checked for a single CachedPlanSource above */
	Assert(cplan != NULL);

	/*
	 * Verify that plancache.c thinks the plan is simple enough to use
	 * CachedPlanIsSimplyValid.  Given the restrictions above, it's unlikely
	 * that this could fail, but if it does, just treat plan as not simple. On
	 * success, save a refcount on the plan in the simple-expression resowner.
	 */
	if (CachedPlanAllowsSimpleValidityCheck(plansource, cplan,
											estate->simple_eval_resowner))
	{
		/* Remember that we have the refcount */
		expr->expr_simple_plansource = plansource;
		expr->expr_simple_plan = cplan;
		expr->expr_simple_plan_lxid = MyProc->vxid.lxid;

		/* Share the remaining work with the replan code path */
		exec_save_simple_expr(expr, cplan);
	}

	/*
	 * Release the plan refcount obtained by SPI_plan_get_cached_plan.  (This
	 * refcount is held by the wrong resowner, so we can't just repurpose it.)
	 */
	ReleaseCachedPlan(cplan, CurrentResourceOwner);
}

/*
 * exec_save_simple_expr --- extract simple expression from CachedPlan
 */
static void
exec_save_simple_expr(PLiSQL_expr * expr, CachedPlan *cplan)
{
	PlannedStmt *stmt;
	Plan	   *plan;
	Expr	   *tle_expr;

	/*
	 * Given the checks that exec_simple_check_plan did, none of the Asserts
	 * here should ever fail.
	 */

	/* Extract the single PlannedStmt */
	Assert(list_length(cplan->stmt_list) == 1);
	stmt = linitial_node(PlannedStmt, cplan->stmt_list);
	Assert(stmt->commandType == CMD_SELECT);

	/*
	 * Ordinarily, the plan node should be a simple Result.  However, if
	 * debug_parallel_query is on, the planner might've stuck a Gather node
	 * atop that; and/or if this plan is for a scrollable cursor, the planner
	 * might've stuck a Material node atop it.  The simplest way to deal with
	 * this is to look through the Gather and/or Material nodes.  The upper
	 * node's tlist would normally contain a Var referencing the child node's
	 * output ... but setrefs.c might also have copied a Const as-is.
	 */
	plan = stmt->planTree;
	for (;;)
	{
		/* Extract the single tlist expression */
		Assert(list_length(plan->targetlist) == 1);
		tle_expr = linitial_node(TargetEntry, plan->targetlist)->expr;

		if (IsA(plan, Result))
		{
			Assert(plan->lefttree == NULL &&
				   plan->righttree == NULL &&
				   plan->initPlan == NULL &&
				   plan->qual == NULL &&
				   ((Result *) plan)->resconstantqual == NULL);
			break;
		}
		else if (IsA(plan, Gather) || IsA(plan, Material))
		{
			Assert(plan->lefttree != NULL &&
				   plan->righttree == NULL &&
				   plan->initPlan == NULL &&
				   plan->qual == NULL);
			/* If setrefs.c copied up a Const, no need to look further */
			if (IsA(tle_expr, Const))
				break;
			/* Otherwise, it better be an outer Var */
			Assert(IsA(tle_expr, Var));
			Assert(((Var *) tle_expr)->varno == OUTER_VAR);
			/* Descend to the child node */
			plan = plan->lefttree;
		}
		else
			elog(ERROR, "unexpected plan node type: %d",
				 (int) nodeTag(plan));
	}

	/*
	 * Save the simple expression, and initialize state to "not valid in
	 * current transaction".
	 */
	expr->expr_simple_expr = tle_expr;
	expr->expr_simple_state = NULL;
	expr->expr_simple_in_use = false;
	expr->expr_simple_lxid = InvalidLocalTransactionId;
	/* Also stash away the expression result type */
	expr->expr_simple_type = exprType((Node *) tle_expr);
	expr->expr_simple_typmod = exprTypmod((Node *) tle_expr);
	/* We also want to remember if it is immutable or not */
	expr->expr_simple_mutable = contain_mutable_functions((Node *) tle_expr);
}

/*
 * exec_check_rw_parameter --- can we pass expanded object as read/write param?
 *
 * There are two separate cases in which we can optimize an update to a
 * variable that has a read/write expanded value by letting the called
 * expression operate directly on the expanded value.  In both cases we
 * are considering assignments like "var := array_append(var, foo)" where
 * the assignment target is also an input to the RHS expression.
 *
 * Case 1 (RWOPT_TRANSFER rule): if the variable is "local" in the sense that
 * its declaration is not outside any BEGIN...EXCEPTION block surrounding the
 * assignment, then we do not need to worry about preserving its value if the
 * RHS expression throws an error.  If in addition the variable is referenced
 * exactly once in the RHS expression, then we can optimize by converting the
 * read/write expanded value into a transient value within the expression
 * evaluation context, and then setting the variable's recorded value to NULL
 * to prevent double-free attempts.  This works regardless of any other
 * details of the RHS expression.  If the expression eventually returns that
 * same expanded object (possibly modified) then the variable will re-acquire
 * ownership; while if it returns something else or throws an error, the
 * expanded object will be discarded as part of cleanup of the evaluation
 * context.
 *
 * Case 2 (RWOPT_INPLACE rule): if we have a non-local assignment or if
 * it looks like "var := array_append(var, var[1])" with multiple references
 * to the target variable, then we can't use case 1.  Nonetheless, if the
 * top-level function is trusted not to corrupt its argument in case of an
 * error, then when the var has an expanded object as value, it is safe to
 * pass the value as a read/write pointer to the top-level function and let
 * the function modify the value in-place.  (Any other references have to be
 * passed as read-only pointers as usual.)  Only the top-level function has to
 * be trusted, since if anything further down fails, the object hasn't been
 * modified yet.
 *
 * This function checks to see if the assignment is optimizable according
 * to either rule, and updates expr->expr_rwopt accordingly.  In addition,
 * it sets expr->expr_rw_param to the address of the Param within the
 * expression that can be passed as read/write (there can be only one);
 * or to NULL when there is no safe Param.
 *
 * Note that this mechanism intentionally allows just one Param to emit a
 * read/write pointer; in case 2, the expression could contain other Params
 * referencing the target variable, but those must be treated as read-only.
 *
 * Also note that we only apply this optimization within simple expressions.
 * There's no point in it for non-simple expressions, because the
 * exec_run_select code path will flatten any expanded result anyway.
 */
static void
exec_check_rw_parameter(PLiSQL_expr * expr, int paramid)
{
	Expr	   *sexpr = expr->expr_simple_expr;
	Oid			funcid;
	List	   *fargs;
	Oid			prosupport;

	/* Assume unsafe */
	expr->expr_rwopt = PLISQL_RWOPT_NOPE;
	expr->expr_rw_param = NULL;

	/* Shouldn't be here for non-simple expression */
	Assert(sexpr != NULL);

	/* Param should match the expression's assignment target, too */
	Assert(paramid == expr->target_param + 1);

	/*
	 * If the assignment is to a "local" variable (one whose value won't
	 * matter anymore if expression evaluation fails), and this Param is the
	 * only reference to that variable in the expression, then we can
	 * unconditionally optimize using the "transfer" method.
	 */
	if (expr->target_is_local)
	{
		count_param_references_context context;

		/* See how many references there are, and find one of them */
		context.paramid = paramid;
		context.count = 0;
		context.last_param = NULL;
		(void) count_param_references((Node *) sexpr, &context);

		/* If we're here, the expr must contain some reference to the var */
		Assert(context.count > 0);

		/* If exactly one reference, success! */
		if (context.count == 1)
		{
			expr->expr_rwopt = PLISQL_RWOPT_TRANSFER;
			expr->expr_rw_param = context.last_param;
			return;
		}
	}

	/*
	 * Otherwise, see if we can trust the expression's top-level function to
	 * apply the "inplace" method.
	 *
	 * Top level of expression must be a simple FuncExpr, OpExpr, or
	 * SubscriptingRef, else we can't identify which function is relevant. But
	 * it's okay to look through any RelabelType above that, since that can't
	 * fail.
	 */
	if (IsA(sexpr, RelabelType))
		sexpr = ((RelabelType *) sexpr)->arg;
	if (IsA(sexpr, FuncExpr))
	{
		FuncExpr   *fexpr = (FuncExpr *) sexpr;

		funcid = fexpr->funcid;
		fargs = fexpr->args;
	}
	else if (IsA(sexpr, OpExpr))
	{
		OpExpr	   *opexpr = (OpExpr *) sexpr;

		funcid = opexpr->opfuncid;
		fargs = opexpr->args;
	}
	else if (IsA(sexpr, SubscriptingRef))
	{
		SubscriptingRef *sbsref = (SubscriptingRef *) sexpr;

		funcid = get_typsubscript(sbsref->refcontainertype, NULL);

		/*
		 * We assume that only the refexpr and refassgnexpr (if any) are
		 * relevant to the support function's decision.  If that turns out to
		 * be a bad idea, we could incorporate the subscript expressions into
		 * the fargs list somehow.
		 */
		fargs = list_make2(sbsref->refexpr, sbsref->refassgnexpr);
	}
	else
		return;

	/*
	 * The top-level function must be one that can handle in-place update
	 * safely.  We allow functions to declare their ability to do that via a
	 * support function request.
	 */
	prosupport = get_func_support(funcid);
	if (OidIsValid(prosupport))
	{
		SupportRequestModifyInPlace req;
		Param	   *param;

		req.type = T_SupportRequestModifyInPlace;
		req.funcid = funcid;
		req.args = fargs;
		req.paramid = paramid;

		param = (Param *)
			DatumGetPointer(OidFunctionCall1(prosupport,
											 PointerGetDatum(&req)));

		if (param == NULL)
			return;				/* support function fails */

		/* Verify support function followed the API */
		Assert(IsA(param, Param));
		Assert(param->paramkind == PARAM_EXTERN);
		Assert(param->paramid == paramid);

		/* Found the Param we want to pass as read/write */
		expr->expr_rwopt = PLISQL_RWOPT_INPLACE;
		expr->expr_rw_param = param;
		return;
	}
}

/*
 * check package datum can be assigned
 */
static void
exec_check_packagedatum_assignable(PLiSQL_pkg_datum * pkg_datum, PLiSQL_execstate * estate)
{
	PLiSQL_datum *datum = pkg_datum->pkgvar;

	switch (datum->dtype)
	{
		case PLISQL_DTYPE_PACKAGE_DATUM:
			{
				PLiSQL_pkg_datum *pkg1_datum = (PLiSQL_pkg_datum *) datum;

				exec_check_packagedatum_assignable(pkg1_datum, estate);
			}
			break;
		case PLISQL_DTYPE_VAR:
		case PLISQL_DTYPE_PROMISE:
		case PLISQL_DTYPE_REC:
			if (((PLiSQL_variable *) datum)->isconst)
				ereport(ERROR,
						(errcode(ERRCODE_ERROR_IN_ASSIGNMENT),
						 errmsg("variable \"%s\" is declared CONSTANT",
								((PLiSQL_variable *) datum)->refname)));
			break;
		case PLISQL_DTYPE_ROW:
			/* always assignable; member vars were checked at compile time */
			break;
		case PLISQL_DTYPE_RECFIELD:
			/* assignable if parent record is */
			exec_check_assignable(estate, ((PLiSQL_recfield *) datum)->recparentno);
			break;
		case PLISQL_DTYPE_EXCEPTION:

			/* Exception variables cannot be used here */

			elog(ERROR, "exception variables cannot be used in this context");

			break;


		default:
			elog(ERROR, "unrecognized dtype: %d", datum->dtype);
			break;
	}
}

/*
 * Count Params referencing the specified paramid, and return one of them
 * if there are any.
 *
 * We actually only need to distinguish 0, 1, and N references; so we can
 * abort the tree traversal as soon as we've found two.
 */
static bool
count_param_references(Node *node, count_param_references_context *context)
{
	if (node == NULL)
		return false;
	else if (IsA(node, Param))
	{
		Param	   *param = (Param *) node;

		if (param->paramkind == PARAM_EXTERN &&
			param->paramid == context->paramid)
		{
			context->last_param = param;
			if (++(context->count) > 1)
				return true;	/* abort tree traversal */
		}
		return false;
	}
	else
		return expression_tree_walker(node, count_param_references, context);
}

/*
 * exec_check_assignable --- is it OK to assign to the indicated datum?
 *
 * This should match pl_gram.y's check_assignable().
 */
static void
exec_check_assignable(PLiSQL_execstate * estate, int dno)
{
	PLiSQL_datum *datum;

	Assert(dno >= 0 && dno < estate->ndatums);
	datum = estate->datums[dno];
	switch (datum->dtype)
	{
		case PLISQL_DTYPE_VAR:
		case PLISQL_DTYPE_PROMISE:
		case PLISQL_DTYPE_REC:
			if (((PLiSQL_variable *) datum)->isconst)
				ereport(ERROR,
						(errcode(ERRCODE_ERROR_IN_ASSIGNMENT),
						 errmsg("variable \"%s\" is declared CONSTANT",
								((PLiSQL_variable *) datum)->refname)));
			break;
		case PLISQL_DTYPE_ROW:
			/* always assignable; member vars were checked at compile time */
			break;
		case PLISQL_DTYPE_RECFIELD:
			/* assignable if parent record is */
			exec_check_assignable(estate,
								  ((PLiSQL_recfield *) datum)->recparentno);
			break;
		case PLISQL_DTYPE_PACKAGE_DATUM:
			exec_check_packagedatum_assignable((PLiSQL_pkg_datum *) datum, estate);
			break;
		case PLISQL_DTYPE_EXCEPTION:

			/* Exception variables cannot be used here */

			elog(ERROR, "exception variables cannot be used in this context");

			break;


		default:
			elog(ERROR, "unrecognized dtype: %d", datum->dtype);
			break;
	}
}

/* ----------
 * exec_set_found			Set the global found variable to true/false
 * ----------
 */
static void
exec_set_found(PLiSQL_execstate * estate, bool state)
{
	PLiSQL_var *var;

	var = (PLiSQL_var *) (estate->datums[estate->found_varno]);

	/*
	 * Use pg_assume() to avoid a spurious warning with some compilers, by
	 * telling the compiler that the VARATT_IS_EXTERNAL_NON_EXPANDED() branch
	 * in assign_simple_var() will never be reached when called from here, due
	 * to "found" being a boolean (i.e. a byvalue type), not a varlena.
	 */
	pg_assume(var->datatype->typlen != -1);

	assign_simple_var(estate, var, BoolGetDatum(state), false, false);
}

/*
 * plisql_create_econtext --- create an eval_econtext for the current function
 *
 * We may need to create a new shared_simple_eval_estate too, if there's not
 * one already for the current transaction.  The EState will be cleaned up at
 * transaction end.  Ditto for shared_simple_eval_resowner.
 */
static void
plisql_create_econtext(PLiSQL_execstate * estate)
{
	SimpleEcontextStackEntry *entry;

	/*
	 * Create an EState for evaluation of simple expressions, if there's not
	 * one already in the current transaction.  The EState is made a child of
	 * TopTransactionContext so it will have the right lifespan.
	 *
	 * Note that this path is never taken when beginning a DO block; the
	 * required EState was already made by plisql_inline_handler.  However, if
	 * the DO block executes COMMIT or ROLLBACK, then we'll come here and make
	 * a shared EState to use for the rest of the DO block.  That's OK; see
	 * the comments for shared_simple_eval_estate.  (Note also that a DO block
	 * will continue to use its private cast hash table for the rest of the
	 * block.  That's okay for now, but it might cause problems someday.)
	 */
	if (estate->simple_eval_estate == NULL)
	{
		MemoryContext oldcontext;

		if (shared_simple_eval_estate == NULL)
		{
			oldcontext = MemoryContextSwitchTo(TopTransactionContext);
			shared_simple_eval_estate = CreateExecutorState();
			MemoryContextSwitchTo(oldcontext);
		}
		estate->simple_eval_estate = shared_simple_eval_estate;
	}

	/*
	 * Likewise for the simple-expression resource owner.
	 */
	if (estate->simple_eval_resowner == NULL)
	{
		if (shared_simple_eval_resowner == NULL)
			shared_simple_eval_resowner =
				ResourceOwnerCreate(TopTransactionResourceOwner,
									"PL/iSQL simple expressions");
		estate->simple_eval_resowner = shared_simple_eval_resowner;
	}

	/*
	 * Create a child econtext for the current function.
	 */
	estate->eval_econtext = CreateExprContext(estate->simple_eval_estate);

	/*
	 * Make a stack entry so we can clean up the econtext at subxact end.
	 * Stack entries are kept in TopTransactionContext for simplicity.
	 */
	entry = (SimpleEcontextStackEntry *)
		MemoryContextAlloc(TopTransactionContext,
						   sizeof(SimpleEcontextStackEntry));

	entry->stack_econtext = estate->eval_econtext;
	entry->xact_subxid = GetCurrentSubTransactionId();

	entry->next = simple_econtext_stack;
	simple_econtext_stack = entry;
}

/*
 * plisql_destroy_econtext --- destroy function's econtext
 *
 * We check that it matches the top stack entry, and destroy the stack
 * entry along with the context.
 */
static void
plisql_destroy_econtext(PLiSQL_execstate * estate)
{
	SimpleEcontextStackEntry *next;

	Assert(simple_econtext_stack != NULL);
	Assert(simple_econtext_stack->stack_econtext == estate->eval_econtext);

	next = simple_econtext_stack->next;
	pfree(simple_econtext_stack);
	simple_econtext_stack = next;

	FreeExprContext(estate->eval_econtext, true);
	estate->eval_econtext = NULL;
}

/*
 * plisql_xact_cb --- post-transaction-commit-or-abort cleanup
 *
 * If a simple-expression EState was created in the current transaction,
 * it has to be cleaned up.  The same for the simple-expression resowner.
 */
void
plisql_xact_cb(XactEvent event, void *arg)
{
	/*
	 * If we are doing a clean transaction shutdown, free the EState and tell
	 * the resowner to release whatever plancache references it has, so that
	 * all remaining resources will be released correctly.  (We don't need to
	 * actually delete the resowner here; deletion of the
	 * TopTransactionResourceOwner will take care of that.)
	 *
	 * In an abort, we expect the regular abort recovery procedures to release
	 * everything of interest, so just clear our pointers.
	 */
	if (event == XACT_EVENT_COMMIT ||
		event == XACT_EVENT_PARALLEL_COMMIT ||
		event == XACT_EVENT_PREPARE)
	{
		simple_econtext_stack = NULL;

		if (shared_simple_eval_estate)
			FreeExecutorState(shared_simple_eval_estate);
		shared_simple_eval_estate = NULL;
		if (shared_simple_eval_resowner)
			ReleaseAllPlanCacheRefsInOwner(shared_simple_eval_resowner);
		shared_simple_eval_resowner = NULL;
	}
	else if (event == XACT_EVENT_ABORT ||
			 event == XACT_EVENT_PARALLEL_ABORT)
	{
		simple_econtext_stack = NULL;
		shared_simple_eval_estate = NULL;
		shared_simple_eval_resowner = NULL;
	}
}

/*
 * plisql_subxact_cb --- post-subtransaction-commit-or-abort cleanup
 *
 * Make sure any simple-expression econtexts created in the current
 * subtransaction get cleaned up.  We have to do this explicitly because
 * no other code knows which econtexts belong to which level of subxact.
 */
void
plisql_subxact_cb(SubXactEvent event, SubTransactionId mySubid,
				  SubTransactionId parentSubid, void *arg)
{
	if (event == SUBXACT_EVENT_COMMIT_SUB || event == SUBXACT_EVENT_ABORT_SUB)
	{
		while (simple_econtext_stack != NULL &&
			   simple_econtext_stack->xact_subxid == mySubid)
		{
			SimpleEcontextStackEntry *next;

			FreeExprContext(simple_econtext_stack->stack_econtext,
							(event == SUBXACT_EVENT_COMMIT_SUB));
			next = simple_econtext_stack->next;
			pfree(simple_econtext_stack);
			simple_econtext_stack = next;
		}
	}
}

/*
 * Free var->value if it is owned (var->freeval), per its actual
 * representation: a read-write expanded object is deleted through the
 * expanded-object protocol, anything else is pfree()'d directly.
 *
 * Shared by assign_simple_var() and plisql_var_collection_flatten_sql():
 * the latter replaces var->value's cache in place rather than going through
 * assign_simple_var() (which would drop the very collection the cache
 * describes), but still has to release whatever assign_simple_var() would
 * have -- the outgoing value can be an expanded array if it was installed by
 * an arrival path that has not been migrated to the collection
 * representation yet.
 */
static void
free_var_old_value(PLiSQL_var * var)
{
	if (var->freeval)
	{
		if (DatumIsReadWriteExpandedObject(var->value,
										   var->isnull,
										   var->datatype->typlen))
			DeleteExpandedObject(var->value);
		else
			pfree(DatumGetPointer(var->value));
	}
}

/*
 * assign_simple_var --- assign a new value to any VAR datum.
 *
 * This should be the only mechanism for assignment to simple variables,
 * lest we do the release of the old value incorrectly (not to mention
 * the detoasting business).
 */
static void
assign_simple_var(PLiSQL_execstate * estate, PLiSQL_var * var,
				  Datum newvalue, bool isnull, bool freeable)
{
	Assert(var->dtype == PLISQL_DTYPE_VAR ||
		   var->dtype == PLISQL_DTYPE_PROMISE);

	/*
	 * In non-atomic contexts, we do not want to store TOAST pointers in
	 * variables, because such pointers might become stale after a commit.
	 * Forcibly detoast in such cases.  We don't want to detoast (flatten)
	 * expanded objects, however; those should be OK across a transaction
	 * boundary since they're just memory-resident objects.  (Elsewhere in
	 * this module, operations on expanded records likewise need to request
	 * detoasting of record fields when !estate->atomic.  Expanded arrays are
	 * not a problem since all array entries are always detoasted.)
	 */
	if (!estate->atomic && !isnull && var->datatype->typlen == -1 &&
		VARATT_IS_EXTERNAL_NON_EXPANDED(DatumGetPointer(newvalue)))
	{
		MemoryContext oldcxt;
		Datum		detoasted;

		/*
		 * Do the detoasting in the eval_mcontext to avoid long-term leakage
		 * of whatever memory toast fetching might leak.  Then we have to copy
		 * the detoasted datum to the function's main context, which is a
		 * pain, but there's little choice.
		 */
		if (OidIsValid(var->pkgoid))
			oldcxt = MemoryContextSwitchTo(plisql_get_relevantContext(var->pkgoid,
																	  get_eval_mcontext(estate)));
		else
			oldcxt = MemoryContextSwitchTo(get_eval_mcontext(estate));
		detoasted = PointerGetDatum(detoast_external_attr((varlena *) DatumGetPointer(newvalue)));
		MemoryContextSwitchTo(oldcxt);
		/* Now's a good time to not leak the input value if it's freeable */
		if (freeable)
			pfree(DatumGetPointer(newvalue));
		/* Once we copy the value, it's definitely freeable */
		newvalue = datumCopy(detoasted, false, -1);
		freeable = true;
		/* Can't clean up eval_mcontext here, but it'll happen before long */
	}

	/* Free the old value if needed */
	free_var_old_value(var);

	/*
	 * An assignment that reaches here with a collection still attached is one
	 * that bypassed the collection representation -- block re-entry, a
	 * FOR-loop store, an argument bind -- and is storing an ordinary datum.
	 * Drop the collection rather than let it survive as a second, now stale,
	 * value.  This is the choke point that makes "collection != NULL implies
	 * collection is authoritative" true by construction rather than by
	 * inspection of every caller.  The collection-aware path detaches the
	 * field before calling here and reinstalls it afterwards, so it never
	 * loses an object this way.
	 */
	if (var->collection != NULL)
		plisql_var_collection_clear(var);

	/* Assign new value to datum */
	var->value = newvalue;
	var->isnull = isnull;
	var->freeval = freeable;

	/*
	 * If it's a promise variable, then either we just assigned the promised
	 * value, or the user explicitly assigned an overriding value.  Either
	 * way, cancel the promise.
	 */
	var->promise = PLISQL_PROMISE_NONE;
}

/*
 * Collection-variable storage helpers.
 *
 * These are the only code that may touch PLiSQL_var.collection; see the
 * field's contract in plisql.h for what the two representations mean and
 * which of them is authoritative.
 */

/*
 * Drop a variable's collection representation.
 *
 * var->value is left alone on purpose.  It borrows the collection's flat
 * value, so after this it points into freed memory -- but every caller
 * either overwrites it immediately (assign_simple_var) or has already
 * handed the storage away (the transfer path).  Nothing may read var->value
 * between this call and the overwrite.
 */
void
plisql_var_collection_clear(PLiSQL_var * var)
{
	plisql_collection_free(var->collection);
	var->collection = NULL;
	var->collection_flat_valid = false;
}

/*
 * Make the SQL-visible elem[] cache in var->value current.
 *
 * Call this before handing var->value to any consumer that expects the
 * declared array type.  It is a no-op for an ordinary variable and for a
 * cache that is already current, so callers need no guard of their own --
 * and every reader calling it unconditionally is what keeps a newly added
 * reader from silently picking up a stale array.
 */
static void
plisql_var_collection_flatten_sql(PLiSQL_execstate * estate, PLiSQL_var * var)
{
	Datum		flat;
	bool		isnull;

	if (var->collection == NULL || var->collection_flat_valid)
		return;

	flat = plisql_collection_flatten_sql(var->collection, &isnull);
	Assert(!isnull);

	/*
	 * Replace the cache in place rather than going through
	 * assign_simple_var(), which would drop the very collection this cache
	 * describes.  free_var_old_value() is the same free-the-old-value logic
	 * assign_simple_var() uses: the outgoing value can be an expanded array
	 * if it was installed by an arrival path that has not been migrated yet.
	 */
	free_var_old_value(var);
	var->freeval = false;

	/* The flat value belongs to the collection, so the variable borrows it. */
	var->value = flat;
	var->isnull = false;
	var->collection_flat_valid = true;
}

/*
 * Make coll the variable's value.  A NULL coll means an atomically NULL
 * collection, which is a different value from an initialized empty one.
 *
 * Takes ownership of coll: it must already live under the right parent
 * context (estate->datum_context, or the package context when pkgoid is
 * valid), and the caller must not free it afterwards.
 */
static void
plisql_var_collection_assign(PLiSQL_execstate * estate, PLiSQL_var * var,
							 PLiSQL_expanded_collection * coll)
{
	PLiSQL_expanded_collection *old = var->collection;

	/*
	 * Detach before storing anything.  assign_simple_var() drops an attached
	 * collection, which here would destroy the object we are installing.
	 * Detaching also keeps the old object alive across the store, which is
	 * what makes "t := t" and "t := u" safe: coll was imported from the old
	 * object while it was still intact, and the old one dies only at the
	 * bottom of this function.
	 */
	var->collection = NULL;
	var->collection_flat_valid = false;

	if (coll == NULL)
	{
		assign_simple_var(estate, var, (Datum) 0, true, false);
	}
	else
	{
		Datum		flat;
		bool		isnull;

		/*
		 * Materialize the cache eagerly.  Lazily would be cheaper, but
		 * var->value is still read directly by paths this migration has not
		 * reached -- RETURN NEXT, OUT-parameter tuple construction, the
		 * ordinary Param variants -- and every one of them requires a valid
		 * elem[].  Flattening is itself cached inside the collection, so the
		 * cost is paid once per mutation generation either way; making it
		 * lazy is a one-line change once those readers route through
		 * plisql_var_collection_flatten_sql().
		 */
		flat = plisql_collection_flatten_sql(coll, &isnull);
		Assert(!isnull);

		/* freeable = false: the cache is borrowed from coll, not owned. */
		assign_simple_var(estate, var, flat, false, false);

		var->collection = coll;
		var->collection_flat_valid = true;
	}

	if (old != NULL && old != coll)
		plisql_collection_free(old);
}

/*
 * Import a plain elem[] Datum into a fresh collection owned by var's
 * storage context.  Returns NULL for a NULL input, meaning an atomically
 * NULL collection.
 *
 * Metadata comes from the compiled DECLARATION, never from the value: a
 * bare array cannot say whether it is a nested table or a VARRAY, nor what
 * limit was declared.  Importing through plisql_collection_from_datum()
 * also applies the one-dimensional check, which is the only thing standing
 * between a multidimensional array and the runtime.
 */
static PLiSQL_expanded_collection *
plisql_var_collection_import(PLiSQL_execstate * estate, PLiSQL_var * var,
							 Datum value, bool isnull)
{
	PLiSQL_coll_meta meta;
	PLiSQL_expanded_collection *coll;
	MemoryContext parent;
	MemoryContext oldcxt;

	Assert(var->datatype->tbltype != NULL);

	if (isnull)
		return NULL;

	plisql_coll_meta_from_tbltype(var->datatype->tbltype, &meta);

	parent = plisql_get_relevantContext(var->pkgoid, estate->datum_context);

	oldcxt = MemoryContextSwitchTo(parent);
	coll = plisql_collection_from_datum(value, false, &meta, parent);
	MemoryContextSwitchTo(oldcxt);

	return coll;
}

/*
 * free old value of a text variable and assign new value from C string
 */
static void
assign_text_var(PLiSQL_execstate * estate, PLiSQL_var * var, const char *str)
{
	MemoryContext ctx = NULL;

	if (OidIsValid(var->pkgoid))
	{
		ctx = MemoryContextSwitchTo(plisql_get_relevantContext(var->pkgoid,
															   CurrentMemoryContext));
	}

	assign_simple_var(estate, var, CStringGetTextDatum(str), false, true);

	if (ctx)
		MemoryContextSwitchTo(ctx);
}

/*
 * assign_record_var --- assign a new value to any REC datum.
 */
static void
assign_record_var(PLiSQL_execstate * estate, PLiSQL_rec * rec,
				  ExpandedRecordHeader *erh)
{
	MemoryContext ctx = NULL;

	Assert(rec->dtype == PLISQL_DTYPE_REC);

	ctx = plisql_get_relevantContext(rec->pkgoid, estate->datum_context);

	/* Transfer new record object into datum_context */
	TransferExpandedRecord(erh, ctx);

	/* Free the old value ... */
	if (rec->erh)
		DeleteExpandedObject(ExpandedRecordGetDatum(rec->erh));

	/* ... and install the new */
	rec->erh = erh;
}

/*
 * exec_eval_using_params --- evaluate params of USING clause
 *
 * The result data structure is created in the stmt_mcontext, and should
 * be freed by resetting that context.
 */
static ParamListInfo
exec_eval_using_params(PLiSQL_execstate * estate, List *params)
{
	ParamListInfo paramLI;
	int			nargs;
	MemoryContext stmt_mcontext;
	MemoryContext oldcontext;
	int			i;
	ListCell   *lc;

	/* Fast path for no parameters: we can just return NULL */
	if (params == NIL)
		return NULL;

	nargs = list_length(params);
	stmt_mcontext = get_stmt_mcontext(estate);
	oldcontext = MemoryContextSwitchTo(stmt_mcontext);
	paramLI = makeParamList(nargs);
	MemoryContextSwitchTo(oldcontext);

	i = 0;
	foreach(lc, params)
	{
		PLiSQL_expr *param = (PLiSQL_expr *) lfirst(lc);
		ParamExternData *prm = &paramLI->params[i];
		int32		ppdtypmod;

		/*
		 * Always mark params as const, since we only use the result with
		 * one-shot plans.
		 */
		prm->pflags = PARAM_FLAG_CONST;

		prm->value = exec_eval_expr(estate, param,
									&prm->isnull,
									&prm->ptype,
									&ppdtypmod);

		oldcontext = MemoryContextSwitchTo(stmt_mcontext);

		if (prm->ptype == UNKNOWNOID)
		{
			/*
			 * Treat 'unknown' parameters as text, since that's what most
			 * people would expect.  The SPI functions can coerce unknown
			 * constants in a more intelligent way, but not unknown Params.
			 * This code also takes care of copying into the right context.
			 * Note we assume 'unknown' has the representation of C-string.
			 */
			prm->ptype = TEXTOID;
			if (!prm->isnull)
				prm->value = CStringGetTextDatum(DatumGetCString(prm->value));
		}
		/* pass-by-ref non null values must be copied into stmt_mcontext */
		else if (!prm->isnull)
		{
			int16		typLen;
			bool		typByVal;

			get_typlenbyval(prm->ptype, &typLen, &typByVal);
			if (!typByVal)
				prm->value = datumCopy(prm->value, typByVal, typLen);
		}

		MemoryContextSwitchTo(oldcontext);

		exec_eval_cleanup(estate);

		i++;
	}

	return paramLI;
}

/*
 * Open portal for dynamic query
 *
 * Caution: this resets the stmt_mcontext at exit.  We might eventually need
 * to move that responsibility to the callers, but currently no caller needs
 * to have statement-lifetime temp data that survives past this, so it's
 * simpler to do it here.
 */
static Portal
exec_dynquery_with_params(PLiSQL_execstate * estate,
						  PLiSQL_expr * dynquery,
						  List *params,
						  const char *portalname,
						  int cursorOptions)
{
	Portal		portal;
	Datum		query;
	bool		isnull;
	Oid			restype;
	int32		restypmod;
	char	   *querystr;
	SPIParseOpenOptions options;
	MemoryContext stmt_mcontext = get_stmt_mcontext(estate);

	/*
	 * Evaluate the string expression after the EXECUTE keyword. Its result is
	 * the querystring we have to execute.
	 */
	query = exec_eval_expr(estate, dynquery, &isnull, &restype, &restypmod);
	if (isnull)
		ereport(ERROR,
				(errcode(ERRCODE_NULL_VALUE_NOT_ALLOWED),
				 errmsg("query string argument of EXECUTE is null")));

	/* Get the C-String representation */
	querystr = convert_value_to_string(estate, query, restype);

	/* copy it into the stmt_mcontext before we clean up */
	querystr = MemoryContextStrdup(stmt_mcontext, querystr);

	exec_eval_cleanup(estate);

	/*
	 * Open an implicit cursor for the query.  We use SPI_cursor_parse_open
	 * even when there are no params, because this avoids making and freeing
	 * one copy of the plan.
	 */
	memset(&options, 0, sizeof(options));
	options.params = exec_eval_using_params(estate, params);
	options.cursorOptions = cursorOptions;
	options.read_only = estate->readonly_func;

	portal = SPI_cursor_parse_open(portalname, querystr, &options);

	if (portal == NULL)
		elog(ERROR, "could not open implicit cursor for query \"%s\": %s",
			 querystr, SPI_result_code_string(SPI_result));

	/* Release transient data */
	MemoryContextReset(stmt_mcontext);

	return portal;
}

/*
 * Return a formatted string with information about an expression's parameters,
 * or NULL if the expression does not take any parameters.
 * The result is in the eval_mcontext.
 */
static char *
format_expr_params(PLiSQL_execstate * estate,
				   const PLiSQL_expr * expr)
{
	int			paramno;
	int			dno;
	StringInfoData paramstr;
	MemoryContext oldcontext;

	if (!expr->paramnos)
		return NULL;

	oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));

	initStringInfo(&paramstr);
	paramno = 0;
	dno = -1;
	while ((dno = bms_next_member(expr->paramnos, dno)) >= 0)
	{
		Datum		paramdatum;
		Oid			paramtypeid;
		bool		paramisnull;
		int32		paramtypmod;
		PLiSQL_var *curvar;

		curvar = (PLiSQL_var *) estate->datums[dno];

		exec_eval_datum(estate, (PLiSQL_datum *) curvar,
						&paramtypeid, &paramtypmod,
						&paramdatum, &paramisnull);

		appendStringInfo(&paramstr, "%s%s = ",
						 paramno > 0 ? ", " : "",
						 curvar->refname);

		if (paramisnull)
			appendStringInfoString(&paramstr, "NULL");
		else
			appendStringInfoStringQuoted(&paramstr,
										 convert_value_to_string(estate,
																 paramdatum,
																 paramtypeid),
										 -1);

		paramno++;
	}

	MemoryContextSwitchTo(oldcontext);

	return paramstr.data;
}

/*
 * Return a formatted string with information about the parameter values,
 * or NULL if there are no parameters.
 * The result is in the eval_mcontext.
 */
static char *
format_preparedparamsdata(PLiSQL_execstate * estate,
						  ParamListInfo paramLI)
{
	int			paramno;
	StringInfoData paramstr;
	MemoryContext oldcontext;

	if (!paramLI)
		return NULL;

	oldcontext = MemoryContextSwitchTo(get_eval_mcontext(estate));

	initStringInfo(&paramstr);
	for (paramno = 0; paramno < paramLI->numParams; paramno++)
	{
		ParamExternData *prm = &paramLI->params[paramno];

		/*
		 * Note: for now, this is only used on ParamListInfos produced by
		 * exec_eval_using_params(), so we don't worry about invoking the
		 * paramFetch hook or skipping unused parameters.
		 */
		appendStringInfo(&paramstr, "%s$%d = ",
						 paramno > 0 ? ", " : "",
						 paramno + 1);

		if (prm->isnull)
			appendStringInfoString(&paramstr, "NULL");
		else
			appendStringInfoStringQuoted(&paramstr,
										 convert_value_to_string(estate,
																 prm->value,
																 prm->ptype),
										 -1);
	}

	MemoryContextSwitchTo(oldcontext);

	return paramstr.data;
}

/*
 * plisql_out_param_setup
 */
static void
plisql_out_param_setup(void *s)
{
	ExprEvalStep *scratch = (ExprEvalStep *) s;

	scratch->d.out_params.outparam_func = plisql_out_param;

	return;
}

/*
 * plisql_out_param
 * separate the return value of function from the tuple
 * which combined out parameter and the return value,
 * and assign values to out parameters.
 */
static void
plisql_out_param(ExprState *state, ExprEvalStep *op)
{
	PLiSQL_execstate *estate = (PLiSQL_execstate *) op->d.out_params.pestate;
	Datum		value = *op->resvalue;
	bool		isNull = *op->resnull;
	int			nout = op->d.out_params.nout;
	int		   *paramids = op->d.out_params.paramids;
	MemoryContext old;
	Datum		func_retval;
	int			i;
	HeapTupleData tmptup;
	TupleDesc	tupdesc = NULL;

	old = MemoryContextSwitchTo(estate->datum_context);

	tupdesc = deconstruct_composite_datum(value, &tmptup);

	/* assign value to out parameters */
	for (i = 0; i < nout; i++)
	{
		bool		isnull;
		Oid			valtype;
		int32		valtypmod = -1;
		PLiSQL_datum *target;

		target = estate->datums[paramids[i]];

		valtype = TupleDescAttr(tupdesc, i)->atttypid;
		valtypmod = TupleDescAttr(tupdesc, i)->atttypmod;
		value = SPI_getbinval(&tmptup, tupdesc, i + 1, &isnull);

		exec_assign_value(estate, target, value, isnull,
						  valtype, valtypmod);
	}

	/* get the function real return value */
	func_retval = SPI_getbinval(&tmptup, tupdesc, tupdesc->natts, &isNull);
	*op->resnull = isNull;
	*op->resvalue = func_retval;

	ReleaseTupleDesc(tupdesc);
	MemoryContextSwitchTo(old);

	return;
}

/*
 * call plisql anonymous using out parameters.
 * this function would be used when jdbc calls plisql anonymous block.
 * should return out parameters.
 */
static void
plisql_anonymous_return_out_parameter(PLiSQL_execstate * estate, PLiSQL_function * func)
{
	int			i = 0;
	int			j = 0;
	HeapTuple	tup;
	PLiSQL_variable **out_variables = NULL;
	PLiSQL_row *row;

	out_variables = (PLiSQL_variable * *) palloc0(func->fn_nargs * sizeof(PLiSQL_variable *));

	for (i = 0; i < func->fn_nargs; i++)
	{
		PLiSQL_variable *argvariable = (PLiSQL_variable *) estate->datums[func->fn_argvarnos[i]];

		if (argvariable->dtype == PLISQL_DTYPE_VAR)
		{
			if (((PLiSQL_var *) argvariable)->info == PROARGMODE_OUT ||
				((PLiSQL_var *) argvariable)->info == PROARGMODE_INOUT)
				out_variables[j++] = (PLiSQL_variable *) estate->datums[func->fn_argvarnos[i]];
		}
		else
		{
			Assert(argvariable->dtype == PLISQL_DTYPE_REC);
			if (((PLiSQL_rec *) argvariable)->info == PROARGMODE_OUT ||
				((PLiSQL_rec *) argvariable)->info == PROARGMODE_INOUT)
				out_variables[j++] = (PLiSQL_variable *) estate->datums[func->fn_argvarnos[i]];
		}
	}

	row = build_row_from_vars(out_variables, j);
	BlessTupleDesc(row->rowtupdesc);

	pfree(out_variables);

	if (!row->rowtupdesc)		/* should not happen */
		elog(ERROR, "row variable has no tupdesc");

	tup = make_tuple_from_row(estate, row, row->rowtupdesc);
	if (tup == NULL)			/* should not happen */
		elog(ERROR, "row not compatible with its own tupdesc");

	estate->retval = HeapTupleGetDatum(tup);
	estate->tuple_store_desc = row->rowtupdesc;
	estate->retisnull = false;
	estate->retistuple = true;

	return;
}

/*
 * plisql_get_current_exception_context
 *
 * Returns the current exception context string if we're in an exception handler,
 * otherwise returns NULL. This is used by Oracle-compatible functions like
 * DBMS_UTILITY.FORMAT_ERROR_BACKTRACE.
 *
 * The returned string is managed by PL/iSQL and should not be freed by the caller.
 */
const char *
plisql_get_current_exception_context(void)
{
	if (exception_handling_estate != NULL &&
		exception_handling_estate->cur_error != NULL)
		return exception_handling_estate->cur_error->context;
	return NULL;
}

/*
 * plisql_get_current_exception_message
 *
 * Returns the current exception message if we're in an exception handler,
 * otherwise returns NULL. This is used by DBMS_UTILITY.FORMAT_ERROR_STACK.
 */
const char *
plisql_get_current_exception_message(void)
{
	if (exception_handling_estate != NULL &&
		exception_handling_estate->cur_error != NULL)
		return exception_handling_estate->cur_error->message;
	return NULL;
}

/*
 * plisql_get_current_exception_sqlerrcode
 *
 * Returns the current exception SQLSTATE error code if we're in an exception handler,
 * otherwise returns 0. This is used by DBMS_UTILITY.FORMAT_ERROR_STACK.
 */
int
plisql_get_current_exception_sqlerrcode(void)
{
	if (exception_handling_estate != NULL &&
		exception_handling_estate->cur_error != NULL)
		return exception_handling_estate->cur_error->sqlerrcode;
	return 0;
}

/*
 * plisql_get_call_stack
 *
 * Returns the current PL/iSQL call stack as a formatted string, one frame
 * per line as "handle\tlineno\tsignature". Package members' signature is
 * schema/package-qualified (see plisql_package_qualified_signature()), not
 * just the bare routine name.
 *
 * This walks the error_context_stack looking for PL/iSQL function contexts,
 * silently skipping any interleaved non-PL/iSQL (e.g. PL/pgSQL) frames --
 * callers that need every frame in true call order regardless of language
 * cannot use this function for that purpose.
 * Used by DBMS_UTILITY.FORMAT_CALL_STACK.
 *
 * Returns NULL if not inside any PL/iSQL function.
 * The returned string is palloc'd in the current memory context.
 */
char *
plisql_get_call_stack(void)
{
	ErrorContextCallback *context;
	StringInfoData buf;
	bool found_any = false;

	initStringInfo(&buf);

	/* Walk the error context stack */
	for (context = error_context_stack; context != NULL; context = context->previous)
	{
		/* Check if this is a PL/iSQL execution context */
		if (context->callback == plisql_exec_error_callback)
		{
			PLiSQL_execstate *estate = (PLiSQL_execstate *) context->arg;
			int lineno = 0;
			char *signature;
			char *qualified_signature;

			/* Get current line number */
			if (estate->err_var != NULL)
				lineno = estate->err_var->lineno;
			else if (estate->err_stmt != NULL)
				lineno = estate->err_stmt->lineno;

			/*
			 * Package members' fn_signature is only ever the bare routine
			 * name (see plisql_build_subproc_function_internal()); qualify
			 * it with the owning package's schema/name, same as the
			 * error-context callback above, so callers of this function
			 * don't have to re-derive package identity themselves.
			 *
			 * qualified_signature, when non-NULL, is a fresh palloc'd
			 * string we own and must free below; the fn_signature fallback
			 * is borrowed from the long-lived function cache.
			 */
			qualified_signature = plisql_package_qualified_signature(estate->func);
			signature = qualified_signature != NULL ? qualified_signature : estate->func->fn_signature;

			/* Add to stack output */
			if (found_any)
				appendStringInfoChar(&buf, '\n');

			appendStringInfo(&buf, "%p\t%d\t%s",
							 (void *) estate->func,
							 lineno,
							 signature);
			found_any = true;

			if (qualified_signature != NULL)
				pfree(qualified_signature);
		}
	}

	if (!found_any)
	{
		pfree(buf.data);
		return NULL;
	}

	return buf.data;
}
