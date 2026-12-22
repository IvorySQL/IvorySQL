/*-------------------------------------------------------------------------
 *
 * testlibpq_binary_float.c
 *
 * Test the C version of LIBPQ, the POSTGRES frontend library.  
 *
 * Portions Copyright (c) 2025-2026, IvorySQL Global Development Team
 *
 * src/interfaces/libpq/ivytest/testlibpq_binary_float.c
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

char *function_str = "create or replace function test_binary_float(id integer,binary1 out binary_float, binary2 out binary_float[],binary3 binary_float) return binary_float as "
"  mds binary_float[3];"
" begin"
"     mds[0] := 1.1234567;"
"     mds[1] := 2.1234567;"
"     mds[2] := 3.1234567;"
"     binary1 := 123.512;"
"     binary2 := mds;"
"     return binary3;"
" end;";



static void
exit_nicely(Ivyconn *conn)
{
	Ivyfinish(conn);
	exit(EXIT_SUCCESS);
}

static void
exec_prepare(Ivyconn *conn)
{
	int   nFields;
	int   i,j;
	int   result_format = 0;
	Ivyresult   *res;
	const char *stmt_name = "test_stmt";
	const char *stmt = "select * from test_binary_float($1,$2,$3,$4);";
	Oid param_types[4];
	IvyPreparedStatement *stmthandle;
	const char* custid = "200";
	const char* time1 = "6.8848";
	const char* time2 = "7.8848'";
	const char* time3 = "8.8848";
	const char* param_values[4];
	int param_lengths[4];
	int param_formats[4];
	char errmsg[256];
	IvyBindOutInfo *bindinfo[2] = {NULL, NULL};
	char bindvar1[256];
	char bindvar2[256];
	int index[2];
	Ivyargmode modes[4];

	memset(bindvar1, 0x00, 256);
	memset(bindvar2, 0x00, 256);

	param_types[0] = 23 | 0x20000000  /* in */;
	param_types[1] = 9522 | 0x40000000  /* out */;
	param_types[2] = 9523 | 0x40000000  /* out */;
	param_types[3] = 9522 | 0x20000000  /* in */;

	stmthandle = IvyCreatePreparedStatement(stmt_name, stmt, 4, param_types);
	IvybindOutParameterByPos(stmthandle,
					&bindinfo[0],
					2,
					bindvar1,
					256,
					&index[0],
					1,
					errmsg,
					256);
	IvybindOutParameterByPos(stmthandle,
					&bindinfo[1],
					3,
					bindvar2,
					256,
					&index[1],
					1,
					errmsg,
					256);
	param_values[0] = custid;
	param_values[1] = time1;
	param_values[2] = time2;
	param_values[3] = time3;

	param_lengths[0] = strlen(custid);
	param_lengths[1] = strlen(time1);
	param_lengths[2] = strlen(time2);
	param_lengths[3] = strlen(time3);

	param_formats[0] = 0;
	param_formats[1] = 0;
	param_formats[2] = 0;
	param_formats[3] = 0;

	modes[0] = argmode_in;
	modes[1] = modes[2] = argmode_out;
	modes[3] = argmode_in;

	res = IvyexecPreparedStatement(conn, stmthandle, 4, param_values, param_lengths,
					param_formats, modes, result_format, errmsg, 256);

	if (IvyresultStatus(res) != PGRES_TUPLES_OK && IvyresultStatus(res) != PGRES_COMMAND_OK &&
		IvyresultStatus(res) != PGRES_EMPTY_QUERY)
	{
		fprintf(stderr, "PQexecPrepared statement not return tuples properly\n");
		Ivyclear(res);
		exit_nicely(conn);
	}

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

	printf("%s,%s\n",bindvar1,bindvar2);
	printf("%d,%d\n",index[0],index[1]);
	Ivyclear(res);
	IvyFreePreparedStatement(stmthandle);
	return;
}

/* Both values lose precision when printed with six fractional digits. */
static void
check_float4_input(Ivyconn *conn)
{
	const char *sql = "select case when :x = cast(0.000000125 as real) then 1 "
		"when :x = cast(-1.00000012 as real) then 2 else 0 end";
	IvyPreparedStatement *stmt = NULL;
	IvyError   *err = NULL;
	IvyBindInfo *bind = NULL;
	Ivyresult  *res;
	int			ind = 0;
	float		x = 0.000000125f;

	if (!IvyHandleAlloc(NULL, (void **) &stmt, IVY_HANDLE_STMT, 4, NULL) ||
		!IvyHandleAlloc(NULL, (void **) &err, IVY_HANDLE_ERROR, 4, NULL) ||
		!IvyStmtPrepare(stmt, err, sql, strlen(sql), 0, 0))
		exit(EXIT_FAILURE);

	if (!IvyBindByName(stmt, &bind, err, ":x", 2, &x, sizeof(x),
					   700 | 0x20000000, &ind, NULL, NULL, 0, NULL, 0))
		exit(EXIT_FAILURE);

	for (int i = 0; i < 2; i++)
	{
		res = IvyStmtExecute(conn, stmt, err);
		if (!res || Ivyntuples(res) != 1)
			exit(EXIT_FAILURE);
		printf("float4 input: %s\n", Ivygetvalue(res, 0, 0));
		Ivyclear(res);
		x = -1.00000012f;
	}

	IvyFreeHandle(stmt, IVY_HANDLE_STMT);
	IvyFreeHandle(err, IVY_HANDLE_ERROR);
}

/*
 * The shortest decimal representation of this value rounds to a midpoint
 * when read as double.  Negate it so an untouched OUT buffer also fails.
 */
static void
check_float4_inout(Ivyconn *conn)
{
	const char *sql = "select -(:x) as _column_1, :x as val";
	IvyPreparedStatement *stmt = NULL;
	IvyError   *err = NULL;
	IvyBindInfo *bind = NULL;
	Ivyresult  *res;
	int			ind = 0;
	const float original = 7.038531e-26f;
	float		x = original;

	if (!IvyHandleAlloc(NULL, (void **) &stmt, IVY_HANDLE_STMT, 4, NULL) ||
		!IvyHandleAlloc(NULL, (void **) &err, IVY_HANDLE_ERROR, 4, NULL) ||
		!IvyStmtPrepare(stmt, err, sql, strlen(sql), 0, 0) ||
		!IvyBindByName(stmt, &bind, err, ":x", 2, &x, sizeof(x),
					   700 | 0x60000000, &ind, NULL, NULL, 0, NULL, 0))
		exit(EXIT_FAILURE);

	res = IvyStmtExecute(conn, stmt, err);
	if (!res || Ivyntuples(res) != 1)
		exit(EXIT_FAILURE);
	printf("float4 inout: %d\n", ind == 0 && x == -original);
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

	res = Ivyexec(conn,function_str);
	Ivyclear(res);

	/* start a transaction block */
	res = Ivyexec(conn, "BEGIN");

	if (IvyresultStatus(res) != PGRES_COMMAND_OK)
	{
		fprintf(stderr, "BEGIN command failed\n");
		Ivyclear(res);
		exit_nicely(conn);
	}
	Ivyclear(res);

	exec_prepare(conn);

	/* end the transaction */
	res = Ivyexec(conn, "END");
	Ivyclear(res);

	res = Ivyexec(conn, "drop function test_binary_float(integer, binary_float, binary_float[], binary_float);");
	Ivyclear(res);

	check_float4_input(conn);
	check_float4_inout(conn);
	Ivyfinish(conn);
	return 0;
}

