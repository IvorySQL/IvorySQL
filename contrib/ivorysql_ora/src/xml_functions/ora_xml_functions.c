/*-------------------------------------------------------------------------------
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
 * File: ora_xml_functions.c
 *
 * Abstract:
 * 		This file implements the C functions that support the XML SQL functions
 *
 * Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * Identification:
 *		contrib/ivorysql_ora/src/xml_functions/ora_xml_functions.c
 *
 *-------------------------------------------------------------------------------
 */
#include "postgres.h"

#include <ctype.h>
#include <math.h>
#include "fmgr.h"
#include "access/htup_details.h"
#include "catalog/pg_type.h"
#include "funcapi.h"
#include "common/string.h"
#include "libpq/pqformat.h"
#include "nodes/nodeFuncs.h"
#include "nodes/supportnodes.h"
#include "optimizer/optimizer.h"
#include "port/pg_bitutils.h"
#include "utils/array.h"
#include "utils/arrayaccess.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/fmgroids.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/selfuncs.h"
#include "utils/typcache.h"
#include "access/table.h"
#include "catalog/namespace.h"
#include "catalog/pg_class.h"
#include "commands/dbcommands.h"
#include "executor/spi.h"
#include "executor/tablefunc.h"
#include "lib/stringinfo.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "nodes/execnodes.h"
#include "utils/date.h"
#include "utils/datetime.h"
#include "utils/rel.h"
#include "utils/syscache.h"
#include "utils/xml.h"
#include "utils/varlena.h"

#include "../include/ivorysql_ora.h"

#ifdef USE_LIBXML
#include <libxml/chvalid.h>
#include <libxml/parser.h>
#include <libxml/parserInternals.h>
#include <libxml/tree.h>
#include <libxml/uri.h>
#include <libxml/xmlerror.h>
#include <libxml/xmlversion.h>
#include <libxml/xmlwriter.h>
#include <libxml/xpath.h>
#include <libxml/xpathInternals.h>
#endif

/*
 * Local definitions
 */
#define IS_STR_XMLNS(str) ((str != NULL) && (str[0] == 'x') && \
	(str[1] == 'm') && (str[2] == 'l') && (str[3] == 'n') && \
	(str[4] == 's') && (str[5] == ':'))

#define NO_XML_SUPPORT() \
	ereport(ERROR, \
			(errcode(ERRCODE_FEATURE_NOT_SUPPORTED), \
			 errmsg("unsupported XML feature"), \
			 errdetail("This functionality requires the server to be built with libxml support."), \
			 errhint("You need to rebuild PostgreSQL using %s.", "--with-libxml")))

PgXmlErrorContext *ivy_xml_parser_init(PgXmlStrictness strictness);

#ifdef USE_LIBXML
typedef struct xpath_ws
{
	xmlDocPtr			doc;
	xmlXPathContextPtr 	xpathctx;
	xmlXPathCompExprPtr xpathcomp;
	xmlXPathObjectPtr 	xpathobj;
	List	   *detached;		/* nodes removed by UPDATEXML */
} xpath_ws;
#endif

/*
 * ----------------------------------------------------------------------------
 *	Helper Function declarations
 * ----------------------------------------------------------------------------
 */
#ifdef USE_LIBXML
static text *rv_newline(text *tv);
static char *left_trim(char *str);
static char *right_trim(char *str);
static char *ivy_trim(char *str);
static char *ivy_escape_xml(const char *str);
static xmltype *ivy_stringinfo_to_xmltype(StringInfo buf);
static void cleanup_ws(xpath_ws *ws);
static xmlXPathObjectPtr ivy_xml_xpath(xpath_ws *ws, text *xpath_expr_text, xmltype *data, char *namespace);
static xmlXPathObjectPtr ivy_xml_xpath2(xpath_ws *ws, text *xpath_expr_text, xmlDocPtr doc, char *namespace);
static void init_ws_doc(xpath_ws *ws, xmltype *data);
static void register_ns_from_csting(xmlXPathContextPtr xpathCtx, char* nsList);
static int ivy_xpathobjnode_nr(xmlXPathObjectPtr xpathobj);
static char *ivy_xmlnode_getcontent(xmlNodePtr cur);
static char *ivy_xml_xpathobjtostring(xmlXPathObjectPtr xpathobj);
static text *ivy_xml_xmlnode2xmltype(xmlNodePtr cur);
static xmltype *ivy_xml_xpathobjtoxmltype(xmlXPathObjectPtr xpathobj);
static void ivy_xml_delenode(xmlXPathObjectPtr xpathobj);
static void ivy_xml_addchildnode(xmlXPathObjectPtr xpathobj, xmlNodePtr cnode);
static void ivy_xml_addprevsiblingnode(xmlXPathObjectPtr xpathobj, const xmlChar* new_node);
static void ivy_xml_addnextsiblingnode(xmlXPathObjectPtr xpathobj, const xmlChar* new_node);
static text *updatexml_utf8(text *value);
static xmlChar *ivy_xmlCharStrndup(const char *str, size_t len);
#endif

#ifdef USE_LIBXML

static bool 
ivy_xml_has_element_child(xmlNodePtr node) 
{
	xmlNodePtr	child;   

	for (child = node ? node->children : NULL; child != NULL; child = child->next)
	{
		if (child->type == XML_ELEMENT_NODE)
			return true;
	}

	return false;
}

/*
 * Initialize for xml parsing.
 *
 * As with the underlying pg_xml_init function, calls to this MUST be followed
 * by a PG_TRY block that guarantees that pg_xml_done is called.
 */
PgXmlErrorContext *
ivy_xml_parser_init(PgXmlStrictness strictness)
{
	PgXmlErrorContext *xmlerrcxt;

	/* Set up error handling (we share the core's error handler) */
	xmlerrcxt = pg_xml_init(strictness);

	/* Note: we're assuming an elog cannot be thrown by the following calls */

	/* Initialize libxml */
	xmlInitParser();

	xmlSubstituteEntitiesDefault(1);
	xmlLoadExtDtdDefaultValue = 1;

	return xmlerrcxt;
}

/* Release a pair's XPath result before any nodes it can still reference. */
static void
cleanup_xpath(xpath_ws * ws)
{
	ListCell   *lc;

	if (ws->xpathobj)
		xmlXPathFreeObject(ws->xpathobj);
	ws->xpathobj = NULL;
	if (ws->xpathcomp)
		xmlXPathFreeCompExpr(ws->xpathcomp);
	ws->xpathcomp = NULL;
	if (ws->xpathctx)
		xmlXPathFreeContext(ws->xpathctx);
	ws->xpathctx = NULL;

	foreach(lc, ws->detached)
		xmlFreeNode((xmlNodePtr) lfirst(lc));
	list_free(ws->detached);
	ws->detached = NIL;
}

static void
cleanup_ws(xpath_ws * ws)
{
	cleanup_xpath(ws);
	if (ws->doc)
		xmlFreeDoc(ws->doc);
	ws->doc = NULL;
}

/*
 * ivy_xml_xpath
 *	build the xpath and return the xpath object
 */
static xmlXPathObjectPtr
ivy_xml_xpath(xpath_ws *ws, text *xpath_expr_text, xmltype *data, char *namespace)
{
	PgXmlErrorContext *xmlerrcxt;
	char	   *datastr;
	int32		len;
	int32		xpath_len;
	xmlChar    *string;
	xmlChar    *xpath_expr;

	ws->doc = NULL;
	ws->xpathcomp = NULL;
	ws->xpathctx = NULL;
	ws->xpathobj = NULL;
	ws->detached = NIL;

	datastr = VARDATA(data);
	len = VARSIZE(data) - VARHDRSZ;
	xpath_len = VARSIZE_ANY_EXHDR(xpath_expr_text);
	if (xpath_len == 0)
		ereport(ERROR, (errcode(ERRCODE_DATA_EXCEPTION),
				 errmsg("empty XPath expression")));

	string = ivy_xmlCharStrndup(datastr, len);
	xpath_expr = ivy_xmlCharStrndup(VARDATA_ANY(xpath_expr_text), xpath_len);

	xmlerrcxt = ivy_xml_parser_init(PG_XML_STRICTNESS_LEGACY);

	PG_TRY();
	{
		ws->doc = xmlReadMemory((const char *)string, len, NULL, NULL, XML_PARSE_NOBLANKS); /* Bug#Z202 */
		if (ws->doc != NULL)
		{
			ws->xpathctx = xmlXPathNewContext(ws->doc);
			if (ws->xpathctx == NULL)
				ereport(ERROR,(errcode(ERRCODE_OUT_OF_MEMORY),
						errmsg("could not allocate XPath context")));
			ws->xpathctx->node = (xmlNodePtr)ws->doc;

			/* register namespaces, if any */
			if (namespace)
				register_ns_from_csting(ws->xpathctx, namespace);

			ws->xpathcomp = xmlXPathCompile(xpath_expr);
			if (ws->xpathcomp == NULL)
				ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR),
						errmsg("invalid XPath expression")));

			ws->xpathobj = xmlXPathCompiledEval(ws->xpathcomp, ws->xpathctx);
			if (ws->xpathobj == NULL)
				ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR),
						errmsg("could not create XPath object")));
		}
		else
			ereport(ERROR,(errcode(ERRCODE_INVALID_XML_DOCUMENT),
					errmsg("could not parse XML document")));
	}
	PG_CATCH();
	{
		cleanup_ws(ws);
		pg_xml_done(xmlerrcxt, true);
		PG_RE_THROW();
	}
	PG_END_TRY();

	if (ws->xpathobj == NULL)
		cleanup_ws(ws);

	pg_xml_done(xmlerrcxt, false);

	return ws->xpathobj;
}

static void
init_ws_doc(xpath_ws *ws, xmltype *data)
{
	PgXmlErrorContext *xmlerrcxt;
	char	   *datastr;
	xmlChar    *string;
	int32		len;

	ws->doc = NULL;
	ws->xpathcomp = NULL;
	ws->xpathctx = NULL;
	ws->xpathobj = NULL;
	ws->detached = NIL;

	datastr = VARDATA(data);
	len = VARSIZE(data) - VARHDRSZ;
	string = ivy_xmlCharStrndup(datastr, len);

	xmlerrcxt = ivy_xml_parser_init(PG_XML_STRICTNESS_LEGACY);

	PG_TRY();
	{
		/* Only SQL_ASCII still contains the original document bytes. */
		ws->doc = xmlReadMemory((const char *) string, len, NULL,
								GetDatabaseEncoding() == PG_SQL_ASCII ? NULL : "UTF-8",
								XML_PARSE_NOBLANKS);
		if (ws->doc == NULL)
			ereport(ERROR,(errcode(ERRCODE_INVALID_XML_DOCUMENT),
					errmsg("could not parse XML document")));
	}
	PG_CATCH();
	{
		cleanup_ws(ws);
		pg_xml_done(xmlerrcxt, true);
		PG_RE_THROW();
	}
	PG_END_TRY();

	pg_xml_done(xmlerrcxt, false);
}

static xmlXPathObjectPtr
ivy_xml_xpath2(xpath_ws *ws, text *xpath_expr_text, xmlDocPtr doc, char *namespace)
{
	PgXmlErrorContext *xmlerrcxt;
	int32		xpath_len;
	xmlChar    *xpath_expr = NULL;

	xpath_len = VARSIZE_ANY_EXHDR(xpath_expr_text);
	if (xpath_len == 0)
		ereport(ERROR, (errcode(ERRCODE_DATA_EXCEPTION),
				 errmsg("empty XPath expression")));
	xpath_expr = ivy_xmlCharStrndup(VARDATA_ANY(xpath_expr_text), xpath_len);

	xmlerrcxt = ivy_xml_parser_init(PG_XML_STRICTNESS_LEGACY);

	PG_TRY();
	{
		ws->xpathctx = xmlXPathNewContext(doc);
		if (ws->xpathctx == NULL)
			ereport(ERROR,(errcode(ERRCODE_OUT_OF_MEMORY),
					errmsg("could not allocate XPath context")));
		ws->xpathctx->node = (xmlNodePtr)doc;

		/* register namespaces, if any */
		if (namespace)
			register_ns_from_csting(ws->xpathctx, namespace);

		ws->xpathcomp = xmlXPathCompile(xpath_expr);
		if (ws->xpathcomp == NULL)
			ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR),
					errmsg("invalid XPath expression")));

		ws->xpathobj = xmlXPathCompiledEval(ws->xpathcomp, ws->xpathctx);
		if (ws->xpathobj == NULL)
			ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR),
					errmsg("could not create XPath object")));
	}
	PG_CATCH();
	{
		cleanup_ws(ws);
		pg_xml_done(xmlerrcxt, true);
		PG_RE_THROW();
	}
	PG_END_TRY();
	pg_xml_done(xmlerrcxt, false);

	return ws->xpathobj;
}
#endif

/*
 * ----------------------------------------------------------------------------
 *				Exported Function declarations
 * ----------------------------------------------------------------------------
 */
PG_FUNCTION_INFO_V1(ivy_xmltype_in);
PG_FUNCTION_INFO_V1(ivy_xmltype_out);

PG_FUNCTION_INFO_V1(ivy_existsnode);
PG_FUNCTION_INFO_V1(ivy_existsnode2);
PG_FUNCTION_INFO_V1(ivy_extractvalue);
PG_FUNCTION_INFO_V1(ivy_extractvalue2);
PG_FUNCTION_INFO_V1(ivy_extract);
PG_FUNCTION_INFO_V1(ivy_extract2);
PG_FUNCTION_INFO_V1(ivy_deletexml);
PG_FUNCTION_INFO_V1(ivy_deletexml2);
PG_FUNCTION_INFO_V1(ivy_appendchildxml);
PG_FUNCTION_INFO_V1(ivy_appendchildxml2);
PG_FUNCTION_INFO_V1(ivy_insertxmlbefore);
PG_FUNCTION_INFO_V1(ivy_insertxmlbefore2);
PG_FUNCTION_INFO_V1(ivy_insertxmlafter);
PG_FUNCTION_INFO_V1(ivy_insertxmlafter2);
PG_FUNCTION_INFO_V1(ivy_insertchildxml);
PG_FUNCTION_INFO_V1(ivy_insertchildxml2);
PG_FUNCTION_INFO_V1(ivy_insertchildxmlbefore);
PG_FUNCTION_INFO_V1(ivy_insertchildxmlbefore2);
PG_FUNCTION_INFO_V1(ivy_insertchildxmlafter);
PG_FUNCTION_INFO_V1(ivy_insertchildxmlafter2);
PG_FUNCTION_INFO_V1(ivy_xmlisvalid);
/*
 * ----------------------------------------------------------------------------
 *	Helper Function definition
 * ----------------------------------------------------------------------------
 */
#ifdef USE_LIBXML
/*
 * rv_newline
 *	Remove the final newline in XMLTYPE data.
 */
static text*
rv_newline(text *tv)
{
	char 	*tmp = NULL;
	int		 len = 0;
	text	*ret = NULL;

	if (!tv)
		return ret;

	tmp = text_to_cstring(tv);
	len = strlen(tmp);
	if (len > 0 && tmp[len - 1] == '\n')
		tmp[len-1] = '\0';
	ret = cstring_to_text(tmp);

	return ret;
}

/*
 * left_trim
 * 	remove the spaces at the beginning of a string
 */
static char *
left_trim(char *str)
{
	char	*start = str;
	char	*tmp = str;

	while (isspace(*start)) start++;
	while ((*tmp++ = *start++));

	return str;
}

/*
 * right_trim
 *	remove the spaces at the end of a string
 */
static char *
right_trim(char *str)
{
	char	*end;
	size_t	len = strlen(str);

	if(len == 0)
		return str;

	end = str + strlen(str) - 1;
	while (isspace(*end)) end--;
	*(end + 1) = '\0';

	return str;
}

/*
 * ivy_trim
 * 	trim spaces at the beginning and end of a string
 */
static char *
ivy_trim(char *str)
{
	str = left_trim(str);
	str = right_trim(str);

	return str;
}

/*
 * Escape characters in text that have special meanings in XML.
 *
 * Returns a palloc'd string.
 *
 * NB: this is intentionally not dependent on libxml.
 */
static char *
ivy_escape_xml(const char *str)
{
	StringInfoData buf;
	const char *p;

	initStringInfo(&buf);
	for (p = str; *p; p++)
	{
		switch (*p)
		{
		case '&':
			appendStringInfoString(&buf, "&amp;");
			break;
		case '<':
			appendStringInfoString(&buf, "&lt;");
			break;
		case '>':
			appendStringInfoString(&buf, "&gt;");
			break;
		case '\r':
			appendStringInfoString(&buf, "&#x0d;");
			break;
		default:
			appendStringInfoCharMacro(&buf, *p);
			break;
		}
	}
	return buf.data;
}

static xmltype *
ivy_stringinfo_to_xmltype(StringInfo buf)
{
	return (xmltype *) cstring_to_text_with_len(buf->data, buf->len);
}

static void
register_ns_from_csting(xmlXPathContextPtr xpathCtx, char* nsList)
{
	char	*nslist = NULL;
	char	*p1 = NULL;
	char	*sub = NULL;
	char	*start = NULL;
	char	*end = NULL;
	char	*f = NULL;
	int 	l1 = 0;

	StringInfoData tmp;
	StringInfoData prefix;
	StringInfoData url;

	initStringInfo(&tmp);
	initStringInfo(&prefix);
	initStringInfo(&url);

	/* process the original string, removing leading and trailing spaces */
	nslist = ivy_trim(nsList);

	f = strchr(nslist, (int)'=');
	while (f != NULL)
	{
		if ((*(f - 1) == ' ') || (*(f + 1) != '"') || (*(f + 2) == ' '))
			elog(ERROR, "Invalid namespace");
		f = strchr(f + 1, (int)'=');
	}

	sub = strtok(nslist, " ");
	while (sub != NULL)
	{
		if (!IS_STR_XMLNS(sub))
			elog(ERROR, "Invalid namespace");

		appendStringInfoString(&tmp, sub);

		/* get the prefix */
		start = strchr(tmp.data, (int)':');
		end = strchr(tmp.data, (int)'=');
		if (start == NULL || end == NULL || end <= start)
			elog(ERROR, "Invalid namespace");
		/* appendBinaryStringInfo() grows the buffer as needed, avoiding overflow */
		appendBinaryStringInfo(&prefix, start + 1, end - start - 1);

		/* get the url */
		p1 = strstr(tmp.data, "=");
		l1 = strlen(p1);
		if (l1 < 3)
			elog(ERROR, "Invalid namespace");
		appendBinaryStringInfo(&url, p1 + 2, l1 - 3);

		/* do register namespace */
		if (xmlXPathRegisterNs(xpathCtx, (xmlChar *)prefix.data, (xmlChar *)url.data) != 0)
			elog(ERROR, "unable to register NS with prefix=%s and url=%s", prefix.data, url.data);

		/* handle the next sub string */
		sub = strtok(NULL, " ");

		resetStringInfo(&tmp);
		resetStringInfo(&prefix);
		resetStringInfo(&url);
	}

	pfree(tmp.data);
	pfree(prefix.data);
	pfree(url.data);
}

static int
ivy_xpathobjnode_nr(xmlXPathObjectPtr xpathobj)
{
	int			result = 0;

	if (xpathobj->type == XPATH_NODESET)
	{
		if (xpathobj->nodesetval != NULL)
			result = xpathobj->nodesetval->nodeNr;
	}

	return result;
}

static char *
ivy_xmlnode_getcontent(xmlNodePtr cur)
{
	char    	*result = NULL;

	if (cur->type == XML_ELEMENT_NODE)
	{
		if (cur->children && cur->children->type == XML_TEXT_NODE)
			result = (char *)xmlNodeGetContent(cur->children);
	}

	return result;
}

static char *
ivy_xml_xpathobjtostring(xmlXPathObjectPtr xpathobj)
{
	int			num = 0;
	char	   *res = NULL;
	char	   *res_str = NULL;
	int			i;
	StringInfoData buf;

	if (xpathobj->type == XPATH_NODESET)
	{
		if (xpathobj->nodesetval != NULL)
		{
			num = xpathobj->nodesetval->nodeNr;
			initStringInfo(&buf);

			for (i = 0; i < num; i++)
			{
				res = ivy_xmlnode_getcontent(xpathobj->nodesetval->nodeTab[i]);
				if (res)
					appendStringInfoString(&buf, res);
				else
					appendStringInfoString(&buf, "");
			}
			res_str = buf.data;
		}
	}

	return res_str;
}

static text *
ivy_xml_xmlnode2xmltype(xmlNodePtr cur)
{
	xmltype    *result = NULL;

	if (cur->type != XML_ATTRIBUTE_NODE && cur->type != XML_TEXT_NODE)
	{
		void		(*volatile nodefree) (xmlNodePtr) = NULL;
		volatile xmlBufferPtr buf = NULL;
		volatile xmlNodePtr cur_copy = NULL;

		PG_TRY();
		{
			int			bytes;

			buf = xmlBufferCreate();
			if (buf == NULL)
				ereport(ERROR, (errcode(ERRCODE_OUT_OF_MEMORY),
						errmsg("could not allocate xmlBuffer")));

			cur_copy = xmlCopyNode(cur, 1);
			if (cur_copy == NULL)
				ereport(ERROR, (errcode(ERRCODE_OUT_OF_MEMORY),
						errmsg("could not copy node")));

			nodefree = (cur_copy->type == XML_DOCUMENT_NODE) ?
				(void (*) (xmlNodePtr)) xmlFreeDoc : xmlFreeNode;

			bytes = xmlNodeDump(buf, NULL, cur_copy, 0, 1); /* Bug#Z202 */
			if (bytes == -1)
				ereport(ERROR, (errcode(ERRCODE_OUT_OF_MEMORY),
						errmsg("could not dump node")));

			result = (xmltype *)cstring_to_text_with_len((const char *) xmlBufferContent(buf),
														 xmlBufferLength(buf));
		}
		PG_FINALLY();
		{
			if (nodefree)
				nodefree(cur_copy);
			if (buf)
				xmlBufferFree(buf);
		}
		PG_END_TRY();
	}
	else
	{
		xmlChar    *str;

		str = xmlXPathCastNodeToString(cur);
		PG_TRY();
		{
			/* Here we rely on XML having the same representation as TEXT */
			char	*escaped = ivy_escape_xml((char *) str);
			result = (xmltype *) cstring_to_text(escaped);
			pfree(escaped);
		}
		PG_FINALLY();
		{
			xmlFree(str);
		}
		PG_END_TRY();
	}

	return result;
}

static xmltype *
ivy_xml_xpathobjtoxmltype(xmlXPathObjectPtr xpathobj)
{
	xmlNodePtr	cur = NULL;
	char	   *str = NULL;
	int			num = 0;
	int			i;
	StringInfoData buf;

	initStringInfo(&buf);

	if (xpathobj->type == XPATH_NODESET)
	{
		if (xpathobj->nodesetval != NULL)
		{
			num = xpathobj->nodesetval->nodeNr;
			for (i = 0; i < num; i++)
			{
				cur = xpathobj->nodesetval->nodeTab[i];
				if (cur->type == XML_TEXT_NODE)
				{
					str = (char *)xmlNodeGetContent(cur);
					appendStringInfoString(&buf, str);
				}
				else
				{
					str = text_to_cstring(ivy_xml_xmlnode2xmltype(cur));
					appendStringInfoString(&buf, str);
					appendStringInfoString(&buf, "\n");
					pfree(str);
				}
			}
		}
	}

	return ivy_stringinfo_to_xmltype(&buf);
}

static void
ivy_xml_delenode(xmlXPathObjectPtr xpathobj)
{
	int			num = 0;
	int			i;

	if (xpathobj->type == XPATH_NODESET)
	{
		num = xpathobj->nodesetval->nodeNr;
		for (i = 0; i < num; i++)
		{
			xmlUnlinkNode(xpathobj->nodesetval->nodeTab[i]);
			xmlFreeNode(xpathobj->nodesetval->nodeTab[i]);
		}
	}
}

static void
ivy_xml_addchildnode(xmlXPathObjectPtr xpathobj, xmlNodePtr cnode)
{
	int			num = 0;
	int			i;
	xmlNodePtr		cnode_copy = NULL;

	if (xpathobj->type == XPATH_NODESET)
	{
		if (xpathobj->nodesetval != NULL)
		{
			num = xpathobj->nodesetval->nodeNr;
			for (i = 0; i < num; i++)
			{
				xmlNodePtr target = xpathobj->nodesetval->nodeTab[i];

				/*   
                                 * XPath '/' returns the document node itself.  Oracle treats
                                 * '/' as the root element, so redirect to the document's root
                                 * element child; otherwise we would add at the document level
                                 * (two root elements), producing invalid XML.
                                 */
                                if (target->type == XML_DOCUMENT_NODE)
                                        target = target->children;
                                if (target == NULL)
                                        continue;

				cnode_copy = xmlCopyNode(cnode, 1);
				xmlAddChild(target, cnode_copy->children);
				cnode_copy->children = NULL;
				xmlFreeNode(cnode_copy);
			}
		}
	}
}

static void
ivy_xml_addprevsiblingnode(xmlXPathObjectPtr xpathobj, const xmlChar* new_node)
{
	int			num = 0;
	int			i;
	xmlDocPtr	n_node = NULL;

	if (xpathobj->type == XPATH_NODESET)
	{
		if (xpathobj->nodesetval != NULL)
		{
			num = xpathobj->nodesetval->nodeNr;
			for (i = 0; i < num; i++)
			{
				n_node = xmlParseDoc(new_node);
				if (n_node == NULL)
					ereport(ERROR, (errcode(ERRCODE_INVALID_XML_DOCUMENT),
							 errmsg("could not parse XML new node")));
				xmlAddPrevSibling(xpathobj->nodesetval->nodeTab[i], (xmlNodePtr)n_node->children);
				xmlFreeDoc(n_node);
			}
		}
	}

}

static void
ivy_xml_addnextsiblingnode(xmlXPathObjectPtr xpathobj, const xmlChar* new_node)
{
	int			num = 0;
	int			i;
	xmlDocPtr	n_node = NULL;

	if (xpathobj->type == XPATH_NODESET)
	{
		if (xpathobj->nodesetval != NULL)
		{
			num = xpathobj->nodesetval->nodeNr;
			for (i = 0; i < num; i++)
			{
				n_node = xmlParseDoc(new_node);
				if (n_node == NULL)
					ereport(ERROR, (errcode(ERRCODE_INVALID_XML_DOCUMENT),
							 errmsg("could not parse XML new node")));
				xmlAddNextSibling(xpathobj->nodesetval->nodeTab[i], (xmlNodePtr)n_node->children);
				xmlFreeDoc(n_node);
			}
		}
	}

}

/* Direct libxml2 setters expect UTF-8 and do not validate XML characters. */
static bool
valid_xml_value(const xmlChar *value, int len)
{
	while (len > 0)
	{
		int			width = pg_encoding_verifymbchar(PG_UTF8, (const char *) value, len);
		pg_wchar	ch;

		if (width <= 0)
			return false;
		ch = utf8_to_unicode(value);
		if (!xmlIsCharQ(ch))
			return false;
		value += width;
		len -= width;
	}
	return true;
}

static void
ivy_xml_replacenode(xpath_ws * ws, text *value, PgXmlErrorContext *errcxt)
{
	xmlXPathObjectPtr xpathobj = ws->xpathobj;
	const xmlChar *new_node = NULL;
	int			len = 0;
	bool		checked = false;
	int			num = 0;
	int			i;
	xmlDocPtr	n_node = NULL;
	xmlNodePtr	cur = NULL;

	if (xpathobj->type == XPATH_NODESET)
	{
		if (xpathobj->nodesetval != NULL)
		{
			num = xpathobj->nodesetval->nodeNr;
			for (i = 0; i < num; i++)
			{
				cur = xpathobj->nodesetval->nodeTab[i];
				if (cur->type == XML_NAMESPACE_DECL)
					continue;
				/* A preceding document match can displace this root. */
				if (cur->type == XML_ELEMENT_NODE && cur->parent == NULL)
					continue;

				/* No match means no conversion, even for raw SQL_ASCII bytes. */
				if (new_node == NULL)
				{
					if (value == NULL)
						new_node = BAD_CAST "";
					else
					{
						if (GetDatabaseEncoding() != PG_SQL_ASCII)
							value = updatexml_utf8(value);
						len = VARSIZE(value) - VARHDRSZ;
						new_node = ivy_xmlCharStrndup(VARDATA(value), len);
					}
				}
				if (cur->type == XML_ATTRIBUTE_NODE ||
					cur->type == XML_TEXT_NODE ||
					cur->type == XML_CDATA_SECTION_NODE)
				{
					/* Validate once, and only if a value is actually set. */
					if (!checked && !valid_xml_value(new_node, len))
					{
						ereport(ERROR,
								(errcode(ERRCODE_INVALID_XML_DOCUMENT),
								 errmsg("invalid XML character in replacement value")));
					}
					checked = true;
					if (cur->type == XML_ATTRIBUTE_NODE)
					{
						if (xmlSetNsProp(cur->parent, cur->ns, cur->name, new_node) == NULL)
							xml_ereport(errcxt, ERROR, ERRCODE_OUT_OF_MEMORY,
										"could not set XML attribute");
					}
					else if (cur->type == XML_CDATA_SECTION_NODE &&
							 xmlStrchr(new_node, '\r') != NULL)
					{
						/*
						 * A literal CR in CDATA becomes LF on the next parse.
						 * A text node lets the serializer emit a character
						 * reference instead. Keep the XPath result valid.
						 */
						xmlNodePtr	replacement = xmlNewDocText(cur->doc, new_node);

						if (replacement == NULL || pg_xml_error_occurred(errcxt))
						{
							xmlFreeNode(replacement);
							xml_ereport(errcxt, ERROR, ERRCODE_OUT_OF_MEMORY,
										"could not allocate XML text node");
						}
						if (xmlReplaceNode(cur, replacement) != cur)
						{
							xmlFreeNode(replacement);
							ereport(ERROR, (errcode(ERRCODE_INVALID_XML_DOCUMENT),
											errmsg("could not replace XML text node")));
						}
						xpathobj->nodesetval->nodeTab[i] = replacement;
						xmlFreeNode(cur);
					}
					else
						xmlNodeSetContent(cur, new_node);
					/* Older libxml2 setters do not return a status. */
					if (pg_xml_error_occurred(errcxt))
						xml_ereport(errcxt, ERROR, ERRCODE_OUT_OF_MEMORY,
									"could not set XML node value");
					continue;
				}
				if (len == 0)
				{
					/* Later matches can be descendants of this node. */
					if (cur->type == XML_ELEMENT_NODE)
					{
						while (cur->children != NULL)
						{
							xmlNodePtr	child = cur->children;

							ws->detached = lappend(ws->detached, child);
							xmlUnlinkNode(child);
						}
					}
					else if (cur->type == XML_DOCUMENT_NODE)
					{
						xmlNodePtr	root = xmlDocGetRootElement((xmlDocPtr) cur);

						if (root != NULL)
						{
							ws->detached = lappend(ws->detached, root);
							xmlUnlinkNode(root);
						}
					}
				}
				else
				{
					xmlNodePtr	root;
					xmlNodePtr	old;

					/* Reserve cleanup space before acquiring any libxml nodes. */
					ws->detached = lappend(ws->detached, NULL);

					n_node = xmlReadDoc(new_node, NULL,
										GetDatabaseEncoding() == PG_SQL_ASCII ? NULL : "UTF-8",
										0);
					root = n_node ? xmlDocGetRootElement(n_node) : NULL;
					if (root == NULL || pg_xml_error_occurred(errcxt))
					{
						xmlFreeDoc(n_node);
						xml_ereport(errcxt, ERROR, ERRCODE_INVALID_XML_DOCUMENT,
									"could not parse XML new node");
					}

					/*
					 * Copy before freeing the source document. Moving a node
					 * can leave xml:lang pointing to the source document's
					 * namespace.
					 */
					root = xmlDocCopyNode(root, ws->doc, 1);
					xmlFreeDoc(n_node);
					if (root == NULL || pg_xml_error_occurred(errcxt))
					{
						xmlFreeNode(root);
						xml_ereport(errcxt, ERROR, ERRCODE_OUT_OF_MEMORY,
									"could not copy XML replacement node");
					}

					/* A document has no parent.  Replace its element instead. */
					if (cur->type == XML_DOCUMENT_NODE)
						old = xmlDocSetRootElement((xmlDocPtr) cur, root);
					else
						old = xmlReplaceNode(cur, root);

					/*
					 * A later match may still point into the displaced
					 * subtree.
					 */
					if (old != NULL && old->parent == NULL)
						llast(ws->detached) = old;
					/* Installing a root after removing it returns no old node. */
					if (pg_xml_error_occurred(errcxt) ||
						(cur->type == XML_DOCUMENT_NODE ?
						 xmlDocGetRootElement((xmlDocPtr) cur) != root : old == NULL))
					{
						if (root->parent == NULL)
							xmlFreeNode(root);
						xml_ereport(errcxt, ERROR, ERRCODE_INVALID_XML_DOCUMENT,
									"could not replace XML node");
					}
				}
			}
		}
	}

}

static xmlChar *
ivy_xmlCharStrndup(const char *str, size_t len)
{
	xmlChar    *result;

	result = (xmlChar *) palloc((len + 1) * sizeof(xmlChar));
	memcpy(result, str, len);
	result[len] = '\0';

	return result;
}
#endif		/* USE_LIBXML */

/*
 * ivy_checkXPath
 * 
 * check xpath argument is not '/' for some XML functions
 */
static void ivy_checkXPath(text *xpath, Oid collid, char *message)
{
	int	cmp;

	/* Oracle refuses to remove all XML data if xpath = '/' */ 
	cmp = varstr_cmp(VARDATA_ANY(xpath), VARSIZE_ANY_EXHDR(xpath),
                     "/", strlen("/"),
                     collid);
	if (cmp == 0) {
		 ereport(ERROR, (errcode(ERRCODE_DATA_EXCEPTION),
                                 errmsg("%s", message)));
	}

}

/*
 * xmltype IN function
 */
Datum
ivy_xmltype_in(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	char	   *s = PG_GETARG_CSTRING(0);
	xmltype    *vardata;

	vardata = (xmltype *) cstring_to_text(s);

	PG_RETURN_XML_P(vardata);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

/*
 * xmltype OUT function
 */
Datum
ivy_xmltype_out(PG_FUNCTION_ARGS)
{
	return xml_out(fcinfo);
}

//------------------------------------
// existsnode
//------------------------------------
Datum
ivy_existsnode(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	int			res_nitems = 0;
	xmltype    *data = NULL;
	text	   *xpath_expr_text = NULL;
	xpath_ws	ws;
	xmlXPathObjectPtr res;

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
		xpath_expr_text = PG_GETARG_TEXT_PP(1);

	res = ivy_xml_xpath(&ws, xpath_expr_text, data, NULL);
	res_nitems = ivy_xpathobjnode_nr(res);

	cleanup_ws(&ws);

	if (res_nitems > 1)
		res_nitems = 1;
	PG_RETURN_INT32(res_nitems);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

Datum
ivy_existsnode2(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	int			res_nitems = 0;
	xmltype    *data = NULL;
	char	   *cns = NULL;
	text	   *xpath_expr_text = NULL;
	text	   *ns = NULL;
	xpath_ws	ws;
	xmlXPathObjectPtr res;

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
		xpath_expr_text = PG_GETARG_TEXT_PP(1);

	if (!fcinfo->args[2].isnull)
	{
		ns = PG_GETARG_TEXT_PP(2);
		cns = text_to_cstring(ns);
	}

	res = ivy_xml_xpath(&ws, xpath_expr_text, data, cns);
	res_nitems = ivy_xpathobjnode_nr(res);

	cleanup_ws(&ws);

	if (res_nitems > 1)
		res_nitems = 1;
	PG_RETURN_INT32(res_nitems);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

//---------------------------------------
// extractvalue
//---------------------------------------
Datum
ivy_extractvalue(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data = NULL;
	text	   *xpath_expr_text = NULL;
	text	   *rval = NULL;
	char	   *ret = NULL;
	xpath_ws	ws;
	xmlXPathObjectPtr res;

	StringInfoData result;

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
		xpath_expr_text = PG_GETARG_TEXT_PP(1);

	initStringInfo(&result);

	res = ivy_xml_xpath(&ws, xpath_expr_text, data, NULL);

	if (res->nodesetval && res->nodesetval->nodeNr > 1)
	{
		cleanup_ws(&ws);
		ereport(ERROR, (errcode(ERRCODE_DATA_EXCEPTION),
				errmsg("EXTRACTVALUE returns value of only one node")));
	}

	if (res->nodesetval && res->nodesetval->nodeNr > 0 && 
	    res->nodesetval->nodeTab &&
	    ivy_xml_has_element_child(res->nodesetval->nodeTab[0]))
	{
		cleanup_ws(&ws);
		ereport(ERROR, (errcode(ERRCODE_DATA_EXCEPTION),
				errmsg("EXTRACTVALUE can only retrieve value of leaf node")));
	}

	ret = ivy_xml_xpathobjtostring(res);

	appendStringInfoString(&result, ret);
	rval = cstring_to_text_with_len(result.data, result.len);
	pfree(result.data);

	cleanup_ws(&ws);

	PG_RETURN_TEXT_P(rval);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

Datum
ivy_extractvalue2(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data = NULL;
	text	   *xpath_expr_text = NULL;
	text	   *rval = NULL;
	text	   *ns = NULL;
	char	   *cns = NULL;
	char	   *ret = NULL;
	xpath_ws	ws;
	xmlXPathObjectPtr res;

	StringInfoData result;

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
		xpath_expr_text = PG_GETARG_TEXT_PP(1);

	if (!fcinfo->args[2].isnull)
	{
		ns = PG_GETARG_TEXT_PP(2);
		cns = text_to_cstring(ns);
	}

	initStringInfo(&result);

	res = ivy_xml_xpath(&ws, xpath_expr_text, data, cns);

	if (res->nodesetval && res->nodesetval->nodeNr > 1)
	{
		cleanup_ws(&ws);
		ereport(ERROR, (errcode(ERRCODE_DATA_EXCEPTION),
				errmsg("EXTRACTVALUE returns value of only one node")));
	}

	if (res->nodesetval && res->nodesetval->nodeNr > 0 &&
	    res->nodesetval->nodeTab &&
	    ivy_xml_has_element_child(res->nodesetval->nodeTab[0]))
	{
		cleanup_ws(&ws);
		ereport(ERROR, (errcode(ERRCODE_DATA_EXCEPTION),
				errmsg("EXTRACTVALUE can only retrieve value of leaf node")));
	}

	ret = ivy_xml_xpathobjtostring(res);

	appendStringInfoString(&result, ret);
	rval = cstring_to_text_with_len(result.data, result.len);
	pfree(result.data);

	cleanup_ws(&ws);

	PG_RETURN_TEXT_P(rval);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

//--------------------------------
// extract
//--------------------------------
Datum
ivy_extract(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data = NULL;
	xmltype    *ret = NULL;
	text	   *xpath_expr_text = NULL;
	text	   *rval = NULL;
	xpath_ws	ws;
	xmlXPathObjectPtr res;

	StringInfoData result;

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
		xpath_expr_text = PG_GETARG_TEXT_PP(1);

	initStringInfo(&result);

	res = ivy_xml_xpath(&ws, xpath_expr_text, data, NULL);
	ret = ivy_xml_xpathobjtoxmltype(res);

	cleanup_ws(&ws);

	if (ret)
	{
		ret = (xmltype *)rv_newline((text *)ret);
		PG_RETURN_XML_P(ret);
	}
	else
	{
		appendStringInfoString(&result, "");
		rval = cstring_to_text_with_len(result.data, result.len);
		pfree(result.data);

		PG_RETURN_TEXT_P(rval);
	}
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

Datum
ivy_extract2(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data = NULL;
	xmltype    *ret = NULL;
	text	   *xpath_expr_text = NULL;
	text	   *rval = NULL;
	text	   *ns = NULL;
	char	   *cns = NULL;
	xpath_ws	ws;
	xmlXPathObjectPtr res;

	StringInfoData result;

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
		xpath_expr_text = PG_GETARG_TEXT_PP(1);

	if (!fcinfo->args[2].isnull)
	{
		ns = PG_GETARG_TEXT_PP(2);
		cns = text_to_cstring(ns);
	}

	initStringInfo(&result);

	res = ivy_xml_xpath(&ws, xpath_expr_text, data, cns);
	ret = ivy_xml_xpathobjtoxmltype(res);

	cleanup_ws(&ws);

	if (ret)
	{
		ret = (xmltype *)rv_newline((text *)ret);
		PG_RETURN_XML_P(ret);
	}
	else
	{
		appendStringInfoString(&result, "");
		rval = cstring_to_text_with_len(result.data, result.len);
		pfree(result.data);

		PG_RETURN_TEXT_P(rval);
	}
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

//-----------------------------------
// deletexml
//-----------------------------------
Datum
ivy_deletexml(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data = NULL;
	text	   *xpath_expr_text = NULL;
	xmltype    *ret = NULL;
	xpath_ws	ws;
	xmlXPathObjectPtr res;
	Oid collid = PG_GET_COLLATION();

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
		xpath_expr_text = PG_GETARG_TEXT_PP(1);

	ivy_checkXPath(xpath_expr_text, collid, "Cannot remove document node with xpath ='/'");

	res = ivy_xml_xpath(&ws, xpath_expr_text, data, NULL);
	if (res->nodesetval && res->nodesetval->nodeTab != NULL)
		ivy_xml_delenode(res);

	ret = (xmltype *)ivy_xml_xmlnode2xmltype((xmlNodePtr)ws.doc);
	ret = (xmltype *)rv_newline((text *)ret);

	/* Begin - BUG#M0000280 */
	if (ws.xpathcomp)
		xmlXPathFreeCompExpr(ws.xpathcomp);
	if (ws.xpathctx)
		xmlXPathFreeContext(ws.xpathctx);
	if (ws.doc)
		xmlFreeDoc(ws.doc);
	/* End - BUG#M0000280 */

	PG_RETURN_XML_P(ret);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

Datum
ivy_deletexml2(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data = NULL;
	text	   *xpath_expr_text = NULL;
	text	   *ns = NULL;
	xmltype    *ret = NULL;
	char	   *cns= NULL;
	xpath_ws	ws;
	xmlXPathObjectPtr res;
	Oid collid = PG_GET_COLLATION();

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
		xpath_expr_text = PG_GETARG_TEXT_PP(1);

	ivy_checkXPath(xpath_expr_text, collid, "Cannot remove document node with xpath ='/'");

	if (!fcinfo->args[2].isnull)
	{
		ns = PG_GETARG_TEXT_PP(2);
		cns = text_to_cstring(ns);
	}

	res = ivy_xml_xpath(&ws, xpath_expr_text, data, cns);
	if (res->nodesetval && res->nodesetval->nodeTab != NULL)
		ivy_xml_delenode(res);

	ret = (xmltype *)ivy_xml_xmlnode2xmltype((xmlNodePtr)ws.doc);
	ret = (xmltype *)rv_newline((text *)ret);

	/* Begin - BUG#M0000280 */
	if (ws.xpathcomp)
		xmlXPathFreeCompExpr(ws.xpathcomp);
	if (ws.xpathctx)
		xmlXPathFreeContext(ws.xpathctx);
	if (ws.doc)
		xmlFreeDoc(ws.doc);
	/* End - BUG#M0000280 */

	PG_RETURN_XML_P(ret);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

//-----------------------------------------
// appendchildxml
//-----------------------------------------
Datum
ivy_appendchildxml(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data = NULL;
	text	   *xpath_expr_text = NULL;
	xmltype    *var = NULL;
	xmltype    *ret = NULL;
	char	   *cnodestr = NULL;
	int 		len;
	xpath_ws	ws;
	xmlDocPtr 	new_node = NULL;
	xmlChar	   *nodestring = NULL;
	xmlXPathObjectPtr res;
	Oid collid = PG_GET_COLLATION();

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
		xpath_expr_text = PG_GETARG_TEXT_PP(1);

	ivy_checkXPath(xpath_expr_text, collid, "Cannot append node with xpath ='/'");

	if (!fcinfo->args[2].isnull)
	{
		var = PG_GETARG_XML_P(2);
		cnodestr = VARDATA(var);
		len = VARSIZE(var) - VARHDRSZ;
		nodestring = ivy_xmlCharStrndup(cnodestr, len);
	}
	else
		PG_RETURN_XML_P(data);

	res = ivy_xml_xpath(&ws, xpath_expr_text, data, NULL);

	new_node = xmlParseDoc(nodestring);
	if (new_node == NULL)
	{
		cleanup_ws(&ws);
		ereport(ERROR, (errcode(ERRCODE_INVALID_XML_DOCUMENT),
				errmsg("could not parse XML new node")));
	}

	ivy_xml_addchildnode(res, (xmlNodePtr)new_node);
	ret = (xmltype *)ivy_xml_xmlnode2xmltype((xmlNodePtr)ws.doc);
	xmlUnlinkNode((xmlNodePtr)ws.xpathctx->node->children);
	xmlFreeNode((xmlNodePtr)ws.xpathctx->node->children);

	ret = (xmltype *)rv_newline((text *)ret);

	if (new_node)
		xmlFreeDoc(new_node);

	cleanup_ws(&ws);

	PG_RETURN_XML_P(ret);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

Datum
ivy_appendchildxml2(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data = NULL;
	text	   *xpath_expr_text = NULL;
	xmltype    *var = NULL;
	text	   *ns = NULL;
	xmltype    *ret = NULL;
	char	   *cns = NULL;
	char	   *cnodestr = NULL;
	int 		len;
	xpath_ws	ws;
	xmlDocPtr 	new_node = NULL;
	xmlChar	   *nodestring = NULL;
	xmlXPathObjectPtr res;
	Oid collid = PG_GET_COLLATION();

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
		xpath_expr_text = PG_GETARG_TEXT_PP(1);

	ivy_checkXPath(xpath_expr_text, collid, "Cannot append node with xpath ='/'");

	if (!fcinfo->args[2].isnull)
	{
		var = PG_GETARG_XML_P(2);
		cnodestr = VARDATA(var);
		len = VARSIZE(var) - VARHDRSZ;
		nodestring = ivy_xmlCharStrndup(cnodestr, len);
	}
	else
		PG_RETURN_XML_P(data);

	if (!fcinfo->args[3].isnull)
	{
		ns = PG_GETARG_TEXT_PP(3);
		cns = text_to_cstring(ns);
	}

	res = ivy_xml_xpath(&ws, xpath_expr_text, data, cns);

	new_node = xmlParseDoc(nodestring);
	if (new_node == NULL)
	{
		cleanup_ws(&ws);
		ereport(ERROR, (errcode(ERRCODE_INVALID_XML_DOCUMENT),
				errmsg("could not parse XML new node")));
	}

	ivy_xml_addchildnode(res, (xmlNodePtr)new_node);
	ret = (xmltype *)ivy_xml_xmlnode2xmltype((xmlNodePtr)ws.doc);
	xmlUnlinkNode((xmlNodePtr)ws.xpathctx->node->children);
	xmlFreeNode((xmlNodePtr)ws.xpathctx->node->children);

	ret = (xmltype *)rv_newline((text *)ret);

	if (new_node)
		xmlFreeDoc(new_node);

	cleanup_ws(&ws);

	PG_RETURN_XML_P(ret);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

//-------------------------------------------
// insertxmlbefore
//-------------------------------------------
Datum
ivy_insertxmlbefore(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data = NULL;
	text	   *xpath_expr_text = NULL;
	xmltype    *var = NULL;
	xmltype    *ret;
	char	   *cnodestr = NULL;
	int 		len;
	xpath_ws	ws;
	xmlChar	   *nodestring = NULL;
	xmlXPathObjectPtr res;
	Oid collid = PG_GET_COLLATION();

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
		xpath_expr_text = PG_GETARG_TEXT_PP(1);

	ivy_checkXPath(xpath_expr_text, collid, "Cannot insert node with xpath ='/'");

	if (!fcinfo->args[2].isnull)
	{
		var = PG_GETARG_XML_P(2);
		cnodestr = VARDATA(var);
		len = VARSIZE(var) - VARHDRSZ;
		nodestring = ivy_xmlCharStrndup(cnodestr, len);
	}
	else
		PG_RETURN_XML_P(data);

	res = ivy_xml_xpath(&ws, xpath_expr_text, data, NULL);

	if (res->nodesetval && res->nodesetval->nodeNr == 1 && /* Bug#Z205 */
		res->nodesetval->nodeTab && res->nodesetval->nodeTab[0]->parent->type == XML_DOCUMENT_NODE)
	{
		cleanup_ws(&ws);
		ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR),
				errmsg("invalid XPath expression")));
	}

	ivy_xml_addprevsiblingnode(res, nodestring);
	ret = (xmltype *)ivy_xml_xmlnode2xmltype((xmlNodePtr)ws.doc);
	ret = (xmltype *)rv_newline((text *)ret);

	cleanup_ws(&ws);

	PG_RETURN_XML_P(ret);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

Datum
ivy_insertxmlbefore2(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data = NULL;
	text	   *xpath_expr_text = NULL;
	xmltype    *var = NULL;
	text	   *ns = NULL;
	xmltype    *ret;
	char	   *cns = NULL;
	char	   *cnodestr = NULL;
	int 		len;
	xpath_ws	ws;
	xmlChar	   *nodestring = NULL;
	xmlXPathObjectPtr res;
	Oid collid = PG_GET_COLLATION();

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
		xpath_expr_text = PG_GETARG_TEXT_PP(1);

	ivy_checkXPath(xpath_expr_text, collid, "Cannot insert node with xpath ='/'");

	if (!fcinfo->args[2].isnull)
	{
		var = PG_GETARG_XML_P(2);
		cnodestr = VARDATA(var);
		len = VARSIZE(var) - VARHDRSZ;
		nodestring = ivy_xmlCharStrndup(cnodestr, len);
	}
	else
		PG_RETURN_XML_P(data);

	if (!fcinfo->args[3].isnull)
	{
		ns = PG_GETARG_TEXT_PP(3);
		cns = text_to_cstring(ns);
	}

	res = ivy_xml_xpath(&ws, xpath_expr_text, data, cns);

	if (res->nodesetval && res->nodesetval->nodeNr == 1 && /* Bug#Z205 */
		res->nodesetval->nodeTab && res->nodesetval->nodeTab[0]->parent->type == XML_DOCUMENT_NODE)
	{
		cleanup_ws(&ws);
		ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR),
				errmsg("invalid XPath expression")));
	}

	ivy_xml_addprevsiblingnode(res, nodestring);
	ret = (xmltype *)ivy_xml_xmlnode2xmltype((xmlNodePtr)ws.doc);
	ret = (xmltype *)rv_newline((text *)ret);

	cleanup_ws(&ws);

	PG_RETURN_XML_P(ret);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

//------------------------------------------
// insertxmlafter
//------------------------------------------
Datum
ivy_insertxmlafter(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data= NULL;
	text	   *xpath_expr_text = NULL;
	xmltype    *var = NULL;
	xmltype    *ret;
	char	   *cnodestr = NULL;
	int 		len;
	xpath_ws	ws;
	xmlChar	   *nodestring = NULL;
	xmlXPathObjectPtr res;
	Oid collid = PG_GET_COLLATION();

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
		xpath_expr_text = PG_GETARG_TEXT_PP(1);

	ivy_checkXPath(xpath_expr_text, collid, "Cannot insert node with xpath ='/'");

	if (!fcinfo->args[2].isnull)
	{
		var = PG_GETARG_XML_P(2);
		cnodestr = VARDATA(var);
		len = VARSIZE(var) - VARHDRSZ;
		nodestring = ivy_xmlCharStrndup(cnodestr, len);
	}
	else
		PG_RETURN_XML_P(data);

	res = ivy_xml_xpath(&ws, xpath_expr_text, data, NULL);

	ivy_xml_addnextsiblingnode(res, nodestring);
	ret = (xmltype *)ivy_xml_xmlnode2xmltype((xmlNodePtr)ws.doc);
	ret = (xmltype *)rv_newline((text *)ret);

	cleanup_ws(&ws);

	PG_RETURN_XML_P(ret);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

Datum
ivy_insertxmlafter2(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data = NULL;
	text	   *xpath_expr_text = NULL;
	xmltype    *var = NULL;
	text	   *ns = NULL;
	xmltype    *ret = NULL;
	char	   *cns = NULL;
	char	   *cnodestr = NULL;
	int 		len;
	xpath_ws	ws;
	xmlChar	   *nodestring = NULL;
	xmlXPathObjectPtr res;
	Oid collid = PG_GET_COLLATION();

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
		xpath_expr_text = PG_GETARG_TEXT_PP(1);

	ivy_checkXPath(xpath_expr_text, collid, "Cannot insert node with xpath ='/'");

	if (!fcinfo->args[2].isnull)
	{
		var = PG_GETARG_XML_P(2);
		cnodestr = VARDATA(var);
		len = VARSIZE(var) - VARHDRSZ;
		nodestring = ivy_xmlCharStrndup(cnodestr, len);
	}
	else
		PG_RETURN_XML_P(data);

	if (!fcinfo->args[3].isnull)
	{
		ns = PG_GETARG_TEXT_PP(3);
		cns = text_to_cstring(ns);
	}

	res = ivy_xml_xpath(&ws, xpath_expr_text, data, cns);

	ivy_xml_addnextsiblingnode(res, nodestring);
	ret = (xmltype *)ivy_xml_xmlnode2xmltype((xmlNodePtr)ws.doc);
	ret = (xmltype *)rv_newline((text *)ret);

	cleanup_ws(&ws);

	PG_RETURN_XML_P(ret);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

//------------------------------------------
// insertchildxml
//------------------------------------------
Datum
ivy_insertchildxml(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data = NULL;
	text	   *xpath_expr_text = NULL;
	text	   *n_name = NULL;
	xmltype    *var = NULL;
	xmltype    *ret = NULL;
	char	   *cname = NULL;
	char	   *cnodestr = NULL;
	int 		len;
	xpath_ws	ws;
	xmlDocPtr 	new_node = NULL;
	xmlChar	   *nodestring = NULL;
	xmlXPathObjectPtr res;

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
		xpath_expr_text = PG_GETARG_TEXT_PP(1);

	if (!fcinfo->args[2].isnull)
	{
		n_name = PG_GETARG_TEXT_PP(2);
		cname = text_to_cstring(n_name);
	}
	else
		ereport(ERROR, (errcode(ERRCODE_DATA_EXCEPTION),
				 errmsg("The document being inserted does not conform to specified child name")));

	if (!fcinfo->args[3].isnull)
	{
		var = PG_GETARG_XML_P(3);
		cnodestr = VARDATA(var);
		len = VARSIZE(var) - VARHDRSZ;
		nodestring = ivy_xmlCharStrndup(cnodestr, len);
	}
	else
		ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR),
				errmsg("invalid XPath expression")));

	new_node = xmlParseDoc(nodestring);
	if (new_node == NULL)
	{
		ereport(ERROR, (errcode(ERRCODE_INVALID_XML_DOCUMENT),
				errmsg("could not parse XML new node")));
	}
	else
	{
		/* Begin - Bug#Z204 */
		if (strcmp(cname, (char *)((xmlNodePtr)new_node->children->name)) != 0)
		{
			xmlFreeDoc(new_node);
			ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR),
					errmsg("The document being inserted does not conform to specified child name")));
		}
		/* End - Bug#Z204 */
	}

	res = ivy_xml_xpath(&ws, xpath_expr_text, data, NULL);
	ivy_xml_addchildnode(res, (xmlNodePtr)new_node);
	ret = (xmltype *)ivy_xml_xmlnode2xmltype((xmlNodePtr)ws.doc);
	ret = (xmltype *)rv_newline((text *)ret);

	if (new_node)
		xmlFreeDoc(new_node);

	cleanup_ws(&ws);

	PG_RETURN_XML_P(ret);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

Datum
ivy_insertchildxml2(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data = NULL;
	text	   *xpath_expr_text = NULL;
	text	   *n_name = NULL;
	xmltype    *var = NULL;
	text	   *ns = NULL;
	xmltype    *ret = NULL;
	char	   *cname = NULL;
	char	   *cns = NULL;
	char	   *cnodestr = NULL;
	int 		len;
	xpath_ws	ws;
	xmlDocPtr 	new_node = NULL;
	xmlChar	   *nodestring = NULL;
	xmlXPathObjectPtr res;

	StringInfoData r;

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
		xpath_expr_text = PG_GETARG_TEXT_PP(1);

	if (!fcinfo->args[2].isnull)
	{
		n_name = PG_GETARG_TEXT_PP(2);
		cname = text_to_cstring(n_name);
	}
	else
		ereport(ERROR, (errcode(ERRCODE_DATA_EXCEPTION),
				 errmsg("The document being inserted does not conform to specified child name")));

	if (!fcinfo->args[3].isnull)
	{
		var = PG_GETARG_XML_P(3);
		cnodestr = VARDATA(var);
		len = VARSIZE(var) - VARHDRSZ;
		nodestring = ivy_xmlCharStrndup(cnodestr, len);
	}
	else
		ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR),
				errmsg("invalid XPath expression")));

	if (!fcinfo->args[4].isnull)
	{
		ns = PG_GETARG_TEXT_PP(4);
		cns = text_to_cstring(ns);
	}

	new_node = xmlParseDoc(nodestring);
	if (new_node == NULL)
	{
		ereport(ERROR, (errcode(ERRCODE_INVALID_XML_DOCUMENT),
				errmsg("could not parse XML new node")));
	}
	else
	{
		/* Begin - Bug#Z204, Bug#Z215 */
		initStringInfo(&r);
		appendStringInfoString(&r, "<");
		appendStringInfoString(&r, cname);

		if (strstr((char *)nodestring, r.data))
		{
			if (!strstr(cname, (char *)((xmlNodePtr)new_node->children->name)))
			{
				xmlFreeDoc(new_node);
				ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR),
						errmsg("The document being inserted does not conform to specified child name")));
			}
		}
		else
		{
			xmlFreeDoc(new_node);
			ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR),
					errmsg("The document being inserted does not conform to specified child name")));
		}
		/* End - Bug#Z204, Bug#Z215 */
	}

	res = ivy_xml_xpath(&ws, xpath_expr_text, data, cns);
	ivy_xml_addchildnode(res, (xmlNodePtr)new_node);
	ret = (xmltype *)ivy_xml_xmlnode2xmltype((xmlNodePtr)ws.doc);
	ret = (xmltype *)rv_newline((text *)ret);

	if (new_node)
		xmlFreeDoc(new_node);

	cleanup_ws(&ws);

	PG_RETURN_XML_P(ret);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

//--------------------------------------------------
// insertchildxmlbefore
//--------------------------------------------------
Datum
ivy_insertchildxmlbefore(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data = NULL;
	text	   *xpath_expr_text = NULL;
	text	   *child_expr_text = NULL;
	xmltype    *var = NULL;
	char	   *c_expr = NULL;
	char	   *xpath_expr = NULL;
	xmltype    *ret = NULL;
	text	   *full_path = NULL;
	char	   *cnodestr = NULL;
	int 		len;
	xpath_ws	ws;
	xmlChar	   *nodestring = NULL;
	xmlXPathObjectPtr res;

	StringInfoData result;

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
	{
		xpath_expr_text = PG_GETARG_TEXT_PP(1);
		xpath_expr = text_to_cstring(xpath_expr_text);
	}

	if (!fcinfo->args[2].isnull)
	{
		child_expr_text = PG_GETARG_TEXT_PP(2);
		c_expr = text_to_cstring(child_expr_text);
	}
	else
		ereport(ERROR, (errcode(ERRCODE_DATA_EXCEPTION),
				 errmsg("The document being inserted does not conform to specified child name")));

	if (!fcinfo->args[3].isnull)
	{
		var = PG_GETARG_XML_P(3);
		cnodestr = VARDATA(var);
		len = VARSIZE(var) - VARHDRSZ;
		nodestring = ivy_xmlCharStrndup(cnodestr, len);
	}
	else
		 PG_RETURN_XML_P(data);

	initStringInfo(&result);
	appendStringInfoString(&result, xpath_expr);
	appendStringInfoString(&result, "/");
	appendStringInfoString(&result, c_expr);

	full_path = cstring_to_text(result.data);
	pfree(result.data);

	res = ivy_xml_xpath(&ws, full_path, data, NULL);
	ivy_xml_addprevsiblingnode(res, nodestring);
	ret = (xmltype *)ivy_xml_xmlnode2xmltype((xmlNodePtr)ws.doc);
	ret = (xmltype *)rv_newline((text *)ret);

	cleanup_ws(&ws);

	PG_RETURN_XML_P(ret);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

Datum
ivy_insertchildxmlbefore2(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data = NULL;
	text	   *xpath_expr_text = NULL;
	text	   *child_expr_text = NULL;
	xmltype    *var = NULL;
	text	   *ns = NULL;
	xmltype    *ret = NULL;
	char	   *c_expr = NULL;
	char	   *xpath_expr = NULL;
	char	   *cns = NULL;
	text	   *full_path = NULL;
	char	   *cnodestr = NULL;
	int 		len;
	xpath_ws	ws;
	xmlChar	   *nodestring = NULL;
	xmlXPathObjectPtr res;

	StringInfoData result;

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
	{
		xpath_expr_text = PG_GETARG_TEXT_PP(1);
		xpath_expr = text_to_cstring(xpath_expr_text);
	}

	if (!fcinfo->args[2].isnull)
	{
		child_expr_text = PG_GETARG_TEXT_PP(2);
		c_expr = text_to_cstring(child_expr_text);
	}
	else
		ereport(ERROR, (errcode(ERRCODE_DATA_EXCEPTION),
				errmsg("The document being inserted does not conform to specified child name")));

	if (!fcinfo->args[3].isnull)
	{
		var = PG_GETARG_XML_P(3);
		cnodestr = VARDATA(var);
		len = VARSIZE(var) - VARHDRSZ;
		nodestring = ivy_xmlCharStrndup(cnodestr, len);
	}
	else
		PG_RETURN_XML_P(data);

	if (!fcinfo->args[4].isnull)
	{
		ns = PG_GETARG_TEXT_PP(4);
		cns = text_to_cstring(ns);
	}

	initStringInfo(&result);
	appendStringInfoString(&result, xpath_expr);
	appendStringInfoString(&result, "/");
	appendStringInfoString(&result, c_expr);

	full_path = cstring_to_text(result.data);
	pfree(result.data);

	res = ivy_xml_xpath(&ws, full_path, data, cns);
	ivy_xml_addprevsiblingnode(res, nodestring);
	ret = (xmltype *)ivy_xml_xmlnode2xmltype((xmlNodePtr)ws.doc);
	ret = (xmltype *)rv_newline((text *)ret);

	cleanup_ws(&ws);

	PG_RETURN_XML_P(ret);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

//-------------------------------------------------
// insertchildxmlafter
//-------------------------------------------------
Datum
ivy_insertchildxmlafter(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data = NULL;
	text	   *xpath_expr_text = NULL;
	text	   *child_expr_text = NULL;
	xmltype    *var= NULL;
	xmltype    *ret = NULL;
	char	   *c_expr = NULL;
	char	   *xpath_expr = NULL;
	text	   *full_path = NULL;
	char	   *cnodestr = NULL;
	int 		len;
	xpath_ws	ws;
	xmlChar	   *nodestring = NULL;
	xmlXPathObjectPtr res;

	StringInfoData result;

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
	{
		xpath_expr_text = PG_GETARG_TEXT_PP(1);
		xpath_expr = text_to_cstring(xpath_expr_text);
	}

	if (!fcinfo->args[2].isnull)
	{
		child_expr_text = PG_GETARG_TEXT_PP(2);
		c_expr = text_to_cstring(child_expr_text);
	}
	else
		ereport(ERROR, (errcode(ERRCODE_DATA_EXCEPTION),
				 errmsg("The document being inserted does not conform to specified child name")));

	if (!fcinfo->args[3].isnull)
	{
		var = PG_GETARG_XML_P(3);
		cnodestr = VARDATA(var);
		len = VARSIZE(var) - VARHDRSZ;
		nodestring = ivy_xmlCharStrndup(cnodestr, len);
	}
	else
		PG_RETURN_XML_P(data);

	initStringInfo(&result);
	appendStringInfoString(&result, xpath_expr);
	appendStringInfoString(&result, "/");
	appendStringInfoString(&result, c_expr);

	full_path = cstring_to_text(result.data);
	pfree(result.data);

	res = ivy_xml_xpath(&ws, full_path, data, NULL);
	ivy_xml_addnextsiblingnode(res, nodestring);
	ret = (xmltype *)ivy_xml_xmlnode2xmltype((xmlNodePtr)ws.doc);
	ret = (xmltype *)rv_newline((text *)ret);

	cleanup_ws(&ws);

	PG_RETURN_XML_P(ret);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

Datum
ivy_insertchildxmlafter2(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	xmltype    *data = NULL;
	text	   *xpath_expr_text = NULL;
	text	   *child_expr_text = NULL;
	xmltype    *var = NULL;
	text	   *ns = NULL;
	xmltype    *ret = NULL;
	char	   *c_expr = NULL;
	char	   *xpath_expr = NULL;
	char	   *cns = NULL;
	text	   *full_path = NULL;
	char	   *cnodestr = NULL;
	int 		len;
	xpath_ws	ws;
	xmlChar	   *nodestring = NULL;
	xmlXPathObjectPtr res;

	StringInfoData result;

	if (fcinfo->args[0].isnull)
		PG_RETURN_NULL();
	else
		data = PG_GETARG_XML_P(0);

	if (fcinfo->args[1].isnull)
		PG_RETURN_NULL();
	else
	{
		xpath_expr_text = PG_GETARG_TEXT_PP(1);
		xpath_expr = text_to_cstring(xpath_expr_text);
	}

	if (!fcinfo->args[2].isnull)
	{
		child_expr_text = PG_GETARG_TEXT_PP(2);
		c_expr = text_to_cstring(child_expr_text);
	}
	else
		ereport(ERROR, (errcode(ERRCODE_DATA_EXCEPTION),
				errmsg("The document being inserted does not conform to specified child name")));

	if (!fcinfo->args[3].isnull)
	{
		var = PG_GETARG_XML_P(3);
		cnodestr = VARDATA(var);
		len = VARSIZE(var) - VARHDRSZ;
		nodestring = ivy_xmlCharStrndup(cnodestr, len);
	}
	else
		PG_RETURN_XML_P(data);

	if (!fcinfo->args[4].isnull)
	{
		ns = PG_GETARG_TEXT_PP(4);
		cns = text_to_cstring(ns);
	}

	initStringInfo(&result);
	appendStringInfoString(&result, xpath_expr);
	appendStringInfoString(&result, "/");
	appendStringInfoString(&result, c_expr);

	full_path = cstring_to_text(result.data);
	pfree(result.data);

	res = ivy_xml_xpath(&ws, full_path, data, cns);
	ivy_xml_addnextsiblingnode(res, nodestring);
	ret = (xmltype *)ivy_xml_xmlnode2xmltype((xmlNodePtr)ws.doc);
	ret = (xmltype *)rv_newline((text *)ret);

	cleanup_ws(&ws);

	PG_RETURN_XML_P(ret);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

#ifdef USE_LIBXML
/* Keep the document, XPath and replacement strings in libxml's encoding. */
static text *
updatexml_utf8(text *value)
{
	char	   *data = VARDATA(value);
	char	   *utf8;

	utf8 = pg_server_to_any(data, VARSIZE(value) - VARHDRSZ, PG_UTF8);
	return utf8 == data ? value : cstring_to_text(utf8);
}

/*
 * The unlabelled serializer escapes character data, but writes DTD defaults
 * verbatim.  Use numeric references there too, without requiring a libxml
 * converter for the database encoding.  The document is about to be saved.
 */
static void
updatexml_escape_defaults(xmlDtdPtr dtd)
{
	xmlNodePtr	node;

	for (node = dtd->children; node; node = node->next)
	{
		xmlAttributePtr attr;
		const xmlChar *p;
		xmlChar    *escaped;
		StringInfoData value;

		if (node->type != XML_ATTRIBUTE_DECL)
			continue;
		attr = (xmlAttributePtr) node;
		p = attr->defaultValue;
		if (p == NULL || pg_is_ascii((const char *) p))
			continue;

		initStringInfo(&value);
		for (; *p; p += pg_utf_mblen(p))
		{
			if (*p < 0x80)
				appendStringInfoChar(&value, *p);
			else
				appendStringInfo(&value, "&#%u;", (unsigned) utf8_to_unicode(p));
		}
		escaped = xmlStrdup(BAD_CAST value.data);
		pfree(value.data);
		if (escaped == NULL)
			ereport(ERROR, (errcode(ERRCODE_OUT_OF_MEMORY),
							errmsg("could not copy XML attribute default")));
		if (!dtd->doc->dict || !xmlDictOwns(dtd->doc->dict, attr->defaultValue))
			xmlFree((xmlChar *) attr->defaultValue);
		attr->defaultValue = escaped;
	}
}

/*
 * Save non-UTF8 results in the database encoding. libxml emits character
 * references for unrepresentable text and an encoding declaration for
 * readers that would otherwise assume UTF-8.
 */
static xmltype *
updatexml_result(xmlDocPtr doc, PgXmlErrorContext *errcxt)
{
	int			dbenc = GetDatabaseEncoding();
	bool		rootless;
	bool		use_encoding;
	const char *encoding;
	xmlChar    *buf = NULL;
	int			len = 0;
	xmltype    *result;

	if (dbenc == PG_UTF8 || dbenc == PG_SQL_ASCII)
		return (xmltype *) ivy_xml_xmlnode2xmltype((xmlNodePtr) doc);

	rootless = xmlDocGetRootElement(doc) == NULL;

	/* Use external names such as ISO-8859-15 (LATIN9) and EUC-JP. */
	encoding = get_encoding_name_for_icu(dbenc);
	if (dbenc == PG_LATIN10)
		encoding = "ISO-8859-16";
	else if (dbenc == PG_WIN874)
		encoding = "CP874";
	else if (dbenc == PG_EUC_JIS_2004)
		encoding = "EUC-JISX0213";
	else if (encoding == NULL)
		encoding = GetDatabaseEncodingName();

	/*
	 * Without iconv a converter may be absent, or ICU may lose the
	 * character following an unrepresentable value (libxml 2.12).
	 * An unspecified encoding lets libxml escape non-ASCII text and
	 * attributes.  If names, comments or CDATA still need an encoding,
	 * use the normal serializer so readers get a matching declaration.
	 */
	use_encoding = !rootless && (dbenc == PG_LATIN1 || xmlHasFeature(XML_WITH_ICONV));
	if (!use_encoding)
	{
		const xmlChar *saved = doc->encoding;

		if (doc->intSubset != NULL)
			updatexml_escape_defaults(doc->intSubset);
		doc->encoding = NULL;
		xmlDocDumpFormatMemoryEnc(doc, &buf, &len, NULL, 1);
		doc->encoding = saved;
		if (!rootless && buf != NULL && !pg_xml_error_occurred(errcxt) &&
			!pg_is_ascii((const char *) buf))
		{
			xmlFree(buf);
			buf = NULL;
			use_encoding = true;
		}
	}
	if (use_encoding)
		xmlDocDumpFormatMemoryEnc(doc, &buf, &len, encoding, 1);
	PG_TRY();
	{
		const char *start = (const char *) buf;

		if (buf == NULL || len <= 0 || pg_xml_error_occurred(errcxt))
			xml_ereport(errcxt, ERROR, ERRCODE_INVALID_XML_DOCUMENT,
						"could not serialize XML in database encoding");

		/* A rootless result may still contain non-ASCII comments. */
		if ((rootless || !use_encoding || pg_is_ascii(start)) &&
			strncmp(start, "<?xml ", 6) == 0)
		{
			const char *body = strchr(start, '\n');

			if (body != NULL)
				start = body + 1;
		}
		if (rootless && !use_encoding)
			start = pg_any_to_server(start, strlen(start), PG_UTF8);
		result = (xmltype *) cstring_to_text(start);
	}
	PG_FINALLY();
	{
		xmlFree(buf);
	}
	PG_END_TRY();
	return result;
}
#endif

xmltype *
updatexml(List *args)
{
#ifdef USE_LIBXML
	int			nargs = list_length(args);
	text	   *input;
	char	   *ns = NULL;
	xpath_ws   *ws;
	PgXmlErrorContext *errcxt;
	xmltype    *ret;

	if (nargs < 3)
		ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR),
						errmsg("invalid XPath expression")));
	if (linitial(args) == NULL)
		return (xmltype *) cstring_to_text("");

	input = DatumGetTextP(PointerGetDatum(linitial(args)));
	if (VARSIZE(input) == VARHDRSZ)
		return (xmltype *) input;

	if (nargs % 2 == 0)
	{
		if (llast(args) != NULL)
			ns = text_to_cstring(updatexml_utf8(DatumGetTextP(PointerGetDatum(llast(args)))));
		nargs--;
	}

	/*
	 * Keep PostgreSQL's error and entity handlers active through
	 * serialization.
	 */
	ws = palloc0(sizeof(*ws));
	errcxt = pg_xml_init(PG_XML_STRICTNESS_ALL);
	PG_TRY();
	{
		init_ws_doc(ws, GetDatabaseEncoding() == PG_SQL_ASCII ?
					input : updatexml_utf8(input));
		for (int i = 1; i < nargs; i += 2)
		{
			void	   *path = list_nth(args, i);
			void	   *value = list_nth(args, i + 1);
			text	   *xpath;

			if (path == NULL)
				ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR),
								errmsg("invalid XPath expression")));
			xpath = updatexml_utf8(DatumGetTextP(PointerGetDatum(path)));
			if (VARSIZE(xpath) == VARHDRSZ)
				ereport(ERROR, (errcode(ERRCODE_INTERNAL_ERROR),
								errmsg("invalid XPath expression")));

			/* Namespace registration tokenizes its input in place. */
			ivy_xml_xpath2(ws, xpath, ws->doc, ns ? pstrdup(ns) : NULL);
			ivy_xml_replacenode(ws, value ? DatumGetTextP(PointerGetDatum(value)) : NULL,
								errcxt);
			cleanup_xpath(ws);
		}

		ret = updatexml_result(ws->doc, errcxt);
		if (pg_xml_error_occurred(errcxt))
			xml_ereport(errcxt, ERROR, ERRCODE_INVALID_XML_DOCUMENT,
						"could not serialize updated XML");
	}
	PG_CATCH();
	{
		cleanup_ws(ws);
		pg_xml_done(errcxt, true);
		PG_RE_THROW();
	}
	PG_END_TRY();

	cleanup_ws(ws);
	pfree(ws);
	pg_xml_done(errcxt, false);
	return (xmltype *) rv_newline((text *) ret);
#else
	NO_XML_SUPPORT();
	return NULL;
#endif
}

Datum ivy_xmlisvalid(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	if (fcinfo->args[0].isnull)
	{
		PG_RETURN_UINT32(1);
	}
	else
	{
		text *data = PG_GETARG_TEXT_PP(0);
		char *datastr = VARDATA(data);
		int32 len = VARSIZE(data) - VARHDRSZ;
		xmlDocPtr doc = NULL;
		if (len <= 0) /* Avoid crash */
		{
			PG_RETURN_BOOL(1);
		}
		doc = xmlReadMemory((const char *)datastr, len, NULL, NULL, XML_PARSE_NOBLANKS);
		if (doc)
		{
			xmlFreeDoc(doc);
			PG_RETURN_UINT32(1);
		}
		else
		{
			PG_RETURN_UINT32(0);
		}
	}
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}
