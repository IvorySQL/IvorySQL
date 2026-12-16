/*-------------------------------------------------------------------------
 *
 * psqlscan_int.h
 *	  lexical scanner internal declarations
 *
 * This file declares the PsqlScanStateData structure used by psqlscan.l
 * and shared by other lexers compatible with it, such as psqlscanslash.l.
 *
 * One difficult aspect of this code is that we need to work in multibyte
 * encodings that are not ASCII-safe.  A "safe" encoding is one in which each
 * byte of a multibyte character has the high bit set (it's >= 0x80).  Since
 * all our lexing rules treat all high-bit-set characters alike, we don't
 * really need to care whether such a byte is part of a sequence or not.
 * In an "unsafe" encoding, we still expect the first byte of a multibyte
 * sequence to be >= 0x80, but later bytes might not be.  If we scan such
 * a sequence as-is, the lexing rules could easily be fooled into matching
 * such bytes to ordinary ASCII characters.  Our solution for this is to
 * substitute 0xFF for each non-first byte within the data presented to flex.
 * The flex rules will then pass the FF's through unmolested.  The
 * psqlscan_emit() subroutine is responsible for looking back to the original
 * string and replacing FF's with the corresponding original bytes.
 *
 * Another interesting thing we do here is scan different parts of the same
 * input with physically separate flex lexers (ie, lexers written in separate
 * .l files).  We can get away with this because the only part of the
 * persistent state of a flex lexer that depends on its parsing rule tables
 * is the start state number, which is easy enough to manage --- usually,
 * in fact, we just need to set it to INITIAL when changing lexers.  But to
 * make that work at all, we must use re-entrant lexers, so that all the
 * relevant state is in the yyscan_t attached to the PsqlScanState;
 * if we were using lexers with separate static state we would soon end up
 * with dangling buffer pointers in one or the other.  Also note that this
 * is unlikely to work very nicely if the lexers aren't all built with the
 * same flex version, or if they don't use the same flex options.
 *
 *
 * Portions Copyright (c) 1996-2026, PostgreSQL Global Development Group
 * Portions Copyright (c) 1994, Regents of the University of California
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * src/include/fe_utils/psqlscan_int.h
 *
 *-------------------------------------------------------------------------
 */
#ifndef PSQLSCAN_INT_H
#define PSQLSCAN_INT_H

#include "fe_utils/psqlscan.h"
#include "mb/pg_wchar.h"
#include "oracle_fe_utils/ora_psqlscan.h"

/*
 * These are just to allow this file to be compilable standalone for header
 * validity checking; in actual use, this file should always be included
 * from the body of a flex file, where these symbols are already defined.
 */
typedef struct yy_buffer_state *YY_BUFFER_STATE;
typedef void *yyscan_t;

/*
 * We use a stack of flex buffers to handle substitution of psql variables.
 * Each stacked buffer contains the as-yet-unread text from one psql variable.
 * When we pop the stack all the way, we resume reading from the outer buffer
 * identified by scanbufhandle.
 */
typedef struct StackElem
{
	YY_BUFFER_STATE buf;		/* flex input control structure */
	char	   *bufstring;		/* data actually being scanned by flex */
	char	   *origstring;		/* copy of original data, if needed */
	char	   *varname;		/* name of variable providing data, or NULL */
	struct StackElem *next;
} StackElem;

typedef enum PLSQL_endSymbolState
{
  END_SYMBOL_INVALID,
  END_SYMBOL_SEMICOLON,		/* It only makes sense if the end exists */
  END_SYMBOL_SLASH
} PLSQL_endSymbolState;

/*
 * Oracle SQL*Plus Client Command Types
 */
typedef enum psqlplus_cmd_type
{
	PSQLPLUS_CMD_VARIABLE,		/* VARIABLE command */
	PSQLPLUS_CMD_EXECUTE,		/* EXECUTE command */
	PSQLPLUS_CMD_PRINT,			/* PRINT command */
	PSQLPLUS_CMD_COLINVISIBLE
} psqlplus_cmd_type;

/*
 * Bind Variable Data Type Information
 */
typedef struct BindVarType
{
	char	*name;		/* name of datatype */
	int32	oid;		/* oid of datatype */
	int32	typmod;		/* length with header */
} BindVarType;

/*
 * Generic SQL*Plus Command Node Base Structure
 */
typedef struct psqlplus_cmd
{
	psqlplus_cmd_type	cmd_type; /* Type of the SQL*Plus command */
} psqlplus_cmd;

/*
 * SQL*Plus VARIABLE Command Node
 *
 * Represents the parsing result of a VARIABLE command, which can be:
 * - Declaration: VARIABLE <name> <type>
 * - Assignment: VARIABLE <name> <type> = <value>
 * - Listing: VARIABLE [<name>]
 */
typedef struct psqlplus_cmd_var
{
	psqlplus_cmd_type	cmd_type;
	char				*var_name;	/* bind variable name */
	BindVarType			*vartype;	/* bind variable datatype */
	bool				list_bind_var;
	bool				assign_bind_var;

	/*
	 * Starting from oracle 12c, an initial value can
	 * be specified when creating a bind variable.
	 *
	 * This is a syntax-specified variable value that
	 * may not be an acceptable valid value.Therefore,
	 * we must interact with the server and perform a
	 * legality check of the initial value.
	 *
	 * If miss_termination_quote is true, we don't need
	 * to perform an interaction with the server.
	 *
	 * init_value is used to save the initial value of the
	 * bind variable or the new value in assignment statement.
	 */
	bool				miss_termination_quote;
	bool				initial_nonnull_value;
	char				*init_value;
} psqlplus_cmd_var;

/* Data fields of the PRINT list structure */
typedef struct print_item
{
	char	*bv_name;			/* name of bind var */
	bool	valid;				/* is it a legal name */
} print_item;

/* PRINT list structure */
typedef struct print_list
{
	print_item	**items;	/* array of print_item* */
	int			length;		/* # of items */
} print_list;

/*
 * PRINT command node
 */
typedef struct psqlplus_cmd_print
{
	psqlplus_cmd_type	cmd_type;
	print_list			*print_items;	/* if NULL print all bind variables */
} psqlplus_cmd_print;

/*
 * EXECUTE command node
 */
typedef struct psqlplus_cmd_execute
{
	psqlplus_cmd_type	cmd_type;
	char				*plisqlstmts;	/* plisql statements text */
} psqlplus_cmd_execute;

typedef struct psqlplus_cmd_colinvisible
{
	psqlplus_cmd_type	cmd_type;
	bool				enabled;
} psqlplus_cmd_colinvisible;

/*
 * All working state of the lexer must be stored in PsqlScanStateData
 * between calls.  This allows us to have multiple open lexer operations,
 * which is needed for nested include files.  The lexer itself is not
 * recursive, but it must be re-entrant.
 */
typedef struct PsqlScanStateData
{
	yyscan_t	scanner;		/* Flex's state for this PsqlScanState */

	PQExpBuffer output_buf;		/* current output buffer */

	StackElem  *buffer_stack;	/* stack of variable expansion buffers */

	/*
	 * These variables always refer to the outer buffer, never to any stacked
	 * variable-expansion buffer.
	 */
	YY_BUFFER_STATE scanbufhandle;
	char	   *scanbuf;		/* start of outer-level input buffer */
	const char *scanline;		/* current input line at outer level */

	/* safe_encoding, curline, refline are used by emit() to replace FFs */
	int			encoding;		/* encoding being used now */
	bool		safe_encoding;	/* is current encoding "safe"? */
	bool		std_strings;	/* are string literals standard? */
	const char *curline;		/* actual flex input string for cur buf */
	const char *refline;		/* original data for cur buffer */

	/* status for psql_scan_get_location() */
	int			cur_line_no;	/* current line#, or 0 if no yylex done */
	const char *cur_line_ptr;	/* points into cur_line_no'th line in scanbuf */

	/*
	 * All this state lives across successive input lines, until explicitly
	 * reset by psql_scan_reset.  start_state is adopted by yylex() on entry,
	 * and updated with its finishing state on exit.
	 */
	int			postion_len;	/* record the postion of the first symmetric char */
	int			start_state;	/* yylex's starting/finishing state */
	int			state_before_str_stop;	/* start cond. before end quote */
	int			paren_depth;	/* depth of nesting in parentheses */
	int			xcdepth;		/* depth of nesting in slash-star comments */
	char	   *dolqstart;		/* current $foo$ quote start string */

	/*
	 * State to track boundaries of BEGIN ... END blocks in function
	 * definitions, so that semicolons do not send query too early.
	 */
	int			begin_depth;	/* depth of begin/end pairs */
	bool		cancel_semicolon_terminator; /* not send command when semicolon found */

	/*
	 * State to track boundaries of Oracle ANONYMOUS BLOCK.
	 * Case 1: Statements starting with << ident >> is Oracle anonymous block.
	 */
	int 		token_count;			/* # of tokens, not blank or newline since start of statement */
	bool		anonymous_label_start;	/* T if the first token is "<<" */
	bool		anonymous_label_ident;	/* T if the second token is an identifier */
	bool		anonymous_label_end;	/* T if the third token is ">>" */
	bool		xcstate;				/* T If a C-style comment is being parsed */

	/*
	 * Case 2: DECLARE BEGIN ... END is Oracle anonymous block sytax.
	 * DECLARE can also be a PostgreSQL cursor declaration statement, we need to distinguish it.
	 */
	bool		maybe_anonymous_declare_start;	/* T if the first token is DECLARE */
	int 		token_cursor_idx; 			/* the position of keyword CURSOR in SQL statement */

	/*
	 * Case 3: DECLARE BEGIN ... END is Oracle anonymous block sytax.
	 * BEGIN can also be a PostgreSQL transaction statement.
	 */
	bool		maybe_anonymous_begin_start;	/* T if the first token is BEGIN */
	int			init_idents_count;	/* # identifiers since start of statement */
	char		init_idents[5]; /* records the first few identifiers */
	int			sub_idents_count;	/* # identifiers since start of a CREATE
									 * SCHEMA element */
	char		sub_idents[4];	/* records the first few of those identifiers */

	/*
	 * Callback functions provided by the program making use of the lexer,
	 * plus a void* callback passthrough argument.
	 */
	const PsqlScanCallbacks *callbacks;
	const Ora_psqlScanCallbacks *oracallbacks;
	void	   *cb_passthrough;

	/* Used to handle function/procedure that does not end properly */
	PLSQL_endSymbolState ora_plsql_expect_end_symbol;

	/*
	 * literalbuf is used to accumulate literal values when multiple rules are
	 * needed to parse a single literal.  Call startlit() to reset buffer to
	 * empty, addlit() to add text.  NOTE: the string in literalbuf is NOT
	 * necessarily null-terminated, but there always IS room to add a trailing
	 * null at offset literallen.  We store a null only when we need it.
	 */
	char	   *literalbuf;		/* palloc'd expandable buffer */
	int			literallen;		/* actual current string length */
	int			literalalloc;	/* current allocated buffer size */

	bool			is_sqlplus_cmd;	/* T if is a psqlplus command */
	psqlplus_cmd	*psqlpluscmd;
} PsqlScanStateData;

/*
 * GB18030 is a server encoding in IvorySQL, but a two-byte character can
 * end with an ASCII backslash and a four-byte one contains ASCII digits.
 * Both SQL scanners and their slash-command lexers need the masked buffer.
 */
static inline bool
psqlscan_encoding_is_safe(int encoding)
{
	return encoding != PG_GB18030 && pg_valid_server_encoding_id(encoding);
}

/*
 * Preserve offsets into the original string for token extraction.  Mask
 * only verified characters, so a malformed or truncated sequence cannot
 * hide syntax immediately following it.
 */
static inline void
psqlscan_copy_input(PsqlScanState state, char *dest, const char *src, int len)
{
	int			i = 0;

	if (state->safe_encoding)
	{
		memcpy(dest, src, len);
		return;
	}

	while (i < len)
	{
		int			width = 1;

		if (IS_HIGHBIT_SET(src[i]))
			width = pg_encoding_verifymbchar(state->encoding, src + i, len - i);

		dest[i] = src[i];
		i++;
		while (--width > 0)
			dest[i++] = (char) 0xFF;
	}
}

/* The original token has the same length but need not be NUL-terminated. */
static inline const char *
psqlscan_token_source(PsqlScanState state, const char *token)
{
	if (state->safe_encoding)
		return token;
	return state->refline + (token - state->curline);
}

/* Different tags can have identical first bytes and masked trailing bytes. */
static inline bool
psqlscan_matches_dolq(PsqlScanState state, const char *token, int len)
{
	return strlen(state->dolqstart) == len &&
		memcmp(psqlscan_token_source(state, token), state->dolqstart, len) == 0;
}


/*
 * Functions exported by psqlscan.l, but only meant for use within
 * compatible lexers.
 */
extern void psqlscan_push_new_buffer(PsqlScanState state,
									 const char *newstr, const char *varname);
extern void psqlscan_pop_buffer_stack(PsqlScanState state);
extern void psqlscan_select_top_buffer(PsqlScanState state);
extern bool psqlscan_var_is_current_source(PsqlScanState state,
										   const char *varname);
extern YY_BUFFER_STATE psqlscan_prepare_buffer(PsqlScanState state,
											   const char *txt, int len,
											   char **txtcopy);
extern void psqlscan_emit(PsqlScanState state, const char *txt, int len);
extern char *psqlscan_extract_substring(PsqlScanState state,
										const char *txt, int len);
extern void psqlscan_escape_variable(PsqlScanState state,
									 const char *txt, int len,
									 PsqlScanQuoteType quote);
extern void psqlscan_test_variable(PsqlScanState state,
								   const char *txt, int len);

/*
 * for oracle parser
 */
extern void ora_psqlscan_push_new_buffer(PsqlScanState state, const char *newstr,
								 const char *varname);
extern void ora_psqlscan_pop_buffer_stack(PsqlScanState state);
extern void ora_psqlscan_select_top_buffer(PsqlScanState state);
extern bool ora_psqlscan_var_is_current_source(PsqlScanState state, const char *varname);
extern YY_BUFFER_STATE ora_psqlscan_prepare_buffer(PsqlScanState state, const char *txt, int len,
								 char **txtcopy);
extern void ora_psqlscan_emit(PsqlScanState state, const char *txt, int len);
extern char * ora_psqlscan_extract_substring(PsqlScanState state, const char *txt, int len);
extern void ora_psqlscan_escape_variable(PsqlScanState state, const char *txt, int len,
							 Ora_psqlScanQuoteType quote);
extern void ora_psqlscan_test_variable(PsqlScanState state, const char *txt, int len);

#endif							/* PSQLSCAN_INT_H */
