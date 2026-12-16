/*-------------------------------------------------------------------------
 *
 * liboracle_parser.c
 *		Main entry point/driver for Oracle grammar
 *
 * Note that the grammar is not allowed to perform any table access
 * (since we need to be able to do basic parsing even while inside an
 * aborted transaction).  Therefore, the data structures returned by
 * the grammar are "raw" parsetrees that still need to be analyzed by
 * analyze.c and related files.
 *
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 * Portions Copyright (c) 1996-2026, PostgreSQL Global Development Group
 * Portions Copyright (c) 1994, Regents of the University of California
 *
 * IDENTIFICATION
 *	  src/backend/oracle_parser/liboracle_parser.c
 *
 * add the file for requirement "SQL PARSER"
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"
#include "fmgr.h"
#include "miscadmin.h"
#include "nodes/miscnodes.h"

#include "catalog/pg_type.h"
#include "common/pg_prng.h"
#include "oracle_parser/ora_keywords.h"
#include "mb/pg_wchar.h"
#include "funcapi.h"
#include "oracle_parser/ora_scanner.h"
#include "ora_gramparse.h"
#include "parser/parser.h"
#include "utils/builtins.h"
#include "utils/memutils.h"
#include "oracle_parser/ora_parser_hook.h"
#include "parser/scansup.h"
#include "utils/ora_compatible.h"
#include "parser/parse_param.h"
#include "nodes/queryjumble.h"

PG_MODULE_MAGIC_EXT(
					.name = "oracle_parser",
					.version = PG_VERSION
);

/* saved hook value */
static raw_parser_hook_type prev_raw_parser = NULL;
static get_keywords_hook_type prev_pg_get_keywords = NULL;
static fill_in_constant_lengths_hook_type prev_fill_in_contant_lengths = NULL;
static quote_identifier_hook_type prev_quote_identifier = NULL;
static protect_owner_identifiers_hook_type prev_protect_owner_identifiers = NULL;

void _PG_init(void);
void _PG_fini(void);

static int	oracle_comp_location(const void *a, const void *b);

static List * oracle_raw_parser(const char *str, RawParseMode mode);
static Datum oracle_pg_get_keywords(PG_FUNCTION_ARGS);
static void oracle_fill_in_constant_lengths(void *jjstate, const char *query, int query_loc);
static const char * oracle_quote_identifier(const char *ident);

/*
 * A decoded SQL body has different byte offsets from its containing string.
 * Number the placeholders in a private copy so nested scans can record edits
 * against the original script without unquoting and re-quoting its literals.
 */
typedef struct OwnerOccurrence
{
	const char *location;
	int			format_len;		/* nonzero for a %s conversion site */
	bool		identifier;
	bool		alias;
	List	   *escapes;		/* enclosing Unicode strings, inside out */
} OwnerOccurrence;

#define OWNER_PLACEHOLDER "@extowner@"
/* Per-script state shared by scans of nested commands and routines. */
typedef struct OwnerScan
{
	char		marker[18];
	const char *quoted;
	bool		collision;
	int			count;
	OwnerOccurrence *items;
} OwnerScan;

static bool check_uescapechar(unsigned char escape);
static char *str_udeescape(const char *str, char escape,
						   int position, ora_core_yyscan_t yyscanner);

/* Return the original occurrence represented by a numbered scan marker. */
static OwnerOccurrence *
owner_marker(const char *str, OwnerScan *scan)
{
	const char *digits = str + strlen(scan->marker);
	char	   *end;
	long		index;

	if (!isdigit((unsigned char) *digits))
		return NULL;
	index = strtol(digits, &end, 10);

	if (end == digits || *end != 'f' || index < 0 || index >= scan->count)
		return NULL;
	return &scan->items[index];
}

static int
owner_marker_length(const char *p, OwnerScan *scan);

/* A decoded string must not manufacture a new reference to an edit site. */
static int
owner_marker_count(const char *str, const char *end, OwnerScan *scan)
{
	int			count = 0;
	Size		len = strlen(scan->marker);

	if (!end)
		end = str + strlen(str);
	while (end - str >= len)
	{
		str = memchr(str, scan->marker[0], end - str - len + 1);
		if (!str)
			break;
		if (memcmp(str, scan->marker, len) == 0)
			count++;
		str++;
	}
	return count;
}

/*
 * An unquoted name can provide hex digits in a Unicode escape. In that
 * case the decoder must consume the actual digits, not the site number.
 * Quoted names cannot complete an escape. Other sites must survive to
 * identify owner references in nested commands.
 */
static bool
owner_inside_escape(const char *start, const char *p, char escape)
{
	const char *digits = p;
	const char *run;
	int			width = 4;

	while (digits > start && p - digits < 7 && isxdigit((unsigned char) digits[-1]))
		digits--;
	if (digits > start && digits[-1] == '+')
	{
		width = 7;			/* include the plus sign */
		digits--;
	}
	if (p - digits >= width)
		return false;
	run = digits;
	while (run > start && run[-1] == escape)
		run--;
	return (digits - run) % 2 != 0;
}

static char *
decode_owner_string(const char *str, char escape, int loc,
					ora_core_yyscan_t scanner, OwnerScan *scan)
{
	const char *p = str;
	const char *start = str;
	StringInfoData expanded = {0};
	char	   *decoded;

	while ((p = strstr(p, scan->marker)) != NULL)
	{
		OwnerOccurrence *owner = owner_marker(p, scan);

		if (owner && escape != '\\')
			owner->escapes = lcons_int(escape, owner->escapes);

		if (owner && !owner->format_len && scan->quoted[0] != '"')
		{
			/* Check the expanded prefix: consecutive sites can supply
			 * digits of the same escape. Preserve any custom escaping. */
			if (!expanded.data)
				initStringInfo(&expanded);
			appendBinaryStringInfo(&expanded, start, p - start);
			start = p;
			if (owner_inside_escape(expanded.data, expanded.data + expanded.len,
									escape))
			{
				for (const char *q = scan->quoted; *q; q += pg_mblen(q))
				{
					if (*q == escape)
						appendStringInfoChar(&expanded, escape);
					appendBinaryStringInfo(&expanded, q, pg_mblen(q));
				}
				p += owner_marker_length(p, scan);
				start = p;
				continue;
			}
		}
		p += strlen(scan->marker);
	}
	if (expanded.data)
	{
		appendStringInfoString(&expanded, start);
		str = expanded.data;
	}
	decoded = str_udeescape(str, escape, loc, scanner);
	if (owner_marker_count(decoded, NULL, scan) > owner_marker_count(str, NULL, scan))
		scan->collision = true;
	return decoded;
}

/*
 * Keep the token kind and only the spellings needed for deciding which
 * strings are commands.  Parenthesis links let us skip whole arguments
 * without treating literals in them as independent commands.
 */
typedef struct OwnerToken
{
	int			kind;
	int			mate;
	const char *text;
} OwnerToken;

static void scan_owner_identifiers(const char *sql, OwnerScan *scan, bool procedural);

/* Quoted names are already case-converted by the Oracle scanner. */
static bool
owner_name(const OwnerToken *t, int keyword, const char *name)
{
	return (keyword && t->kind == keyword) ||
		(t->kind == IDENT && strcmp(t->text, name) == 0);
}

/* Return the first token after a built-in text type, or i on mismatch. */
static int
owner_text_type(const OwnerToken *t, int i, int end)
{
	int			start = i;

	if (i + 2 < end && owner_name(&t[i], 0, "pg_catalog") && t[i + 1].kind == '.')
		i += 2;
	return i < end && owner_name(&t[i], TEXT_P, "text") ? i + 1 : start;
}

static int
owner_skip_casts(const OwnerToken *t, int i, int end)
{
	while (i < end && t[i].kind == TYPECAST)
	{
		int			next = owner_text_type(t, i + 1, end);

		if (next == i + 1)
			break;
		i = next;
	}
	return i;
}

/*
 * Find the operand inside a parenthesized expression or CAST(... AS text).
 * Use the same rules in format arguments, declarations and EXECUTE.
 */
static bool
owner_unwrap(const OwnerToken *t, int *first, int *end)
{
	int			i = *first;
	bool		cast = i < *end && t[i].kind == CAST;
	int			close;

	if (cast)
		i++;
	if (i >= *end || t[i].kind != '(' || t[i].mate <= i ||
		t[i].mate >= *end || owner_skip_casts(t, t[i].mate + 1, *end) != *end)
		return false;
	close = t[i].mate;
	if (cast)
	{
		int			as = close - 2;

		if (as > i + 2 && t[as].kind == '.')
			as -= 2;
		if (as <= i || t[as].kind != AS ||
			owner_text_type(t, as + 1, close) != close)
			return false;
		close = as;
	}
	*first = i + 1;
	*end = close;
	return true;
}

/* Accept one atom only, never a subexpression of an unknown call. */
static int
owner_atom(const OwnerToken *t, int first, int end)
{
	while (owner_unwrap(t, &first, &end))
		continue;
	return first < end && owner_skip_casts(t, first + 1, end) == end ? first : -1;
}

static int
owner_arg_end(const OwnerToken *t, int first, int end)
{
	for (int i = first; i < end; i++)
	{
		if (t[i].kind == ',')
			return i;
		if (t[i].kind == '(' && t[i].mate > i && t[i].mate < end)
			i = t[i].mate;
	}
	return end;
}

/*
 * Only rewrite an initializer whose every use is a whole EXECUTE operand.
 * Other reads, reassignment or shadowing make the binding ambiguous.
 */
static const char *
owner_command_variable(const OwnerToken *t, int n, int use)
{
	const char *command = NULL;

	for (int i = 0; i < n; i++)
	{
		int			start;
		int			end;
		int			atom;

		if (i == use || t[i].kind != IDENT || strcmp(t[i].text, t[use].text))
			continue;
		if (command)
		{
			/* Scan the initializer just once, at its first read. */
			if (i < use)
				return NULL;
			start = i;
			while (start > 0 && t[start - 1].kind == '(')
			{
				start--;
				if (start > 0 && t[start - 1].kind == CAST)
					start--;
			}
			if (start == 0 || t[start - 1].kind != EXECUTE)
				return NULL;
			end = start;
			while (end < n && t[end].kind != ';' && t[end].kind != INTO &&
				   t[end].kind != USING && t[end].kind != LOOP_P)
				end++;
			if (owner_atom(t, start, end) != i)
				return NULL;
			continue;
		}
		if (i >= use)
			return NULL;
		start = i + 1;
		if (start < n && owner_name(&t[start], 0, "constant"))
			start++;
		end = owner_text_type(t, start, n);
		if (end == start || end >= n ||
			(t[end].kind != COLON_EQUALS && t[end].kind != '=' && t[end].kind != DEFAULT))
			return NULL;
		start = ++end;
		while (end < use && t[end].kind != ';')
			end++;
		atom = owner_atom(t, start, end);
		if (end == use || atom < 0 || t[atom].kind != SCONST)
			return NULL;
		command = t[atom].text;
	}
	return command;
}

/* Length of a numbered marker in a decoded format string. */
static int
owner_marker_length(const char *p, OwnerScan *scan)
{
	const char *digits;
	Size		n;

	if (strncmp(p, scan->marker, strlen(scan->marker)) != 0)
		return 0;
	digits = p + strlen(scan->marker);
	n = strspn(digits, "0123456789");
	return n > 0 && digits[n] == 'f' ? strlen(scan->marker) + n + 1 : 0;
}

/*
 * Locate a format conversion without evaluating its arguments. Position
 * and indirect width each consume an argument (see text_format). Only the
 * width's position matters here, never its value.
 */
static const char *
owner_format_spec(const char *p, int *argument, const char **flags)
{
	const char *digits = p;
	long		pos = 0;

	p += strspn(p, "0123456789");
	if (p > digits && *p == '$')
	{
		pos = strtol(digits, NULL, 10);
		if (pos <= 0 || pos >= INT_MAX)
			return NULL;
		p++;
	}
	else
		p = digits;
	*flags = p;
	p += strspn(p, "-");
	if (*p == '*')
	{
		digits = ++p;
		p += strspn(p, "0123456789");
		if (p > digits)
		{
			long		widthpos = strtol(digits, NULL, 10);

			if (*p != '$' || widthpos <= 0 || widthpos >= INT_MAX)
				return NULL;
			*argument = widthpos;
			p++;
		}
		if (*argument >= INT_MAX)
			return NULL;
		(*argument)++;
	}
	else
		p += strspn(p, "0123456789");
	if (pos)
		*argument = pos;
	return *p && strchr("sIL", *p) ? p : NULL;
}

static int
owner_conversion_length(const char *p)
{
	const char *flags;
	int			arg = 1;
	const char *type = owner_format_spec(p + 1, &arg, &flags);

	return type && *type == 's' ? type + 1 - p : 0;
}

/* quote_ident and quote_literal each contribute one opaque SQL atom. */
static const char *
owner_quoted_atom(const OwnerToken *t, int i, int end)
{
	if (i + 2 < end && owner_name(&t[i], 0, "pg_catalog") && t[i + 1].kind == '.')
		i += 2;
	if (i + 1 >= end || t[i + 1].kind != '(' || t[i + 1].mate != end - 1)
		return NULL;
	if (owner_name(&t[i], 0, "quote_ident"))
		return " x ";
	if (owner_name(&t[i], 0, "quote_literal"))
		return " 'x' ";
	return NULL;
}

/* Restrict cast recognition to unqualified SQL types and built-in aliases. */
static bool
owner_numeric_type(const OwnerToken *t, int first, int end)
{
	if (end - first == 3 && owner_name(&t[first], 0, "pg_catalog") &&
		t[first + 1].kind == '.')
		first += 2;
	if (first + 1 != end)
		return false;
	return owner_name(&t[first], INT_P, "int4") ||
		owner_name(&t[first], INTEGER, "integer") ||
		owner_name(&t[first], BIGINT, "int8") ||
		owner_name(&t[first], SMALLINT, "int2") ||
		owner_name(&t[first], NUMERIC, "numeric") ||
		t[first].kind == DECIMAL_P;
}

/*
 * Accept numeric literals as %s operands without evaluating SQL. Use
 * decimal text for ICONST (including binary, octal and hex input). A
 * leading sign must stay adjacent to the value, since '-' can start a
 * comment. Never assume the result of a call or a user-defined cast.
 */
static const char *
owner_number(const OwnerToken *t, int i, int end)
{
	bool		negative = false;

	while (i < end)
	{
		if (owner_unwrap(t, &i, &end))
			continue;
		if (i + 2 < end && t[end - 2].kind == TYPECAST &&
			owner_numeric_type(t, end - 1, end))
		{
			end -= 2;
			continue;
		}
		if (i + 4 < end && t[end - 4].kind == TYPECAST &&
			owner_numeric_type(t, end - 3, end))
		{
			end -= 4;
			continue;
		}
		if (i + 5 < end && t[i].kind == CAST && t[i + 1].kind == '(' &&
			t[i + 1].mate == end - 1)
		{
			int			as = end - 3;

			if (t[as].kind == '.')
				as -= 2;
			if (as <= i + 2 || t[as].kind != AS || !owner_numeric_type(t, as + 1, end - 1))
				return NULL;
			i += 2;
			end = as;
			continue;
		}
		if (t[i].kind == '+' || t[i].kind == '-')
		{
			if (t[i++].kind == '-')
				negative = !negative;
			continue;
		}
		break;
	}
	if (i >= end || owner_skip_casts(t, i + 1, end) != end ||
		(t[i].kind != ICONST && t[i].kind != FCONST) || !t[i].text)
		return NULL;
	return negative && strcmp(t[i].text, "0") != 0 ?
		psprintf("-%s", t[i].text) : t[i].text;
}

/*
 * A delimited arithmetic expression on numeric constants can stand in for
 * a number if neither boundary can join an operator or identifier. We only
 * need its lexical class. Never evaluate the expression in the scanner.
 */
static bool
owner_numeric_expression(const OwnerToken *t, int first, int end)
{
	bool		number = false;

	for (int i = first; i < end; i++)
	{
		switch (t[i].kind)
		{
			case ICONST:
			case FCONST:
				number = true;
				break;
			case '(':
			case ')':
			case '+':
			case '-':
			case '*':
			case '/':
			case '%':
				break;
			default:
				return false;
		}
	}
	return number;
}

/* Joining fragments must never create a reference to an unrelated site.
 * Inspect only the bytes that could span this boundary. */
static void
owner_fragment(StringInfo buf, const char *text, int len, OwnerScan *scan)
{
	int			join = buf->len;
	int			width = strlen(scan->marker) - 1;

	appendBinaryStringInfo(buf, text, len);
	if (join && owner_marker_count(buf->data + Max(join - width, 0),
								   buf->data + join + Min(len, width), scan))
		scan->collision = true;
}

/*
 * Only the SQL template of format() is code.  %I and %L yield quoted
 * atoms.  For %s the argument can contain arbitrary SQL, so only inline
 * a known literal.  Never execute a function in the scan pass.
 */
static bool
owner_format(StringInfo buf, const OwnerToken *t, int first, int end,
			 OwnerScan *scan)
{
	int			argument = 1;
	int			fmt = owner_atom(t, first, owner_arg_end(t, first, end));
	Bitmapset  *used = NULL;
	Bitmapset  *inlined = NULL;

	if (fmt < 0 || t[fmt].kind != SCONST)
		return false;
	for (const char *p = t[fmt].text; *p; p++)
	{
		const char *flags;

		if (*p != '%')
		{
			Size		length = strcspn(p, "%");

			owner_fragment(buf, p, length, scan);
			p += length - 1;
			continue;
		}
		if (*++p == '%')
		{
			appendStringInfoChar(buf, *p);
			continue;
		}
		p = owner_format_spec(p, &argument, &flags);
		if (!p || argument >= end - first)
			return false;
		/* One source argument cannot carry distinct rewrites per use. */
		if (bms_is_member(argument, inlined))
			return false;
		if (*p == 'I')
			appendStringInfoString(buf, " x ");
		else if (*p == 'L')
			appendStringInfoString(buf, " 'x' ");
		else if (*p == 's')
		{
			int			arg = first;
			int			argend;
			int			site = owner_marker_length(p + 1, scan);
			const char *value;
			int			len;

			for (int i = 0; i < argument; i++)
			{
				arg = owner_arg_end(t, arg, end);
				if (++arg >= end)
					return false;
			}
			argend = owner_arg_end(t, arg, end);
			value = owner_quoted_atom(t, arg, argend);
			if (!value)
				value = owner_number(t, arg, argend);
			if (!value && (buf->len == 0 || scanner_isspace(buf->data[buf->len - 1])) &&
				(p[site + 1] == '\0' || scanner_isspace(p[site + 1])) &&
				owner_numeric_expression(t, arg, argend))
				value = "0";
			if (value)
			{
				owner_fragment(buf, value, strlen(value), scan);
				p += site;
				used = bms_add_member(used, argument);
				argument++;
				continue;
			}
			arg = owner_atom(t, arg, argend);
			if (arg < 0 || t[arg].kind != SCONST)
				return false;

			/*
			 * With a plain owner argument, mark the conversion rather
			 * than its source.  A positional argument can supply both
			 * literal data and an identifier in the same statement.
			 */
			value = t[arg].text;
			len = *value == '"' ? owner_marker_length(value + 1, scan) : 0;
			if (site && len && value[len + 1] == '"' && value[len + 2] == '\0')
			{
				appendStringInfoChar(buf, '"');
				appendBinaryStringInfo(buf, p + 1, site);
				appendStringInfoChar(buf, '"');
			}
			else
			{
				if (strstr(t[arg].text, scan->marker))
				{
					if (bms_is_member(argument, used))
						return false;
					inlined = bms_add_member(inlined, argument);
				}
				owner_fragment(buf, value, strlen(value), scan);
			}
			p += site;
		}
		else
			return false;
		used = bms_add_member(used, argument);
		argument++;
	}
	return true;
}

/*
 * Build a lexical copy of a complete dynamic command.  This never evaluates
 * PL expressions.  A quoted identifier or literal is one opaque SQL token,
 * so stand-ins suffice for those arguments.  Unknown expressions cannot
 * safely be joined (they may supply part of a string or comment).
 */
static bool
owner_command(StringInfo buf, const OwnerToken *tokens, int n, int first, int end,
			  OwnerScan *scan)
{
	int			i = first;

	check_stack_depth();
	while (i < end)
	{
		int			kind;

		if (i + 3 < end && tokens[i].kind == IDENT &&
			strcmp(tokens[i].text, "pg_catalog") == 0 &&
			tokens[i + 1].kind == '.' && tokens[i + 3].kind == '(')
			i += 2;
		kind = tokens[i].kind;

		if (kind == SCONST)
		{
			const char *value = tokens[i++].text;

			owner_fragment(buf, value, strlen(value), scan);
		}
		else if (kind == '(' || kind == CAST)
		{
			int			open = i + (kind == CAST);
			int			inner = i;
			int			close;

			if (open >= end || tokens[open].kind != '(' ||
				tokens[open].mate <= open || tokens[open].mate >= end)
				return false;
			close = tokens[open].mate + 1;
			if (!owner_unwrap(tokens, &inner, &close) ||
				!owner_command(buf, tokens, n, inner, close, scan))
				return false;
			i = tokens[open].mate + 1;
		}
		else if (i + 1 < end && tokens[i + 1].kind == '(' &&
				 tokens[i + 1].mate > i + 1 && tokens[i + 1].mate < end)
		{
			int			close = tokens[i + 1].mate;

			if (owner_name(&tokens[i], FORMAT, "format"))
			{
				if (!owner_format(buf, tokens, i + 2, close, scan))
					return false;
			}
			else
			{
				const char *value = owner_quoted_atom(tokens, i, close + 1);

				if (!value)
					return false;
				owner_fragment(buf, value, strlen(value), scan);
			}
			i = close + 1;
		}
		else if (kind == IDENT && i == first &&
				 owner_skip_casts(tokens, i + 1, end) == end)
		{
			const char *command = owner_command_variable(tokens, n, i);

			if (!command)
				return false;
			owner_fragment(buf, command, strlen(command), scan);
			i++;
		}
		else
			return false;

		i = owner_skip_casts(tokens, i, end);
		if (i == end)
			return true;
		if (tokens[i].kind != Op || strcmp(tokens[i].text, "||") != 0)
			return false;
		i++;
	}
	return false;
}

/*
 * Routine validation can be deferred and EXECUTE can catch lexical errors.
 * Leave those errors to the normal execution path. Snapshot only the
 * occurrences in this command so a failed scan cannot leak partial edits.
 */
static void
owner_scan_nested(const char *sql, OwnerScan *scan, bool procedural)
{
	typedef struct OwnerSave
	{
		OwnerOccurrence *target;
		OwnerOccurrence original;
	} OwnerSave;

	MemoryContext oldctx = CurrentMemoryContext;
	List	   *volatile saved = NIL;
	const char *p = sql;

	while ((p = strstr(p, scan->marker)) != NULL)
	{
		OwnerOccurrence *owner = owner_marker(p, scan);

		if (owner)
		{
			OwnerSave  *copy = palloc_object(OwnerSave);

			copy->target = owner;
			copy->original = *owner;
			copy->original.escapes = list_copy(owner->escapes);
			saved = lappend(saved, copy);
		}
		p += strlen(scan->marker);
	}
	PG_TRY();
	{
		scan_owner_identifiers(sql, scan, procedural);
	}
	PG_CATCH();
	{
		ListCell   *lc;

		if (geterrcode() != ERRCODE_SYNTAX_ERROR &&
			geterrcode() != ERRCODE_INVALID_ESCAPE_SEQUENCE &&
			geterrcode() != ERRCODE_NONSTANDARD_USE_OF_ESCAPE_CHARACTER)
			PG_RE_THROW();
		MemoryContextSwitchTo(oldctx);
		FlushErrorState();
		foreach(lc, saved)
		{
			OwnerSave  *copy = lfirst(lc);

			*copy->target = copy->original;
		}
	}
	PG_END_TRY();
}

/*
 * Inspect a whole statement before entering a body: LANGUAGE may appear on
 * either side of AS or the DO string.  Do not interpret comments, defaults,
 * non-SQL bodies, format arguments or ordinary string values as SQL.
 */
static void
owner_statement(const OwnerToken *t, int n, int start, int end, bool procedural,
				OwnerScan *scan)
{
	bool		is_do = t[start].kind == DO;
	bool		routine = false;
	const char *language = NULL;
	const char *body = NULL;

	for (int i = start; i < end; i++)
	{
		int			kind = t[i].kind;

		if (kind == '(' && t[i].mate > i && t[i].mate < end)
		{
			i = t[i].mate;
			continue;
		}
		if (t[start].kind == CREATE && (kind == FUNCTION || kind == PROCEDURE))
			routine = true;
		if ((routine || is_do) && kind == LANGUAGE && i + 1 < end)
		{
			i++;
			language = t[i].kind == SQL_P ? "sql" : t[i].text;
			if (!language)
				return;
		}
		else if (kind == SCONST && (is_do || (routine && i > start &&
				 (t[i - 1].kind == AS || t[i - 1].kind == IS))))
			body = t[i].text;
		else if (procedural && kind == EXECUTE)
		{
			int			first = i + 1;
			int			last;
			StringInfoData command;

			if (first < end && t[first].kind == IMMEDIATE)
				first++;
			for (last = first; last < end; last++)
			{
				if (t[last].kind == '(' && t[last].mate > last && t[last].mate < end)
					last = t[last].mate;
				else if (t[last].kind == INTO || t[last].kind == USING ||
						 t[last].kind == LOOP_P)
					break;
			}
			initStringInfo(&command);
			if (owner_command(&command, t, n, first, last, scan) && !scan->collision &&
				strstr(command.data, scan->marker))
				owner_scan_nested(command.data, scan, false);
			pfree(command.data);
			i = last - 1;
		}
	}
	if (body && strstr(body, scan->marker))
	{
		if (!language || strcmp(language, "plpgsql") == 0 ||
			strcmp(language, "plisql") == 0)
			owner_scan_nested(body, scan, true);
		else if (strcmp(language, "sql") == 0)
			owner_scan_nested(body, scan, false);
	}
}

/*
 * Feed the first body token back to the normal Oracle routine lexer.
 * It already knows how to handle declarations, local routines, nested
 * blocks and END IF/LOOP. Leave quoted bodies to the language check.
 */
static void ora_push_back_token(ora_core_yyscan_t yyscanner, int token,
								ora_core_YYSTYPE lval, YYLTYPE lloc, int length);

static bool
owner_routine_header(const OwnerToken *t, int start, int n)
{
	int			i = start + 1;

	if (n <= start + 2 || t[start].kind != CREATE ||
		(t[n - 1].kind != AS && t[n - 1].kind != IS))
		return false;
	if (t[i].kind == OR && t[i + 1].kind == REPLACE)
		i += 2;
	return i < n && (t[i].kind == FUNCTION || t[i].kind == PROCEDURE);
}

static void
scan_owner_identifiers(const char *sql, OwnerScan *scan,
					   bool procedural)
{
	ora_core_yyscan_t scanner;
	ora_base_yy_extra_type extra = {0};
	ora_core_YYSTYPE lookahead = {0};
	YYLTYPE		nextloc;
	int			next;
	int			n = 0;
	int			capacity = 64;
	int			open = -1;
	int			start = 0;
	OwnerToken *tokens;

	check_stack_depth();
	tokens = palloc_array(OwnerToken, capacity);
	scanner = ora_scanner_init(sql, &extra.core_yy_extra, &OraScanKeywords,
							   OraScanKeywordTokens);
	extra.core_yy_extra.escape_string_warning = false;
	extra.max_pushbacks = MAX_PUSHBACKS;
	extra.pushback_token = palloc_array(int, MAX_PUSHBACKS);
	extra.pushback_auxdata = palloc_array(TokenAuxData, MAX_PUSHBACKS);

	next = ora_core_yylex(&lookahead, &nextloc, scanner);
	while (next != 0)
	{
		int			token = next;
		YYLTYPE		loc = nextloc;
		ora_core_YYSTYPE value = lookahead;

		CHECK_FOR_INTERRUPTS();

		/*
		 * Let the normal lexer distinguish anonymous blocks from BEGIN
		 * TRANSACTION and DECLARE CURSOR.  Include the introducer in the
		 * body, but never recapture it during the procedural scan.
		 */
		if (!procedural && n == start && open < 0 &&
			(token == BEGIN_P || token == DECLARE || token == LESS_LESS))
		{
			YYSTYPE		body;

			if (token == BEGIN_P)
				set_oracle_plsql_body(scanner, OraBody_MAYBE_ANONYMOUS_BLOCK_BEGIN);
			else if (token == DECLARE)
				set_oracle_plsql_body(scanner, OraBody_MAYBE_ANONYMOUS_BLOCK_DECLARE);
			else
				set_oracle_plsql_body(scanner, OraBody_ANONYMOUS_BLOCK);
			set_oracle_plsql_bodystart(scanner, loc, token == BEGIN_P ? 1 : 0);
			next = ora_base_yylex(&body, &nextloc, scanner);
			lookahead = body.core_yystype;
			/* The grammar represents a captured block as a DO statement. */
			if (next == SCONST)
				token = DO;
		}
		else if (open < 0 && token != SCONST && token != USCONST && token != ';' &&
				 owner_routine_header(tokens, start, n))
		{
			YYSTYPE		body;

			ora_push_back_token(scanner, token, value, loc, 0);
			set_oracle_plsql_body(scanner, OraBody_FUNC);
			set_oracle_plsql_bodystart(scanner, loc, 0);
			token = ora_base_yylex(&body, &loc, scanner);
			Assert(token == SCONST);
			value = body.core_yystype;
			if (extra.num_pushbacks)
			{
				YYSTYPE		separator;

				next = ora_base_yylex(&separator, &nextloc, scanner);
				Assert(next == ';');
				lookahead = separator.core_yystype;
			}
			else
				next = 0;
		}
		else if (extra.num_pushbacks)
		{
			/* Consume the block separator or DECLARE's cursor lookahead. */
			YYSTYPE		buffered;

			next = ora_base_yylex(&buffered, &nextloc, scanner);
			lookahead = buffered.core_yystype;
		}
		else
			next = ora_core_yylex(&lookahead, &nextloc, scanner);

		/* E strings and continued literals can also synthesize markers. */
		if (token == SCONST && strstr(value.str, scan->marker) &&
			owner_marker_count(value.str, NULL, scan) >
			owner_marker_count(sql + loc, next ? sql + nextloc : NULL, scan))
		{
			scan->collision = true;
			break;
		}

		/* Decode Unicode language names as well as Unicode bodies. */
		if (token == USCONST || token == UIDENT)
		{
			char		escape = '\\';

			if (next == UESCAPE)
			{
				next = ora_core_yylex(&lookahead, &nextloc, scanner);
				if (next != SCONST || strlen(lookahead.str) != 1 ||
					!check_uescapechar(lookahead.str[0]))
					break;		/* leave malformed clauses to the parser */
				escape = lookahead.str[0];
				next = ora_core_yylex(&lookahead, &nextloc, scanner);
			}
			value.str = decode_owner_string(value.str, escape, loc, scanner,
											scan);
			token = token == UIDENT ? IDENT : SCONST;
		}

		if (scan->collision)
			break;

		if (token == IDENT &&
			sql[loc] == '"' &&
			strncmp(sql + loc + 1, scan->marker, strlen(scan->marker)) == 0)
		{
			OwnerOccurrence *owner = owner_marker(sql + loc + 1, scan);

			if (owner)
			{
				owner->identifier = true;
				/* U&"name" uescape would start a Unicode escape clause. */
				owner->alias = (next == UESCAPE);
			}
		}

		if (n == capacity)
		{
			capacity *= 2;
			tokens = repalloc_array(tokens, OwnerToken, capacity);
		}
		tokens[n].kind = token;
		tokens[n].text = (token == IDENT || token == SCONST || token == Op)
			? value.str : NULL;
		if (token == ICONST)
			tokens[n].text = psprintf("%d", value.ival);
		else if (token == FCONST)
		{
			ErrorSaveContext escontext = {T_ErrorSaveContext};
			int64		number = pg_strtoint64_safe(value.str, (Node *) &escontext);

			if (!escontext.error_occurred)
				tokens[n].text = psprintf(INT64_FORMAT, number);
			else if (value.str[strspn(value.str, "0123456789.")] == '\0')
				tokens[n].text = value.str;
		}
		tokens[n].mate = -1;
		if (token == '(')
		{
			tokens[n].mate = open;
			open = n;
		}
		else if (token == ')' && open >= 0)
		{
			int			prev = tokens[open].mate;

			tokens[open].mate = n;
			open = prev;
		}
		n++;
		if (token == ';')
			start = n;
	}
	ora_scanner_finish(scanner);
	start = 0;
	if (scan->collision)
		return;
	for (int i = 0; i <= n; i++)
	{
		if (i == n || tokens[i].kind == ';')
		{
			if (start < i)
				owner_statement(tokens, n, start, i, procedural, scan);
			start = i + 1;
		}
	}
	pfree(tokens);
}

/*
 * Re-encode the entire replacement, including the name and any alias
 * separator, through each enclosing U& string.  An escape may be U, &,
 * S, or a character in the name itself.  Do not rescan the replacement.
 */
static void
append_owner(StringInfo buf, const OwnerOccurrence *owner, const char *quoted,
			 bool guard_case)
{
	StringInfoData part;
	ListCell   *lc;
	StringInfo	dest = buf;

	if (owner->escapes)
	{
		initStringInfo(&part);
		dest = &part;
	}
	if (guard_case && owner->identifier)
		appendStringInfoString(dest, " U&");
	if (owner->format_len)
	{
		const char *flags;
		int			arg = 1;
		const char *type = owner_format_spec(owner->location + 1, &arg, &flags);

		/* Padding between U& and the opening quote would split the token. */
		Assert(type && *type == 's');
		appendBinaryStringInfo(dest, owner->location, flags - owner->location);
		if (flags < type && *flags != '-')
			appendStringInfoChar(dest, '-');
		appendBinaryStringInfo(dest, flags, type + 1 - flags);
	}
	else
		appendStringInfoString(dest, quoted);
	if (guard_case && owner->alias)
		appendStringInfoString(dest, " AS ");
	if (!owner->escapes)
		return;

	foreach(lc, owner->escapes)
	{
		char		escape = lfirst_int(lc);
		char	   *old = part.data;

		initStringInfo(&part);
		for (const char *p = old; *p; p += pg_mblen(p))
		{
			if (*p == escape)
				appendStringInfoChar(&part, escape);
			appendBinaryStringInfo(&part, p, pg_mblen(p));
		}
		pfree(old);
	}
	appendStringInfoString(buf, part.data);
	pfree(part.data);
}

/* Find the next non-overlapping edit site, just as replace_text does. */
static const char *
owner_next_site(const char *p, int *site)
{
	while ((p = strpbrk(p, "@%")) != NULL)
	{
		*site = *p == '%' ? owner_conversion_length(p) : 0;
		if (*site || strncmp(p, OWNER_PLACEHOLDER, strlen(OWNER_PLACEHOLDER)) == 0)
			return p;
		p++;
	}
	return NULL;
}

static void
owner_scan_script(const char *sql, OwnerScan *scan, expand_script_hook_type expand,
				  const void *context)
{
	const char *start = sql;
	StringInfoData buf;
	const char *expanded;
	Datum		script;

	initStringInfo(&buf);
	for (int i = 0; i < scan->count; i++)
	{
		int			site;
		const char *match = owner_next_site(start, &site);

		scan->items[i].location = match;
		scan->items[i].format_len = site;
		appendBinaryStringInfo(&buf, start, match - start);
		if (site)
			appendBinaryStringInfo(&buf, match, site);
		else if (*scan->quoted == '"')
			appendStringInfoChar(&buf, '"');
		appendStringInfo(&buf, "%s%df", scan->marker, i);
		if (!site && *scan->quoted == '"')
			appendStringInfoChar(&buf, '"');
		start = match + (site ? site : strlen(OWNER_PLACEHOLDER));
	}
	appendStringInfoString(&buf, start);

	/* Resolve schema and module placeholders exactly as extension.c will. */
	script = expand(CStringGetTextDatum(buf.data), context);
	expanded = TextDatumGetCString(script);
	if (owner_marker_count(expanded, NULL, scan) > scan->count)
		scan->collision = true;
	else
		scan_owner_identifiers(expanded, scan, false);
}

static Datum
oracle_protect_owner_identifiers(Datum script, const char *quoted, bool guard_case,
								 expand_script_hook_type expand, const void *context)
{
	const char *sql = TextDatumGetCString(script);
	const char *start = sql;
	OwnerScan	state = {0};
	int			site;
	const char *match;
	StringInfoData buf;
	MemoryContext scanctx;
	MemoryContext oldctx;

	if (!strstr(sql, OWNER_PLACEHOLDER))
		return script;
	for (match = sql; (match = owner_next_site(match, &site)) != NULL;
		 match += site ? site : strlen(OWNER_PLACEHOLDER))
		state.count++;
	state.quoted = quoted;
	scanctx = AllocSetContextCreate(CurrentMemoryContext,
									"extension owner scan",
									ALLOCSET_DEFAULT_SIZES);
	oldctx = MemoryContextSwitchTo(scanctx);

	/* A collision invalidates the entire analysis, including nested edits. */
	for (uint32 attempt = 0;; attempt++)
	{
		uint32		hi = pg_prng_uint32(&pg_global_prng_state);
		uint32		lo = pg_prng_uint32(&pg_global_prng_state);

		CHECK_FOR_INTERRUPTS();
#ifdef USE_ASSERT_CHECKING
		/* Exercise the retry path deterministically in 003_superuser_name. */
		if (attempt == 0)
		{
			hi = 0x12345678;
			lo = 0xabcdef01;
		}
#endif
		snprintf(state.marker, sizeof(state.marker), "a%08x%08x", hi, lo + attempt);
		if (strstr(sql, state.marker) || strstr(quoted, state.marker))
			continue;
		state.collision = false;
		state.items = palloc0_array(OwnerOccurrence, state.count);
		owner_scan_script(sql, &state, expand, context);
		if (!state.collision)
			break;
		MemoryContextReset(scanctx);
	}
	MemoryContextSwitchTo(oldctx);
	initStringInfo(&buf);
	for (int i = 0; i < state.count; i++)
	{
		OwnerOccurrence *owner = &state.items[i];

		if (owner->format_len && !(guard_case && owner->identifier))
			continue;
		match = owner->location;
		/*
		 * The site points at the last '%' of the encoded conversion.
		 * append_owner re-encodes that character once per UESCAPE '%'
		 * layer. Consume exactly those copies, leaving any earlier
		 * literal percent signs intact.
		 */
		if (owner->format_len)
		{
			ListCell   *lc;
			ptrdiff_t	width = 1;

			foreach(lc, owner->escapes)
			{
				if (lfirst_int(lc) == '%' && width <= (match - start + 1) / 2)
					width *= 2;
			}
			while (width > 1 && match[-1] == '%')
			{
				match--;
				width--;
			}
		}
		appendBinaryStringInfo(&buf, start, match - start);
		append_owner(&buf, owner, quoted, guard_case);
		start = owner->location + (owner->format_len ? owner->format_len :
								  strlen(OWNER_PLACEHOLDER));
	}
	appendStringInfoString(&buf, start);
	MemoryContextDelete(scanctx);
	return CStringGetTextDatum(buf.data);
}

/*
 * Module load callback
 */
void
_PG_init(void)
{
	prev_raw_parser 			  = ora_raw_parser;
	prev_pg_get_keywords 		  = get_keywords_hook;
	prev_fill_in_contant_lengths  = fill_in_constant_lengths_hook;
	prev_quote_identifier 		  = quote_identifier_hook;
	prev_protect_owner_identifiers = protect_owner_identifiers_hook;

	ora_raw_parser 			  	  = oracle_raw_parser;
	get_keywords_hook 			  = oracle_pg_get_keywords;
	fill_in_constant_lengths_hook = oracle_fill_in_constant_lengths;
	quote_identifier_hook		  = oracle_quote_identifier;
	protect_owner_identifiers_hook = oracle_protect_owner_identifiers;
}

/*
 * Module unload callback
 */
void
_PG_fini(void)
{
	ora_raw_parser 			  = prev_raw_parser;
	get_keywords_hook 			  = prev_pg_get_keywords;
	fill_in_constant_lengths_hook = prev_fill_in_contant_lengths;
	quote_identifier_hook		  = prev_quote_identifier;
	protect_owner_identifiers_hook = prev_protect_owner_identifiers;
}

/*
 * comp_location: comparator for qsorting LocationLen structs by location
 */
static int
oracle_comp_location(const void *a, const void *b)
{
	int			l = ((const LocationLen *) a)->location;
	int			r = ((const LocationLen *) b)->location;

	if (l < r)
		return -1;
	else if (l > r)
		return +1;
	else
		return 0;
}

/*
 * oracle_raw_parser
 *		Given a query in string form, do lexical and grammatical analysis.
 *
 * Returns a list of raw (un-analyzed) parse trees.  The contents of the
 * list have the form required by the specified RawParseMode.
 */

static List *
oracle_raw_parser(const char *str, RawParseMode mode)
{
	ora_core_yyscan_t yyscanner;
	ora_base_yy_extra_type yyextra;
	int			yyresult;

	/* initialize the flex scanner */
	yyscanner = ora_scanner_init(str, &yyextra.core_yy_extra,
							 &OraScanKeywords, OraScanKeywordTokens);

	yyextra.max_pushbacks = MAX_PUSHBACKS;
	yyextra.pushback_token = palloc(sizeof(int)* MAX_PUSHBACKS);
	yyextra.pushback_auxdata = palloc(sizeof(TokenAuxData)* MAX_PUSHBACKS);
	yyextra.num_pushbacks = 0;
	yyextra.loc_pushback = 0;
	yyextra.lookahead_end = NULL;
	yyextra.insert_target_state = ORA_INSERT_TARGET_NONE;

	set_oracle_plsql_body(yyscanner, OraBody_UNKOWN);


	/* base_yylex() only needs us to initialize the lookahead token, if any */
	if (mode != RAW_PARSE_DEFAULT)
	{
		/* this array is indexed by RawParseMode enum */
		static const int mode_token[] = {
			[RAW_PARSE_DEFAULT] = 0,
			[RAW_PARSE_TYPE_NAME] = MODE_TYPE_NAME,
			[RAW_PARSE_PLPGSQL_EXPR] = MODE_PLPGSQL_EXPR,
			[RAW_PARSE_PLPGSQL_ASSIGN1] = MODE_PLPGSQL_ASSIGN1,
			[RAW_PARSE_PLPGSQL_ASSIGN2] = MODE_PLPGSQL_ASSIGN2,
			[RAW_PARSE_PLPGSQL_ASSIGN3] = MODE_PLPGSQL_ASSIGN3,
			[RAW_PARSE_PLISQL_EXPR] = MODE_PLISQL_EXPR,
			[RAW_PARSE_PLISQL_ASSIGN1] = MODE_PLISQL_ASSIGN1,
			[RAW_PARSE_PLISQL_ASSIGN2] = MODE_PLISQL_ASSIGN2,
			[RAW_PARSE_PLISQL_ASSIGN3] = MODE_PLISQL_ASSIGN3,
		};

		TokenAuxData auxdata;

		auxdata.lval.core_yystype.str = " ";	/* token value doesn't matter, no one uses it */
		auxdata.lloc = 0;
		auxdata.leng = 1;
		yyextra.pushback_token[yyextra.num_pushbacks] = mode_token[mode];
		yyextra.pushback_auxdata[yyextra.num_pushbacks] = auxdata;
		yyextra.num_pushbacks++;
	}

	/* initialize the bison parser */
	ora_parser_init(&yyextra);

	/* Parse! */
	yyresult = ora_base_yyparse(yyscanner);

	/* Clean up (release memory) */
	ora_scanner_finish(yyscanner);

	pfree(yyextra.pushback_token);
	pfree(yyextra.pushback_auxdata);

	if (yyresult)				/* error */
		return NIL;

	calculate_oraparamnumbers(yyextra.parsetree);

	return yyextra.parsetree;
}

/*
 * Push a token into cache arrays using the token number and TokenAuxData.
 */
static void
push_back_token(ora_core_yyscan_t yyscanner,  int token, TokenAuxData *auxdata)
{
	ora_base_yy_extra_type *yyextra = pg_yyget_extra(yyscanner);

	/* ensure enough space */
	if (yyextra->num_pushbacks >= yyextra->max_pushbacks)
	{
		yyextra->max_pushbacks = yyextra->max_pushbacks * 2;
		yyextra->pushback_token = repalloc(yyextra->pushback_token, sizeof(int) * yyextra->max_pushbacks);
		yyextra->pushback_auxdata = repalloc(yyextra->pushback_auxdata, sizeof(TokenAuxData)* yyextra->max_pushbacks);

	}

	yyextra->pushback_token[yyextra->num_pushbacks] = token;
	yyextra->pushback_auxdata[yyextra->num_pushbacks] = *auxdata;
	yyextra->num_pushbacks++;
}

/*
 * Push a token into cache arrays using yylval, yylloc and token number.
 */
static void
ora_push_back_token(ora_core_yyscan_t yyscanner, int token, ora_core_YYSTYPE lval, YYLTYPE lloc, int length)
{
	TokenAuxData auxdata;

	auxdata.lval.core_yystype = lval;
	auxdata.lloc = lloc;
	auxdata.leng = length;
	push_back_token(yyscanner, token, &auxdata);
}

static void
forward_token(ora_core_yyscan_t yyscanner, int token, TokenAuxData *auxdata)
{
	ora_base_yy_extra_type *yyextra = pg_yyget_extra(yyscanner);

	if (yyextra->loc_pushback >= yyextra->num_pushbacks)
	{
		push_back_token(yyscanner, token, auxdata);
	}
	else
	{
		Assert(yyextra->loc_pushback > 0);

		yyextra->pushback_token[yyextra->loc_pushback-1] = token;
		yyextra->pushback_auxdata[yyextra->loc_pushback-1] = *auxdata;
		yyextra->loc_pushback--;
	}
}

/* Get next token using ora_core_yylex() */
static int
ora_internal_yylex(ora_core_yyscan_t yyscanner, YYLTYPE *llocp, TokenAuxData *auxdata)
{

	ora_base_yy_extra_type *yyextra = pg_yyget_extra(yyscanner);
	int			token;
	const char *yytext;

	token = ora_core_yylex(&auxdata->lval.core_yystype,
		llocp,
		yyscanner);
	auxdata->lloc = *llocp;

	/* remember the length of yytext before it gets changed */
	yytext = yyextra->core_yy_extra.scanbuf + auxdata->lloc;
	auxdata->leng = strlen(yytext);

	return token;
}

/*
 * Get next token directly from the cache when cache array
 * in yyextra is available, otherwise call ora_core_yylex()
 * to get the next token.
 */
static int
internal_yylex(ora_core_yyscan_t yyscanner, YYLTYPE *llocp, TokenAuxData *auxdata)
{
	ora_base_yy_extra_type *yyextra = pg_yyget_extra(yyscanner);
	int token;

	/* get token from cache arrays */
	if (yyextra->loc_pushback < yyextra->num_pushbacks)
	{
		token = yyextra->pushback_token[yyextra->loc_pushback];
		*auxdata = yyextra->pushback_auxdata[yyextra->loc_pushback];
		yyextra->loc_pushback++;
		*llocp = auxdata->lloc;

		/* If this is the last token in the cache array, reset it */
		if (yyextra->loc_pushback >= yyextra->num_pushbacks)
		{
			yyextra->loc_pushback = 0;
			yyextra->num_pushbacks = 0;
		}
	}
	else
	{
		token = ora_internal_yylex(yyscanner, llocp, auxdata);
	}

	return token;
}

static bool
token_is_col_id(int token)
{
	int	i = 0;

	if (token == IDENT)
		return true;

	/* Get the subscript of token in the keyword array */
	for (i = 0; i < OraScanKeywords.num_keywords; i++)
	{
		if (OraScanKeywordTokens[i] == token)
			break;
	}

	if (i < OraScanKeywords.num_keywords &&
		(OraScanKeywordCategories[i]== UNRESERVED_KEYWORD ||
		OraScanKeywordCategories[i]== COL_NAME_KEYWORD))
		return true;
	return false;
}

/* Recognize a bare alias only after the name of an INSERT target. */
static int
insert_target_token(ora_base_yy_extra_type *yyextra, int token, YYSTYPE *lvalp)
{
	switch (yyextra->insert_target_state)
	{
		case ORA_INSERT_TARGET_NONE:
			break;
		case ORA_INSERT_TARGET_NAME:
			yyextra->insert_target_state = ORA_INSERT_TARGET_AFTER_NAME;
			break;
		case ORA_INSERT_TARGET_AFTER_NAME:
			if (token == '.')
			{
				yyextra->insert_target_state = ORA_INSERT_TARGET_NAME;
				break;
			}
			yyextra->insert_target_state = ORA_INSERT_TARGET_NONE;

			/* These tokens begin clauses that can follow a target name. */
			if (token == VALUES || token == '(' || token == SELECT ||
				token == AS || token == OVERRIDING)
				break;

			if (token_is_col_id(token))
			{
				if (token != IDENT)
					lvalp->str = pstrdup(lvalp->keyword);
				return INSERT_TARGET_ALIAS;
			}
			break;
	}
	return token;
}


/*
 * Intermediate filter between parser and core lexer (core_yylex in scan.l).
 *
 * This filter is needed because in some cases the standard SQL grammar
 * requires more than one token lookahead.  We reduce these cases to one-token
 * lookahead by replacing tokens here, in order to keep the grammar LALR(1).
 *
 * Using a filter is simpler than trying to recognize multiword tokens
 * directly in scan.l, because we'd have to allow for comments between the
 * words.  Furthermore it's not clear how to do that without re-introducing
 * scanner backtrack, which would cost more performance than this filter
 * layer does.
 *
 * We also use this filter to convert UIDENT and USCONST sequences into
 * plain IDENT and SCONST tokens.  While that could be handled by additional
 * productions in the main grammar, it's more efficient to do it like this.
 *
 * The filter also provides a convenient place to translate between
 * the core_YYSTYPE and YYSTYPE representations (which are really the
 * same thing anyway, but notationally they're different).
 */
int
ora_base_yylex(YYSTYPE *lvalp, YYLTYPE *llocp, ora_core_yyscan_t yyscanner)
{
	ora_base_yy_extra_type *yyextra = pg_yyget_extra(yyscanner);
	int			cur_token;
	int			next_token;
	int			cur_token_length;
	YYLTYPE		cur_yylloc;

	TokenAuxData aux1;

	/* Get next token --- we might already have it */
	cur_token = internal_yylex(yyscanner, llocp, &aux1);

	lvalp->core_yystype = aux1.lval.core_yystype;

	if (yyextra->lookahead_end)
	{
		*(yyextra->lookahead_end) = yyextra->lookahead_hold_char;
		yyextra->lookahead_end = NULL;
	}

	if (yyextra->body_style == OraBody_MAYBE_ANONYMOUS_BLOCK_BEGIN)
	{
		/* If it is the beginning of BEGIN, maybe it is a Transaction or routine_body of function */
		if (cur_token != WORK &&
			cur_token != TRANSACTION &&
			cur_token != ATOMIC &&
			cur_token != ';' &&
			cur_token != ISOLATION &&
			cur_token != READ &&
			cur_token != DEFERRABLE &&
			cur_token != NOT &&
			cur_token != 0)
		{
			yyextra->body_style = OraBody_ANONYMOUS_BLOCK;
		}
	}

	else if (yyextra->body_style == OraBody_MAYBE_ANONYMOUS_BLOCK_DECLARE)
	{
		/* If it is the beginning of DECLARE, maybe the transaction defines a cursor */
		int	token = cur_token;
		bool is_def_cursor_stmt = false;

		if (token_is_col_id(cur_token))
		{
			bool has_cursor = false;

			token = ora_internal_yylex(yyscanner, llocp, &aux1);
			push_back_token(yyscanner, token, &aux1);

			is_def_cursor_stmt = false;
			while (token != 0 && token != ';')
			{
				/*
				 * support anonymous block.
				 * In the PLSQL, the cursor declare must be 'CURSOR ...',
				 * not '... CURSOR ...'.
				 *
				 * PLSQL supports "type xxx is ref cursor" grammer
				 * so we check the last token is ref or not.
				 * declare cursor doesn't support ref for the cursor name.
				 *
				 * Inline function supports cursor
				 * we know it is the cursor of SQL, if the next token
				 * is WITH or FOR or WITHOUT. see details for ora_gram.y about
				 * declare cursor stmt.
				 */
				if (token == CURSOR)
					has_cursor = true;

				token = ora_internal_yylex(yyscanner, llocp, &aux1);
				push_back_token(yyscanner, token, &aux1);

				if (has_cursor &&
					(token == WITH ||
					token == FOR ||
					token == WITHOUT))
				{
					is_def_cursor_stmt = true;
					break;
				}
				else if (has_cursor)
					break;
			}
		}

		if (!is_def_cursor_stmt)
		{
			yyextra->body_style = OraBody_ANONYMOUS_BLOCK;
		}
	}

	if ((yyextra->body_style == OraBody_FUNC && cur_token != SCONST) ||
		(yyextra->body_style == OraBody_ANONYMOUS_BLOCK))
	{
		int beginpos = yyextra->body_start;
		int blocklevel = yyextra->body_level;
		bool found_begin = false;
		bool found_foreign_begin = false;
		int subproc_define_level = 0;

		/*
		 * Stored routine bodies start after IS or AS.  Skip whitespace
		 * up to the first comment or token, which keeps leading comments
		 * without changing the stored source of comment-free bodies.
		 */
		if (yyextra->body_style == OraBody_FUNC && beginpos >= 0)
		{
			const char *scanbuf = yyextra->core_yy_extra.scanbuf;

			while (beginpos < *llocp && scanner_isspace(scanbuf[beginpos]))
				beginpos++;
		}

		if (blocklevel > 0)
		{
			found_begin = true;
			found_foreign_begin = true;
		}

		while (cur_token != 0)
		{
			if (beginpos < 0)
				beginpos = *llocp;

			if (cur_token == FUNCTION || cur_token == PROCEDURE)
			{
				while (true)
				{
					cur_token = internal_yylex(yyscanner, llocp, &aux1);

					if (cur_token == IS || cur_token == AS)
					{
						subproc_define_level++;
						break;
					}
					if (cur_token == ';' || cur_token == 0)
						break;
				}
			}
			while (cur_token == BEGIN_P)
			{
				cur_token = internal_yylex(yyscanner, llocp, &aux1);
				if (cur_token != ';' && cur_token != '(')
				{
					blocklevel++;
					found_begin = true;
					if (subproc_define_level == 0)
						found_foreign_begin = true;
				}
			}

			if (found_begin)
			{
				if (cur_token == CASE)
				{
					blocklevel++;
				}
				else if (cur_token == END_P)
				{
					if (blocklevel > 0)
					{
						cur_token = internal_yylex(yyscanner, llocp, &aux1);
						if (cur_token == ';')
						{
							blocklevel--;
						}
						else if (cur_token == 0)
						{
							blocklevel--;
							break;
						}
						else if (cur_token != LOOP_P && cur_token != IF_P)
						{
							blocklevel--;
						}
				}

				if (blocklevel == 0)
				{
						if (found_foreign_begin && subproc_define_level == 0)
							break;
						else if (subproc_define_level > 0)
							subproc_define_level--;
					}
				}
			}

			cur_token = internal_yylex(yyscanner, llocp, &aux1);
		}

		if ((cur_token == ';' && blocklevel == 0 &&
			subproc_define_level == 0) ||
			(cur_token == 0 && blocklevel > 0))
		{
			aux1.lval.str = ";";
			ora_push_back_token(yyscanner, ';', aux1.lval.core_yystype, aux1.lloc, 1);

			/* Now revert the un-truncation of the current token */
			yyextra->lookahead_end = yyextra->core_yy_extra.scanbuf +
				aux1.lloc;
			yyextra->lookahead_hold_char = *(yyextra->lookahead_end);
			*(yyextra->lookahead_end) = '\0';
		}

		lvalp->core_yystype.str = pstrdup(yyextra->core_yy_extra.scanbuf + beginpos);
		*llocp = beginpos;
		cur_token = SCONST;
	}

	else if ((yyextra->body_style == OraBody_PACKAGE ||
		yyextra->body_style == OraBody_PACKAGEBODY ||
		yyextra->body_style == OraBody_TYPEBODY) &&
			cur_token != SCONST)
	{
		int beginpos = yyextra->body_start;
		int blocklevel = yyextra->body_level;
		bool found_end = false;
		int sub_proc_level = 0;

		while (cur_token != 0)
		{
			if (beginpos < 0)
				beginpos = *llocp;

			if ((yyextra->body_style == OraBody_PACKAGEBODY ||
				yyextra->body_style == OraBody_TYPEBODY) &&
				(cur_token == FUNCTION || cur_token == PROCEDURE))
			{
				while(true)
				{
					cur_token = internal_yylex(yyscanner, llocp, &aux1);

					if (cur_token == IS || cur_token == AS)
					{
						sub_proc_level++;
						break;
					}
					if (cur_token == ';' || cur_token == 0)
						break;
				}
			}

			while (cur_token == BEGIN_P)
			{
				cur_token = internal_yylex(yyscanner, llocp, &aux1);
				if (cur_token != ';' && cur_token != '(')
				{
					blocklevel++;
				}
			}

			if (cur_token == CASE)
			{
				blocklevel++;
			}
			else if (cur_token == END_P)
			{
				if (blocklevel > 0)
				{
					cur_token = internal_yylex(yyscanner, llocp, &aux1);
					if (cur_token == ';')
					{
						blocklevel--;
					}
					else if (cur_token == 0)
					{
						blocklevel--;
						break;
					}
					else if (cur_token != LOOP_P && cur_token != IF_P)
					{
						blocklevel--;
					}

					/*
					 * package body may have init block
					 */
					if ((yyextra->body_style == OraBody_PACKAGEBODY ||
						yyextra->body_style == OraBody_TYPEBODY) &&
						blocklevel == 0)
					{
						if (sub_proc_level > 0)
							sub_proc_level--;
						else
							found_end = true;
					}
				}
				else
					found_end = true;
			}
			if (blocklevel == 0 && found_end && cur_token == ';')
			{
				break;
			}

			cur_token = internal_yylex(yyscanner, llocp, &aux1);
		}

		if ((cur_token == ';'  && blocklevel == 0) ||
			(cur_token == 0    && blocklevel > 0))
		{
			aux1.lval.str = ";";
			ora_push_back_token(yyscanner, ';', aux1.lval.core_yystype,
				aux1.lloc, 1);


			/* Now revert the un-truncation of the current token */
			yyextra->lookahead_end = yyextra->core_yy_extra.scanbuf +
				aux1.lloc;
			yyextra->lookahead_hold_char = *(yyextra->lookahead_end);
			*(yyextra->lookahead_end) = '\0';
		}

		lvalp->core_yystype.str = pstrdup(yyextra->core_yy_extra.scanbuf + beginpos);
		*llocp = beginpos;
		cur_token = SCONST;
	}

	set_oracle_plsql_body(yyscanner, OraBody_UNKOWN);

	/* Keep a target name and its alias separate from multiword tokens. */
	if (yyextra->insert_target_state != ORA_INSERT_TARGET_NONE && cur_token != UIDENT)
	{
		bool		in_target_name = yyextra->insert_target_state == ORA_INSERT_TARGET_NAME;

		cur_token = insert_target_token(yyextra, cur_token, lvalp);
		if (in_target_name || cur_token == INSERT_TARGET_ALIAS)
			return cur_token;
	}

	/*
	 * If this token isn't one that requires lookahead, just return it.  If it
	 * does, determine the token length.  (We could get that via strlen(), but
	 * since we have such a small set of possibilities, hardwiring seems
	 * feasible and more efficient --- at least for the fixed-length cases.)
	 */
	switch (cur_token)
	{
		case FORMAT:
			cur_token_length = 6;
			break;
		case NOT:
			cur_token_length = 3;
			break;
		case NULLS_P:
			cur_token_length = 5;
			break;
		case WITH:
			cur_token_length = 4;
			break;
		case UIDENT:
		case USCONST:
			cur_token_length = strlen(yyextra->core_yy_extra.scanbuf + *llocp);
			break;
		case WITHOUT:
			cur_token_length = 7;
			break;
		case LONG_P:
			cur_token_length = 4;
			break;
		case PACKAGE:
			cur_token_length = 7;
			break;
		case TYPE_P:
			cur_token_length = 4;
			break;
		case REF_P:
			cur_token_length = 3;
			break;
		case MEMBER:
			cur_token_length = 6;
			break;
		case CONSTRUCTOR:
			cur_token_length = 11;
			break;
		case STATIC_P:
			cur_token_length = 6;
			break;
		case '(':
			cur_token_length = 1;
			break;
		default:
			return cur_token;
	}

	/*
	 * Identify end+1 of current token.  core_yylex() has temporarily stored a
	 * '\0' here, and will undo that when we call it again.  We need to redo
	 * it to fully revert the lookahead call for error reporting purposes.
	 */
	yyextra->lookahead_end = yyextra->core_yy_extra.scanbuf +
		*llocp + cur_token_length;
	Assert(*(yyextra->lookahead_end) == '\0');

	/*
	 * Save and restore *llocp around the call.  It might look like we could
	 * avoid this by just passing &lookahead_yylloc to core_yylex(), but that
	 * does not work because flex actually holds onto the last-passed pointer
	 * internally, and will use that for error reporting.  We need any error
	 * reports to point to the current token, not the next one.
	 */
	cur_yylloc = aux1.lloc;

	/* Get next token, saving outputs into lookahead variables */
	next_token = internal_yylex(yyscanner, llocp, &aux1);
	forward_token(yyscanner, next_token, &aux1);

	*llocp = cur_yylloc;

	/* Now revert the un-truncation of the current token */
	yyextra->lookahead_hold_char = *(yyextra->lookahead_end);
	*(yyextra->lookahead_end) = '\0';

	yyextra->have_lookahead = true;

	/* Replace cur_token if needed, based on lookahead */
	switch (cur_token)
	{
		case FORMAT:
			/* Replace FORMAT by FORMAT_LA if it's followed by JSON */
			switch (next_token)
			{
				case JSON:
					cur_token = FORMAT_LA;
					break;
			}
			break;

		case NOT:
			/* Replace NOT by NOT_LA if it's followed by BETWEEN, IN, etc */
			switch (next_token)
			{
				case BETWEEN:
				case IN_P:
				case LIKE:
				case ILIKE:
				case SIMILAR:
					cur_token = NOT_LA;
					break;
			}
			break;

		case NULLS_P:
			/* Replace NULLS_P by NULLS_LA if it's followed by FIRST or LAST */
			switch (next_token)
			{
				case FIRST_P:
				case LAST_P:
					cur_token = NULLS_LA;
					break;
			}
			break;

		case PACKAGE:
			/* Replace PACKAGE by PACKAGE_BODY if it's followed by BODY */
			if (next_token == BODY)
				cur_token = PACKAGE_BODY;
			break;

		case TYPE_P:
			/* Replace TYPE by TYPE_BODY if it's followed by BODY. */
			if (next_token == BODY)
				cur_token = TYPE_BODY;
			break;

		case REF_P:
			/* A REF declaration starts with a (possibly quoted) type name. */
			if (next_token == IDENT)
				cur_token = REF_LA;
			break;

		case MEMBER:
			/* Distinguish an object method prefix from an identifier. */
			if (next_token == FUNCTION || next_token == PROCEDURE)
				cur_token = MEMBER_LA;
			break;

		case CONSTRUCTOR:
			if (next_token == FUNCTION)
				cur_token = CONSTRUCTOR_LA;
			break;

		case STATIC_P:
			if (next_token == FUNCTION || next_token == PROCEDURE)
				cur_token = STATIC_LA;
			break;

		case WITH:
			/* Replace WITH by WITH_LA if it's followed by TIME or ORDINALITY */
			switch (next_token)
			{
				case TIME:
				case ORDINALITY:
					cur_token = WITH_LA;
					break;
				case LOCAL:	
					{
						/*
						 * Get third token, if it is TIME return WITH_LA
						 * otherwise return WITH.
						 */
						next_token = ora_internal_yylex(yyscanner, llocp, &aux1);
						push_back_token(yyscanner, next_token, &aux1);

						if (next_token == TIME)
							cur_token = WITH_LA;
					}
					break;
			}
			break;

		case WITHOUT:
			/* Replace WITHOUT by WITHOUT_LA if it's followed by TIME */
			switch (next_token)
			{
				case TIME:
					cur_token = WITHOUT_LA;
					break;
			}
			break;

		case LONG_P:
			switch (next_token)
				{
				case RAW_P:
					yyextra->loc_pushback++;	/* eat RAW_P token */
					cur_token = LONG_RAW;
					break;
				}
			break;

		case UIDENT:
		case USCONST:
			/* Look ahead for UESCAPE */
			if (next_token == UESCAPE)
			{
				/* Yup, so get third token, which had better be SCONST */
				const char *escstr;

				/* Un-truncate current token so errors point to third token */
				*(yyextra->lookahead_end) = yyextra->lookahead_hold_char;

				/* Get third token using ora_core_yylex() and don't push it into cache arrays */
				next_token = ora_internal_yylex(yyscanner, llocp, &aux1);

				/* If we throw error here, it will point to third token */
				if (next_token != SCONST)
					ora_scanner_yyerror("UESCAPE must be followed by a simple string literal",
									yyscanner);

				escstr = aux1.lval.str;
				if (strlen(escstr) != 1 || !check_uescapechar(escstr[0]))
					ora_scanner_yyerror("invalid Unicode escape character",
									yyscanner);

				/* Apply Unicode conversion */
				lvalp->core_yystype.str =
					str_udeescape(lvalp->core_yystype.str,
								  escstr[0],
								  *llocp,
								  yyscanner);

				/*
				 * We don't need to revert the un-truncation of UESCAPE.  What
				 * we do want to do is  eat one-token within cache array, thereby
				 * consuming all three tokens.
				 */
				yyextra->loc_pushback++;
			}
			else
			{
				/* No UESCAPE, so convert using default escape character */
				lvalp->core_yystype.str =
					str_udeescape(lvalp->core_yystype.str,
								  '\\',
								  *llocp,
								  yyscanner);
			}

			if (cur_token == UIDENT)
			{
				/* It's an identifier, so truncate as appropriate */
				truncate_identifier(lvalp->core_yystype.str,
									strlen(lvalp->core_yystype.str),
									true);
				cur_token = IDENT;
			}
			else if (cur_token == USCONST)
			{
				cur_token = SCONST;
			}
			break;

		case '(':
			/*
			 * Combine the three tokens "(" "+" ")" into one ORAJOINOPR token
			 * (the Oracle outer join operator).  Whitespace and comments may
			 * appear between them, which is why this is done here with
			 * lookahead rather than as a scanner rule.
			 */
			if (next_token == '+')
			{
				/* fetch the third token directly (not via the cache) */
				next_token = ora_internal_yylex(yyscanner, llocp, &aux1);
				if (next_token == ')')
				{
					cur_token = ORAJOINOPR;
					/*
					 * Consume the cached '+'; the ')' just fetched is
					 * simply dropped.  lookahead_end / lookahead_hold_char
					 * were already set up for '(' by the common lookahead
					 * code above and still point one past '(' with the real
					 * character saved, so leave them alone -- recomputing
					 * lookahead_hold_char here would capture the scanner's
					 * temporary '\0' after ')' instead of the real byte.
					 */
					yyextra->loc_pushback++;
				}
				else
				{
					/* not "(+)": keep '(', replay the cached '+' then this token */
					push_back_token(yyscanner, next_token, &aux1);
				}

				/*
				 * ora_internal_yylex() above moved *llocp to the third
				 * token; restore it to '(' so this token is reported at the
				 * right position (matching the matched and unmatched cases).
				 */
				*llocp = cur_yylloc;
			}
			break;
	}

	return insert_target_token(yyextra, cur_token, lvalp);
}

/*
 * Sets the current syntax type.
 */
void set_oracle_plsql_body(ora_core_yyscan_t yyscanner, OraBodyStyle body_style)
{

	ora_base_yy_extra_type *yyextra = pg_yyget_extra(yyscanner);
	yyextra->body_style = body_style;

	set_oracle_plsql_bodystart(yyscanner, -1, 0);
}

/*
 * Sets the current syntax position.
 */
void set_oracle_plsql_bodystart(ora_core_yyscan_t yyscanner, int body_start, int body_level)
{

	ora_base_yy_extra_type *yyextra = pg_yyget_extra(yyscanner);
	yyextra->body_start = body_start;
	yyextra->body_level = body_level;
}

/* convert hex digit (caller should have verified that) to value */
static unsigned int
hexval(unsigned char c)
{
	if (c >= '0' && c <= '9')
		return c - '0';
	if (c >= 'a' && c <= 'f')
		return c - 'a' + 0xA;
	if (c >= 'A' && c <= 'F')
		return c - 'A' + 0xA;
	elog(ERROR, "invalid hexadecimal digit");
	return 0;					/* not reached */
}

/* is Unicode code point acceptable? */
static void
check_unicode_value(pg_wchar c)
{
	if (!is_valid_unicode_codepoint(c))
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("invalid Unicode escape value")));
}

/* is 'escape' acceptable as Unicode escape character (UESCAPE syntax) ? */
static bool
check_uescapechar(unsigned char escape)
{
	if (isxdigit(escape)
		|| escape == '+'
		|| escape == '\''
		|| escape == '"'
		|| scanner_isspace(escape))
		return false;
	else
		return true;
}

/*
 * Process Unicode escapes in "str", producing a palloc'd plain string
 *
 * escape: the escape character to use
 * position: start position of U&'' or U&"" string token
 * yyscanner: context information needed for error reports
 */
static char *
str_udeescape(const char *str, char escape,
			  int position, ora_core_yyscan_t yyscanner)
{
	const char *in;
	char	   *new,
			   *out;
	size_t		new_len;
	pg_wchar	pair_first = 0;
	OraScannerCallbackState scbstate;

	/*
	 * Guesstimate that result will be no longer than input, but allow enough
	 * padding for Unicode conversion.
	 */
	new_len = strlen(str) + MAX_UNICODE_EQUIVALENT_STRING + 1;
	new = palloc(new_len);

	in = str;
	out = new;
	while (*in)
	{
		/* Enlarge string if needed */
		size_t		out_dist = out - new;

		if (out_dist > new_len - (MAX_UNICODE_EQUIVALENT_STRING + 1))
		{
			new_len *= 2;
			new = repalloc(new, new_len);
			out = new + out_dist;
		}

		if (in[0] == escape)
		{
			/*
			 * Any errors reported while processing this escape sequence will
			 * have an error cursor pointing at the escape.
			 */
			ora_setup_scanner_errposition_callback(&scbstate, yyscanner,
											   in - str + position + 3);	/* 3 for U&" */
			if (in[1] == escape)
			{
				if (pair_first)
					goto invalid_pair;
				*out++ = escape;
				in += 2;
			}
			else if (isxdigit((unsigned char) in[1]) &&
					 isxdigit((unsigned char) in[2]) &&
					 isxdigit((unsigned char) in[3]) &&
					 isxdigit((unsigned char) in[4]))
			{
				pg_wchar	unicode;

				unicode = (hexval(in[1]) << 12) +
					(hexval(in[2]) << 8) +
					(hexval(in[3]) << 4) +
					hexval(in[4]);
				check_unicode_value(unicode);
				if (pair_first)
				{
					if (is_utf16_surrogate_second(unicode))
					{
						unicode = surrogate_pair_to_codepoint(pair_first, unicode);
						pair_first = 0;
					}
					else
						goto invalid_pair;
				}
				else if (is_utf16_surrogate_second(unicode))
					goto invalid_pair;

				if (is_utf16_surrogate_first(unicode))
					pair_first = unicode;
				else
				{
					pg_unicode_to_server(unicode, (unsigned char *) out);
					out += strlen(out);
				}
				in += 5;
			}
			else if (in[1] == '+' &&
					 isxdigit((unsigned char) in[2]) &&
					 isxdigit((unsigned char) in[3]) &&
					 isxdigit((unsigned char) in[4]) &&
					 isxdigit((unsigned char) in[5]) &&
					 isxdigit((unsigned char) in[6]) &&
					 isxdigit((unsigned char) in[7]))
			{
				pg_wchar	unicode;

				unicode = (hexval(in[2]) << 20) +
					(hexval(in[3]) << 16) +
					(hexval(in[4]) << 12) +
					(hexval(in[5]) << 8) +
					(hexval(in[6]) << 4) +
					hexval(in[7]);
				check_unicode_value(unicode);
				if (pair_first)
				{
					if (is_utf16_surrogate_second(unicode))
					{
						unicode = surrogate_pair_to_codepoint(pair_first, unicode);
						pair_first = 0;
					}
					else
						goto invalid_pair;
				}
				else if (is_utf16_surrogate_second(unicode))
					goto invalid_pair;

				if (is_utf16_surrogate_first(unicode))
					pair_first = unicode;
				else
				{
					pg_unicode_to_server(unicode, (unsigned char *) out);
					out += strlen(out);
				}
				in += 8;
			}
			else
				ereport(ERROR,
						(errcode(ERRCODE_SYNTAX_ERROR),
						 errmsg("invalid Unicode escape"),
						 errhint("Unicode escapes must be \\XXXX or \\+XXXXXX.")));

			ora_cancel_scanner_errposition_callback(&scbstate);
		}
		else
		{
			if (pair_first)
				goto invalid_pair;

			*out++ = *in++;
		}
	}

	/* unfinished surrogate pair? */
	if (pair_first)
		goto invalid_pair;

	*out = '\0';
	return new;

	/*
	 * We might get here with the error callback active, or not.  Call
	 * scanner_errposition to make sure an error cursor appears; if the
	 * callback is active, this is duplicative but harmless.
	 */
invalid_pair:
	ereport(ERROR,
			(errcode(ERRCODE_SYNTAX_ERROR),
			 errmsg("invalid Unicode surrogate pair"),
			 ora_scanner_errposition(in - str + position + 3,	/* 3 for U&" */
								 yyscanner)));
	return NULL;				/* keep compiler quiet */
}

static Datum
oracle_pg_get_keywords(PG_FUNCTION_ARGS)
{
	FuncCallContext *funcctx;

	if (SRF_IS_FIRSTCALL())
	{
		MemoryContext oldcontext;
		TupleDesc	tupdesc;

		funcctx = SRF_FIRSTCALL_INIT();
		oldcontext = MemoryContextSwitchTo(funcctx->multi_call_memory_ctx);

		tupdesc = CreateTemplateTupleDesc(3);
		TupleDescInitEntry(tupdesc, (AttrNumber) 1, "word",
						   TEXTOID, -1, 0);
		TupleDescInitEntry(tupdesc, (AttrNumber) 2, "catcode",
						   CHAROID, -1, 0);
		TupleDescInitEntry(tupdesc, (AttrNumber) 3, "catdesc",
						   TEXTOID, -1, 0);

		TupleDescFinalize(tupdesc);
		funcctx->attinmeta = TupleDescGetAttInMetadata(tupdesc);

		MemoryContextSwitchTo(oldcontext);
	}

	funcctx = SRF_PERCALL_SETUP();

	if (funcctx->call_cntr < OraScanKeywords.num_keywords)
	{
		char	   *values[3];
		HeapTuple	tuple;

		/* cast-away-const is ugly but alternatives aren't much better */
		values[0] = unconstify(char *,
							   GetScanKeyword(funcctx->call_cntr,
											  &OraScanKeywords));

		switch (OraScanKeywordCategories[funcctx->call_cntr])
		{
			case UNRESERVED_KEYWORD:
				values[1] = "U";
				values[2] = _("unreserved");
				break;
			case COL_NAME_KEYWORD:
				values[1] = "C";
				values[2] = _("unreserved (cannot be function or type name)");
				break;
			case TYPE_FUNC_NAME_KEYWORD:
				values[1] = "T";
				values[2] = _("reserved (can be function or type name)");
				break;
			case RESERVED_KEYWORD:
				values[1] = "R";
				values[2] = _("reserved");
				break;
			default:			/* shouldn't be possible */
				values[1] = NULL;
				values[2] = NULL;
				break;
		}

		tuple = BuildTupleFromCStrings(funcctx->attinmeta, values);

		SRF_RETURN_NEXT(funcctx, HeapTupleGetDatum(tuple));
	}

	SRF_RETURN_DONE(funcctx);
}

static void
oracle_fill_in_constant_lengths(void *jjstate, const char *query,
						 int query_loc)
{
	JumbleState	*jstate;
	LocationLen *locs;
	ora_core_yyscan_t yyscanner;
	ora_core_yy_extra_type yyextra;
	ora_core_YYSTYPE yylval;
	YYLTYPE		yylloc;
	int			last_loc = -1;
	int			i;

	/*
	 * Sort the records by location so that we can process them in order while
	 * scanning the query text.
	 */
	jstate = (JumbleState *)jjstate;
	if (jstate->clocations_count > 1)
		qsort(jstate->clocations, jstate->clocations_count,
			  sizeof(LocationLen), oracle_comp_location);
	locs = jstate->clocations;

	/* initialize the flex scanner --- should match oracle_raw_parser() */
	yyscanner = ora_scanner_init(query,
							 &yyextra,
							 &OraScanKeywords,
							 OraScanKeywordTokens);

	/* we don't want to re-emit any escape string warnings */
	yyextra.escape_string_warning = false;

	/* Search for each constant, in sequence */
	for (i = 0; i < jstate->clocations_count; i++)
	{
		int			loc = locs[i].location;
		int			tok;

		/* Adjust recorded location if we're dealing with partial string */
		loc -= query_loc;

		Assert(loc >= 0);

		if (locs[i].squashed)
			continue;			/* squashable list, ignore */
		
		if (loc <= last_loc)
			continue;			/* Duplicate constant, ignore */

		/* Lex tokens until we find the desired constant */
		for (;;)
		{
			tok = ora_core_yylex(&yylval, &yylloc, yyscanner);

			/* We should not hit end-of-string, but if we do, behave sanely */
			if (tok == 0)
				break;			/* out of inner for-loop */

			/*
			 * We should find the token position exactly, but if we somehow
			 * run past it, work with that.
			 */
			if (yylloc >= loc)
			{
				if (query[loc] == '-')
				{
					/*
					 * It's a negative value - this is the one and only case
					 * where we replace more than a single token.
					 *
					 * Do not compensate for the core system's special-case
					 * adjustment of location to that of the leading '-'
					 * operator in the event of a negative constant.  It is
					 * also useful for our purposes to start from the minus
					 * symbol.  In this way, queries like "select * from foo
					 * where bar = 1" and "select * from foo where bar = -2"
					 * will have identical normalized query strings.
					 */
					tok = ora_core_yylex(&yylval, &yylloc, yyscanner);
					if (tok == 0)
						break;	/* out of inner for-loop */
				}

				/*
				 * We now rely on the assumption that flex has placed a zero
				 * byte after the text of the current token in scanbuf.
				 */
				locs[i].length = strlen(yyextra.scanbuf + loc);
				break;			/* out of inner for-loop */
			}
		}

		/* If we hit end-of-string, give up, leaving remaining lengths -1 */
		if (tok == 0)
			break;

		last_loc = loc;
	}

	ora_scanner_finish(yyscanner);
}

static const char *
oracle_quote_identifier(const char *ident)
{
	/*
	 * Can avoid quoting if ident starts with a lowercase letter or underscore
	 * and contains only lowercase letters, digits, underscores, and the
	 * special characters # and $ (for Oracle compatibility), *and* is not any
	 * SQL keyword.  Otherwise, supply quotes.
	 */
	int			nquotes = 0;
	bool		safe;
	const char *ptr;
	char	   *result;
	char	   *optr;

	/*
	 * would like to use <ctype.h> macros here, but they might yield unwanted
	 * locale-specific results...
	 */
	safe = ((ident[0] >= 'a' && ident[0] <= 'z') || ident[0] == '_');

	for (ptr = ident; *ptr; ptr++)
	{
		char		ch = *ptr;

		if ((ch >= 'a' && ch <= 'z') ||
			(ch >= '0' && ch <= '9') ||
			(ch == '_') ||
			(ch == '#') ||
			(ch == '$'))
		{
			/* okay */
		}
		else
		{
			safe = false;
			if (ch == '"')
				nquotes++;
		}
	}

	if (quote_all_identifiers)
		safe = false;

	if (safe)
	{
		/*
		 * Check for keyword.  We quote keywords except for unreserved ones.
		 * (In some cases we could avoid quoting a col_name or type_func_name
		 * keyword, but it seems much harder than it's worth to tell that.)
		 *
		 * Note: ScanKeywordLookup() does case-insensitive comparison, but
		 * that's fine, since we already know we have all-lower-case.
		 */
		int			kwnum = ScanKeywordLookup(ident, &OraScanKeywords);

		if (kwnum >= 0 && OraScanKeywordCategories[kwnum] != UNRESERVED_KEYWORD)
			safe = false;
	}

	if (safe)
		return ident;			/* no change needed */

	result = (char *) palloc(strlen(ident) + nquotes + 2 + 1);

	optr = result;
	*optr++ = '"';
	for (ptr = ident; *ptr; ptr++)
	{
		char		ch = *ptr;

		if (ch == '"')
			*optr++ = '"';
		*optr++ = ch;
	}
	*optr++ = '"';
	*optr = '\0';

	return result;
}
