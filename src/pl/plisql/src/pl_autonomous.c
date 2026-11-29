/*-------------------------------------------------------------------------
 *
 * pl_autonomous.c
 *	  Autonomous transaction support for PL/iSQL
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "access/xact.h"
#include "catalog/namespace.h"
#include "catalog/pg_extension.h"
#include "catalog/pg_proc.h"
#include "catalog/pg_type.h"
#include "commands/extension.h"
#include "common/ip.h"
#include "executor/spi.h"
#include "fmgr.h"
#include "libpq/libpq-be.h"
#include "libpq/pqcomm.h"
#include "miscadmin.h"
#include "nodes/makefuncs.h"
#include "parser/parse_func.h"
#include "parser/parse_type.h"
#include "storage/fd.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/guc.h"
#include "utils/inval.h"
#include "utils/lsyscache.h"
#include "utils/pidfile.h"
#include "utils/syscache.h"
#include "utils/varlena.h"

#include "plisql.h"
#include "pl_autonomous.h"

static Oid	dblink_exec_oid = InvalidOid;
static Oid	dblink_oid = InvalidOid;

/**
 * Reset the cached dblink_exec OID when the pg_proc catalog changes.
 *
 * This invalidation callback clears the module-level cache so the dblink_exec
 * function OID will be looked up again on next use.
 *
 * @param arg Unused callback argument passed by the syscache infrastructure.
 * @param cacheid Syscache identifier for the cache that signaled the invalidation.
 * @param hashvalue Hash value associated with the cache event (unused).
 */
static void
dblink_oid_invalidation_callback(Datum arg, int cacheid, uint32 hashvalue)
{
	/* Reset the cached OIDs so they will be looked up again next time */
	dblink_exec_oid = InvalidOid;
	dblink_oid = InvalidOid;
}

/**
 * Initialize support for autonomous transactions in PL/iSQL.
 *
 * Registers a syscache invalidation callback so the cached OID for
 * dblink_exec is reset when pg_proc changes.
 */
void
plisql_autonomous_init(void)
{
	/* Register callback to invalidate cached dblink_exec OID on pg_proc changes */
	CacheRegisterSyscacheCallback(PROCOID, dblink_oid_invalidation_callback, (Datum) 0);
}

/**
 * Retrieve a duplicated copy of the current database name from the backend connection port.
 *
 * Errors if not running in a client backend or if the connection's database name is unavailable.
 *
 * @return A newly allocated, null-terminated string containing the current database name.
 *         The string is allocated with pstrdup in the current memory context.
 *
 * @throws ERROR when MyProcPort is NULL (not a client backend) or when MyProcPort->database_name is NULL.
 */
static char *
get_current_database(void)
{
	/*
	 * Get database name from MyProcPort structure.
	 * This is safe - no catalog access needed, just reading from
	 * the connection's Port structure.
	 *
	 * MyProcPort is set during backend startup and should always be
	 * available in a normal client backend. If it's NULL, we're in
	 * an unexpected context (e.g., background worker, standalone mode).
	 */
	if (MyProcPort == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_INTERNAL_ERROR),
				 errmsg("autonomous transactions cannot run in background processes"),
				 errdetail("MyProcPort is NULL - not a client backend")));

	if (MyProcPort->database_name == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_INTERNAL_ERROR),
				 errmsg("database name not available in connection info"),
				 errdetail("MyProcPort->database_name is NULL")));

	return pstrdup(MyProcPort->database_name);
}

/**
 * Construct the schema-qualified, quoted name of the function identified by the given OID.
 *
 * @param funcoid OID of the target function.
 * @returns A palloc'd string containing the schema-qualified, quoted function name (e.g. "schema"."function").
 *          Caller is responsible for freeing the returned string with pfree.
 * @throws ERROR if the pg_proc cache lookup for the given OID fails.
 */
static char *
get_procedure_name(Oid funcoid)
{
	HeapTuple proctup;
	Form_pg_proc procstruct;
	char *procname;
	char *nspname;
	char *result;

	proctup = SearchSysCache1(PROCOID, ObjectIdGetDatum(funcoid));
	if (!HeapTupleIsValid(proctup))
		elog(ERROR, "cache lookup failed for function %u", funcoid);

	procstruct = (Form_pg_proc) GETSTRUCT(proctup);
	procname = NameStr(procstruct->proname);

	/* Get schema name for fully qualified name */
	nspname = get_namespace_name(procstruct->pronamespace);
	if (nspname == NULL)
	{
		Oid nspoid = procstruct->pronamespace;
		ReleaseSysCache(proctup);
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_SCHEMA),
				 errmsg("schema for function \"%s\" (OID %u) was dropped concurrently",
						procname, funcoid),
				 errdetail("Schema OID %u no longer exists.", nspoid)));
	}

	/* Build schema-qualified name */
	result = psprintf("%s.%s", quote_identifier(nspname), quote_identifier(procname));

	ReleaseSysCache(proctup);
	pfree(nspname);
	return result;
}

/**
 * Mark a PL/pgPLiSQL function or procedure as an autonomous transaction.
 *
 * Validates that the pragma appears inside a function/procedure and that the
 * function is not already marked autonomous; on validation failure a syntax
 * error is reported using the provided parse location and scanner context.
 *
 * @param func The PLiSQL function object to mark; must be non-NULL.
 * @param location Parse location used to produce an error cursor for diagnostics.
 * @param yyscanner Scanner state used to produce an error cursor for diagnostics.
 */
void
plisql_mark_autonomous_transaction(PLiSQL_function *func, int location, void *yyscanner)
{
	if (func == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("PRAGMA AUTONOMOUS_TRANSACTION must be inside a function or procedure"),
				 plisql_scanner_errposition(location, yyscanner)));

	if (func->fn_is_autonomous)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("duplicate PRAGMA AUTONOMOUS_TRANSACTION"),
				 plisql_scanner_errposition(location, yyscanner)));

	/*
	 * Don't check for dblink availability at procedure creation time.
	 * Check it at execution time instead. This avoids crashes during
	 * CREATE PROCEDURE when dblink might not be accessible yet.
	 */

	func->fn_is_autonomous = true;
}

/**
 * Check whether the dblink extension is installed in the current database.
 *
 * @returns `true` if the dblink extension is installed in the current database, `false` otherwise.
 */
bool
plisql_check_dblink_available(void)
{
	return OidIsValid(get_extension_oid("dblink", true));
}

/**
 * Construct the SQL statement that invokes the specified function/procedure inside an autonomous session.
 *
 * Formats and quotes each argument according to its SQL type and wraps the call with session-local
 * settings required for autonomous execution. For functions (non-VOID return type), builds a SELECT
 * statement; for procedures (VOID return), builds a CALL statement.
 *
 * @param func The PL/pgSQL function descriptor representing the target function/procedure.
 * @param fcinfo The FunctionCallInfo containing the actual call arguments to be formatted.
 * @param is_function Output parameter set to true if this is a function, false if procedure.
 * @return A palloc'd null-terminated C string containing the complete SQL statement to execute
 *         (including mode/flag settings and the SELECT/CALL invocation). The caller is
 *         responsible for freeing the returned string with pfree.
 */
static char *
build_autonomous_call(PLiSQL_function *func, FunctionCallInfo fcinfo, bool *is_function)
{
	StringInfoData sql;
	StringInfoData args;
	char *proc_name;
	HeapTuple proctup;
	Form_pg_proc procstruct;
	int i;

	initStringInfo(&sql);
	initStringInfo(&args);

	/* Get procedure/function name */
	proc_name = get_procedure_name(func->fn_oid);

	/* Get procedure info for argument types and return type */
	proctup = SearchSysCache1(PROCOID, ObjectIdGetDatum(func->fn_oid));
	if (!HeapTupleIsValid(proctup))
		elog(ERROR, "cache lookup failed for function %u", func->fn_oid);
	procstruct = (Form_pg_proc) GETSTRUCT(proctup);

	/* Determine if this is a function (returns value) or procedure (void) */
	*is_function = (procstruct->prorettype != VOIDOID);

	/* Validate argument count */
	if (fcinfo->nargs > procstruct->pronargs)
		elog(ERROR, "argument count mismatch: got %d, expected %d",
			 fcinfo->nargs, procstruct->pronargs);

	/* Format arguments */
	for (i = 0; i < fcinfo->nargs; i++)
	{
		if (i > 0)
			appendStringInfoString(&args, ", ");

		if (fcinfo->args[i].isnull)
		{
			appendStringInfoString(&args, "NULL");
		}
		else
		{
			Oid argtype = procstruct->proargtypes.values[i];
			Oid typoutput;
			bool typIsVarlena;
			char *valstr;

			getTypeOutputInfo(argtype, &typoutput, &typIsVarlena);
			valstr = OidOutputFunctionCall(typoutput, fcinfo->args[i].value);

			/* Format based on type */
			switch (argtype)
			{
				case INT2OID:
				case INT4OID:
				case INT8OID:
				case FLOAT4OID:
				case FLOAT8OID:
				case NUMERICOID:
				case OIDOID:
					/* Numeric types don't need quoting */
					appendStringInfoString(&args, valstr);
					break;
				case BOOLOID:
					/* Convert 't'/'f' to 'true'/'false' for SQL */
					if (DatumGetBool(fcinfo->args[i].value))
						appendStringInfoString(&args, "true");
					else
						appendStringInfoString(&args, "false");
					break;
				default:
					/* Quote string literals and other types */
					appendStringInfoString(&args, quote_literal_cstr(valstr));
					break;
			}
			pfree(valstr);
		}
	}

	/* Build complete SQL - use SELECT for functions, CALL for procedures */
	if (*is_function)
	{
		/* Functions: use SELECT to capture return value */
		appendStringInfo(&sql,
			"SET ivorysql.compatible_mode = oracle; "
			"SET plisql.inside_autonomous_transaction = true; "
			"SELECT %s(%s);",
			proc_name,
			args.data);
	}
	else
	{
		/* Procedures: use CALL (no return value) */
		appendStringInfo(&sql,
			"SET ivorysql.compatible_mode = oracle; "
			"SET plisql.inside_autonomous_transaction = true; "
			"CALL %s(%s);",
			proc_name,
			args.data);
	}

	ReleaseSysCache(proctup);
	pfree(proc_name);
	pfree(args.data);  /* Free args buffer after building SQL */

	return sql.data;
}

/**
 * Execute an autonomous function (that returns a value) using dblink() and SPI.
 *
 * @param connstr libpq connection string for dblink
 * @param sql SQL SELECT statement to execute
 * @param rettype OID of the return type
 * @param fcinfo Function call info (used to set isnull)
 * @return The return value from the autonomous function
 */
static Datum
execute_autonomous_function(char *connstr, char *sql, Oid rettype, FunctionCallInfo fcinfo)
{
	char *query;
	int ret;
	Datum result;
	bool isnull;
	int16 typlen;
	bool typbyval;
	MemoryContext oldcontext;
	bool spi_connected = false;

	/* Look up dblink() function if not cached */
	if (!OidIsValid(dblink_oid))
	{
		Oid argtypes[2] = {TEXTOID, TEXTOID};
		dblink_oid = LookupFuncName(list_make1(makeString("dblink")), 2, argtypes, true);
		if (!OidIsValid(dblink_oid))
			ereport(ERROR,
					(errcode(ERRCODE_UNDEFINED_FUNCTION),
					 errmsg("dblink function not found"),
					 errhint("Install dblink extension: CREATE EXTENSION dblink")));
	}

	/* Build query: SELECT * FROM dblink('connstr', 'sql') AS t(result rettype) */
	query = psprintf("SELECT * FROM dblink(%s, %s) AS t(result %s)",
					 quote_literal_cstr(connstr),
					 quote_literal_cstr(sql),
					 format_type_be(rettype));

	/* Execute via SPI with proper error handling */
	PG_TRY();
	{
		/* Connect to SPI */
		ret = SPI_connect();
		if (ret < 0)
			ereport(ERROR,
					(errcode(ERRCODE_INTERNAL_ERROR),
					 errmsg("could not connect to SPI for autonomous function execution"),
					 errdetail("SPI_connect returned %d", ret)));
		spi_connected = true;

		/* Execute the query */
		ret = SPI_execute(query, true, 1);
		if (ret != SPI_OK_SELECT)
			ereport(ERROR,
					(errcode(ERRCODE_INTERNAL_ERROR),
					 errmsg("autonomous function execution failed"),
					 errdetail("SPI_execute returned %d", ret)));

		if (SPI_processed != 1)
			ereport(ERROR,
					(errcode(ERRCODE_INTERNAL_ERROR),
					 errmsg("autonomous function returned unexpected number of rows: %lu",
							(unsigned long) SPI_processed)));

		/* Extract return value from result */
		result = SPI_getbinval(SPI_tuptable->vals[0],
							  SPI_tuptable->tupdesc,
							  1,
							  &isnull);

		/* Get type information for datumCopy */
		get_typlenbyval(rettype, &typlen, &typbyval);

		/*
		 * Copy result to function's memory context before SPI_finish frees SPI memory.
		 * For pass-by-reference types, switch to the caller's context to ensure the
		 * copied data survives after SPI_finish().
		 */
		if (!isnull && !typbyval)
		{
			oldcontext = MemoryContextSwitchTo(fcinfo->flinfo->fn_mcxt);
			result = datumCopy(result, typbyval, typlen);
			MemoryContextSwitchTo(oldcontext);
		}

		SPI_finish();
	}
	PG_CATCH();
	{
		/* Clean up on error */
		if (spi_connected)
			SPI_finish();
		pfree(query);
		PG_RE_THROW();
	}
	PG_END_TRY();

	pfree(query);

	fcinfo->isnull = isnull;
	return result;
}

/*
 * Append a key='value' parameter to a libpq conninfo string, escaping single
 * quotes and backslashes.
 */
static void
append_libpq_conn_param(StringInfo buf, const char *key, const char *val)
{
	if (buf->len > 0)
		appendStringInfoChar(buf, ' ');
	appendStringInfo(buf, "%s='", key);
	for (const char *p = val; *p; p++)
	{
		if (*p == '\'' || *p == '\\')
			appendStringInfoChar(buf, '\\');
		appendStringInfoChar(buf, *p);
	}
	appendStringInfoChar(buf, '\'');
}

/*
 * Resolve a unix_socket_directories entry to a host string that libpq will
 * recognize as a Unix-domain socket directory.  Absolute filesystem paths and
 * '@' abstract socket names are preserved as-is; relative filesystem paths are
 * resolved against DataDir (the postmaster working directory).
 */
static char *
resolve_socket_directory(const char *dir)
{
	char	   *resolved;

	if (is_unixsock_path(dir))
		return pstrdup(dir);

	if (DataDir != NULL && DataDir[0] != '\0')
	{
		resolved = psprintf("%s/%s", DataDir, dir);
		canonicalize_path(resolved);
		return resolved;
	}

	{
		char	   *abs_path = make_absolute_path(dir);

		resolved = pstrdup(abs_path);
		free(abs_path);
		return resolved;
	}
}

static bool
is_loopback_ip(const char *addr)
{
	return (strcmp(addr, "127.0.0.1") == 0 || strcmp(addr, "::1") == 0);
}

static bool
is_wildcard_addr(const char *addr)
{
	return (strcmp(addr, "*") == 0 ||
			strcmp(addr, "0.0.0.0") == 0 ||
			strcmp(addr, "::") == 0);
}

static bool
is_loopback_or_wildcard(const char *addr)
{
	return (is_loopback_ip(addr) ||
			is_wildcard_addr(addr) ||
			strcmp(addr, "localhost") == 0);
}

/*
 * Append a (host, hostaddr) candidate pair to parallel lists, preserving
 * first-seen order and deduplicating on the pair.
 */
static void
append_unique_endpoint(List **hosts, List **hostaddrs,
					   const char *host, const char *hostaddr)
{
	const char *norm_addr = (hostaddr != NULL) ? hostaddr : "";
	ListCell   *hc;
	ListCell   *ac;

	if (host == NULL || host[0] == '\0')
		return;

	forboth(hc, *hosts, ac, *hostaddrs)
	{
		if (strcmp((const char *) lfirst(hc), host) == 0 &&
			strcmp((const char *) lfirst(ac), norm_addr) == 0)
			return;
	}

	*hosts = lappend(*hosts, pstrdup(host));
	*hostaddrs = lappend(*hostaddrs, pstrdup(norm_addr));
}

/*
 * Map a confirmed bound TCP listen address to a libpq (host, hostaddr) pair.
 * Loopback IPs and single-family wildcards keep "localhost" as the host name
 * so .pgpass entries matching "localhost" continue to work while connecting
 * directly to the bound loopback IP via hostaddr.
 */
static void
append_listen_endpoint(List **hosts, List **hostaddrs, const char *addr)
{
	if (addr == NULL || addr[0] == '\0')
		return;

	if (strcmp(addr, "0.0.0.0") == 0)
		append_unique_endpoint(hosts, hostaddrs, "localhost", "127.0.0.1");
	else if (strcmp(addr, "::") == 0)
		append_unique_endpoint(hosts, hostaddrs, "localhost", "::1");
	else if (strcmp(addr, "*") == 0)
		append_unique_endpoint(hosts, hostaddrs, "localhost", NULL);
	else if (is_loopback_ip(addr))
		append_unique_endpoint(hosts, hostaddrs, "localhost", addr);
	else
		append_unique_endpoint(hosts, hostaddrs, addr, NULL);
}

/*
 * Format parallel (host, hostaddr) candidate lists into comma-separated libpq
 * connection parameter values.  Whenever a host value is emitted, an explicit
 * hostaddr value (paired list or empty string) is also emitted so an inherited
 * PGHOSTADDR environment variable cannot override or mismatch the host list.
 */
static void
format_endpoint_lists(List *hosts, List *hostaddrs,
					  char **out_host, char **out_hostaddr)
{
	StringInfoData host_buf;
	StringInfoData addr_buf;
	ListCell   *lc;
	bool		has_any_addr = false;

	*out_host = NULL;
	*out_hostaddr = NULL;

	if (hosts == NIL)
		return;

	foreach(lc, hostaddrs)
	{
		if (((const char *) lfirst(lc))[0] != '\0')
		{
			has_any_addr = true;
			break;
		}
	}

	initStringInfo(&host_buf);
	foreach(lc, hosts)
	{
		if (host_buf.len > 0)
			appendStringInfoChar(&host_buf, ',');
		appendStringInfoString(&host_buf, (const char *) lfirst(lc));
	}
	*out_host = host_buf.data;

	if (has_any_addr)
	{
		bool		first = true;

		initStringInfo(&addr_buf);
		foreach(lc, hostaddrs)
		{
			if (!first)
				appendStringInfoChar(&addr_buf, ',');
			appendStringInfoString(&addr_buf, (const char *) lfirst(lc));
			first = false;
		}
		*out_hostaddr = addr_buf.data;
	}
	else
	{
		*out_hostaddr = pstrdup("");
	}
}

/*
 * Read the first confirmed Unix socket directory (line 5) and first confirmed
 * TCP listen address (line 6) recorded by this postmaster in postmaster.pid.
 * Returns true if postmaster.pid was opened and read.
 */
static bool
read_postmaster_pid_endpoints(char **bound_sock_dir, char **bound_listen_addr)
{
	char	   *pidfile_path;
	FILE	   *fp;
	char		line[MAXPGPATH];
	int			lineno = 0;

	*bound_sock_dir = NULL;
	*bound_listen_addr = NULL;

	if (DataDir != NULL && DataDir[0] != '\0')
		pidfile_path = psprintf("%s/postmaster.pid", DataDir);
	else
		pidfile_path = pstrdup("postmaster.pid");

	fp = AllocateFile(pidfile_path, "r");
	pfree(pidfile_path);
	if (fp == NULL)
		return false;

	while (lineno < LOCK_FILE_LINE_LISTEN_ADDR &&
		   fgets(line, sizeof(line), fp) != NULL)
	{
		size_t		len = strlen(line);
		bool		saw_newline = (len > 0 && line[len - 1] == '\n');

		while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r'))
			line[--len] = '\0';

		if (!saw_newline)
		{
			int			ch;

			while ((ch = fgetc(fp)) != EOF && ch != '\n')
				;
		}

		lineno++;
		if (lineno == LOCK_FILE_LINE_SOCKET_DIR && line[0] != '\0')
			*bound_sock_dir = resolve_socket_directory(line);
		else if (lineno == LOCK_FILE_LINE_LISTEN_ADDR && line[0] != '\0')
			*bound_listen_addr = pstrdup(line);
	}

	FreeFile(fp);
	return true;
}

/*
 * Return the numeric local TCP IP address of the current client connection if
 * it was accepted on the PostgreSQL port (port_str), or NULL otherwise.
 */
static char *
get_current_conn_local_tcp_addr(const char *port_str)
{
	char		hostbuf[NI_MAXHOST];
	char		portbuf[NI_MAXSERV];

	if (MyProcPort == NULL || port_str == NULL || port_str[0] == '\0')
		return NULL;

	if (MyProcPort->laddr.salen == 0 ||
		(MyProcPort->laddr.addr.ss_family != AF_INET &&
		 MyProcPort->laddr.addr.ss_family != AF_INET6))
		return NULL;

	if (pg_getnameinfo_all(&MyProcPort->laddr.addr,
						   MyProcPort->laddr.salen,
						   hostbuf, sizeof(hostbuf),
						   portbuf, sizeof(portbuf),
						   NI_NUMERICHOST | NI_NUMERICSERV) != 0)
		return NULL;

	if (strcmp(portbuf, port_str) != 0)
		return NULL;

	return pstrdup(hostbuf);
}

/*
 * Choose confirmed local endpoint(s) (host and hostaddr) bound by this
 * instance for dblink self-connection based on postmaster.pid, the current
 * connection's local address, listen_addresses, and unix_socket_directories.
 * Leaves *out_host and *out_hostaddr NULL to let libpq use its default
 * (including PGHOST / PGHOSTADDR when set).
 */
static void
resolve_autonomous_endpoint(const char *port_str,
							char **out_host, char **out_hostaddr)
{
	const char *pghost = getenv("PGHOST");
	bool		has_pghost = (pghost != NULL && pghost[0] != '\0');
	const char *sock_str;
	const char *listen_str;
	bool		has_sock_config = false;
	bool		has_listen_config = false;
	bool		wildcard_only = false;
	bool		pidfile_ok;
	char	   *bound_sock_dir = NULL;
	char	   *bound_listen_addr = NULL;
	char	   *conn_local_ip = NULL;
	List	   *hosts = NIL;
	List	   *hostaddrs = NIL;

	*out_host = NULL;
	*out_hostaddr = NULL;

	sock_str = GetConfigOption("unix_socket_directories", false, false);
	if (sock_str && sock_str[0] != '\0')
	{
		char	   *sock_copy = pstrdup(sock_str);
		List	   *sock_list = NIL;

		if (SplitDirectoriesString(sock_copy, ',', &sock_list))
		{
			ListCell   *lc;

			foreach(lc, sock_list)
			{
				const char *dir = (const char *) lfirst(lc);

				if (dir && dir[0] != '\0')
				{
					has_sock_config = true;
					break;
				}
			}
		}
		list_free_deep(sock_list);
		pfree(sock_copy);
	}

	listen_str = GetConfigOption("listen_addresses", false, false);
	if (listen_str && listen_str[0] != '\0')
	{
		char	   *listen_copy = pstrdup(listen_str);
		List	   *listen_list = NIL;

		if (SplitGUCList(listen_copy, ',', &listen_list))
		{
			ListCell   *lc;
			bool		saw_non_wildcard = false;

			foreach(lc, listen_list)
			{
				const char *addr = (const char *) lfirst(lc);

				if (addr == NULL || addr[0] == '\0')
					continue;
				has_listen_config = true;
				if (!is_wildcard_addr(addr))
					saw_non_wildcard = true;
			}
			wildcard_only = (has_listen_config && !saw_non_wildcard);
		}
		list_free(listen_list);
		pfree(listen_copy);
	}

	pidfile_ok = read_postmaster_pid_endpoints(&bound_sock_dir,
											   &bound_listen_addr);

	/*
	 * Discard lockfile lines that do not belong to active PostgreSQL-port
	 * listeners (e.g. IvorySQL records OraListenAddresses on line 6 when
	 * listen_addresses is empty).
	 */
	if (!has_sock_config && bound_sock_dir != NULL)
	{
		pfree(bound_sock_dir);
		bound_sock_dir = NULL;
	}
	if (!has_listen_config && bound_listen_addr != NULL)
	{
		pfree(bound_listen_addr);
		bound_listen_addr = NULL;
	}

	/*
	 * Defensive fallback if postmaster.pid could not be read: resolve the
	 * first configured socket directory when sockets are enabled.
	 */
	if (!pidfile_ok && has_sock_config && bound_sock_dir == NULL)
	{
		char	   *sock_copy = pstrdup(sock_str);
		List	   *sock_list = NIL;

		if (SplitDirectoriesString(sock_copy, ',', &sock_list))
		{
			ListCell   *lc;

			foreach(lc, sock_list)
			{
				const char *dir = (const char *) lfirst(lc);

				if (dir && dir[0] != '\0')
				{
					bound_sock_dir = resolve_socket_directory(dir);
					break;
				}
			}
		}
		list_free_deep(sock_list);
		pfree(sock_copy);
	}

	if (has_listen_config)
		conn_local_ip = get_current_conn_local_tcp_addr(port_str);

	if (has_listen_config && !wildcard_only)
	{
		/*
		 * Only use endpoints confirmed bound by this instance (the current
		 * connection's local TCP address on PostPortNumber and/or the bound
		 * listen address / Unix socket directory recorded in postmaster.pid).
		 * Never emit unconfirmed addresses from listen_addresses that failed
		 * to bind and might belong to another server.
		 */
		bool		conn_is_loopback = (conn_local_ip != NULL &&
										is_loopback_ip(conn_local_ip));
		bool		bound_is_loopback = (bound_listen_addr != NULL &&
										 is_loopback_or_wildcard(bound_listen_addr));

		if (conn_is_loopback || bound_is_loopback)
		{
			if (conn_is_loopback)
				append_listen_endpoint(&hosts, &hostaddrs, conn_local_ip);
			if (bound_is_loopback)
				append_listen_endpoint(&hosts, &hostaddrs, bound_listen_addr);
			if (bound_sock_dir != NULL)
				append_unique_endpoint(&hosts, &hostaddrs,
									   bound_sock_dir, NULL);
			if (conn_local_ip != NULL && !conn_is_loopback)
				append_listen_endpoint(&hosts, &hostaddrs, conn_local_ip);
			if (bound_listen_addr != NULL && !bound_is_loopback)
				append_listen_endpoint(&hosts, &hostaddrs, bound_listen_addr);
		}
		else
		{
			if (bound_sock_dir != NULL)
				append_unique_endpoint(&hosts, &hostaddrs,
									   bound_sock_dir, NULL);
			if (conn_local_ip != NULL)
				append_listen_endpoint(&hosts, &hostaddrs, conn_local_ip);
			if (bound_listen_addr != NULL)
				append_listen_endpoint(&hosts, &hostaddrs, bound_listen_addr);
		}
	}
	else if (has_listen_config && wildcard_only)
	{
		/*
		 * Wildcard listening: preserve an existing PGHOST (e.g. for .pgpass
		 * credential lookup).  When PGHOST is unset, use a non-default Unix
		 * socket directory with confirmed wildcard fallback, or the confirmed
		 * wildcard listener directly when Unix sockets are disabled.
		 */
		if (!has_pghost)
		{
			const char *wild = (bound_listen_addr != NULL) ? bound_listen_addr : "*";

			if (bound_sock_dir != NULL)
			{
				if (strcmp(bound_sock_dir, DEFAULT_PGSOCKET_DIR) != 0)
				{
					append_unique_endpoint(&hosts, &hostaddrs,
										   bound_sock_dir, NULL);
					append_listen_endpoint(&hosts, &hostaddrs, wild);
				}
			}
			else
				append_listen_endpoint(&hosts, &hostaddrs, wild);
		}
	}
	else if (bound_sock_dir != NULL && !has_pghost)
	{
		/*
		 * Unix sockets only: preserve PGHOST when set, omit host when only
		 * DEFAULT_PGSOCKET_DIR is configured, otherwise provide the resolved
		 * bound socket directory.
		 */
		if (strcmp(bound_sock_dir, DEFAULT_PGSOCKET_DIR) != 0)
			append_unique_endpoint(&hosts, &hostaddrs, bound_sock_dir, NULL);
	}

	format_endpoint_lists(hosts, hostaddrs, out_host, out_hostaddr);

	if (bound_sock_dir != NULL)
		pfree(bound_sock_dir);
	if (bound_listen_addr != NULL)
		pfree(bound_listen_addr);
	if (conn_local_ip != NULL)
		pfree(conn_local_ip);
	list_free_deep(hosts);
	list_free_deep(hostaddrs);
}

/**
 * Execute a PL/iSQL function or procedure in an autonomous transaction.
 *
 * For procedures (VOID return), dispatches a CALL statement via dblink_exec().
 * For functions (non-VOID return), dispatches a SELECT statement via dblink() and SPI
 * to capture the return value.
 *
 * @param func PLiSQL function object to invoke in the autonomous transaction.
 * @param fcinfo Call context carrying the function's argument values and result slot.
 * @param simple_eval_estate Evaluation estate used for simple-eval execution (passed through).
 * @param simple_eval_resowner Resource owner used for simple-eval execution (passed through).
 * @returns For functions: the return value. For procedures: NULL Datum with fcinfo->isnull = true.
 */
Datum
plisql_exec_autonomous_function(PLiSQL_function *func, FunctionCallInfo fcinfo,
								EState *simple_eval_estate, ResourceOwner simple_eval_resowner)
{
	char *sql;
	char *connstr;
	StringInfoData connstr_buf;
	const char *port_str;
	char	   *host_str = NULL;
	char	   *hostaddr_str = NULL;
	char *dbname;
	Datum connstr_datum;
	Datum sql_datum;
	Datum result_datum;
	Datum result;
	char *result_str;
	Oid dblink_exec_oid_local;
	bool is_function;
	HeapTuple proctup;
	Form_pg_proc procstruct;
	Oid rettype;

	/* Lookup dblink_exec function if not cached */
	if (!OidIsValid(dblink_exec_oid))
	{
		Oid argtypes[2] = {TEXTOID, TEXTOID};
		dblink_exec_oid_local = LookupFuncName(list_make1(makeString("dblink_exec")), 2, argtypes, true);
		if (!OidIsValid(dblink_exec_oid_local))
			ereport(ERROR,
					(errcode(ERRCODE_UNDEFINED_FUNCTION),
					 errmsg("dblink_exec function not found"),
					 errhint("Install dblink extension: CREATE EXTENSION dblink")));
		dblink_exec_oid = dblink_exec_oid_local;
	}

	/* Get current database name dynamically */
	dbname = get_current_database();

	/* Get return type to determine if this is a function or procedure */
	proctup = SearchSysCache1(PROCOID, ObjectIdGetDatum(func->fn_oid));
	if (!HeapTupleIsValid(proctup))
		elog(ERROR, "cache lookup failed for function %u", func->fn_oid);
	procstruct = (Form_pg_proc) GETSTRUCT(proctup);
	rettype = procstruct->prorettype;
	ReleaseSysCache(proctup);

	/* Build SQL - will be SELECT for functions, CALL for procedures */
	sql = build_autonomous_call(func, fcinfo, &is_function);

	/* Build connection string with libpq-safe quoting */
	port_str = GetConfigOption("port", false, false);
	initStringInfo(&connstr_buf);

	append_libpq_conn_param(&connstr_buf, "dbname", dbname);

	/* Resolve confirmed local endpoint(s) bound by this instance */
	resolve_autonomous_endpoint(port_str, &host_str, &hostaddr_str);
	if (host_str != NULL)
	{
		append_libpq_conn_param(&connstr_buf, "host", host_str);
		if (hostaddr_str != NULL)
			append_libpq_conn_param(&connstr_buf, "hostaddr", hostaddr_str);
		pfree(host_str);
	}
	if (hostaddr_str != NULL)
		pfree(hostaddr_str);

	/* Add port if configured */
	if (port_str)
		appendStringInfo(&connstr_buf, " port=%s", port_str);

	connstr = connstr_buf.data;

	/* Execute based on whether this is a function or procedure */
	if (is_function)
	{
		/* Function: use dblink() with SPI to capture return value */
		PG_TRY();
		{
			result = execute_autonomous_function(connstr, sql, rettype, fcinfo);
		}
		PG_CATCH();
		{
			/* Clean up and re-throw */
			pfree(connstr_buf.data);
			pfree(sql);
			pfree(dbname);
			PG_RE_THROW();
		}
		PG_END_TRY();

		/* Clean up */
		pfree(connstr_buf.data);
		pfree(sql);
		pfree(dbname);

		return result;
	}
	else
	{
		/* Procedure: use dblink_exec() - no return value */
		connstr_datum = CStringGetTextDatum(connstr);
		sql_datum = CStringGetTextDatum(sql);

		PG_TRY();
		{
			result_datum = OidFunctionCall2(dblink_exec_oid, connstr_datum, sql_datum);
			result_str = TextDatumGetCString(result_datum);
			pfree(result_str);  /* Result is typically "OK" or similar */
		}
		PG_CATCH();
		{
			/* Clean up and re-throw */
			pfree(connstr_buf.data);
			pfree(sql);
			pfree(dbname);
			PG_RE_THROW();
		}
		PG_END_TRY();

		/* Clean up */
		pfree(connstr_buf.data);
		pfree(sql);
		pfree(dbname);

		/* Procedures return NULL */
		fcinfo->isnull = true;
		return (Datum) 0;
	}
}
