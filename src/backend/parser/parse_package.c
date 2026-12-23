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
 * File:parse_package.c
 *
 * Abstract:
 *		Definitions for the PLISQL Package parser
 *
 *
 * Portions Copyright (c) 2024-2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/backend/parser/parse_package.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"
#include "access/htup_details.h"
#include "parser/parse_package.h"
#include "utils/packagecache.h"
#include "utils/acl.h"
#include "utils/guc.h"
#include "utils/lsyscache.h"
#include "utils/ora_compatible.h"
#include "utils/syscache.h"
#include "catalog/namespace.h"
#include "catalog/pg_namespace.h"
#include "catalog/pg_package.h"
#include "catalog/pg_type.h"
#include "commands/packagecmds.h"
#include "commands/dbcommands.h"
#include "miscadmin.h"

/* useful functions */
static Oid	lookup_package_in_schema(const char *schemaname,
									 const char *pkgname,
									 Oid *denied_nspoid);
static bool first_name_is_current_db(List *names);
static bool package_resolve_stage(List *names, int stage,
								  PackageCacheKey *pkey,
								  int *startloc, Oid *denied_nspoid);
static bool package_resolve_names(List *names, PackageCacheKey *pkey,
								  int *pkgname_startloc, bool exact_member);
static PkgType *parse_package_type(List *names, PackageCacheKey *pkey,
				 int typename_startloc, bool missing_ok);
static PkgVar *parse_package_var(List *names, PackageCacheKey *pkey,
			 int varname_startloc, bool missing_ok);
static PkgEntry *parse_package_entry(List *names, PackageCacheKey *pkey,
			 int name_startloc, bool missing_ok);
static FuncDetailCode parse_package_func(ParseState *pstate, PackageCacheKey *pkey,
										 List *names, int varname_startloc,
										 List **fargs, /* return value */
										 List *fargnames,
										 int nargs,
										 Oid *argtypes,
										 bool expand_variadic,
										 bool expand_defaults,
										 bool proc_call,
										 Oid *funcid,	/* return value */
										 Oid *rettype,	/* return value */
										 bool *retset,	/* return value */
										 int *nvargs,	/* return value */
										 Oid *vatype,	/* return value */
										 Oid **true_typeids, /* return value */
										 List **argdefaults, /* return value */
										 void **pfunc,
										 bool missing_ok);


/*
 * Look up a package in a named schema without immediately raising on denied
 * schema USAGE.  If the schema exists and the caller lacks USAGE, record its
 * OID in *denied_nspoid (if not already set) and return InvalidOid so an
 * alternate interpretation or deferred permission error can be handled by the
 * caller.
 */
static Oid
lookup_package_in_schema(const char *schemaname, const char *pkgname,
						 Oid *denied_nspoid)
{
	Oid			nspoid;
	AclResult	aclresult;

	nspoid = get_namespace_oid(schemaname, true);
	if (!OidIsValid(nspoid))
		return InvalidOid;

	aclresult = object_aclcheck(NamespaceRelationId, nspoid,
								GetUserId(), ACL_USAGE);
	if (aclresult != ACLCHECK_OK)
	{
		if (denied_nspoid != NULL && !OidIsValid(*denied_nspoid))
			*denied_nspoid = nspoid;
		return InvalidOid;
	}

	return get_package_pkgid(pkgname, nspoid);
}

/*
 * Check whether the first component of names matches the current database name.
 */
static bool
first_name_is_current_db(List *names)
{
	char	   *dbname = get_database_name(MyDatabaseId);
	bool		match;

	if (dbname == NULL)
		return false;

	match = (strcmp(strVal(linitial(names)), dbname) == 0);
	pfree(dbname);
	return match;
}

/*
 * Lazily resolve a single qualification stage for a package reference:
 *   stage 0: unqualified package.xxx...            (startloc = 1, list_size >= 2)
 *   stage 1: schema.package.xxx...                 (startloc = 2, list_size >= 3)
 *   stage 2: database.schema.package.xxx...        (startloc = 3, list_size >= 4)
 *
 * Probing one stage at a time ensures a valid unqualified match (e.g. p.r.f)
 * never speculatively checks USAGE on an unrelated schema of the same name.
 */
static bool
package_resolve_stage(List *names, int stage, PackageCacheKey *pkey,
					  int *startloc, Oid *denied_nspoid)
{
	int			list_size = list_length(names);
	Oid			pkgoid = InvalidOid;

	switch (stage)
	{
		case 0:
			if (list_size >= 2)
			{
				pkgoid = PkgnameGetPkgid(strVal(linitial(names)));
				if (OidIsValid(pkgoid))
				{
					*pkey = pkgoid;
					*startloc = 1;
					return true;
				}
			}
			break;

		case 1:
			if (list_size >= 3)
			{
				pkgoid = lookup_package_in_schema(strVal(linitial(names)),
												  strVal(lsecond(names)),
												  denied_nspoid);
				if (OidIsValid(pkgoid))
				{
					*pkey = pkgoid;
					*startloc = 2;
					return true;
				}
			}
			break;

		case 2:
			if (list_size >= 4 && first_name_is_current_db(names))
			{
				pkgoid = lookup_package_in_schema(strVal(lsecond(names)),
												  strVal(lthird(names)),
												  denied_nspoid);
				if (OidIsValid(pkgoid))
				{
					*pkey = pkgoid;
					*startloc = 3;
					return true;
				}
			}
			break;
	}

	return false;
}

/*
 * Resolve a qualified name list to a single package OID and member start
 * index.  When exact_member is true (used for package function/procedure
 * lookups, where a routine name is always a single identifier directly under
 * the package), only the qualification level leaving exactly one trailing
 * component is considered:
 *   - list_size == 2: package.member             (startloc = 1)
 *   - list_size == 3: schema.package.member      (startloc = 2)
 *   - list_size == 4: database.schema.pkg.member (startloc = 3)
 */
static bool
package_resolve_names(List *names, PackageCacheKey *pkey,
					  int *pkgname_startloc, bool exact_member)
{
	int			list_size = list_length(names);
	Oid			denied_nspoid = InvalidOid;

	Assert(pkey != NULL);

	if (exact_member)
	{
		int			stage = list_size - 2;

		if (stage < 0 || stage > 2)
			return false;

		if (package_resolve_stage(names, stage, pkey, pkgname_startloc,
								  &denied_nspoid))
			return true;

		if (OidIsValid(denied_nspoid))
			aclcheck_error(ACLCHECK_NO_PRIV, OBJECT_SCHEMA,
						   get_namespace_name(denied_nspoid));

		return false;
	}

	for (int stage = 0; stage < 3; stage++)
	{
		if (package_resolve_stage(names, stage, pkey, pkgname_startloc,
								  &denied_nspoid))
			return true;
	}

	if (OidIsValid(denied_nspoid))
		aclcheck_error(ACLCHECK_NO_PRIV, OBJECT_SCHEMA,
					   get_namespace_name(denied_nspoid));

	return false;
}


/*
 * according pkey to parse package type
 *
 */

static PkgType *
parse_package_type(List *names, PackageCacheKey *pkey,
		 int typename_startloc, bool missing_ok)
{
	PackageCacheItem *item;
	Oid basetypeid;
	void *type;
	PkgType *pkgtype;
	int32	basetypmod = -1;

	if (PackageCacheIsValid(pkey, false))
		item = PackageCacheLookup(pkey);
	else
		item = PackageHandle(*pkey, false);

	Assert(item != NULL);
	plisql_internel_funcs_init();
	type = plisql_internal_funcs.package_parse(NULL, item, names, typename_startloc,
							 PACKAGE_PARSE_TYPE, &basetypeid, 
							 &basetypmod, NULL, 
							 NULL, NULL, 0, NULL, false, false,
							 NULL, NULL, NULL, NULL, NULL, NULL,
							 NULL, NULL,
							 missing_ok);
	if (type == NULL)
		return NULL;

	pkgtype = palloc(sizeof(PkgType));
	pkgtype->pkgoid = *pkey;
	pkgtype->basetypid = basetypeid;
	pkgtype->item = item;
	pkgtype->value = type;
	pkgtype->basetypmod = basetypmod;

	return pkgtype;
 }


/*
 * according to pkey to parse package var
 *
 */

static PkgVar *
parse_package_var(List *names, PackageCacheKey *pkey,
			 int varname_startloc, bool missing_ok)
{
	PackageCacheItem *item;
	void *var;
	PkgVar *pkgvar;


	if (PackageCacheIsValid(pkey, false))
		item = PackageCacheLookup(pkey);
	else
		item = PackageHandle(*pkey, false);

	Assert(item != NULL);
	plisql_internel_funcs_init();
	var = plisql_internal_funcs.package_parse(NULL, item, names, varname_startloc,
							 PACKAGE_PARSE_VAR, NULL, 
							 NULL, NULL, 
							 NULL, NULL, 0, NULL, false, false,
							 NULL, NULL, NULL, NULL, NULL, NULL,
							 NULL, NULL,
							 missing_ok);
	if (var == NULL)
		return NULL;

	pkgvar = palloc(sizeof(PkgVar));
	pkgvar->pkgoid = *pkey;
	pkgvar->value = (Datum) var;
	pkgvar->item = item;

	return pkgvar;
}

/*
 * according to pkey to parse package'var or type
 *
 */
PkgEntry *
parse_package_entry(List *names, PackageCacheKey *pkey,
				 int name_startloc, bool missing_ok)
{
	PackageCacheItem *item;
	int	 entry_type;
	PkgEntry *entry;
	void *value;

	if (PackageCacheIsValid(pkey, false))
		item = PackageCacheLookup(pkey);
	else
		item = PackageHandle(*pkey, false);

	Assert(item != NULL);
	plisql_internel_funcs_init();
	value = plisql_internal_funcs.package_parse(NULL, item, names, name_startloc,
									 PACKAGE_PARSE_ENTRY, NULL, 
									 NULL, &entry_type,
									 NULL, NULL, 0, NULL, false, false,
									 NULL, NULL, NULL, NULL, NULL, NULL,
									 NULL, NULL,
									 missing_ok);

	if (value == NULL)
		return NULL;

	entry = palloc0(sizeof(PkgEntry));

	entry->type = entry_type;
	entry->value = value;
	entry->item = item;

	return entry;
}


/*
 * according to pkey,parsing a func in package
 *
 */
static FuncDetailCode
parse_package_func(ParseState *pstate, PackageCacheKey *pkey,
						List *names, int varname_startloc,
						List **fargs, /* return value */
						List *fargnames,
						int nargs,
						Oid *argtypes,
						bool expand_variadic,
						bool expand_defaults,
						bool proc_call,
						Oid *funcid,	/* return value */
						Oid *rettype,	/* return value */
						bool *retset,	/* return value */
						int *nvargs,	/* return value */
						Oid *vatype,	/* return value */
						Oid **true_typeids, /* return value */
						List **argdefaults, /* return value */
						void **pfunc,		/* return value */
						bool missing_ok)
{
	PackageCacheItem *item;
	FuncDetailCode result;
	package_parse_flags flags;

	if (PackageCacheIsValid(pkey, false))
		item = PackageCacheLookup(pkey);
	else
		item = PackageHandle(*pkey, false);

	Assert(item != NULL);
	if (proc_call)
		flags = PACKAGE_PARSE_PROC;
	else
		flags = PACKAGE_PARSE_FUNC;
	plisql_internel_funcs_init();
	result = (FuncDetailCode) (uintptr_t) plisql_internal_funcs.package_parse(pstate,
										item, names,
										varname_startloc,
										flags,
										NULL,
										NULL,
										NULL,
										fargs, /* return value */
										fargnames,
										nargs,
										argtypes,
										expand_variadic,
										expand_defaults,
										funcid,	/* return value */
										rettype,	/* return value */
										retset,	/* return value */
										nvargs,	/* return value */
										vatype,	/* return value */
										true_typeids, /* return value */
										argdefaults, /* return value */
										pfunc,		/* return value */
										missing_ok);

	return result;
}


/*
 * find typname in a package
 */
PkgType *
LookupPkgTypeByTypename(const List *names, bool missing_ok)
{
	int			list_size;
	Oid			denied_nspoid = InvalidOid;
	PackageCacheKey fallback_pkey = InvalidOid;
	int			fallback_startloc = 0;

	if (ORA_PARSER != compatible_db)
		return NULL;

	list_size = list_length(names);
	if (list_size < 2)
		return NULL;

	for (int stage = 0; stage < 3; stage++)
	{
		PackageCacheKey pkey;
		int			startloc;
		AclResult	aclresult;
		bool		may_have_later;
		PkgType    *pkgtype;

		if (!package_resolve_stage((List *) names, stage, &pkey, &startloc,
								   &denied_nspoid))
			continue;

		/*
		 * Enforce EXECUTE on the resolved package immediately; a revoked
		 * preferred binding must fail rather than falling through to another
		 * package.
		 */
		aclresult = pg_package_aclcheck(pkey, GetUserId(), ACL_EXECUTE);
		if (aclresult != ACLCHECK_OK)
			aclcheck_error(aclresult, OBJECT_PACKAGE, get_package_name(pkey));

		may_have_later = (stage == 0 && list_size >= 3) ||
			(stage == 1 && list_size >= 4);

		pkgtype = parse_package_type((List *) names, &pkey, startloc,
									 may_have_later ? true : missing_ok);
		if (pkgtype != NULL)
		{
			pkgtype->pkgname_startloc = startloc;
			return pkgtype;
		}

		fallback_pkey = pkey;
		fallback_startloc = startloc;
	}

	if (OidIsValid(fallback_pkey))
	{
		if (!missing_ok)
		{
			PkgType    *pkgtype = parse_package_type((List *) names,
													 &fallback_pkey,
													 fallback_startloc, false);

			if (pkgtype != NULL)
				pkgtype->pkgname_startloc = fallback_startloc;
			return pkgtype;
		}
		return NULL;
	}

	if (OidIsValid(denied_nspoid))
		aclcheck_error(ACLCHECK_NO_PRIV, OBJECT_SCHEMA,
					   get_namespace_name(denied_nspoid));

	return NULL;
}


/*
 * find var in a package
 */
PkgVar *
LookupPkgVarByvarnames(const List *names, bool missing_ok)
{
	int			list_size;
	Oid			denied_nspoid = InvalidOid;
	PackageCacheKey fallback_pkey = InvalidOid;
	int			fallback_startloc = 0;

	if (ORA_PARSER != compatible_db)
		return NULL;

	list_size = list_length(names);
	if (list_size < 2)
		return NULL;

	for (int stage = 0; stage < 3; stage++)
	{
		PackageCacheKey pkey;
		int			startloc;
		AclResult	aclresult;
		bool		may_have_later;
		PkgVar	   *pkgvar;

		if (!package_resolve_stage((List *) names, stage, &pkey, &startloc,
								   &denied_nspoid))
			continue;

		aclresult = pg_package_aclcheck(pkey, GetUserId(), ACL_EXECUTE);
		if (aclresult != ACLCHECK_OK)
			aclcheck_error(aclresult, OBJECT_PACKAGE, get_package_name(pkey));

		may_have_later = (stage == 0 && list_size >= 3) ||
			(stage == 1 && list_size >= 4);

		pkgvar = parse_package_var((List *) names, &pkey, startloc,
								   may_have_later ? true : missing_ok);
		if (pkgvar != NULL)
			return pkgvar;

		fallback_pkey = pkey;
		fallback_startloc = startloc;
	}

	if (OidIsValid(fallback_pkey))
	{
		if (!missing_ok)
			return parse_package_var((List *) names, &fallback_pkey,
									 fallback_startloc, false);
		return NULL;
	}

	if (OidIsValid(denied_nspoid))
		aclcheck_error(ACLCHECK_NO_PRIV, OBJECT_SCHEMA,
					   get_namespace_name(denied_nspoid));

	return NULL;
}


/*
 * find type or var in a package
 * we support this function, because
 * plsql support this : array := pkg.collect_type(var1)
 * to use type to construct
 *
 */
PkgEntry *
LookupPkgEntryByTypename(const List *names, bool missing_ok)
{
	int			list_size;
	Oid			denied_nspoid = InvalidOid;
	PackageCacheKey fallback_pkey = InvalidOid;
	int			fallback_startloc = 0;

	if (ORA_PARSER != compatible_db)
		return NULL;

	list_size = list_length(names);
	if (list_size < 2)
		return NULL;

	for (int stage = 0; stage < 3; stage++)
	{
		PackageCacheKey pkey;
		int			startloc;
		AclResult	aclresult;
		bool		may_have_later;
		PkgEntry   *pkgentry;

		if (!package_resolve_stage((List *) names, stage, &pkey, &startloc,
								   &denied_nspoid))
			continue;

		aclresult = pg_package_aclcheck(pkey, GetUserId(), ACL_EXECUTE);
		if (aclresult != ACLCHECK_OK)
			aclcheck_error(aclresult, OBJECT_PACKAGE, get_package_name(pkey));

		may_have_later = (stage == 0 && list_size >= 3) ||
			(stage == 1 && list_size >= 4);

		pkgentry = parse_package_entry((List *) names, &pkey, startloc,
									   may_have_later ? true : missing_ok);
		if (pkgentry != NULL)
			return pkgentry;

		fallback_pkey = pkey;
		fallback_startloc = startloc;
	}

	if (OidIsValid(fallback_pkey))
	{
		if (!missing_ok)
			return parse_package_entry((List *) names, &fallback_pkey,
									   fallback_startloc, false);
		return NULL;
	}

	if (OidIsValid(denied_nspoid))
		aclcheck_error(ACLCHECK_NO_PRIV, OBJECT_SCHEMA,
					   get_namespace_name(denied_nspoid));

	return NULL;
}


/*
 * find a func in package
 */
FuncDetailCode
LookupPkgFunc(ParseState *pstate, List *funcname,
					List **fargs, /* return value */
					List *fargnames,
					int nargs,
					Oid *argtypes,
					bool expand_variadic,
					bool expand_defaults,
					bool proc_call,
					Oid *funcid,	/* return value */
					Oid *rettype,	/* return value */
					bool *retset,	/* return value */
					int *nvargs,	/* return value */
					Oid *vatype,	/* return value */
					Oid **true_typeids, /* return value */
					List **argdefaults, /* return value */
					void **pfunc,		/* return value */
					Oid *pkgoid,		/* return value */
					bool missing_ok)

{
	PackageCacheKey pkey;
	int funcname_startloc;
	AclResult aclresult;

	if (ORA_PARSER != compatible_db)
		return FUNCDETAIL_NOTFOUND;

	if (!package_resolve_names(funcname, &pkey, &funcname_startloc, true))
		return FUNCDETAIL_NOTFOUND;

	*pkgoid = pkey;

	/*
	 * Object methods are an implementation detail of the type, so access is
	 * governed by USAGE on the type rather than EXECUTE on the hidden package.
	 */
	{
		HeapTuple	packageTuple;
		Form_pg_package packageForm;

		packageTuple = SearchSysCache1(PKGOID, ObjectIdGetDatum(pkey));
		if (!HeapTupleIsValid(packageTuple))
			elog(ERROR, "cache lookup failed for package %u", pkey);
		packageForm = (Form_pg_package) GETSTRUCT(packageTuple);
		if (OidIsValid(packageForm->pkgtypeoid))
		{
			Oid			typeOid = packageForm->pkgtypeoid;

			ReleaseSysCache(packageTuple);
			aclresult = object_aclcheck(TypeRelationId, typeOid,
										GetUserId(), ACL_USAGE);
			if (aclresult != ACLCHECK_OK)
				aclcheck_error_type(aclresult, typeOid);
		}
		else
		{
			ReleaseSysCache(packageTuple);
			aclresult = pg_package_aclcheck(pkey, GetUserId(), ACL_EXECUTE);
			if (aclresult != ACLCHECK_OK)
				aclcheck_error(aclresult, OBJECT_PACKAGE, get_package_name(pkey));
		}
	}

	return parse_package_func(pstate, &pkey, funcname,
			 funcname_startloc, fargs, fargnames, nargs,
			 argtypes, expand_variadic, expand_defaults,
			 proc_call, funcid, rettype, retset,
			 nvargs, vatype, true_typeids, argdefaults,
			 pfunc, missing_ok);
}
