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
 * compatible_oracle_precedence.c
 *
 * Compatible with Oracle data type precedence.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/datatype/compatible_oracle_precedence.c
 *
 * add the file for Oracle's built-in data types
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"
#include "catalog/pg_type.h"
#include "fmgr.h"
#include "parser/parse_coerce.h"
#include "utils/lsyscache.h"

#include "../include/ivorysql_ora.h"

#define	ORACLE_DATATYPE_MUMBER		15

/* Oracle numeric precedence levels used by the funcarg resolver below */
#define ORA_PREC_NUMBER				3
#define ORA_PREC_BFLOAT				4
#define ORA_PREC_BDOUBLE			5

/*
 * Bitmask flags for the Oracle numeric targets an argument can reach
 * through an implicit coercion, as returned by
 * oracle_numeric_reachability().
 */
#define ORA_TARGET_NUMBER			(1 << 0)
#define ORA_TARGET_BFLOAT			(1 << 1)
#define ORA_TARGET_BDOUBLE			(1 << 2)

/* Oracle data type precedence array */
static const int OracleDataTypePriority[ORACLE_DATATYPE_MUMBER][2] =
{
	{ORACHARCHAROID, 1},
	{ORACHARBYTEOID, 1},
	{ORAVARCHARCHAROID, 2},   /* assume the precedence of varchar2 higher than char */
	{ORAVARCHARBYTEOID, 2},
	{NUMBEROID, 3},
	{BINARY_FLOATOID, 4},
	{BINARY_DOUBLEOID, 5},
	{ORADATEOID, 6},
	{ORATIMESTAMPOID, 6},
	{ORATIMESTAMPTZOID, 6},
	{ORATIMESTAMPLTZOID, 6},
	{YMINTERVALOID, 6},
	{DSINTERVALOID, 6},
	{InvalidOid, 0},	/* Used in the future */
	{InvalidOid, 0}		/* Used in the future */
};

/* parameter_in_priorityarray()
 * Search the left operand or the right operand is or not in the priority array.
 * Return true if successful, otherwise return false.
 */
static bool
parameter_in_priorityarray(Oid datatype)
{
	int i;

	for (i = 0; i < ORACLE_DATATYPE_MUMBER; i++)
	{
		if (datatype == (Oid)OracleDataTypePriority[i][0])
			return true;
	}

	return false;
}

/*
 * get_precedence()
 * Get precedence of oracle data type.
 * Before calling this function, we assume datatype
 * is the data type of compatible oracle .
 */
static int
get_precedence(Oid datatype)
{
	int i;
	int result = 0;

	for (i=0; i < ORACLE_DATATYPE_MUMBER; i++)
	{
		if (datatype == OracleDataTypePriority[i][0])
		{
			result = OracleDataTypePriority[i][1];
			break;
		}
	}

	return result;
}


/*
 * oracle_numeric_reachability()
 * Return the bitmask of Oracle numeric types (sys.number,
 * sys.binary_float, sys.binary_double) that the given type can reach
 * through an implicit coercion, i.e. what find_coercion_pathway() admits
 * in the COERCION_IMPLICIT context -- the same judgement that the
 * coercion applied to the rewritten arguments will use.  IvorySQL
 * registers implicit casts from the CHAR/VARCHAR2 family to all three
 * numeric targets, so typed string values reach every one of them.
 */
static int
oracle_numeric_reachability(Oid argtype)
{
	static const Oid targets[3] = {NUMBEROID, BINARY_FLOATOID, BINARY_DOUBLEOID};
	static const int bits[3] = {ORA_TARGET_NUMBER, ORA_TARGET_BFLOAT, ORA_TARGET_BDOUBLE};
	int			mask = 0;
	int			i;

	for (i = 0; i < 3; i++)
	{
		Oid			castfunc;

		if (find_coercion_pathway(targets[i], argtype,
								  COERCION_IMPLICIT, &castfunc) != COERCION_PATH_NONE)
			mask |= bits[i];
	}

	return mask;
}


/*
 * pg_compatible_oracle_precedence
 * The function is used to compatible with the Oracle data type precedence ,
 * It is the caller's responsibility to ensure that opname_p is not NULL.
 *
 * If the data type are in Postgresql, then return false. otherwise success return true;
 */
bool
pg_compatible_oracle_precedence(Oid arg1, Oid arg2, char *opname_p, Oid *result_arg1, Oid *result_arg2)
{
	bool	arg1_is_oracle = false;
	bool	arg2_is_oracle = false;
	int		arg1_precedence = 0;
	int		arg2_precedence = 0;

	/* 
	 * Compatible Oracle text literals properties.
	 * In Postgresql text literals 'abc' is UNKNOWN data type.
	 * In Oracle text literals 'abc' is CHAR data type , except
	 * that maximum length is 4000 bytes.
	 */
	if (arg1 == UNKNOWNOID)
		arg1 = ORACHARCHAROID;
	if (arg2 == UNKNOWNOID)
		arg2 = ORACHARCHAROID;

	/* If arg1 or arg2 is a domain, reduce them to their base types */
	arg1 = getBaseType(arg1);
	arg2 = getBaseType(arg2);

	arg1_is_oracle = parameter_in_priorityarray(arg1);
	arg2_is_oracle = parameter_in_priorityarray(arg2);

	/* Compatible Oracle
	 * If the left operand or right operand is compatible with oracle's data type and
	 * and the other operand is the data type of POSTGREQSL. We convert to compatible
	 * oracle data types.
	 */
	if (arg1_is_oracle && arg2_is_oracle)
	{
		/* Both arg1 and arg2 are Oracle data type , so do nothing */
	}
	else if (arg1_is_oracle)
	{
		switch(arg2)
		{
			case BPCHAROID:
				arg2 = ORACHARCHAROID;
				break;

			case VARCHAROID:
				arg2 = ORAVARCHARCHAROID;
				break;

			case NUMERICOID:
			case INT2OID:
			case INT4OID:
			case INT8OID:
				arg2 = NUMBEROID;
				break;

			case FLOAT4OID:
				arg2 = BINARY_FLOATOID;
				break;

			case FLOAT8OID:
				arg2 = BINARY_DOUBLEOID;
				break;

			case DATEOID:
				arg2 = ORADATEOID;
				break;

			case TIMESTAMPOID:
				arg2 = ORATIMESTAMPOID;
				break;

			case TIMESTAMPTZOID:
				arg2 = ORATIMESTAMPTZOID;
				break;

			case INTERVALOID:
			default:
				;
				/* do nothing */
		}
	}
	else if (arg2_is_oracle)
	{
		switch(arg1)
		{
			case BPCHAROID:
				arg1 = ORACHARCHAROID;
				break;

			case VARCHAROID:
				arg1 = ORAVARCHARCHAROID;
				break;

			case NUMERICOID:
			case INT2OID:
			case INT4OID:
			case INT8OID:
				arg1 = NUMBEROID;
				break;

			case FLOAT4OID:
				arg1 = BINARY_FLOATOID;
				break;

			case FLOAT8OID:
				arg1 = BINARY_DOUBLEOID;
				break;

			case DATEOID:
				arg1 = ORADATEOID;
				break;

			case TIMESTAMPOID:
				arg1 = ORATIMESTAMPOID;
				break;

			case TIMESTAMPTZOID:
				arg1 = ORATIMESTAMPTZOID;
				break;

			case INTERVALOID:
			default:
				;
				/* do nothing */
		}
	}
	else
	{
		/* Both arg1 and arg2 are Postgresql data type, return -1 */
		PG_RETURN_BOOL(false);
	}

	/* At this point,be sure both arg1 and arg2 are oracle data type */
	arg1_is_oracle = parameter_in_priorityarray(arg1);
	arg2_is_oracle = parameter_in_priorityarray(arg2);

	if (arg1_is_oracle && arg2_is_oracle)
	{
		arg1_precedence = get_precedence(arg1);
		arg2_precedence = get_precedence(arg2);

		/* Compatible Oracle implicit conversion
		 * In arithmetic operations between CHAR/VARCHAR2 and NCHAR/NVARCHAR2,
		 * Oracle converts CHAR/VARCHAR2 to a NUMBER.
		 */
		if ((arg1_precedence == 1 || arg1_precedence == 2) &&
			(arg2_precedence == 1 || arg2_precedence == 2) &&
			(strcmp(opname_p, "+") == 0 ||
			 strcmp(opname_p, "-") == 0 ||
			 strcmp(opname_p, "*") == 0 ||
			 strcmp(opname_p, "/") == 0))
		{
			*result_arg1 = NUMBEROID;
			*result_arg2 = NUMBEROID;	

			PG_RETURN_BOOL(true);	
		}

		/* Compatible Oracle
		 * If the operational is Datetime/Interval Arithmetic,
		 * in this case, we do not adhere to the priority policy.
		 */
		if ((arg1_precedence == 6 &&
			 (arg2_precedence == 3 ||
			  arg2_precedence == 4 ||
			  arg2_precedence == 5)) &&
			(strcmp(opname_p, "+") == 0 ||
			 strcmp(opname_p, "-") == 0 ||
			 strcmp(opname_p, "*") == 0 ||
			 strcmp(opname_p, "/") == 0))
		{
			/* Compatible Oracle
			 * Oracle implicitly converts BINARY_FLOAT and BINARY_DOUBLE
			 * operands to NUMBER in Datetime/Interval Arithmetic.
			 */
			if (arg2_precedence == 4 || arg2_precedence == 5)
			{
				*result_arg2 = NUMBEROID;
				*result_arg1 = arg1;

				PG_RETURN_BOOL(true);
			}
			else
			{
				*result_arg2 = arg2;
				*result_arg1 = arg1;
				
				PG_RETURN_BOOL(true);
			}	
		}
		else if ((arg2_precedence == 6 &&
				 (arg1_precedence == 3 ||
				  arg1_precedence == 4 ||
				  arg1_precedence == 5)) &&
				(strcmp(opname_p, "+") == 0 ||
				 strcmp(opname_p, "-") == 0 ||
				 strcmp(opname_p, "*") == 0 ||
				 strcmp(opname_p, "/") == 0))
		{
			/* Compatible Oracle
			 * Oracle implicitly converts BINARY_FLOAT and BINARY_DOUBLE
			 * operands to NUMBER in Datetime/Interval Arithmetic.
			 */
			if (arg1_precedence == 4 || arg1_precedence == 5)
			{
				*result_arg1 = NUMBEROID;
				*result_arg2 = arg2;

				PG_RETURN_BOOL(true);
			}
			else
			{
				*result_arg2 = arg2;
				*result_arg1 = arg1;
				
				PG_RETURN_BOOL(true);
			}
		}		

		if (arg1_precedence == arg2_precedence)
		{
			*result_arg1 = arg1;
			*result_arg2 = arg2;
		}
		else if (arg1_precedence > arg2_precedence)
		{
			*result_arg1 = arg1;
			*result_arg2 = arg1;
		}
		else
		{
			*result_arg1 = arg2;
			*result_arg2 = arg2;
		}
	}
	else
	{
		/* arg1 and arg2 is postgresql data type */
		*result_arg1 = InvalidOid;
		*result_arg2 = InvalidOid;
		PG_RETURN_BOOL(false);
	}

	PG_RETURN_BOOL(true);
}

/*
 * pg_compatible_oracle_funcarg_precedence
 *
 * Function-side counterpart of pg_compatible_oracle_precedence(), plugged
 * into ParseFuncOrColumn through oracle_funcarg_precedence_hook.  It
 * selects the Oracle overload of the whitelisted built-in functions before
 * the regular PostgreSQL overload resolution runs, implementing Oracle's
 * numeric precedence for the arguments:
 *
 *   1. Numeric arguments (int2/int4/int8/numeric mapped onto sys.number,
 *      float4 onto sys.binary_float, float8 onto sys.binary_double, and
 *      unknown literals in the numeric context of these functions) drive
 *      the precedence.
 *   2. Nonnumeric arguments that IvorySQL can implicitly coerce to a
 *      numeric type also take part, but they never raise the precedence
 *      themselves: Oracle documents for REMAINDER that the arguments "can
 *      be any numeric datatype or any nonnumeric datatype that can be
 *      implicitly converted to a numeric datatype", and the nonnumeric
 *      argument is converted to the family of the highest-precedence
 *      numeric argument.  Typed CHAR/VARCHAR2 values and columns are the
 *      common case.
 *   3. When every argument is implicitly numeric nonnumeric, NUMBER is
 *      the family (Oracle's lowest numeric precedence as the default).
 *   4. A common target type is chosen with the priority
 *      BINARY_DOUBLE > BINARY_FLOAT > NUMBER, and every argument is
 *      retargeted to it.
 *
 * On success rewritten_arg_types[0..nargs-1] holds the types to look the
 * function up with; the caller keeps the real argument types so that
 * make_fn_arguments() coerces them to the declared types of the overload
 * that the lookup selects.  Returns false (no rewrite) when some argument
 * cannot take part in the precedence rewrite -- either it cannot reach any
 * numeric type through an implicit coercion, or an implicitly numeric
 * argument cannot reach the target type the numeric arguments selected,
 * in which case coercing it onto the selected overload would fail anyway.
 * The caller then leaves the call to the regular PostgreSQL resolution:
 * the rewrite is a preference, not a mandate.
 *
 * It is the caller's responsibility to ensure that proname_p is not NULL
 * and that rewritten_arg_types has room for nargs Oids.
 */
bool
pg_compatible_oracle_funcarg_precedence(const char *proname_p, int nargs,
										const Oid *actual_arg_types,
										Oid *rewritten_arg_types)
{
	int			i;
	int			typed_precedence = 0;
	int			implicit_targets = (ORA_TARGET_NUMBER | ORA_TARGET_BFLOAT |
									ORA_TARGET_BDOUBLE);
	Oid			target_type;
	int			target_bit;

	(void) proname_p;			/* the name gate lives in the caller */

	/*
	 * Step 1: classify each argument.  Numeric arguments keep their
	 * precedence level; a nonnumeric argument contributes the set of
	 * numeric types it can implicitly reach (intersected across all such
	 * arguments) instead of raising the precedence.  An argument that
	 * cannot implicitly reach any numeric type leaves the call to the
	 * regular PostgreSQL resolution.
	 */
	for (i = 0; i < nargs; i++)
	{
		Oid			argtype = getBaseType(actual_arg_types[i]);
		int			prec = 0;

		switch (argtype)
		{
			case UNKNOWNOID:
			case NUMERICOID:
			case NUMBEROID:
			case INT2OID:
			case INT4OID:
			case INT8OID:
				prec = ORA_PREC_NUMBER;
				break;

			case FLOAT4OID:
			case BINARY_FLOATOID:
				prec = ORA_PREC_BFLOAT;
				break;

			case FLOAT8OID:
			case BINARY_DOUBLEOID:
				prec = ORA_PREC_BDOUBLE;
				break;

			default:
				implicit_targets &= oracle_numeric_reachability(argtype);
				break;
		}

		if (prec > typed_precedence)
			typed_precedence = prec;

		rewritten_arg_types[i] = argtype;
	}

	/*
	 * Step 2: choose the common target type with the Oracle numeric
	 * precedence BINARY_DOUBLE (5) > BINARY_FLOAT (4) > NUMBER (3).
	 * Implicitly numeric nonnumeric arguments never raise the precedence,
	 * so NUMBER is the target when only such arguments take part.
	 */
	if (typed_precedence == 0)
		typed_precedence = ORA_PREC_NUMBER;

	switch (typed_precedence)
	{
		case ORA_PREC_BDOUBLE:
			target_type = BINARY_DOUBLEOID;
			target_bit = ORA_TARGET_BDOUBLE;
			break;

		case ORA_PREC_BFLOAT:
			target_type = BINARY_FLOATOID;
			target_bit = ORA_TARGET_BFLOAT;
			break;

		default:
			target_type = NUMBEROID;
			target_bit = ORA_TARGET_NUMBER;
			break;
	}

	/*
	 * Bail out if an implicitly numeric argument cannot reach the target
	 * type: the coercion onto the selected overload would fail, so leave
	 * the call to the regular PostgreSQL resolution.
	 */
	if ((implicit_targets & target_bit) == 0)
		return false;

	for (i = 0; i < nargs; i++)
		rewritten_arg_types[i] = target_type;

	return true;
}

