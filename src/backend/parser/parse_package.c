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
#include "catalog/pg_package.h"
#include "catalog/pg_type.h"
#include "commands/packagecmds.h"
#include "commands/dbcommands.h"
#include "miscadmin.h"

typedef struct PackageResolveCandidate
{
	PackageCacheKey pkey;
	int			startloc;
} PackageResolveCandidate;

/* useful functions */
static bool package_resolve_names(List *names, PackageCacheKey *pkey,
								  int *pkgname_startloc, bool exact_member);
static int	package_resolve_candidates(List *names,
									   PackageResolveCandidate candidates[3]);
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
 * Collect all candidate package resolutions for a qualified name list, ordered
 * from least-qualified to most-qualified:
 *   1. package.xxx...                            (startloc = 1, list_size >= 2)
 *   2. schema.package.xxx...                     (startloc = 2, list_size >= 3)
 *   3. database.schema.package.xxx...            (startloc = 3, list_size >= 4)
 *
 * Callers that allow multi-part member paths (e.g. pkg.rec_var.field) try
 * candidates in order with missing_ok = true until one resolves a member,
 * falling back to the remaining candidates before reporting an error.  This
 * preserves Oracle's preference for pkg.rec_var.field when pkg is in scope
 * while still resolving schema.pkg.member and database.schema.pkg.member when
 * an unqualified package happens to share the schema or database name.
 */
static int
package_resolve_candidates(List *names, PackageResolveCandidate candidates[3])
{
	char	   *first_name;
	int			list_size;
	int			ncandidates = 0;
	Oid			pkgoid;
	List	   *tmp;

	list_size = list_length(names);
	if (list_size < 2)
		return 0;

	first_name = strVal(linitial(names));

	/* 1. Unqualified package.xxx... */
	pkgoid = PkgnameGetPkgid(first_name);
	if (OidIsValid(pkgoid))
	{
		candidates[ncandidates].pkey = pkgoid;
		candidates[ncandidates].startloc = 1;
		ncandidates++;
	}

	/* 2. Schema-qualified schema.package.xxx... */
	if (list_size >= 3)
	{
		tmp = list_make2(linitial(names), lsecond(names));
		pkgoid = LookupPackageByNames(tmp, true);
		list_free(tmp);
		if (OidIsValid(pkgoid))
		{
			candidates[ncandidates].pkey = pkgoid;
			candidates[ncandidates].startloc = 2;
			ncandidates++;
		}
	}

	/* 3. Database- and schema-qualified database.schema.package.xxx... */
	if (list_size >= 4)
	{
		char	   *dbname = get_database_name(MyDatabaseId);

		if (dbname != NULL)
		{
			bool		db_match = (strcmp(first_name, dbname) == 0);

			pfree(dbname);
			if (db_match)
			{
				tmp = list_make2(lsecond(names), lthird(names));
				pkgoid = LookupPackageByNames(tmp, true);
				list_free(tmp);
				if (OidIsValid(pkgoid))
				{
					candidates[ncandidates].pkey = pkgoid;
					candidates[ncandidates].startloc = 3;
					ncandidates++;
				}
			}
		}
	}

	return ncandidates;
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
	PackageResolveCandidate candidates[3];
	int			ncandidates;
	int			list_size;

	Assert(pkey != NULL);

	ncandidates = package_resolve_candidates(names, candidates);
	if (ncandidates == 0)
		return false;

	list_size = list_length(names);
	for (int i = 0; i < ncandidates; i++)
	{
		if (!exact_member || candidates[i].startloc == list_size - 1)
		{
			*pkey = candidates[i].pkey;
			*pkgname_startloc = candidates[i].startloc;
			return true;
		}
	}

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
	PackageResolveCandidate candidates[3];
	int			ncandidates;
	AclResult	denied_acl = ACLCHECK_OK;
	Oid			denied_pkgoid = InvalidOid;

	if (ORA_PARSER != compatible_db)
		return NULL;

	ncandidates = package_resolve_candidates((List *) names, candidates);
	for (int i = 0; i < ncandidates; i++)
	{
		bool		is_last = (i == ncandidates - 1);
		AclResult	aclresult;
		PkgType    *pkgtype;

		/* check package usage */
		aclresult = pg_package_aclcheck(candidates[i].pkey, GetUserId(), ACL_EXECUTE);
		if (aclresult != ACLCHECK_OK)
		{
			if (!OidIsValid(denied_pkgoid))
			{
				denied_acl = aclresult;
				denied_pkgoid = candidates[i].pkey;
			}
			if (is_last)
				aclcheck_error(denied_acl, OBJECT_PACKAGE, get_package_name(denied_pkgoid));
			continue;
		}

		pkgtype = parse_package_type((List *) names, &candidates[i].pkey,
									 candidates[i].startloc,
									 is_last ? missing_ok : true);
		if (pkgtype != NULL)
		{
			pkgtype->pkgname_startloc = candidates[i].startloc;
			return pkgtype;
		}
	}

	if (OidIsValid(denied_pkgoid))
		aclcheck_error(denied_acl, OBJECT_PACKAGE, get_package_name(denied_pkgoid));

	return NULL;
}


/*
 * find var in a package
 */
PkgVar *
LookupPkgVarByvarnames(const List *names, bool missing_ok)
{
	PackageResolveCandidate candidates[3];
	int			ncandidates;
	AclResult	denied_acl = ACLCHECK_OK;
	Oid			denied_pkgoid = InvalidOid;

	if (ORA_PARSER != compatible_db)
		return NULL;

	ncandidates = package_resolve_candidates((List *) names, candidates);
	for (int i = 0; i < ncandidates; i++)
	{
		bool		is_last = (i == ncandidates - 1);
		AclResult	aclresult;
		PkgVar	   *pkgvar;

		/* check package usage */
		aclresult = pg_package_aclcheck(candidates[i].pkey, GetUserId(), ACL_EXECUTE);
		if (aclresult != ACLCHECK_OK)
		{
			if (!OidIsValid(denied_pkgoid))
			{
				denied_acl = aclresult;
				denied_pkgoid = candidates[i].pkey;
			}
			if (is_last)
				aclcheck_error(denied_acl, OBJECT_PACKAGE, get_package_name(denied_pkgoid));
			continue;
		}

		pkgvar = parse_package_var((List *) names, &candidates[i].pkey,
								   candidates[i].startloc,
								   is_last ? missing_ok : true);
		if (pkgvar != NULL)
			return pkgvar;
	}

	if (OidIsValid(denied_pkgoid))
		aclcheck_error(denied_acl, OBJECT_PACKAGE, get_package_name(denied_pkgoid));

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
	PackageResolveCandidate candidates[3];
	int			ncandidates;
	AclResult	denied_acl = ACLCHECK_OK;
	Oid			denied_pkgoid = InvalidOid;

	if (ORA_PARSER != compatible_db)
		return NULL;

	ncandidates = package_resolve_candidates((List *) names, candidates);
	for (int i = 0; i < ncandidates; i++)
	{
		bool		is_last = (i == ncandidates - 1);
		AclResult	aclresult;
		PkgEntry   *pkgentry;

		/* check package usage */
		aclresult = pg_package_aclcheck(candidates[i].pkey, GetUserId(), ACL_EXECUTE);
		if (aclresult != ACLCHECK_OK)
		{
			if (!OidIsValid(denied_pkgoid))
			{
				denied_acl = aclresult;
				denied_pkgoid = candidates[i].pkey;
			}
			if (is_last)
				aclcheck_error(denied_acl, OBJECT_PACKAGE, get_package_name(denied_pkgoid));
			continue;
		}

		pkgentry = parse_package_entry((List *) names, &candidates[i].pkey,
									   candidates[i].startloc,
									   is_last ? missing_ok : true);
		if (pkgentry != NULL)
			return pkgentry;
	}

	if (OidIsValid(denied_pkgoid))
		aclcheck_error(denied_acl, OBJECT_PACKAGE, get_package_name(denied_pkgoid));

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
