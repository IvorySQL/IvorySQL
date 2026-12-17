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
 * scheduler_worker.c
 *
 * DBMS_SCHEDULER job execution.  execute_job_action() renders and runs a
 * job's action and is shared between RUN_JOB (current session) and the
 * background job worker, which executes one due job as the job owner and
 * records the outcome in sys.scheduler_job_run_details.
 *
 * Portions Copyright (c) 2025-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_scheduler/scheduler_worker.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "access/xact.h"
#include "executor/spi.h"
#include "miscadmin.h"
#include "nodes/miscnodes.h"
#include "nodes/params.h"
#include "parser/parser.h"
#include "parser/parse_type.h"
#include "pgstat.h"
#include "postmaster/bgworker.h"
#include "postmaster/interrupt.h"
#include "storage/ipc.h"
#include "storage/latch.h"
#include "storage/proc.h"
#include "tcop/pquery.h"
#include "tcop/tcopprot.h"
#include "utils/builtins.h"
#include "utils/guc.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/resowner.h"
#include "utils/snapmgr.h"
#include "utils/timeout.h"
#include "utils/timestamp.h"

#include "dbms_scheduler.h"

static void execute_job_action(SchedJobDef * job, bool nonatomic);

/* SYS_CONTEXT('USERENV', ...) job identity */
int64		sched_bg_job_id = 0;
int64		sched_fg_job_id = 0;
char		sched_job_name[SCHED_MAX_NAME_LEN + 1] = "";

/*
 * sched_execute_job - render and execute a job action through SPI.
 *
 * RUN_JOB in the caller's session remains atomic.  Only here can we use a
 * transaction-scoped GUC nest level to restore the caller's parser.
 */
void
sched_execute_job(SchedJobDef * job)
{
	int			save_nestlevel = NewGUCNestLevel();

	(void) set_config_option("ivorysql.compatible_mode", "oracle",
							 PGC_USERSET, PGC_S_SESSION,
							 GUC_ACTION_SAVE, true, 0, false);
	execute_job_action(job, false);
	AtEOXact_GUC(true, save_nestlevel);
}

/* Both callers have connected to SPI and selected the Oracle parser. */
static void
execute_job_action(SchedJobDef * job, bool nonatomic)
{
	const char *sql;
	int			nparams = 0;
	Oid		   *paramtypes = NULL;
	Datum	   *paramvalues = NULL;
	char	   *paramnulls = NULL;
	int			rc;

	if (strcmp(job->job_type, "STORED_PROCEDURE") == 0)
	{
		StringInfoData buf;
		int			i;

		if (job->number_of_arguments > 0)
		{
			paramtypes = palloc(sizeof(Oid) * job->number_of_arguments);
			paramvalues = palloc(sizeof(Datum) * job->number_of_arguments);
			paramnulls = palloc(sizeof(char) * job->number_of_arguments);
		}

		initStringInfo(&buf);
		appendStringInfo(&buf, "CALL %s(", job->job_action);
		for (i = 0; i < job->number_of_arguments; i++)
		{
			char	   *typename = job->arg_types ? job->arg_types[i] : NULL;
			ErrorSaveContext escontext = {T_ErrorSaveContext};
			Oid			typid = InvalidOid;
			int32		typmod = -1;

			if (i > 0)
				appendStringInfoString(&buf, ", ");

			/*
			 * Argument values are stored as text, so they have to be given a
			 * type on the way in.  The program's declared type is the right
			 * one: an untyped literal leaves the choice to the parser, which
			 * picks the wrong overload of a procedure that has several, and
			 * fails outright for a parameter type with no cast from unknown.
			 *
			 * The declared type is free text that nothing validated when it
			 * was recorded, so a name that does not resolve falls back to the
			 * literal form rather than failing the run.  parseTypeString is
			 * called under the oracle parser, so Oracle spellings such as
			 * NUMBER and VARCHAR2(10) resolve here.
			 */
			if (typename != NULL &&
				!parseTypeString(typename, &typid, &typmod,
								 (Node *) &escontext))
				typid = InvalidOid;

			if (!OidIsValid(typid))
			{
				if (job->arg_values[i] == NULL)
					appendStringInfoString(&buf, "NULL");
				else
					appendStringInfoString(&buf,
										   quote_literal_cstr(job->arg_values[i]));
				continue;
			}

			paramtypes[nparams] = typid;
			if (job->arg_values[i] == NULL)
			{
				paramvalues[nparams] = (Datum) 0;
				paramnulls[nparams] = 'n';
			}
			else
			{
				Oid			typinput;
				Oid			typioparam;

				getTypeInputInfo(typid, &typinput, &typioparam);
				paramvalues[nparams] = OidInputFunctionCall(typinput,
															job->arg_values[i],
															typioparam, typmod);
				paramnulls[nparams] = ' ';
			}
			nparams++;
			appendStringInfo(&buf, "$%d", nparams);
		}
		appendStringInfoChar(&buf, ')');
		sql = buf.data;
	}
	else
	{
		sql = job->job_action;
		if (nonatomic)
		{
			List	   *stmts = raw_parser(sql, RAW_PARSE_DEFAULT);
			Node	   *stmt = list_length(stmts) == 1 ?
				linitial_node(RawStmt, stmts)->stmt : NULL;

			/*
			 * PLSQL_BLOCK also accepts plain SQL scripts.  Keep their
			 * per-statement snapshots and command counter advances.  Use raw
			 * parsing here: preparing the whole script would analyze later
			 * statements before earlier DDL has run.
			 */
			nonatomic = stmt && (IsA(stmt, DoStmt) || IsA(stmt, CallStmt));
		}
	}

	if (nonatomic)
	{
		SPIExecuteOptions options = {0};

		options.allow_nonatomic = true;
		if (nparams > 0)
		{
			SPIPlanPtr	plan;
			int			i;

			/*
			 * A generated CALL can contain typed placeholders.  Supply their
			 * types at parse time as SPI_execute_with_args does.  Both the
			 * unsaved plan and the parameter values live in the non-atomic
			 * SPI connection's memory until SPI_finish, across transactions.
			 */
			plan = SPI_prepare(sql, nparams, paramtypes);
			if (plan == NULL)
				elog(ERROR, "SPI_prepare failed: %s",
					 SPI_result_code_string(SPI_result));
			options.params = makeParamList(nparams);
			for (i = 0; i < nparams; i++)
			{
				ParamExternData *param = &options.params->params[i];

				param->ptype = paramtypes[i];
				param->value = paramvalues[i];
				param->isnull = (paramnulls[i] == 'n');
				param->pflags = PARAM_FLAG_CONST;
			}
			rc = SPI_execute_plan_extended(plan, &options);
		}
		else
			rc = SPI_execute_extended(sql, &options);
	}
	else
		rc = SPI_execute_with_args(sql, nparams, paramtypes, paramvalues,
								   paramnulls, false, 0);
	if (rc < 0)
		ereport(ERROR,
				(errcode(ERRCODE_INTERNAL_ERROR),
				 errmsg("job \"%s\".\"%s\" execution failed: %s",
						job->job_owner, job->job_name,
						SPI_result_code_string(rc))));
}

/* ------------------------------------------------------------------
 * Background job worker
 * ------------------------------------------------------------------
 */

/*
 * Supply the outer portal normally provided by the frontend command loop.
 * SPI runs the actual statements.  Keeping the portal active preserves its
 * memory during a procedure's COMMIT or ROLLBACK, and lets SPI discard and
 * recreate the portal snapshot as needed.
 */
static void
worker_execute_job(SchedJobDef * job)
{
	Portal		portal;

	Assert(ActivePortal == NULL && PortalContext == NULL);
	Assert(CurrentResourceOwner == TopTransactionResourceOwner);
	Assert(CurrentMemoryContext == TopTransactionContext);

	portal = CreateNewPortal();
	portal->visible = false;
	PortalDefineQuery(portal, NULL, job->job_action, CMDTAG_UNKNOWN, NIL, NULL);
	PortalStart(portal, NULL, 0, InvalidSnapshot);
	MarkPortalActive(portal);

	PG_TRY();
	{
		ActivePortal = portal;
		PortalContext = portal->portalContext;
		CurrentResourceOwner = portal->resowner;
		MemoryContextSwitchTo(PortalContext);

		/* The SPI connection's saved context must outlive the first xact. */
		SPI_connect_ext(SPI_OPT_NONATOMIC);
		EnsurePortalSnapshotExists();
		execute_job_action(job, true);
		SPI_finish();

		/* A final COMMIT or ROLLBACK may have already removed it. */
		if (portal->portalSnapshot != NULL)
		{
			PopActiveSnapshot();
			portal->portalSnapshot = NULL;
		}
	}
	PG_CATCH();
	{
		/* Let the caller's AbortCurrentTransaction clean up SPI and portal. */
		ActivePortal = NULL;
		PortalContext = NULL;
		CurrentResourceOwner = TopTransactionResourceOwner;
		MemoryContextSwitchTo(TopMemoryContext);
		MarkPortalFailed(portal);
		PG_RE_THROW();
	}
	PG_END_TRY();

	/* Restore the current transaction's contexts, not the original ones. */
	ActivePortal = NULL;
	PortalContext = NULL;
	CurrentResourceOwner = TopTransactionResourceOwner;
	MemoryContextSwitchTo(TopTransactionContext);
	MarkPortalDone(portal);
	PortalDrop(portal, false);
}

/*
 * Execute one transaction's worth of metadata work in the worker.
 * Each helper below owns its transaction boundaries.
 */
static void
worker_finish_log(SchedWorkerArgs * args, bool success, int error_no,
				  const char *error_message, TimestampTz start_ts,
				  SchedJobDef * def)
{
	SetCurrentStatementStartTimestamp();
	StartTransactionCommand();
	PushActiveSnapshot(GetTransactionSnapshot());
	SPI_connect();

	sched_log_finish(args->log_id, success, error_no, error_message, start_ts);
	if (def != NULL)
		sched_update_job_stats(def, success, start_ts, true);

	SPI_finish();
	PopActiveSnapshot();
	CommitTransactionCommand();
}

void
SchedulerJobWorkerMain(Datum main_arg)
{
	SchedWorkerArgs args;
	SchedJobDef def;
	bool		found;
	TimestampTz start_ts;
	ErrorData  *edata = NULL;

	memcpy(&args, MyBgworkerEntry->bgw_extra, sizeof(args));

	pqsignal(SIGTERM, die);
	pqsignal(SIGHUP, SignalHandlerForConfigReload);
	BackgroundWorkerUnblockSignals();

	BackgroundWorkerInitializeConnectionByOid(args.dboid, args.roloid, 0);

	/* Job text is Oracle syntax; parse it with the oracle parser. */
	SetConfigOption("ivorysql.compatible_mode", "oracle",
					PGC_USERSET, PGC_S_SESSION);

	/* Transaction 1: load the job definition. */
	SetCurrentStatementStartTimestamp();
	StartTransactionCommand();
	PushActiveSnapshot(GetTransactionSnapshot());
	SPI_connect();
	found = false;
	PG_TRY();
	{
		/* let STOP_JOB find this process while the job runs */
		sched_log_set_worker_pid(args.log_id);

		found = sched_load_job_by_id(args.job_id, &def);
		if (found)
		{
			/* copy out of SPI memory before SPI_finish */
			MemoryContext oldcxt = MemoryContextSwitchTo(TopMemoryContext);
			SchedJobDef stable = def;
			int			i;

			stable.job_owner = pstrdup(def.job_owner);
			stable.job_name = pstrdup(def.job_name);
			stable.job_type = pstrdup(def.job_type);
			stable.job_action = pstrdup(def.job_action);
			if (def.number_of_arguments > 0)
			{
				stable.arg_values = palloc0(sizeof(char *) * def.number_of_arguments);
				stable.arg_types = palloc0(sizeof(char *) * def.number_of_arguments);
				for (i = 0; i < def.number_of_arguments; i++)
				{
					if (def.arg_values[i] != NULL)
						stable.arg_values[i] = pstrdup(def.arg_values[i]);
					if (def.arg_types != NULL && def.arg_types[i] != NULL)
						stable.arg_types[i] = pstrdup(def.arg_types[i]);
				}
			}
			def = stable;
			MemoryContextSwitchTo(oldcxt);
		}
		SPI_finish();
		PopActiveSnapshot();
		CommitTransactionCommand();
	}
	PG_CATCH();
	{
		MemoryContext oldcxt = MemoryContextSwitchTo(TopMemoryContext);

		edata = CopyErrorData();
		FlushErrorState();
		MemoryContextSwitchTo(oldcxt);

		AbortCurrentTransaction();
	}
	PG_END_TRY();

	if (edata != NULL)
	{
		/* e.g. the referenced program was dropped after dispatch */
		elog(LOG, "scheduler job worker: could not load job " INT64_FORMAT ": %s",
			 args.job_id, edata->message);
		worker_finish_log(&args, false, edata->sqlerrcode, edata->message,
						  GetCurrentTimestamp(), NULL);
		FreeErrorData(edata);
		proc_exit(0);
	}

	if (!found)
	{
		worker_finish_log(&args, false, ERRCODE_UNDEFINED_OBJECT,
						  "job was dropped before execution",
						  GetCurrentTimestamp(), NULL);
		proc_exit(0);
	}

	sched_bg_job_id = args.job_id;
	strlcpy(sched_job_name, def.job_name, sizeof(sched_job_name));

	elog(LOG, "scheduler job worker: running job \"%s\".\"%s\" (job_id " INT64_FORMAT ")",
		 def.job_owner, def.job_name, args.job_id);

	start_ts = GetCurrentTimestamp();

	/* Run the job, which may end and restart its own transaction. */
	SetCurrentStatementStartTimestamp();
	StartTransactionCommand();

	/*
	 * Bound the run time.  The STATEMENT_TIMEOUT handler is registered by
	 * InitPostgres, but what arms it for a regular backend is the frontend
	 * statement loop, which a background worker never enters -- so setting
	 * the statement_timeout GUC alone would have no effect and the timeout
	 * has to be armed here.  Firing it raises an ordinary query cancel, which
	 * the PG_CATCH below records like any other job failure.
	 */
	PG_TRY();
	{
		if (scheduler_job_timeout > 0)
			enable_timeout_after(STATEMENT_TIMEOUT, scheduler_job_timeout);
		worker_execute_job(&def);
		CommitTransactionCommand();
		disable_timeout(STATEMENT_TIMEOUT, false);
		QueryCancelPending = false;
	}
	PG_CATCH();
	{
		/* A pending job timeout must not cancel the outcome update. */
		disable_timeout(STATEMENT_TIMEOUT, false);
		QueryCancelPending = false;
		MemoryContextSwitchTo(TopMemoryContext);

		edata = CopyErrorData();
		FlushErrorState();

		AbortCurrentTransaction();
	}
	PG_END_TRY();

	/* A job may have committed a change to the session's parser. */
	SetConfigOption("ivorysql.compatible_mode", "oracle",
					PGC_USERSET, PGC_S_SESSION);

	/* Record the outcome in a separate transaction. */
	if (edata == NULL)
		worker_finish_log(&args, true, 0, NULL, start_ts, &def);
	else
	{
		elog(LOG, "scheduler job \"%s\".\"%s\" failed: %s",
			 def.job_owner, def.job_name, edata->message);
		worker_finish_log(&args, false, edata->sqlerrcode, edata->message,
						  start_ts, &def);
		FreeErrorData(edata);
	}

	sched_bg_job_id = 0;
	sched_job_name[0] = '\0';

	proc_exit(0);
}
