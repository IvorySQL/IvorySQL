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
 * dbms_output.c
 *
 * This file contains the native implementation of Oracle's DBMS_OUTPUT
 * package for IvorySQL.
 *
 * Provides session-level buffering for PUT_LINE, PUT, NEW_LINE,
 * GET_LINE, and GET_LINES functions with high Oracle compatibility.
 * See ora_dbms_output.sql tests for known behavioral differences.
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_output/dbms_output.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "fmgr.h"
#include "funcapi.h"
#include "lib/stringinfo.h"
#include "miscadmin.h"
#include "utils/array.h"
#include "utils/builtins.h"
#include "utils/memutils.h"
#include "varatt.h"

#include "../../include/ivorysql_ora.h"

/*
 * DbmsOutputLine - a single line in the output buffer
 *
 * Lines are stored in a singly-linked list. Each node contains:
 * - next: pointer to next line (NULL for last line)
 * - len: length of line data (-1 indicates NULL line)
 * - data: flexible array member containing line content
 *
 * This design allows:
 * - O(1) append (via tail pointer)
 * - O(1) consume from head
 * - Immediate memory reclamation via pfree (AllocSet handles recycling)
 * - No buffer expansion overhead for large buffers
 */
typedef struct DbmsOutputLine
{
	struct DbmsOutputLine *next;
	int			len;			/* -1 for NULL line, else byte length */
	char		data[FLEXIBLE_ARRAY_MEMBER];
} DbmsOutputLine;

/*
 * DBMS_OUTPUT buffer structure
 *
 * This is a per-backend global buffer that stores output lines.
 * The buffer is session-scoped and persists across transactions (Oracle behavior).
 *
 * Uses a linked list of lines. Memory is allocated per-line and freed
 * immediately when lines are consumed via GET_LINE/GET_LINES.
 * PostgreSQL's AllocSet maintains internal free lists for efficient reuse.
 */
typedef struct DbmsOutputBuffer
{
	DbmsOutputLine *head;		/* First line (for reading) */
	DbmsOutputLine *tail;		/* Last line (for appending) */
	int64		buffer_size;	/* User-specified content limit, -1 = unlimited */
	int64		buffer_used;	/* Content bytes only (user-perceived usage) */
	int			line_count;		/* Number of lines currently in buffer */
	bool		enabled;		/* Buffer enabled/disabled state */
	StringInfo	current_line;	/* Accumulator for PUT calls (not yet a line) */
	MemoryContext buffer_mcxt;	/* Memory context for buffer allocations */
} DbmsOutputBuffer;

/* Global buffer - one per backend process */
static DbmsOutputBuffer *output_buffer = NULL;

/* Oracle line length limit: 32767 bytes per line */
#define DBMS_OUTPUT_MAX_LINE_LENGTH 32767

/* Buffer size constants */
#define DBMS_OUTPUT_MIN_BUFFER_SIZE 2000
#define DBMS_OUTPUT_DEFAULT_BUFFER_SIZE 20000
#define DBMS_OUTPUT_UNLIMITED ((int64) -1)

/* Marker for NULL lines */
#define DBMS_OUTPUT_NULL_LINE_LEN (-1)

/* Internal function declarations */
static void init_output_buffer(int64 buffer_size);
static void cleanup_output_buffer(void);
static void add_line_to_buffer(const char *line, int line_len);
static DbmsOutputLine *pop_line_from_buffer(void);
static ArrayType *consume_output_lines(int max_lines, int *actual_lines);

/* SQL-callable function declarations */
PG_FUNCTION_INFO_V1(ora_dbms_output_enable);
PG_FUNCTION_INFO_V1(ora_dbms_output_disable);
PG_FUNCTION_INFO_V1(ora_dbms_output_put_line);
PG_FUNCTION_INFO_V1(ora_dbms_output_put);
PG_FUNCTION_INFO_V1(ora_dbms_output_new_line);
PG_FUNCTION_INFO_V1(ora_dbms_output_get_line);
PG_FUNCTION_INFO_V1(ora_dbms_output_get_lines);


/*
 * init_output_buffer
 *
 * Initialize the output buffer or update its size when already enabled.
 *
 * buffer_size: user-specified content limit in bytes, or -1 for unlimited.
 *
 * Re-enabling an active buffer preserves unread output and applies the latest
 * size limit.  Enabling a disabled buffer starts with an empty buffer.
 */
static void
init_output_buffer(int64 buffer_size)
{
	MemoryContext oldcontext;

	if (output_buffer != NULL && output_buffer->enabled)
	{
		output_buffer->buffer_size = buffer_size;
		return;
	}

	if (output_buffer != NULL)
		cleanup_output_buffer();

	/* Allocate buffer structure in TopMemoryContext */
	oldcontext = MemoryContextSwitchTo(TopMemoryContext);

	output_buffer = (DbmsOutputBuffer *) palloc0(sizeof(DbmsOutputBuffer));

	/* Create dedicated memory context for buffer contents */
	output_buffer->buffer_mcxt = AllocSetContextCreate(
		TopMemoryContext,
		"DBMS_OUTPUT buffer",
		ALLOCSET_DEFAULT_SIZES);

	MemoryContextSwitchTo(output_buffer->buffer_mcxt);

	/* Initialize linked list as empty */
	output_buffer->head = NULL;
	output_buffer->tail = NULL;

	/* Store buffer size (user limit, or -1 for unlimited) */
	output_buffer->buffer_size = buffer_size;
	output_buffer->buffer_used = 0;
	output_buffer->line_count = 0;

	output_buffer->current_line = makeStringInfo();
	output_buffer->enabled = true;

	MemoryContextSwitchTo(oldcontext);
}

/*
 * cleanup_output_buffer
 *
 * Free all buffer resources and reset to NULL.
 * Called when buffer state needs to be discarded.
 */
static void
cleanup_output_buffer(void)
{
	if (output_buffer == NULL)
		return;

	/* Delete memory context (automatically frees all lines and current_line) */
	MemoryContextDelete(output_buffer->buffer_mcxt);

	/* Free buffer structure itself */
	pfree(output_buffer);
	output_buffer = NULL;
}

/*
 * add_line_to_buffer
 *
 * Add a completed line to the linked list buffer.
 *
 * line: pointer to line data, or NULL for a NULL line
 * line_len: length of line data (ignored if line is NULL)
 *
 * Overflow check (Oracle behavior):
 * - Only content bytes count toward user limit (not node overhead)
 * - Raises ORU-10027 if limit exceeded
 */
static void
add_line_to_buffer(const char *line, int line_len)
{
	MemoryContext oldcontext;
	DbmsOutputLine *node;
	Size		node_size;

	/*
	 * Check user-perceived buffer limit BEFORE adding (Oracle behavior).
	 * Only content bytes count toward limit, not node overhead.
	 * Skip check for unlimited buffer (buffer_size == -1).
	 */
	if (output_buffer->buffer_size != DBMS_OUTPUT_UNLIMITED)
	{
		/* Use subtraction to avoid potential integer overflow in addition */
		if (line_len > output_buffer->buffer_size - output_buffer->buffer_used)
			ereport(ERROR,
					(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
					 errmsg("ORU-10027: buffer overflow, limit of %lld bytes",
							(long long) output_buffer->buffer_size)));
	}

	/* Allocate node with embedded data in buffer memory context */
	oldcontext = MemoryContextSwitchTo(output_buffer->buffer_mcxt);

	if (line == NULL)
	{
		/* NULL line: just allocate the header */
		node_size = offsetof(DbmsOutputLine, data);
		node = (DbmsOutputLine *) palloc(node_size);
		node->len = DBMS_OUTPUT_NULL_LINE_LEN;
	}
	else
	{
		/* Regular line: allocate header + data */
		node_size = offsetof(DbmsOutputLine, data) + line_len;
		node = (DbmsOutputLine *) palloc(node_size);
		node->len = line_len;
		if (line_len > 0)
			memcpy(node->data, line, line_len);
	}
	node->next = NULL;

	MemoryContextSwitchTo(oldcontext);

	/* Append to linked list */
	if (output_buffer->tail == NULL)
	{
		/* Empty list */
		output_buffer->head = node;
		output_buffer->tail = node;
	}
	else
	{
		/* Append to end */
		output_buffer->tail->next = node;
		output_buffer->tail = node;
	}

	output_buffer->buffer_used += line_len;
	output_buffer->line_count++;
}

/*
 * pop_line_from_buffer
 *
 * Remove and return the first line from the buffer.
 * Caller is responsible for freeing the returned node with pfree().
 *
 * Returns NULL if buffer is empty.
 */
static DbmsOutputLine *
pop_line_from_buffer(void)
{
	DbmsOutputLine *node;

	if (output_buffer == NULL || output_buffer->head == NULL)
		return NULL;

	node = output_buffer->head;
	output_buffer->head = node->next;

	/* If list is now empty, clear tail pointer too */
	if (output_buffer->head == NULL)
		output_buffer->tail = NULL;

	/* Update usage tracking (NULL lines have len = -1, don't count) */
	if (node->len > 0)
		output_buffer->buffer_used -= node->len;

	output_buffer->line_count--;

	return node;
}

/*
 * Build a text array directly from the pending prefix, avoiding temporary
 * text Datums and a second copy of each line's contents.  Size and allocate
 * the array before consuming any lines.  As with GET_LINE, an error after
 * consumption begins need not preserve lines already removed from the buffer.
 */
static ArrayType *
consume_output_lines(int max_lines, int *actual_lines)
{
	DbmsOutputLine *node;
	ArrayType  *result;
	Size		nbytes = 0;
	Size		overhead;
	bool		hasnulls = false;
	int			nelems = 0;
	int			lbound = 1;
	int			i;
	char	   *data;
	uint8	   *bitmap;

	/* Count the actual prefix and its aligned, four-byte-header text values. */
	for (node = output_buffer->head;
		 node != NULL && nelems < max_lines;
		 node = node->next)
	{
		if ((nelems & 1023) == 0)
			CHECK_FOR_INTERRUPTS();

		if (node->len == DBMS_OUTPUT_NULL_LINE_LEN)
			hasnulls = true;
		else
		{
			Size		itemsize;

			Assert(node->len >= 0 && node->len <= DBMS_OUTPUT_MAX_LINE_LENGTH);
			itemsize = INTALIGN((Size) VARHDRSZ + node->len);
			if (itemsize > MaxAllocSize - nbytes)
				ereport(ERROR,
						(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
						 errmsg("array size exceeds the maximum allowed (%zu)",
								MaxAllocSize)));
			nbytes += itemsize;
		}
		nelems++;
	}

	*actual_lines = nelems;
	if (nelems == 0)
		return construct_empty_array(TEXTOID);

	/* Apply the normal array dimension limits, even for all-NULL arrays. */
	(void) ArrayGetNItems(1, &nelems);
	ArrayCheckBounds(1, &nelems, &lbound);
	overhead = hasnulls ? ARR_OVERHEAD_WITHNULLS(1, nelems) :
		ARR_OVERHEAD_NONULLS(1);
	if (nbytes > MaxAllocSize - overhead)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("array size exceeds the maximum allowed (%zu)",
						MaxAllocSize)));

	result = (ArrayType *) palloc0(overhead + nbytes);
	SET_VARSIZE(result, overhead + nbytes);
	result->ndim = 1;
	result->dataoffset = hasnulls ? overhead : 0;
	result->elemtype = TEXTOID;
	ARR_DIMS(result)[0] = nelems;
	ARR_LBOUND(result)[0] = lbound;
	data = ARR_DATA_PTR(result);
	bitmap = ARR_NULLBITMAP(result);

	for (i = 0; i < nelems; i++)
	{
		/* Check only while the buffer's head, tail and counters are consistent. */
		if ((i & 1023) == 0)
			CHECK_FOR_INTERRUPTS();

		node = pop_line_from_buffer();
		Assert(node != NULL);
		if (node->len != DBMS_OUTPUT_NULL_LINE_LEN)
		{
			Size		itemsize = (Size) VARHDRSZ + node->len;

			SET_VARSIZE(data, itemsize);
			memcpy(VARDATA(data), node->data, node->len);
			data += INTALIGN(itemsize);
			if (bitmap != NULL)
				bitmap[i / 8] |= 1 << (i % 8);
		}
		pfree(node);
	}

	return result;
}

/*
 * ora_dbms_output_enable
 *
 * Enable output buffering with optional size limit.
 *
 * - NULL parameter: unlimited buffer (grows dynamically, Oracle behavior)
 * - Default (from SQL wrapper): DEFAULT_BUFFER_SIZE bytes
 * - Minimum: MIN_BUFFER_SIZE bytes (values below are clamped, Oracle behavior)
 *
 * Oracle behavior: silently clamps below-min values to MIN_BUFFER_SIZE.
 */
Datum
ora_dbms_output_enable(PG_FUNCTION_ARGS)
{
	int64		buffer_size;

	/* Handle NULL argument - unlimited buffer (Oracle behavior) */
	if (PG_ARGISNULL(0))
		buffer_size = DBMS_OUTPUT_UNLIMITED;
	else
	{
		buffer_size = PG_GETARG_INT32(0);

		/* Oracle behavior: silently clamp below-min values to 2000 */
		if (buffer_size < DBMS_OUTPUT_MIN_BUFFER_SIZE)
			buffer_size = DBMS_OUTPUT_MIN_BUFFER_SIZE;
	}

	/* Initialize the buffer or update the active buffer's size limit */
	init_output_buffer(buffer_size);

	PG_RETURN_VOID();
}

/*
 * ora_dbms_output_disable
 *
 * Disable output buffering.
 * Oracle behavior: purge the buffer and ignore output until re-enabled.
 */
Datum
ora_dbms_output_disable(PG_FUNCTION_ARGS)
{
	cleanup_output_buffer();

	PG_RETURN_VOID();
}

/*
 * ora_dbms_output_put_line
 *
 * Output a line to the buffer (with newline).
 * If there's pending PUT text, append it first (Oracle behavior).
 * Oracle behavior: NULL stores actual NULL in buffer (not empty string).
 * Oracle behavior: raises ORU-10028 if line exceeds 32767 bytes.
 */
Datum
ora_dbms_output_put_line(PG_FUNCTION_ARGS)
{
	char	   *line_str;
	bool		is_null = false;
	int			line_len = 0;

	/* Silently discard if buffer not enabled (Oracle behavior) */
	if (output_buffer == NULL || !output_buffer->enabled)
		PG_RETURN_VOID();

	/* Handle NULL argument - Oracle stores actual NULL */
	if (PG_ARGISNULL(0))
	{
		line_str = NULL;
		is_null = true;
	}
	else
	{
		text	   *line_text = PG_GETARG_TEXT_PP(0);
		line_str = text_to_cstring(line_text);
		line_len = strlen(line_str);
	}

	/* If there's pending PUT text, append it first (Oracle behavior) */
	if (output_buffer->current_line->len > 0)
	{
		/* Check line length limit BEFORE appending (Oracle behavior) */
		if (output_buffer->current_line->len + line_len > DBMS_OUTPUT_MAX_LINE_LENGTH)
			ereport(ERROR,
					(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
					 errmsg("ORU-10028: line length overflow, limit of %d bytes per line",
							DBMS_OUTPUT_MAX_LINE_LENGTH)));

		/* Append non-NULL text to current line */
		if (!is_null)
			appendStringInfoString(output_buffer->current_line, line_str);
		add_line_to_buffer(output_buffer->current_line->data,
						   output_buffer->current_line->len);
		resetStringInfo(output_buffer->current_line);
	}
	else
	{
		/* No pending PUT text - check line length for direct add */
		if (line_len > DBMS_OUTPUT_MAX_LINE_LENGTH)
			ereport(ERROR,
					(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
					 errmsg("ORU-10028: line length overflow, limit of %d bytes per line",
							DBMS_OUTPUT_MAX_LINE_LENGTH)));

		/* Just add the line (may be NULL) */
		add_line_to_buffer(line_str, line_len);
	}

	PG_RETURN_VOID();
}

/*
 * ora_dbms_output_put
 *
 * Output text without newline (accumulates in current_line).
 * Oracle behavior: not retrievable until NEW_LINE or PUT_LINE is called.
 * Oracle behavior: NULL is treated as empty string (appends nothing).
 * Oracle behavior: raises ORU-10028 if line exceeds 32767 bytes.
 */
Datum
ora_dbms_output_put(PG_FUNCTION_ARGS)
{
	char	   *str;
	int			str_len;

	/* Silently discard if buffer not enabled */
	if (output_buffer == NULL || !output_buffer->enabled)
		PG_RETURN_VOID();

	/* Handle NULL argument - treat as empty string (Oracle behavior) */
	if (PG_ARGISNULL(0))
		PG_RETURN_VOID();  /* NULL appends nothing */

	str = text_to_cstring(PG_GETARG_TEXT_PP(0));
	str_len = strlen(str);

	/* Check line length limit BEFORE appending (Oracle behavior) */
	if (output_buffer->current_line->len + str_len > DBMS_OUTPUT_MAX_LINE_LENGTH)
		ereport(ERROR,
				(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
				 errmsg("ORU-10028: line length overflow, limit of %d bytes per line",
						DBMS_OUTPUT_MAX_LINE_LENGTH)));

	/* Accumulate in current_line without creating a line yet */
	appendStringInfoString(output_buffer->current_line, str);

	PG_RETURN_VOID();
}

/*
 * ora_dbms_output_new_line
 *
 * Flush accumulated PUT text as a line.
 * Oracle behavior: creates empty line if no PUT text accumulated.
 */
Datum
ora_dbms_output_new_line(PG_FUNCTION_ARGS)
{
	/* Silently discard if buffer not enabled */
	if (output_buffer == NULL || !output_buffer->enabled)
		PG_RETURN_VOID();

	/* Flush current_line to buffer as a completed line */
	if (output_buffer->current_line->len > 0)
	{
		add_line_to_buffer(output_buffer->current_line->data,
						   output_buffer->current_line->len);
		resetStringInfo(output_buffer->current_line);
	}
	else
	{
		/* Empty NEW_LINE creates empty string line (Oracle behavior) */
		add_line_to_buffer("", 0);
	}

	PG_RETURN_VOID();
}

/*
 * ora_dbms_output_get_line
 *
 * Retrieve one line from buffer and free its memory.
 * Returns: (line TEXT, status INTEGER)
 * - status = 0: success, line contains data
 * - status = 1: no more lines, line is NULL (Oracle behavior)
 */
Datum
ora_dbms_output_get_line(PG_FUNCTION_ARGS)
{
	TupleDesc	tupdesc;
	Datum		values[2];
	bool		nulls[2] = {false, false};
	HeapTuple	tuple;
	DbmsOutputLine *node;

	/* Build tuple descriptor for return type */
	if (get_call_result_type(fcinfo, NULL, &tupdesc) != TYPEFUNC_COMPOSITE)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("function returning record called in context that cannot accept type record")));

	tupdesc = BlessTupleDesc(tupdesc);

	node = pop_line_from_buffer();

	if (node == NULL)
	{
		/* No more lines available - return NULL, not empty string (Oracle behavior) */
		nulls[0] = true;		/* line = NULL */
		values[0] = (Datum) 0;
		values[1] = Int32GetDatum(1);	/* status = 1 (no more lines) */
	}
	else
	{
		if (node->len == DBMS_OUTPUT_NULL_LINE_LEN)
		{
			/* NULL line */
			nulls[0] = true;
			values[0] = (Datum) 0;
		}
		else
		{
			/* Regular line - create text datum from embedded data */
			values[0] = PointerGetDatum(cstring_to_text_with_len(node->data, node->len));
		}
		values[1] = Int32GetDatum(0);	/* status = 0 (success) */

		/* Free the node - AllocSet will recycle the memory */
		pfree(node);
	}

	tuple = heap_form_tuple(tupdesc, values, nulls);
	PG_RETURN_DATUM(HeapTupleGetDatum(tuple));
}

/*
 * ora_dbms_output_get_lines
 *
 * Retrieve multiple lines from buffer and free their memory.
 * Input: numlines (max lines to retrieve)
 * Returns: (lines TEXT[], actual_count INTEGER)
 * - actual_count is set to number of lines actually retrieved
 */
Datum
ora_dbms_output_get_lines(PG_FUNCTION_ARGS)
{
	int32		requested_lines;
	int32		actual_lines = 0;
	ArrayType  *lines_array;
	TupleDesc	tupdesc;
	Datum		values[2];
	bool		nulls[2] = {false, false};
	HeapTuple	tuple;

	requested_lines = PG_GETARG_INT32(0);

	/* Normalize negative values to 0 (Oracle behavior) */
	if (requested_lines < 0)
		requested_lines = 0;

	/* Build tuple descriptor for return type */
	if (get_call_result_type(fcinfo, NULL, &tupdesc) != TYPEFUNC_COMPOSITE)
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("function returning record called in context that cannot accept type record")));

	tupdesc = BlessTupleDesc(tupdesc);

	if (output_buffer == NULL || output_buffer->line_count == 0 || requested_lines == 0)
	{
		/* No buffer or no lines requested, return empty array */
		lines_array = construct_empty_array(TEXTOID);
		actual_lines = 0;
	}
	else
	{
		/* Calculate how many lines we can actually return */
		actual_lines = (requested_lines < output_buffer->line_count) ?
			requested_lines : output_buffer->line_count;

		lines_array = consume_output_lines(actual_lines, &actual_lines);
	}

	/* Return composite (lines[], count) */
	values[0] = PointerGetDatum(lines_array);
	values[1] = Int32GetDatum(actual_lines);

	tuple = heap_form_tuple(tupdesc, values, nulls);
	PG_RETURN_DATUM(HeapTupleGetDatum(tuple));
}

/*
 * ora_dbms_output_reset
 *
 * Reset DBMS_OUTPUT buffer state. Called by DISCARD ALL/PACKAGES
 * to ensure session state is properly cleared, which is important
 * for connection pooling environments (e.g., PgBouncer).
 */
void
ora_dbms_output_reset(void)
{
	if (output_buffer != NULL)
		cleanup_output_buffer();
}
