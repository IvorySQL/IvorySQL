/*-------------------------------------------------------------------------
 *
 * testlibpq_prepare_dml.c
 *
 * Test the C version of LIBPQ, the POSTGRES frontend library.  
 *
 * Portions Copyright (c) 2025-2026, IvorySQL Global Development Team
 *
 * src/interfaces/libpq/ivytest/testlibpq_prepare_dml.c
 *
 *-------------------------------------------------------------------------
 */

#include <stdio.h>
#include <stdlib.h>
#include "libpq-fe.h"
#include "libpq-ivy.h"
#include <string.h>
#include <stdint.h>
#include <netinet/in.h>
#include <sys/types.h>


const char *update_parameter_str = "update t_update set id = :x where name = :y";
const char *insert_parameter_str = "insert into t_insert values(:x,:y);";


static void
exit_nicely(Ivyconn *conn)
{
	Ivyfinish(conn);
	exit(EXIT_SUCCESS);
}

static void
print_tuple(Ivyresult *res)
{
	int nFields;
	int i;
	int j;

	nFields = Ivynfields(res);
	for (i = 0; i < nFields; i++)
		printf("%-15s", Ivyfname(res, i));

	printf("\n");

	/* print out the instances */
	for (i = 0; i < Ivyntuples(res); i++)
	{
		for (j = 0; j < nFields; j++)
		{
			printf("%-15s", Ivygetvalue(res, i, j));
			printf("\t");
		}
		printf("\n");
	}

	return;
}

static void
exec_prepare(Ivyconn *conn, int byname, int update)
{
	Ivyresult   *res;
	IvyPreparedStatement *stmthandle = NULL;
	IvyError *errhp = NULL;
	int		x = 23;
	char	y[256] = "update";
	IvyBindInfo *bindinfo[2] = {NULL, NULL};
	int index[2] = {0,0};
	char	*query = NULL;
	int i;

	if (!IvyHandleAlloc(NULL, (void **) &stmthandle,IVY_HANDLE_STMT,4, NULL))
	{
		fprintf(stderr, "IvyHandleAlloc prepared stmt failed\n");
		exit_nicely(conn);
	}

	if (!IvyHandleAlloc(NULL, (void **) &errhp, IVY_HANDLE_ERROR, 4, NULL))
	{
		IvyFreeHandle(stmthandle, IVY_HANDLE_STMT);
		fprintf(stderr, "IvyHandleAlloc Error handle failed\n");
		exit_nicely(conn);
	}

	if (update)
		query = (char *) update_parameter_str;
	else
		query = (char *) insert_parameter_str;

	if (!IvyStmtPrepare(stmthandle, errhp, query, strlen(query), 0, 0))
	{
		fprintf(stderr, "%s\n", errhp->error_msg);
		IvyFreeHandle(stmthandle, IVY_HANDLE_STMT);
		IvyFreeHandle(errhp, IVY_HANDLE_ERROR);
		exit_nicely(conn);
	}

	if (byname)
	{
		IvyBindByName(stmthandle,
				&bindinfo[0],
				errhp,
				":x",
				strlen(":x"),
				&x,
				sizeof(x),
				23 | 0x20000000  /* in */,
				&index[0],
				NULL,
				NULL,
				256,
				NULL,
				0);
		IvyBindByName(stmthandle,
				&bindinfo[1],
				errhp,
				":y",
				strlen(":y"),
				y,
				256,
				25 | 0x20000000  /* in */,
				&index[1],
				NULL,
				NULL,
				256,
				NULL,
				0);
	}
	else
	{
		IvyBindByPos(stmthandle,
				&bindinfo[0],
				errhp,
				1,
				&x,
				sizeof(int),
				23 | 0x20000000  /* in */,
				&index[0],
				NULL,
				NULL,
				256,
				NULL,
				0);
		IvyBindByPos(stmthandle,
				&bindinfo[1],
				errhp,
				2,
				y,
				256,
				25 | 0x20000000  /* in */,
				&index[1],
				NULL,
				NULL,
				256,
				NULL,
				0);
	}

	for (i = 0; i < 10; i++)
	{
		res = IvyStmtExecute(conn, stmthandle, errhp);
		if (IvyresultStatus(res) != PGRES_TUPLES_OK && IvyresultStatus(res) != PGRES_COMMAND_OK &&
			IvyresultStatus(res) != PGRES_EMPTY_QUERY)
		{
			IvyFreeHandle(stmthandle, IVY_HANDLE_STMT);
			IvyFreeHandle(errhp, IVY_HANDLE_ERROR);
			fprintf(stderr, "PQexecPrepared statement not return tuples properly\n");
			Ivyclear(res);
			exit_nicely(conn);
		}
		x++;
		Ivyclear(res);
	}

	IvyFreeHandle(stmthandle, IVY_HANDLE_STMT);
	IvyFreeHandle(errhp, IVY_HANDLE_ERROR);

	return;
}

/* Replace a named binding after the statement has been prepared. */
static void
check_rebind(Ivyconn *conn)
{
	const char *sql = "select :x + 10 as num";
	IvyPreparedStatement *stmt = NULL;
	IvyError   *err = NULL;
	IvyBindInfo *bind = NULL;
	Ivyresult  *res;
	int			ind = 0;
	int			x = 2;
	int			y = 8;
	IvyBindInfo *replacement = NULL;

	if (!IvyHandleAlloc(NULL, (void **) &stmt, IVY_HANDLE_STMT, 4, NULL) ||
		!IvyHandleAlloc(NULL, (void **) &err, IVY_HANDLE_ERROR, 4, NULL) ||
		!IvyStmtPrepare(stmt, err, sql, strlen(sql), 0, 0))
		exit(EXIT_FAILURE);

	if (!IvyBindByName(stmt, &bind, err, ":x", 2, &x, sizeof(x),
					   23 | 0x20000000, &ind, NULL, NULL, 0, NULL, 0))
		exit(EXIT_FAILURE);
	res = IvyStmtExecute(conn, stmt, err);
	if (!res || Ivyntuples(res) != 1)
		exit(EXIT_FAILURE);
	printf("original: %s\n", Ivygetvalue(res, 0, 0));
	Ivyclear(res);

	if (!IvyBindByName(stmt, &replacement, err, ":x", 2, &y, sizeof(y),
					   23 | 0x20000000, &ind, NULL, NULL, 0, NULL, 0))
		exit(EXIT_FAILURE);
	res = IvyStmtExecute(conn, stmt, err);
	if (!res || Ivyntuples(res) != 1)
		exit(EXIT_FAILURE);
	printf("rebound: %s\n", Ivygetvalue(res, 0, 0));
	Ivyclear(res);

	IvyFreeHandle(stmt, IVY_HANDLE_STMT);
	IvyFreeHandle(err, IVY_HANDLE_ERROR);
}

/* Reusing one named handle must not unlink later OUT buffers. */
static void
check_inout_rebind(Ivyconn *conn)
{
	const char *sql = "select :x + 1 as _column_1, :y + 10 as _column_2, 99 as n";
	IvyPreparedStatement *stmt = NULL;
	IvyError   *err = NULL;
	IvyBindInfo *first = NULL;
	IvyBindInfo *second = NULL;
	Ivyresult  *res;
	int			ind1 = 0;
	int			ind2 = 0;
	int			x = 2;
	int			y = 5;
	int			replacement = 8;

	if (!IvyHandleAlloc(NULL, (void **) &stmt, IVY_HANDLE_STMT, 4, NULL) ||
		!IvyHandleAlloc(NULL, (void **) &err, IVY_HANDLE_ERROR, 4, NULL) ||
		!IvyStmtPrepare(stmt, err, sql, strlen(sql), 0, 0))
		exit(EXIT_FAILURE);

	if (!IvyBindByName(stmt, &first, err, ":x", 2, &x, sizeof(x),
					   23 | 0x60000000, &ind1, NULL, NULL, 0, NULL, 0) ||
		!IvyBindByName(stmt, &second, err, ":y", 2, &y, sizeof(y),
					   23 | 0x60000000, &ind2, NULL, NULL, 0, NULL, 0))
		exit(EXIT_FAILURE);
	res = IvyStmtExecute(conn, stmt, err);
	if (!res || Ivyntuples(res) != 1)
		exit(EXIT_FAILURE);
	printf("initial inout: %d, %d\n", x, y);
	Ivyclear(res);

	if (!IvyBindByName(stmt, &first, err, ":x", 2, &replacement, sizeof(replacement),
					   23 | 0x60000000, &ind1, NULL, NULL, 0, NULL, 0))
		exit(EXIT_FAILURE);
	res = IvyStmtExecute(conn, stmt, err);
	if (!res || Ivyntuples(res) != 1)
		exit(EXIT_FAILURE);
	printf("rebound inout: %d, %d, original: %d\n", replacement, y, x);
	Ivyclear(res);

	IvyFreeHandle(stmt, IVY_HANDLE_STMT);
	IvyFreeHandle(err, IVY_HANDLE_ERROR);
}

int
main()
{
	Ivyconn    *conn;
	Ivyresult   *res;
	const char *pgport = getenv("PGPORT");
	const char *conninfo = (pgport && pgport[0]) ?
		"user=system dbname=postgres" :
		"user=system dbname=postgres port=1521";

	/* make a connection to the database */
	conn = Ivyconnectdb(conninfo);

	/* check to see if the backend connection was successfully setup */
	if (Ivystatus(conn) == CONNECTION_BAD)
	{
		fprintf(stderr, "Connection to database failed.\n");
		fprintf(stderr, "%s", IvyerrorMessage(conn));
		exit_nicely(conn);
	}

	/* start a transaction block */
	res = Ivyexec(conn, "BEGIN");

	if (IvyresultStatus(res) != PGRES_COMMAND_OK)
	{
		fprintf(stderr, "BEGIN command failed\n");
		Ivyclear(res);
		exit_nicely(conn);
	}
	Ivyclear(res);

	/* create insert table */
	res = Ivyexec(conn, "create table t_insert(id integer, name text)");
	if (IvyresultStatus(res) != PGRES_COMMAND_OK)
	{
		fprintf(stderr, "create table t_insert failed\n");
		Ivyclear(res);
		exit_nicely(conn);
	}
	Ivyclear(res);

	/* create insert table */
	res = Ivyexec(conn, "create table t_update(id integer, name text)");
	if (IvyresultStatus(res) != PGRES_COMMAND_OK)
	{
		fprintf(stderr, "create table t_update failed\n");
		Ivyclear(res);
		exit_nicely(conn);
	}
	Ivyclear(res);

	/* insert a row to t_update */
	res = Ivyexec(conn, "insert into t_update values(1,'ok')");
	if (IvyresultStatus(res) != PGRES_COMMAND_OK)
	{
		fprintf(stderr, "insert t_update failed\n");
		Ivyclear(res);
		exit_nicely(conn);
	}
	Ivyclear(res);

	/* insert a row to t_update */
	res = Ivyexec(conn, "insert into t_update values(1,'update')");
	if (IvyresultStatus(res) != PGRES_COMMAND_OK)
	{
		fprintf(stderr, "insert t_update failed\n");
		Ivyclear(res);
		exit_nicely(conn);
	}
	Ivyclear(res);

	exec_prepare(conn, 1, 0);
	exec_prepare(conn, 0, 1);

	res = Ivyexec(conn, "select * from t_insert order by id");
	if (IvyresultStatus(res) != PGRES_TUPLES_OK)
	{
		fprintf(stderr, "select t_insert failed\n");
		Ivyclear(res);
		exit_nicely(conn);
	}
	print_tuple(res);
	Ivyclear(res);

	res = Ivyexec(conn, "select * from t_update order by id");
	if (IvyresultStatus(res) != PGRES_TUPLES_OK)
	{
		fprintf(stderr, "select t_update failed\n");
		Ivyclear(res);
		exit_nicely(conn);
	}
	print_tuple(res);
	Ivyclear(res);

	/* drop table */
	res = Ivyexec(conn, "drop table t_insert");
	if (IvyresultStatus(res) != PGRES_COMMAND_OK)
	{
		fprintf(stderr, "drop t_insert failed\n");
		Ivyclear(res);
		exit_nicely(conn);
	}
	Ivyclear(res);

	res = Ivyexec(conn, "drop table t_update");
	if (IvyresultStatus(res) != PGRES_COMMAND_OK)
	{
		fprintf(stderr, "drop t_update failed\n");
		Ivyclear(res);
		exit_nicely(conn);
	}
	Ivyclear(res);

	/* end the transaction */
	res = Ivyexec(conn, "END");
	Ivyclear(res);

	check_rebind(conn);
	check_inout_rebind(conn);
	Ivyfinish(conn);
	return 0;
}

