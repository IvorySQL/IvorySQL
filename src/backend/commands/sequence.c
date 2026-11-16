/*-------------------------------------------------------------------------
 *
 * sequence.c
 *	  PostgreSQL sequences support code.
 *
 * Portions Copyright (c) 1996-2026, PostgreSQL Global Development Group
 * Portions Copyright (c) 1994, Regents of the University of California
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 *
 * IDENTIFICATION
 *	  src/backend/commands/sequence.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"
#include <math.h>

#include "access/htup_details.h"
#include "access/multixact.h"
#include "access/relation.h"
#include "access/sequence.h"
#include "access/table.h"
#include "access/transam.h"
#include "access/xact.h"
#include "access/xloginsert.h"
#include "catalog/dependency.h"
#include "catalog/indexing.h"
#include "catalog/namespace.h"
#include "catalog/objectaccess.h"
#include "catalog/pg_sequence.h"
#include "catalog/pg_type.h"
#include "catalog/storage_xlog.h"
#include "commands/defrem.h"
#include "commands/sequence.h"
#include "commands/sequence_xlog.h"
#include "commands/tablecmds.h"
#include "funcapi.h"
#include "miscadmin.h"
#include "nodes/makefuncs.h"
#include "parser/parse_type.h"
#include "storage/bufmgr.h"
#include "storage/lmgr.h"
#include "storage/proc.h"
#include "storage/smgr.h"
#include "utils/acl.h"
#include "utils/builtins.h"
#include "utils/lsyscache.h"
#include "utils/pg_lsn.h"
#include "utils/resowner.h"
#include "utils/syscache.h"
#include "utils/varlena.h"
#include "utils/guc.h"
#include "utils/ora_compatible.h"
#include "catalog/pg_namespace_d.h"
#include "common/fe_memutils.h"


/*
 * We don't want to log each fetching of a value from a sequence,
 * so we pre-log a few fetches in advance. In the event of
 * crash we can lose (skip over) as many values as we pre-logged.
 */
#define SEQ_LOG_VALS	32

/*
 * We store a SeqTable item for every sequence we have touched in the current
 * session.  This is needed to hold onto nextval/currval state.  (We can't
 * rely on the relcache, since it's only, well, a cache, and may decide to
 * discard entries.)
 */
typedef struct SeqTableData
{
	Oid			relid;			/* pg_class OID of this sequence (hash key) */
	RelFileNumber filenumber;	/* last seen relfilenumber of this sequence */
	LocalTransactionId lxid;	/* xact in which we last did a seq op */
	bool		last_valid;		/* do we have a valid "last" value? */
	int64		last;			/* value last returned by nextval */
	int64		cached;			/* last value already cached for nextval */
	/* if last != cached, we have not used up all the cached values */
	int64		increment;		/* copy of sequence's increment field */
	/* note that increment is zero until we first do nextval_internal() */
	int64		scale_value;
	/* SCALE settings that scale_value was built from */
	bool		scale_extend;
	int			scale_bits;
	/* is "last" from nextval, and the SCALE offset of the value it returned */
	bool		last_from_nextval;
	int64		last_offset;
} SeqTableData;

typedef SeqTableData *SeqTable;

static HTAB *seqhashtab = NULL; /* hash table for SeqTable items */
static int64	session_id = 0;
static int32	scale_value = 0;

/*
 * last_used_seq is updated by nextval() to point to the last used
 * sequence.
 */
static SeqTableData *last_used_seq = NULL;

static void fill_seq_with_data(Relation rel, HeapTuple tuple);
static void fill_seq_fork_with_data(Relation rel, HeapTuple tuple, ForkNumber forkNum);
static Relation lock_and_open_sequence(SeqTable seq);
static void create_seq_hashtable(void);
static void init_sequence(Oid relid, SeqTable *p_elm, Relation *p_rel);
static Form_pg_sequence_data read_seq_tuple(Relation rel,
											Buffer *buf, HeapTuple seqdatatuple);
static void init_params(ParseState *pstate, List *options, bool for_identity,
						bool isInit, char seq_type,
						Form_pg_sequence seqform,
						int64 *last_value,
						bool *reset_state,
						bool *is_called,
						bool *need_seq_rewrite,
						List **owned_by, SeqTable seqelm);
static void process_owned_by(Relation seqrel, List *owned_by, bool for_identity);
static bool seq_is_scale(int16 seq_flag);
static bool seq_is_extend(int16 seq_flag);
static bool seq_is_session(int16 seq_flag);


/*
 * DefineSequence
 *				Creates a new sequence relation
 */
ObjectAddress
DefineSequence(ParseState *pstate, CreateSeqStmt *seq)
{
	FormData_pg_sequence seqform;
	int64		last_value;
	bool		reset_state;
	bool		is_called;
	bool		need_seq_rewrite;
	List	   *owned_by;
	CreateStmt *stmt = makeNode(CreateStmt);
	Oid			seqoid;
	ObjectAddress address;
	Relation	rel;
	HeapTuple	tuple;
	TupleDesc	tupDesc;
	Datum		value[SEQ_COL_LASTCOL];
	bool		null[SEQ_COL_LASTCOL];
	Datum		pgs_values[Natts_pg_sequence];
	bool		pgs_nulls[Natts_pg_sequence];
	int			i;

	/*
	 * If if_not_exists was given and a relation with the same name already
	 * exists, bail out. (Note: we needn't check this when not if_not_exists,
	 * because DefineRelation will complain anyway.)
	 */
	if (seq->if_not_exists)
	{
		RangeVarGetAndCheckCreationNamespace(seq->sequence, NoLock, &seqoid);
		if (OidIsValid(seqoid))
		{
			/*
			 * If we are in an extension script, insist that the pre-existing
			 * object be a member of the extension, to avoid security risks.
			 */
			ObjectAddressSet(address, RelationRelationId, seqoid);
			checkMembershipInCurrentExtension(&address);

			/* OK to skip */
			ereport(NOTICE,
					(errcode(ERRCODE_DUPLICATE_TABLE),
					 errmsg("relation \"%s\" already exists, skipping",
							seq->sequence->relname)));
			return InvalidObjectAddress;
		}
	}

	/* Check and set all option values */
	init_params(pstate, seq->options, seq->for_identity, true, seq->seq_type,
				&seqform, &last_value, &reset_state, &is_called,
				&need_seq_rewrite, &owned_by, NULL);

	/*
	 * Create relation (and fill value[] and null[] for the tuple)
	 */
	stmt->tableElts = NIL;
	for (i = SEQ_COL_FIRSTCOL; i <= SEQ_COL_LASTCOL; i++)
	{
		ColumnDef  *coldef = NULL;

		switch (i)
		{
			case SEQ_COL_LASTVAL:
				coldef = makeColumnDef("last_value", INT8OID, -1, InvalidOid);
				value[i - 1] = Int64GetDatumFast(last_value);
				break;
			case SEQ_COL_LOG:
				coldef = makeColumnDef("log_cnt", INT8OID, -1, InvalidOid);
				value[i - 1] = Int64GetDatum((int64) 0);
				break;
			case SEQ_COL_CALLED:
				coldef = makeColumnDef("is_called", BOOLOID, -1, InvalidOid);
				value[i - 1] = BoolGetDatum(false);
				break;
		}

		coldef->is_not_null = true;
		null[i - 1] = false;

		stmt->tableElts = lappend(stmt->tableElts, coldef);
	}

	stmt->relation = seq->sequence;
	stmt->inhRelations = NIL;
	stmt->constraints = NIL;
	stmt->options = NIL;
	stmt->oncommit = ONCOMMIT_NOOP;
	stmt->tablespacename = NULL;
	stmt->if_not_exists = seq->if_not_exists;
	stmt->with_rowid_seq = seq->with_rowid;

	address = DefineRelation(stmt, RELKIND_SEQUENCE, seq->ownerId, NULL, NULL);
	seqoid = address.objectId;
	Assert(seqoid != InvalidOid);

	rel = sequence_open(seqoid, AccessExclusiveLock);
	tupDesc = RelationGetDescr(rel);

	/* now initialize the sequence's data */
	tuple = heap_form_tuple(tupDesc, value, null);
	fill_seq_with_data(rel, tuple);

	/* process OWNED BY if given */
	if (owned_by)
		process_owned_by(rel, owned_by, seq->for_identity);

	sequence_close(rel, NoLock);

	/* fill in pg_sequence */
	rel = table_open(SequenceRelationId, RowExclusiveLock);
	tupDesc = RelationGetDescr(rel);

	memset(pgs_nulls, 0, sizeof(pgs_nulls));

	pgs_values[Anum_pg_sequence_seqrelid - 1] = ObjectIdGetDatum(seqoid);
	pgs_values[Anum_pg_sequence_seqtypid - 1] = ObjectIdGetDatum(seqform.seqtypid);
	pgs_values[Anum_pg_sequence_seqstart - 1] = Int64GetDatumFast(seqform.seqstart);
	pgs_values[Anum_pg_sequence_seqincrement - 1] = Int64GetDatumFast(seqform.seqincrement);
	pgs_values[Anum_pg_sequence_seqmax - 1] = Int64GetDatumFast(seqform.seqmax);
	pgs_values[Anum_pg_sequence_seqmin - 1] = Int64GetDatumFast(seqform.seqmin);
	pgs_values[Anum_pg_sequence_seqcache - 1] = Int64GetDatumFast(seqform.seqcache);
	pgs_values[Anum_pg_sequence_seqcycle - 1] = BoolGetDatum(seqform.seqcycle);
	pgs_values[Anum_pg_sequence_flags - 1] = Int16GetDatum(seqform.flags);

	tuple = heap_form_tuple(tupDesc, pgs_values, pgs_nulls);
	CatalogTupleInsert(rel, tuple);

	heap_freetuple(tuple);
	table_close(rel, RowExclusiveLock);

	return address;
}

/*
 * Reset a sequence to its initial value.
 *
 * The change is made transactionally, so that on failure of the current
 * transaction, the sequence will be restored to its previous state.
 * We do that by creating a whole new relfilenumber for the sequence; so this
 * works much like the rewriting forms of ALTER TABLE.
 *
 * Caller is assumed to have acquired AccessExclusiveLock on the sequence,
 * which must not be released until end of transaction.  Caller is also
 * responsible for permissions checking.
 */
void
ResetSequence(Oid seq_relid)
{
	Relation	seq_rel;
	SeqTable	elm;
	Form_pg_sequence_data seq;
	Buffer		buf;
	HeapTupleData seqdatatuple;
	HeapTuple	tuple;
	HeapTuple	pgstuple;
	Form_pg_sequence pgsform;
	int64		startv;

	/*
	 * Read the old sequence.  This does a bit more work than really
	 * necessary, but it's simple, and we do want to double-check that it's
	 * indeed a sequence.
	 */
	init_sequence(seq_relid, &elm, &seq_rel);
	(void) read_seq_tuple(seq_rel, &buf, &seqdatatuple);

	pgstuple = SearchSysCache1(SEQRELID, ObjectIdGetDatum(seq_relid));
	if (!HeapTupleIsValid(pgstuple))
		elog(ERROR, "cache lookup failed for sequence %u", seq_relid);
	pgsform = (Form_pg_sequence) GETSTRUCT(pgstuple);
	startv = pgsform->seqstart;
	ReleaseSysCache(pgstuple);

	/*
	 * Copy the existing sequence tuple.
	 */
	tuple = heap_copytuple(&seqdatatuple);

	/* Now we're done with the old page */
	UnlockReleaseBuffer(buf);

	/*
	 * Modify the copied tuple to execute the restart (compare the RESTART
	 * action in AlterSequence)
	 */
	seq = (Form_pg_sequence_data) GETSTRUCT(tuple);
	seq->last_value = startv;
	seq->is_called = false;
	seq->log_cnt = 0;

	/*
	 * Create a new storage file for the sequence.
	 */
	RelationSetNewRelfilenumber(seq_rel, seq_rel->rd_rel->relpersistence);

	/*
	 * Ensure sequence's relfrozenxid is at 0, since it won't contain any
	 * unfrozen XIDs.  Same with relminmxid, since a sequence will never
	 * contain multixacts.
	 */
	Assert(seq_rel->rd_rel->relfrozenxid == InvalidTransactionId);
	Assert(seq_rel->rd_rel->relminmxid == InvalidMultiXactId);

	/*
	 * Insert the modified tuple into the new storage file.
	 */
	fill_seq_with_data(seq_rel, tuple);

	/* Clear local cache so that we don't think we have cached numbers */
	/* Note that we do not change the currval() state */
	elm->cached = elm->last;

	sequence_close(seq_rel, NoLock);
}

/*
 * Initialize a sequence's relation with the specified tuple as content
 *
 * This handles unlogged sequences by writing to both the main and the init
 * fork as necessary.
 */
static void
fill_seq_with_data(Relation rel, HeapTuple tuple)
{
	fill_seq_fork_with_data(rel, tuple, MAIN_FORKNUM);

	if (rel->rd_rel->relpersistence == RELPERSISTENCE_UNLOGGED)
	{
		SMgrRelation srel;

		srel = smgropen(rel->rd_locator, INVALID_PROC_NUMBER);
		smgrcreate(srel, INIT_FORKNUM, false);
		log_smgrcreate(&rel->rd_locator, INIT_FORKNUM);
		fill_seq_fork_with_data(rel, tuple, INIT_FORKNUM);
		FlushRelationBuffers(rel);
		smgrclose(srel);
	}
}

/*
 * Initialize a sequence's relation fork with the specified tuple as content
 */
static void
fill_seq_fork_with_data(Relation rel, HeapTuple tuple, ForkNumber forkNum)
{
	Buffer		buf;
	Page		page;
	sequence_magic *sm;
	OffsetNumber offnum;

	/* Initialize first page of relation with special magic number */

	buf = ExtendBufferedRel(BMR_REL(rel), forkNum, NULL,
							EB_LOCK_FIRST | EB_SKIP_EXTENSION_LOCK);
	Assert(BufferGetBlockNumber(buf) == 0);

	page = BufferGetPage(buf);

	PageInit(page, BufferGetPageSize(buf), sizeof(sequence_magic));
	sm = (sequence_magic *) PageGetSpecialPointer(page);
	sm->magic = SEQ_MAGIC;

	/* Now insert sequence tuple */

	/*
	 * Since VACUUM does not process sequences, we have to force the tuple to
	 * have xmin = FrozenTransactionId now.  Otherwise it would become
	 * invisible to SELECTs after 2G transactions.  It is okay to do this
	 * because if the current transaction aborts, no other xact will ever
	 * examine the sequence tuple anyway.
	 */
	HeapTupleHeaderSetXmin(tuple->t_data, FrozenTransactionId);
	HeapTupleHeaderSetXminFrozen(tuple->t_data);
	HeapTupleHeaderSetCmin(tuple->t_data, FirstCommandId);
	HeapTupleHeaderSetXmax(tuple->t_data, InvalidTransactionId);
	tuple->t_data->t_infomask |= HEAP_XMAX_INVALID;
	ItemPointerSet(&tuple->t_data->t_ctid, 0, FirstOffsetNumber);

	/* check the comment above nextval_internal()'s equivalent call. */
	if (RelationNeedsWAL(rel))
		GetTopTransactionId();

	START_CRIT_SECTION();

	MarkBufferDirty(buf);

	offnum = PageAddItem(page, tuple->t_data, tuple->t_len, InvalidOffsetNumber, false, false);
	if (offnum != FirstOffsetNumber)
		elog(ERROR, "failed to add sequence tuple to page");

	/* XLOG stuff */
	if (RelationNeedsWAL(rel) || forkNum == INIT_FORKNUM)
	{
		xl_seq_rec	xlrec;
		XLogRecPtr	recptr;

		XLogBeginInsert();
		XLogRegisterBuffer(0, buf, REGBUF_WILL_INIT);

		xlrec.locator = rel->rd_locator;

		XLogRegisterData(&xlrec, sizeof(xl_seq_rec));
		XLogRegisterData(tuple->t_data, tuple->t_len);

		recptr = XLogInsert(RM_SEQ_ID, XLOG_SEQ_LOG);

		PageSetLSN(page, recptr);
	}

	END_CRIT_SECTION();

	UnlockReleaseBuffer(buf);
}

/*
 * AlterSequence
 *
 * Modify the definition of a sequence relation
 */
ObjectAddress
AlterSequence(ParseState *pstate, AlterSeqStmt *stmt)
{
	Oid			relid;
	SeqTable	elm;
	Relation	seqrel;
	Buffer		buf;
	HeapTupleData datatuple;
	Form_pg_sequence seqform;
	Form_pg_sequence_data newdataform;
	bool		need_seq_rewrite;
	List	   *owned_by;
	ObjectAddress address;
	Relation	rel;
	HeapTuple	seqtuple;
	bool		reset_state = false;
	bool		is_called;
	int64		last_value;
	HeapTuple	newdatatuple;

	/* Open and lock sequence, and check for ownership along the way. */
	relid = RangeVarGetRelidExtended(stmt->sequence,
									 ShareRowExclusiveLock,
									 stmt->missing_ok ? RVR_MISSING_OK : 0,
									 RangeVarCallbackOwnsRelation,
									 NULL);
	if (relid == InvalidOid)
	{
		ereport(NOTICE,
				(errmsg("relation \"%s\" does not exist, skipping",
						stmt->sequence->relname)));
		return InvalidObjectAddress;
	}

	init_sequence(relid, &elm, &seqrel);

	rel = table_open(SequenceRelationId, RowExclusiveLock);
	seqtuple = SearchSysCacheCopy1(SEQRELID,
								   ObjectIdGetDatum(relid));
	if (!HeapTupleIsValid(seqtuple))
		elog(ERROR, "cache lookup failed for sequence %u",
			 relid);

	seqform = (Form_pg_sequence) GETSTRUCT(seqtuple);

	/* lock page buffer and read tuple into new sequence structure */
	(void) read_seq_tuple(seqrel, &buf, &datatuple);

	/* copy the existing sequence data tuple, so it can be modified locally */
	newdatatuple = heap_copytuple(&datatuple);
	newdataform = (Form_pg_sequence_data) GETSTRUCT(newdatatuple);
	last_value = newdataform->last_value;
	is_called = newdataform->is_called;

	UnlockReleaseBuffer(buf);

	/* Check and set new values */
	init_params(pstate, stmt->options, stmt->for_identity, false, 0,
				seqform, &last_value, &reset_state, &is_called,
				&need_seq_rewrite, &owned_by, elm);

	/* If needed, rewrite the sequence relation itself */
	if (need_seq_rewrite)
	{
		/* check the comment above nextval_internal()'s equivalent call. */
		if (RelationNeedsWAL(seqrel))
			GetTopTransactionId();

		/*
		 * Create a new storage file for the sequence, making the state
		 * changes transactional.
		 */
		RelationSetNewRelfilenumber(seqrel, seqrel->rd_rel->relpersistence);

		/*
		 * Ensure sequence's relfrozenxid is at 0, since it won't contain any
		 * unfrozen XIDs.  Same with relminmxid, since a sequence will never
		 * contain multixacts.
		 */
		Assert(seqrel->rd_rel->relfrozenxid == InvalidTransactionId);
		Assert(seqrel->rd_rel->relminmxid == InvalidMultiXactId);

		/*
		 * Insert the modified tuple into the new storage file.
		 */
		newdataform->last_value = last_value;
		newdataform->is_called = is_called;
		if (reset_state)
			newdataform->log_cnt = 0;
		fill_seq_with_data(seqrel, newdatatuple);
	}

	/* Clear local cache so that we don't think we have cached numbers */
	/* Note that we do not change the currval() state */
	elm->cached = elm->last;

	/* process OWNED BY if given */
	if (owned_by)
		process_owned_by(seqrel, owned_by, stmt->for_identity);

	/* update the pg_sequence tuple (we could skip this in some cases...) */
	CatalogTupleUpdate(rel, &seqtuple->t_self, seqtuple);

	InvokeObjectPostAlterHook(RelationRelationId, relid, 0);

	ObjectAddressSet(address, RelationRelationId, relid);

	table_close(rel, RowExclusiveLock);
	sequence_close(seqrel, NoLock);

	return address;
}

void
SequenceChangePersistence(Oid relid, char newrelpersistence)
{
	SeqTable	elm;
	Relation	seqrel;
	Buffer		buf;
	HeapTupleData seqdatatuple;

	/*
	 * ALTER SEQUENCE acquires this lock earlier.  If we're processing an
	 * owned sequence for ALTER TABLE, lock now.  Without the lock, we'd
	 * discard increments from nextval() calls (in other sessions) between
	 * this function's buffer unlock and this transaction's commit.
	 */
	LockRelationOid(relid, AccessExclusiveLock);
	init_sequence(relid, &elm, &seqrel);

	/* check the comment above nextval_internal()'s equivalent call. */
	if (RelationNeedsWAL(seqrel))
		GetTopTransactionId();

	(void) read_seq_tuple(seqrel, &buf, &seqdatatuple);
	RelationSetNewRelfilenumber(seqrel, newrelpersistence);
	fill_seq_with_data(seqrel, &seqdatatuple);
	UnlockReleaseBuffer(buf);

	sequence_close(seqrel, NoLock);
}

void
DeleteSequenceTuple(Oid relid)
{
	Relation	rel;
	HeapTuple	tuple;

	rel = table_open(SequenceRelationId, RowExclusiveLock);

	tuple = SearchSysCache1(SEQRELID, ObjectIdGetDatum(relid));
	if (!HeapTupleIsValid(tuple))
		elog(ERROR, "cache lookup failed for sequence %u", relid);

	CatalogTupleDelete(rel, &tuple->t_self);

	ReleaseSysCache(tuple);
	table_close(rel, RowExclusiveLock);
}

/*
 * Note: nextval with a text argument is no longer exported as a pg_proc
 * entry, but we keep it around to ease porting of C code that may have
 * called the function directly.
 */
Datum
nextval(PG_FUNCTION_ARGS)
{
	text	   *seqin = PG_GETARG_TEXT_PP(0);
	RangeVar   *sequence;
	Oid			relid;

	sequence = makeRangeVarFromNameList(textToQualifiedNameList(seqin));

	/*
	 * XXX: This is not safe in the presence of concurrent DDL, but acquiring
	 * a lock here is more expensive than letting nextval_internal do it,
	 * since the latter maintains a cache that keeps us from hitting the lock
	 * manager more than once per transaction.  It's not clear whether the
	 * performance penalty is material in practice, but for now, we do it this
	 * way.
	 */
	relid = RangeVarGetRelid(sequence, NoLock, false);

	PG_RETURN_INT64(nextval_internal(relid, true));
}

Datum
nextval_oid(PG_FUNCTION_ARGS)
{
	Oid			relid = PG_GETARG_OID(0);

	PG_RETURN_INT64(nextval_internal(relid, true));
}

int64
nextval_internal(Oid relid, bool check_permissions)
{
	SeqTable	elm;
	Relation	seqrel;
	Buffer		buf;
	Page		page;
	HeapTuple	pgstuple;
	Form_pg_sequence pgsform;
	HeapTupleData seqdatatuple;
	Form_pg_sequence_data seq;
	int64		incby,
				maxv,
				minv,
				cache,
				log,
				fetch,
				last;
	int64		result,
				next,
				rescnt = 0;
	bool		cycle;
	bool		logit = false;
	bool		isScale = false;
	bool		isExtend = false;
	bool		isSession = false;
	int 		maxvalue_bits = 0;
	int		minvalue_bits = 0;
	char		maxstr[MAXINT8LEN + 1];

	/* open and lock sequence */
	init_sequence(relid, &elm, &seqrel);

	pgstuple = SearchSysCache1(SEQRELID, ObjectIdGetDatum(relid));
	if (!HeapTupleIsValid(pgstuple))
		elog(ERROR, "cache lookup failed for sequence %u", relid);
	pgsform = (Form_pg_sequence) GETSTRUCT(pgstuple);
	isScale = seq_is_scale(pgsform->flags);
	isExtend = seq_is_extend(pgsform->flags);
	isSession = seq_is_session(pgsform->flags);
	maxvalue_bits = pg_lltoa((int64)Abs(pgsform->seqmax), maxstr);
	minvalue_bits = pg_lltoa((int64)Abs(pgsform->seqmin), maxstr);
	maxvalue_bits = minvalue_bits > maxvalue_bits ? minvalue_bits : maxvalue_bits;

	if(isSession)
	{
		if (!elm->last_valid)
		{
			seq = read_seq_tuple(seqrel, &buf, &seqdatatuple);
			elm->last = seq->last_value;
			elm->last_valid = true;
			elm->last_from_nextval = true;
			elm->last_offset = 0;

			relation_close(seqrel, NoLock);
			ReleaseSysCache(pgstuple);
			UnlockReleaseBuffer(buf);

			return elm->last;
		}

		elm->increment = pgsform->seqincrement;
		result = elm->last + elm->increment;
		if(result > pgsform->seqmax && !pgsform->seqcycle)
			elog(ERROR, "sequence %s.nextval exceeds MAXVALUE and cannot be instantiated",get_rel_name(relid));
		else if(result < pgsform->seqmin && !pgsform->seqcycle)
			elog(ERROR, "sequence %s.nextval goes below MINVALUE and cannot be instantiated",get_rel_name(relid));
		else if(result > pgsform->seqmax && pgsform->seqcycle && pgsform->seqincrement > 0)
			elm->last = pgsform->seqmin;
		else if(result < pgsform->seqmin && pgsform->seqcycle && pgsform->seqincrement < 0)
			elm->last = pgsform->seqmax;
		else
			elm->last += elm->increment;
		elm->last_from_nextval = true;
		elm->last_offset = 0;

		relation_close(seqrel, NoLock);
		ReleaseSysCache(pgstuple);

		return elm->last;
	}

	if (check_permissions &&
		pg_class_aclcheck(elm->relid, GetUserId(),
						  ACL_USAGE | ACL_UPDATE) != ACLCHECK_OK)
		ereport(ERROR,
				(errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
				 errmsg("permission denied for sequence %s",
						RelationGetRelationName(seqrel))));

	/* read-only transactions may only modify temp sequences */
	if (!seqrel->rd_islocaltemp)
		PreventCommandIfReadOnly("nextval()");

	/*
	 * Forbid this during parallel operation because, to make it work, the
	 * cooperating backends would need to share the backend-local cached
	 * sequence information.  Currently, we don't support that.
	 */
	PreventCommandIfParallelMode("nextval()");

	if (elm->last != elm->cached)	/* some numbers were cached */
	{
		Assert(elm->last_valid);
		Assert(elm->increment != 0);
		elm->last += elm->increment;
		elm->last_from_nextval = true;
		elm->last_offset = 0;
		sequence_close(seqrel, NoLock);
		ReleaseSysCache(pgstuple);

		if (isScale)
		{
			int64	instanc_id;
			int64	sessionid;
			char	str[MAXINT8LEN + 1];
			int		len;
		
			/*
			 * Check whether the scale value is cached, and was built from
			 * the current SCALE settings
			 */
			if (!elm->scale_value || elm->scale_extend != isExtend ||
				elm->scale_bits != maxvalue_bits)
			{
				elm->scale_extend = isExtend;
				elm->scale_bits = maxvalue_bits;
				if (!scale_value)
				{
					instanc_id = GetSystemIdentifier();
					instanc_id = instanc_id%100 + 100;
					if (!session_id)
						session_id = get_sessionid();
					sessionid = session_id;
					sessionid = sessionid%1000;
					last_used_seq = elm;
					if (seq_scale_fixed)
						scale_value = 199999;
					else
						scale_value = instanc_id * pow(10, 3) + sessionid;
				}

				if (isExtend)
				{
					if (elm->last >= 0)
						elm->scale_value = (int64)(scale_value * (int64)pow(10, maxvalue_bits));
					else
						elm->scale_value = -(int64)(scale_value * (int64)pow(10, maxvalue_bits));
				}
				else
				{
					if(elm->last >= 0)
						elm->scale_value = scale_value * (int64)pow(10, maxvalue_bits - 6);
					else
						elm->scale_value = -(scale_value * (int64)pow(10, maxvalue_bits - 6));
				}
			}

			if (isExtend)
			{
				if (elm->last > pgsform->seqmax && !pgsform->seqcycle)
					elog(ERROR, "sequence %s.nextval exceeds MAXVALUE and cannot be instantiated",get_rel_name(relid));
				else if(elm->last < pgsform->seqmin && !pgsform->seqcycle)
					elog(ERROR, "sequence %s.nextval goes below MINVALUE and cannot be instantiated",get_rel_name(relid));
				else if(elm->last > pgsform->seqmax && pgsform->seqcycle && pgsform->seqincrement > 0)
					elm->last = pgsform->seqmin;
				else if(elm->last < pgsform->seqmin && pgsform->seqcycle && pgsform->seqincrement < 0)
					elm->last = pgsform->seqmax;

				elm->last_offset = elm->scale_value;
				result = elm->scale_value + elm->last;
				return result;
			}
			else
			{
				if (elm->last > pgsform->seqmax && !pgsform->seqcycle)
					elog(ERROR, "sequence %s.nextval exceeds MAXVALUE and cannot be instantiated",get_rel_name(relid));
				else if(elm->last < pgsform->seqmin && !pgsform->seqcycle)
					elog(ERROR, "sequence %s.nextval goes below MINVALUE and cannot be instantiated",get_rel_name(relid));
				else if(elm->last > pgsform->seqmax && pgsform->seqcycle && pgsform->seqincrement > 0)
					elm->last = pgsform->seqmin;
				else if(elm->last < pgsform->seqmin && pgsform->seqcycle && pgsform->seqincrement < 0)
					elm->last = pgsform->seqmax;

				len = pg_lltoa((int64)Abs(elm->last), str);
				if (maxvalue_bits - len - 6 < 0)
					ereport(ERROR,
						(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
						errmsg("NEXTVAL cannot be instantiated for %s. Widen the sequence by %d digits or alter sequence with SCALE EXTEND",
								RelationGetRelationName(seqrel), 6 + len - maxvalue_bits)));

				elm->last_offset = elm->scale_value;
				result = elm->scale_value + elm->last;
				return result;
			}
		}

		last_used_seq = elm;
		return elm->last;
	}

	incby = pgsform->seqincrement;
	maxv = pgsform->seqmax;
	minv = pgsform->seqmin;
	cache = pgsform->seqcache;
	cycle = pgsform->seqcycle;
	ReleaseSysCache(pgstuple);

	/* lock page buffer and read tuple */
	seq = read_seq_tuple(seqrel, &buf, &seqdatatuple);
	page = BufferGetPage(buf);

	last = next = result = seq->last_value;
	fetch = cache;
	log = seq->log_cnt;
	if (result > maxv && compatible_db == ORA_PARSER)
		elog(ERROR, "sequence %s.nextval exceeds MAXVALUE and cannot be instantiated",get_rel_name(relid));

	if (!seq->is_called)
	{
		rescnt++;				/* return last_value if not is_called */
		fetch--;
	}

	/*
	 * Decide whether we should emit a WAL log record.  If so, force up the
	 * fetch count to grab SEQ_LOG_VALS more values than we actually need to
	 * cache.  (These will then be usable without logging.)
	 *
	 * If this is the first nextval after a checkpoint, we must force a new
	 * WAL record to be written anyway, else replay starting from the
	 * checkpoint would fail to advance the sequence past the logged values.
	 * In this case we may as well fetch extra values.
	 */
	if (log < fetch || !seq->is_called)
	{
		/* forced log to satisfy local demand for values */
		fetch = log = fetch + SEQ_LOG_VALS;
		logit = true;
	}
	else
	{
		XLogRecPtr	redoptr = GetRedoRecPtr();

		if (PageGetLSN(page) <= redoptr)
		{
			/* last update of seq was before checkpoint */
			fetch = log = fetch + SEQ_LOG_VALS;
			logit = true;
		}
	}

	while (fetch)				/* try to fetch cache [+ log ] numbers */
	{
		/*
		 * Check MAXVALUE for ascending sequences and MINVALUE for descending
		 * sequences
		 */
		if (incby > 0)
		{
			/* ascending sequence */
			if ((maxv >= 0 && next > maxv - incby) ||
				(maxv < 0 && next + incby > maxv))
			{
				if (rescnt > 0)
					break;		/* stop fetching */
				if (!cycle)
					ereport(ERROR,
							(errcode(ERRCODE_SEQUENCE_GENERATOR_LIMIT_EXCEEDED),
							 errmsg("nextval: reached maximum value of sequence \"%s\" (%" PRId64 ")",
									RelationGetRelationName(seqrel),
									maxv)));
				next = minv;
			}
			else
				next += incby;
		}
		else
		{
			/* descending sequence */
			if ((minv < 0 && next < minv - incby) ||
				(minv >= 0 && next + incby < minv))
			{
				if (rescnt > 0)
					break;		/* stop fetching */
				if (!cycle)
					ereport(ERROR,
							(errcode(ERRCODE_SEQUENCE_GENERATOR_LIMIT_EXCEEDED),
							 errmsg("nextval: reached minimum value of sequence \"%s\" (%" PRId64 ")",
									RelationGetRelationName(seqrel),
									minv)));
				next = maxv;
			}
			else
				next += incby;
		}
		fetch--;
		if (rescnt < cache)
		{
			log--;
			rescnt++;
			last = next;
			if (rescnt == 1)	/* if it's first result - */
				result = next;	/* it's what to return */
		}
	}

	log -= fetch;				/* adjust for any unfetched numbers */
	Assert(log >= 0);

	/* save info in local cache */
	elm->increment = incby;
	elm->last = result;			/* last returned number */
	elm->cached = last;			/* last fetched number */
	elm->last_valid = true;
	elm->last_from_nextval = true;
	elm->last_offset = 0;

	last_used_seq = elm;

	/*
	 * If something needs to be WAL logged, acquire an xid, so this
	 * transaction's commit will trigger a WAL flush and wait for syncrep.
	 * It's sufficient to ensure the toplevel transaction has an xid, no need
	 * to assign xids subxacts, that'll already trigger an appropriate wait.
	 * (Have to do that here, so we're outside the critical section)
	 */
	if (logit && RelationNeedsWAL(seqrel))
		GetTopTransactionId();

	/* ready to change the on-disk (or really, in-buffer) tuple */
	START_CRIT_SECTION();

	/*
	 * We must mark the buffer dirty before doing XLogInsert(); see notes in
	 * SyncOneBuffer().  However, we don't apply the desired changes just yet.
	 * This looks like a violation of the buffer update protocol, but it is in
	 * fact safe because we hold exclusive lock on the buffer.  Any other
	 * process, including a checkpoint, that tries to examine the buffer
	 * contents will block until we release the lock, and then will see the
	 * final state that we install below.
	 */
	MarkBufferDirty(buf);

	/* XLOG stuff */
	if (logit && RelationNeedsWAL(seqrel))
	{
		xl_seq_rec	xlrec;
		XLogRecPtr	recptr;

		/*
		 * We don't log the current state of the tuple, but rather the state
		 * as it would appear after "log" more fetches.  This lets us skip
		 * that many future WAL records, at the cost that we lose those
		 * sequence values if we crash.
		 */
		XLogBeginInsert();
		XLogRegisterBuffer(0, buf, REGBUF_WILL_INIT);

		/* set values that will be saved in xlog */
		seq->last_value = next;
		seq->is_called = true;
		seq->log_cnt = 0;

		xlrec.locator = seqrel->rd_locator;

		XLogRegisterData(&xlrec, sizeof(xl_seq_rec));
		XLogRegisterData(seqdatatuple.t_data, seqdatatuple.t_len);

		recptr = XLogInsert(RM_SEQ_ID, XLOG_SEQ_LOG);

		PageSetLSN(page, recptr);
	}

	/* Now update sequence tuple to the intended final state */
	seq->last_value = last;		/* last fetched number */
	seq->is_called = true;
	seq->log_cnt = log;			/* how much is logged */

	END_CRIT_SECTION();

	UnlockReleaseBuffer(buf);

	sequence_close(seqrel, NoLock);

	if (isScale)
	{
		int64	instanc_id;
		int64	sessionid;
		char	str[MAXINT8LEN + 1];
		int		len;

		/*
		 * Check whether the scale value is cached, and was built from the
		 * current SCALE settings
		 */
		if (!elm->scale_value || elm->scale_extend != isExtend ||
			elm->scale_bits != maxvalue_bits)
		{
			elm->scale_extend = isExtend;
			elm->scale_bits = maxvalue_bits;
			if (!scale_value)
			{
				instanc_id = GetSystemIdentifier();
				instanc_id = instanc_id%100 + 100;
				if (!session_id)
					session_id = get_sessionid();
				sessionid = session_id;
				sessionid = sessionid%1000;
				if (seq_scale_fixed)
					scale_value = 199999;
				else
					scale_value = instanc_id * pow(10, 3) + sessionid;
			}

			if (isExtend)
			{
				if(result >= 0)
					elm->scale_value = (int64)(scale_value * (int64)pow(10, maxvalue_bits));
				else
					elm->scale_value = -(int64)(scale_value * (int64)pow(10, maxvalue_bits));
			}
			else
			{
				if(result >= 0)
					elm->scale_value = (int64)(scale_value * (int64)pow(10, maxvalue_bits - 6));
				else
					elm->scale_value = -(int64)(scale_value * (int64)pow(10, maxvalue_bits - 6));
			}
		}
		if (isExtend)
		{
			elm->last_offset = elm->scale_value;
			result = elm->scale_value + elm->last;
			return result;
		}
		else
		{
			len = pg_lltoa((int64)Abs(result), str);
			if (len > maxvalue_bits)
				elog(ERROR, "result is bigger than maxvalue");
			if (maxvalue_bits - len - 6 < 0)
				ereport(ERROR,
					(errcode(ERRCODE_PROGRAM_LIMIT_EXCEEDED),
					errmsg("NEXTVAL cannot be instantiated for %s. Widen the sequence by %d digits or alter sequence with SCALE EXTEND",
							RelationGetRelationName(seqrel), 6 + len - maxvalue_bits)));

			elm->last_offset = elm->scale_value;
			result = elm->scale_value + elm->last;
			return result;
		}
	}

	return result;
}

Datum
currval_oid(PG_FUNCTION_ARGS)
{
	Oid			relid = PG_GETARG_OID(0);
	int64		result;
	SeqTable	elm;
	Relation	seqrel;
	HeapTuple	pgstuple;
	Form_pg_sequence pgsform;
	bool		isScale = false;
	bool		isExtend = false;
	bool		isSession = false;
	int		maxvalue_bits = 0;
	int		minvalue_bits = 0;
	char		maxstr[MAXINT8LEN + 1];
	Buffer		buf;
	Form_pg_sequence_data	seq;
	HeapTupleData	seqdatatuple;


	/* open and lock sequence */
	init_sequence(relid, &elm, &seqrel);

	pgstuple = SearchSysCache1(SEQRELID, ObjectIdGetDatum(relid));
	if (!HeapTupleIsValid(pgstuple))
		elog(ERROR, "cache lookup failed for sequence %u", relid);
	pgsform = (Form_pg_sequence) GETSTRUCT(pgstuple);
	isSession = seq_is_session(pgsform->flags);
	maxvalue_bits = pg_lltoa((int64)Abs(pgsform->seqmax), maxstr);
	minvalue_bits = pg_lltoa((int64)Abs(pgsform->seqmin), maxstr);
	maxvalue_bits = minvalue_bits > maxvalue_bits ? minvalue_bits : maxvalue_bits;
	isScale = seq_is_scale(pgsform->flags);
	isExtend = seq_is_extend(pgsform->flags);

	seq = read_seq_tuple(seqrel, &buf, &seqdatatuple);

	if (isSession)
	{
		if (!elm->last_valid)
			ereport(ERROR,
					(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
					errmsg("currval of sequence \"%s\" is not yet defined in this session",
							RelationGetRelationName(seqrel))));
		relation_close(seqrel, NoLock);
		ReleaseSysCache(pgstuple);
		UnlockReleaseBuffer(buf);

		PG_RETURN_INT64(elm->last);
	}
	ReleaseSysCache(pgstuple);

	if (pg_class_aclcheck(elm->relid, GetUserId(),
						  ACL_SELECT | ACL_USAGE) != ACLCHECK_OK)
		ereport(ERROR,
				(errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
				 errmsg("permission denied for sequence %s",
						RelationGetRelationName(seqrel))));

	if (!elm->last_valid)
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("currval of sequence \"%s\" is not yet defined in this session",
						RelationGetRelationName(seqrel))));

	result = elm->last;

	sequence_close(seqrel, NoLock);
	UnlockReleaseBuffer(buf);

	/* After nextval, return the value it returned, whatever SCALE is now */
	if (elm->last_from_nextval)
		PG_RETURN_INT64(result + elm->last_offset);

	if (isScale && seq->is_called)
	{
		int64	instanc_id;
		int64	sessionid;

		/* Check whether the scale value is cached */
		if (!elm->scale_value)
		{
			if (!scale_value)
			{
				instanc_id = GetSystemIdentifier();
				instanc_id = instanc_id%100 + 100;
				sessionid = session_id%1000;
				if (!session_id)
					session_id = get_sessionid();

				if (seq_scale_fixed)
					scale_value = 199999;
				else
					scale_value = instanc_id * pow(10, 3) + sessionid;
			}

			if (isExtend)
			{
				if (result >= 0)
					elm->scale_value = (int64)(scale_value * (int64)pow(10, maxvalue_bits));
				else
					elm->scale_value = -(int64)(scale_value * (int64)pow(10, maxvalue_bits));
			}
			else
			{
				if (result >= 0)
					elm->scale_value = (int64)(scale_value * (int64)pow(10, maxvalue_bits - 6));
				else
					elm->scale_value = -(int64)(scale_value * (int64)pow(10, maxvalue_bits - 6));
			}
		}
		if (isExtend)
		{
			result = elm->scale_value + result;

			PG_RETURN_INT64(result);
		}
		else
		{
			result = elm->scale_value + result;

			PG_RETURN_INT64(result);
		}
	}

	PG_RETURN_INT64(result);
}

Datum
lastval(PG_FUNCTION_ARGS)
{
	Relation	seqrel;
	int64		result;

	if (last_used_seq == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("lastval is not yet defined in this session")));

	/* Someone may have dropped the sequence since the last nextval() */
	if (!SearchSysCacheExists1(RELOID, ObjectIdGetDatum(last_used_seq->relid)))
		ereport(ERROR,
				(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
				 errmsg("lastval is not yet defined in this session")));

	seqrel = lock_and_open_sequence(last_used_seq);

	/* nextval() must have already been called for this sequence */
	Assert(last_used_seq->last_valid);

	if (pg_class_aclcheck(last_used_seq->relid, GetUserId(),
						  ACL_SELECT | ACL_USAGE) != ACLCHECK_OK)
		ereport(ERROR,
				(errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
				 errmsg("permission denied for sequence %s",
						RelationGetRelationName(seqrel))));

	result = last_used_seq->last;
	sequence_close(seqrel, NoLock);

	PG_RETURN_INT64(result);
}

/*
 * Main internal procedure that handles 2 & 3 arg forms of SETVAL.
 *
 * Note that the 3 arg version (which sets the is_called flag) is
 * only for use in pg_dump, and setting the is_called flag may not
 * work if multiple users are attached to the database and referencing
 * the sequence (unlikely if pg_dump is restoring it).
 *
 * It is necessary to have the 3 arg version so that pg_dump can
 * restore the state of a sequence exactly during data-only restores -
 * it is the only way to clear the is_called flag in an existing
 * sequence.
 */
void
SetSequence(Oid relid, int64 next, bool iscalled)
{
	SeqTable	elm;
	Relation	seqrel;
	Buffer		buf;
	HeapTupleData seqdatatuple;
	Form_pg_sequence_data seq;
	HeapTuple	pgstuple;
	Form_pg_sequence pgsform;
	int64		maxv,
				minv;

	/* open and lock sequence */
	init_sequence(relid, &elm, &seqrel);

	if (pg_class_aclcheck(elm->relid, GetUserId(), ACL_UPDATE) != ACLCHECK_OK)
		ereport(ERROR,
				(errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
				 errmsg("permission denied for sequence %s",
						RelationGetRelationName(seqrel))));

	pgstuple = SearchSysCache1(SEQRELID, ObjectIdGetDatum(relid));
	if (!HeapTupleIsValid(pgstuple))
		elog(ERROR, "cache lookup failed for sequence %u", relid);
	pgsform = (Form_pg_sequence) GETSTRUCT(pgstuple);
	maxv = pgsform->seqmax;
	minv = pgsform->seqmin;
	ReleaseSysCache(pgstuple);

	/* read-only transactions may only modify temp sequences */
	if (!seqrel->rd_islocaltemp)
		PreventCommandIfReadOnly("setval()");

	/*
	 * Forbid this during parallel operation because, to make it work, the
	 * cooperating backends would need to share the backend-local cached
	 * sequence information.  Currently, we don't support that.
	 */
	PreventCommandIfParallelMode("setval()");

	/* lock page buffer and read tuple */
	seq = read_seq_tuple(seqrel, &buf, &seqdatatuple);

	if ((next < minv) || (next > maxv))
		ereport(ERROR,
				(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
				 errmsg("setval: value %" PRId64 " is out of bounds for sequence \"%s\" (%" PRId64 "..%" PRId64 ")",
						next, RelationGetRelationName(seqrel),
						minv, maxv)));

	/* Set the currval() state only if iscalled = true */
	if (iscalled)
	{
		elm->last = next;		/* last returned number */
		elm->last_valid = true;
		elm->last_from_nextval = false;
	}

	/* In any case, forget any future cached numbers */
	elm->cached = elm->last;

	/* check the comment above nextval_internal()'s equivalent call. */
	if (RelationNeedsWAL(seqrel))
		GetTopTransactionId();

	/* ready to change the on-disk (or really, in-buffer) tuple */
	START_CRIT_SECTION();

	seq->last_value = next;		/* last fetched number */
	seq->is_called = iscalled;
	seq->log_cnt = 0;

	MarkBufferDirty(buf);

	/* XLOG stuff */
	if (RelationNeedsWAL(seqrel))
	{
		xl_seq_rec	xlrec;
		XLogRecPtr	recptr;
		Page		page = BufferGetPage(buf);

		XLogBeginInsert();
		XLogRegisterBuffer(0, buf, REGBUF_WILL_INIT);

		xlrec.locator = seqrel->rd_locator;
		XLogRegisterData(&xlrec, sizeof(xl_seq_rec));
		XLogRegisterData(seqdatatuple.t_data, seqdatatuple.t_len);

		recptr = XLogInsert(RM_SEQ_ID, XLOG_SEQ_LOG);

		PageSetLSN(page, recptr);
	}

	END_CRIT_SECTION();

	UnlockReleaseBuffer(buf);

	sequence_close(seqrel, NoLock);
}

/*
 * Implement the 2 arg setval procedure.
 * See SetSequence for discussion.
 */
Datum
setval_oid(PG_FUNCTION_ARGS)
{
	Oid			relid = PG_GETARG_OID(0);
	int64		next = PG_GETARG_INT64(1);

	SetSequence(relid, next, true);

	PG_RETURN_INT64(next);
}

/*
 * Implement the 3 arg setval procedure.
 * See SetSequence for discussion.
 */
Datum
setval3_oid(PG_FUNCTION_ARGS)
{
	Oid			relid = PG_GETARG_OID(0);
	int64		next = PG_GETARG_INT64(1);
	bool		iscalled = PG_GETARG_BOOL(2);

	SetSequence(relid, next, iscalled);

	PG_RETURN_INT64(next);
}


/*
 * Open the sequence and acquire lock if needed
 *
 * If we haven't touched the sequence already in this transaction,
 * we need to acquire a lock.  We arrange for the lock to
 * be owned by the top transaction, so that we don't need to do it
 * more than once per xact.
 */
static Relation
lock_and_open_sequence(SeqTable seq)
{
	LocalTransactionId thislxid = MyProc->vxid.lxid;

	/* Get the lock if not already held in this xact */
	if (seq->lxid != thislxid)
	{
		ResourceOwner currentOwner;

		currentOwner = CurrentResourceOwner;
		CurrentResourceOwner = TopTransactionResourceOwner;

		LockRelationOid(seq->relid, RowExclusiveLock);

		CurrentResourceOwner = currentOwner;

		/* Flag that we have a lock in the current xact */
		seq->lxid = thislxid;
	}

	/* We now know we have the lock, and can safely open the rel */
	return sequence_open(seq->relid, NoLock);
}

/*
 * Creates the hash table for storing sequence data
 */
static void
create_seq_hashtable(void)
{
	HASHCTL		ctl;

	ctl.keysize = sizeof(Oid);
	ctl.entrysize = sizeof(SeqTableData);

	seqhashtab = hash_create("Sequence values", 16, &ctl,
							 HASH_ELEM | HASH_BLOBS);
}

/*
 * Given a relation OID, open and lock the sequence.  p_elm and p_rel are
 * output parameters.
 */
static void
init_sequence(Oid relid, SeqTable *p_elm, Relation *p_rel)
{
	SeqTable	elm;
	Relation	seqrel;
	bool		found;

	/* Find or create a hash table entry for this sequence */
	if (seqhashtab == NULL)
		create_seq_hashtable();

	elm = (SeqTable) hash_search(seqhashtab, &relid, HASH_ENTER, &found);

	/*
	 * Initialize the new hash table entry if it did not exist already.
	 *
	 * NOTE: seqhashtab entries are stored for the life of a backend (unless
	 * explicitly discarded with DISCARD). If the sequence itself is deleted
	 * then the entry becomes wasted memory, but it's small enough that this
	 * should not matter.
	 */
	if (!found)
	{
		/* relid already filled in */
		elm->filenumber = InvalidRelFileNumber;
		elm->lxid = InvalidLocalTransactionId;
		elm->last_valid = false;
		elm->last = elm->cached = 0;
		elm->scale_value = 0;
		elm->scale_extend = false;
		elm->scale_bits = 0;
		elm->last_from_nextval = false;
		elm->last_offset = 0;
	}

	/*
	 * Open the sequence relation.
	 */
	seqrel = lock_and_open_sequence(elm);

	/*
	 * If the sequence has been transactionally replaced since we last saw it,
	 * discard any cached-but-unissued values.  We do not touch the currval()
	 * state, however.
	 */
	if (seqrel->rd_rel->relfilenode != elm->filenumber)
	{
		elm->filenumber = seqrel->rd_rel->relfilenode;
		elm->cached = elm->last;
	}

	/* Return results */
	*p_elm = elm;
	*p_rel = seqrel;
}


/*
 * Given an opened sequence relation, lock the page buffer and find the tuple
 *
 * *buf receives the reference to the pinned-and-ex-locked buffer
 * *seqdatatuple receives the reference to the sequence tuple proper
 *		(this arg should point to a local variable of type HeapTupleData)
 *
 * Function's return value points to the data payload of the tuple
 */
static Form_pg_sequence_data
read_seq_tuple(Relation rel, Buffer *buf, HeapTuple seqdatatuple)
{
	Page		page;
	ItemId		lp;
	sequence_magic *sm;
	Form_pg_sequence_data seq;

	*buf = ReadBuffer(rel, 0);
	LockBuffer(*buf, BUFFER_LOCK_EXCLUSIVE);

	page = BufferGetPage(*buf);
	sm = (sequence_magic *) PageGetSpecialPointer(page);

	if (sm->magic != SEQ_MAGIC)
		elog(ERROR, "bad magic number in sequence \"%s\": %08X",
			 RelationGetRelationName(rel), sm->magic);

	lp = PageGetItemId(page, FirstOffsetNumber);
	Assert(ItemIdIsNormal(lp));

	/* Note we currently only bother to set these two fields of *seqdatatuple */
	seqdatatuple->t_data = (HeapTupleHeader) PageGetItem(page, lp);
	seqdatatuple->t_len = ItemIdGetLength(lp);

	/*
	 * Previous releases of Postgres neglected to prevent SELECT FOR UPDATE on
	 * a sequence, which would leave a non-frozen XID in the sequence tuple's
	 * xmax, which eventually leads to clog access failures or worse. If we
	 * see this has happened, clean up after it.  We treat this like a hint
	 * bit update, ie, don't bother to WAL-log it, since we can certainly do
	 * this again if the update gets lost.
	 */
	Assert(!(seqdatatuple->t_data->t_infomask & HEAP_XMAX_IS_MULTI));
	if (HeapTupleHeaderGetRawXmax(seqdatatuple->t_data) != InvalidTransactionId)
	{
		HeapTupleHeaderSetXmax(seqdatatuple->t_data, InvalidTransactionId);
		seqdatatuple->t_data->t_infomask &= ~HEAP_XMAX_COMMITTED;
		seqdatatuple->t_data->t_infomask |= HEAP_XMAX_INVALID;
		MarkBufferDirtyHint(*buf, true);
	}

	seq = (Form_pg_sequence_data) GETSTRUCT(seqdatatuple);

	return seq;
}

/*
 * init_params: process the options list of CREATE or ALTER SEQUENCE, and
 * store the values into appropriate fields of seqform, for changes that go
 * into the pg_sequence catalog, and fields for changes to the sequence
 * relation itself (*is_called, *last_value and *reset_state).  Set
 * *need_seq_rewrite to true if we changed any parameters that require
 * rewriting the sequence's relation (interesting for ALTER SEQUENCE).  Also
 * set *owned_by to any OWNED BY option, or to NIL if there is none.  Set
 * *reset_state to true if the internal state of the sequence needs to be
 * reset, affecting future nextval() calls, for example with WAL logging.
 *
 * If isInit is true, fill any unspecified options with default values;
 * otherwise, do not change existing options that aren't explicitly overridden.
 *
 * Note: we force a sequence rewrite whenever we change parameters that affect
 * generation of future sequence values, even if the metadata per se is not
 * changed.  This allows ALTER SEQUENCE to behave transactionally.  Currently,
 * the only option that doesn't cause that is OWNED BY.  It's *necessary* for
 * ALTER SEQUENCE OWNED BY to not rewrite the sequence, because that would
 * break pg_upgrade by causing unwanted changes in the sequence's
 * relfilenumber.
 */
static void
init_params(ParseState *pstate, List *options, bool for_identity,
			bool isInit,char		seq_type,
			Form_pg_sequence seqform,
			int64 *last_value,
			bool *reset_state,
			bool *is_called,
			bool *need_seq_rewrite,
			List **owned_by,
			SeqTable seqelm)
{
	DefElem    *as_type = NULL;
	DefElem    *start_value = NULL;
	DefElem    *restart_value = NULL;
	DefElem    *increment_by = NULL;
	DefElem    *max_value = NULL;
	DefElem    *min_value = NULL;
	DefElem    *cache_value = NULL;
	DefElem    *is_cycled = NULL;
	ListCell   *option;
	bool		reset_max_value = false;
	bool		reset_min_value = false;
	int		ordercnt = 0;
	int		keepcnt = 0;
	int		shardcnt = 0;
	bool		scale_flag = false;
	bool		session_flag = false;
	bool		global_flag = false;
	bool		extend_flag = false;
	bool		noscale_flag = false;
	bool		no_cache_flag = false;
	int64		old_maxvalue;

	*need_seq_rewrite = false;
	*owned_by = NIL;

	foreach(option, options)
	{
		DefElem    *defel = (DefElem *) lfirst(option);

		if (strcmp(defel->defname, "as") == 0)
		{
			if (as_type)
				errorConflictingDefElem(defel, pstate);
			as_type = defel;
			*need_seq_rewrite = true;
		}
		else if (strcmp(defel->defname, "increment") == 0)
		{
			if (increment_by)
				errorConflictingDefElem(defel, pstate);
			increment_by = defel;
			*need_seq_rewrite = true;
		}
		else if (strcmp(defel->defname, "start") == 0)
		{
			if (start_value)
				errorConflictingDefElem(defel, pstate);
			start_value = defel;
			*need_seq_rewrite = true;
		}
		else if (strcmp(defel->defname, "restart") == 0)
		{
			if (restart_value)
				errorConflictingDefElem(defel, pstate);
			restart_value = defel;
			if(isInit && compatible_db == ORA_PARSER)
				elog(ERROR, "CREATE SEQUENCE cannot have a RESTART clause");
			if(!isInit && restart_value->arg != NULL && compatible_db == ORA_PARSER)
				elog(ERROR, "SQL command not properly ended");
			*need_seq_rewrite = true;
		}
		else if (strcmp(defel->defname, "maxvalue") == 0)
		{
			if (max_value)
				errorConflictingDefElem(defel, pstate);
			max_value = defel;
			*need_seq_rewrite = true;
		}
		else if (strcmp(defel->defname, "minvalue") == 0)
		{
			if (min_value)
				errorConflictingDefElem(defel, pstate);
			min_value = defel;
			*need_seq_rewrite = true;
		}
		else if (strcmp(defel->defname, "cache") == 0)
		{
			if (cache_value || no_cache_flag)
				errorConflictingDefElem(defel, pstate);
			cache_value = defel;
			*need_seq_rewrite = true;
		}
		else if (strcmp(defel->defname, "nocache") == 0)
		{
			if (cache_value || no_cache_flag)
				ereport(ERROR,
						(errcode(ERRCODE_SYNTAX_ERROR),
						 errmsg("conflicting or redundant options"),
						 parser_errposition(pstate, defel->location)));
			no_cache_flag = true;
			*need_seq_rewrite = true;
		}
		else if (strcmp(defel->defname, "cycle") == 0)
		{
			if (is_cycled)
				errorConflictingDefElem(defel, pstate);
			is_cycled = defel;
			*need_seq_rewrite = true;
		}
		else if (strcmp(defel->defname, "owned_by") == 0)
		{
			if (*owned_by)
				errorConflictingDefElem(defel, pstate);
			*owned_by = defGetQualifiedName(defel);
		}
		else if (strcmp(defel->defname, "sequence_name") == 0)
		{
			/*
			 * The parser allows this, but it is only for identity columns, in
			 * which case it is filtered out in parse_utilcmd.c.  We only get
			 * here if someone puts it into a CREATE SEQUENCE, where it'd be
			 * redundant.  (The same is true for the equally-nonstandard
			 * LOGGED and UNLOGGED options, but for those, the default error
			 * below seems sufficient.)
			 */
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("invalid sequence option SEQUENCE NAME"),
					 parser_errposition(pstate, defel->location)));
		}
		else if (strcmp(defel->defname, "order") == 0 || strcmp(defel->defname, "noorder") == 0)
		{
			ordercnt++;
			if (ordercnt > 1)
			{
				ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("dumplicate or conflicting ORDER/NOORDER specifications"),
					 parser_errposition(pstate, defel->location)));
			}
		}
		else if(strcmp(defel->defname, "scale_extend") == 0)
		{
			if (scale_flag || noscale_flag)
			{
				ereport(ERROR,
						(errcode(ERRCODE_SYNTAX_ERROR),
						errmsg("duplicate or conflicting SCALE or EXTEND specifications"),
						parser_errposition(pstate, defel->location)));
			}
			scale_flag = true;
			extend_flag = true;
		}
		else if(strcmp(defel->defname, "scale_noextend") == 0)
		{
			if (scale_flag || noscale_flag)
			{
				ereport(ERROR,
						(errcode(ERRCODE_SYNTAX_ERROR),
						errmsg("duplicate or conflicting SCALE or EXTEND specifications"),
						parser_errposition(pstate, defel->location)));
			}
			scale_flag = true;
			extend_flag = false;
		}
		else if(strcmp(defel->defname, "noscale") == 0)
		{
			if (scale_flag || noscale_flag)
			{
				ereport(ERROR,
						(errcode(ERRCODE_SYNTAX_ERROR),
						errmsg("duplicate or conflicting SCALE or EXTEND specifications"),
						parser_errposition(pstate, defel->location)));
			}
			noscale_flag = true;
		}
		else if(strcmp(defel->defname, "session") == 0)
		{
			if (session_flag || global_flag)
			{
				ereport(ERROR,
						(errcode(ERRCODE_SYNTAX_ERROR),
						errmsg("duplicate SESSION or GLOBAL specifications"),
						parser_errposition(pstate, defel->location)));
			}
			session_flag = true;
		}
		else if(strcmp(defel->defname, "global") == 0)
		{
			if (session_flag || global_flag)
			{
				ereport(ERROR,
						(errcode(ERRCODE_SYNTAX_ERROR),
						errmsg("duplicate SESSION or GLOBAL specifications"),
						parser_errposition(pstate, defel->location)));
			}
			global_flag = true;
		}
		else if(strcmp(defel->defname, "keep") == 0 || strcmp(defel->defname, "nokeep") == 0)
		{
			keepcnt++;
			if(keepcnt > 1)
			{
				ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("dumplicate or conflicting KEEP/NOKEEP specifications"),
					 parser_errposition(pstate, defel->location)));
			}
		}
		else if(strcmp(defel->defname, "shard_extend") == 0 || strcmp(defel->defname, "shard_noextend") == 0
			|| strcmp(defel->defname, "noshard") == 0)
		{
			shardcnt++;
			if(shardcnt > 1)
			{
				ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("dumplicate or conflicting SHARD EXTEND/NOEXTEND specifications"),
					 parser_errposition(pstate, defel->location)));
			}
		}
		else
			elog(ERROR, "option \"%s\" not recognized",
				 defel->defname);
	}

	/*
	 * We must reset the state of the sequence when isInit or when changing
	 * any parameters that would affect future nextval allocations.
	 */
	if (isInit)
		*reset_state = true;

	if (start_value && !isInit && !restart_value &&
			compatible_db == ORA_PARSER && !for_identity)
		elog(ERROR, "cannot alter starting sequence number");

	/* AS type */
	if (as_type != NULL)
	{
		Oid			newtypid = typenameTypeId(pstate, defGetTypeName(as_type));

		if (seq_type == ATTRIBUTE_IDENTITY_ALWAYS || seq_type == ATTRIBUTE_IDENTITY_BY_DEFAULT || compatible_db == PG_PARSER)
		{
			if (newtypid != INT2OID &&
				newtypid != INT4OID &&
				newtypid != INT8OID)
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						 for_identity
						 ? errmsg("identity column type must be smallint, integer, or bigint")
						 : errmsg("sequence type must be smallint, integer, or bigint")));
		}
		else if (seq_type == ATTRIBUTE_IDENTITY_DEFAULT_ON_NULL || seq_type == ATTRIBUTE_ORA_IDENTITY_ALWAYS
						|| seq_type == ATTRIBUTE_ORA_IDENTITY_BY_DEFAULT || compatible_db == ORA_PARSER)
		{
			if (newtypid != INT2OID &&
				newtypid != INT4OID &&
				newtypid != INT8OID &&
				newtypid != FLOAT4OID	&&
				newtypid != FLOAT8OID	&&
				newtypid != NUMBEROID	&&
				newtypid != NUMERICOID)
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						 for_identity
						 ? errmsg("identity column type must be a numeric type")
						 : errmsg("sequence type must be a numeric type")));
		}

		if (!isInit)
		{
			/*
			 * When changing type and the old sequence min/max values were the
			 * min/max of the old type, adjust sequence min/max values to
			 * min/max of new type.  (Otherwise, the user chose explicit
			 * min/max values, which we'll leave alone.)
			 */
			if ((seqform->seqtypid == INT2OID && seqform->seqmax == PG_INT16_MAX) ||
				(seqform->seqtypid == INT4OID && seqform->seqmax == PG_INT32_MAX) ||
				(seqform->seqtypid == INT8OID && seqform->seqmax == PG_INT64_MAX) ||
				(seqform->seqtypid == FLOAT4OID && seqform->seqmax == PG_INT32_MAX) ||
				(seqform->seqtypid == FLOAT8OID && seqform->seqmax == PG_INT64_MAX) ||
				(seqform->seqtypid == NUMBEROID && seqform->seqmax == PG_INT64_MAX))
				reset_max_value = true;
			if ((seqform->seqtypid == INT2OID && seqform->seqmin == PG_INT16_MIN) ||
				(seqform->seqtypid == INT4OID && seqform->seqmin == PG_INT32_MIN) ||
				(seqform->seqtypid == INT8OID && seqform->seqmin == PG_INT64_MIN) ||
				(seqform->seqtypid == FLOAT4OID && seqform->seqmin == PG_INT32_MAX) ||
				(seqform->seqtypid == FLOAT8OID && seqform->seqmin == PG_INT64_MAX) ||
				(seqform->seqtypid == NUMBEROID && seqform->seqmin == PG_INT64_MIN))
				reset_min_value = true;
		}

		seqform->seqtypid = newtypid;
	}
	else if (isInit)
	{
		seqform->seqtypid = INT8OID;
	}

	/* INCREMENT BY */
	if (increment_by != NULL)
	{
		if (compatible_db == ORA_PARSER)
		{
			PG_TRY();
			{
				seqform->seqincrement = defGetInt64(increment_by);
				if (seqform->seqincrement == 0)
					ereport(ERROR,
							(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
							errmsg("INCREMENT must not be zero")));
				*reset_state = true;
			}
			PG_CATCH();
			{
				int		errcod;

				errcod = geterrcode();
				if (errcod == ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)
				{
					if(internal_warning)	
						ereport(WARNING,
								(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
								errmsg("Increment value is out of range for data type bigint")));

					if (seqform->seqincrement < 0)
						seqform->seqincrement = PG_INT64_MIN;
					else
						seqform->seqincrement = PG_INT64_MAX;
					*reset_state = true;
				}
				else if (errcod == ERRCODE_INVALID_TEXT_REPRESENTATION || errcod == ERRCODE_INVALID_PARAMETER_VALUE)
				{
					PG_RE_THROW();
				}
				FlushErrorState();
			}
			PG_END_TRY();
		}
		else
		{
			seqform->seqincrement = defGetInt64(increment_by);
			if (seqform->seqincrement == 0)
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						errmsg("INCREMENT must not be zero")));
			*reset_state = true;
		}
	}
	else if (isInit)
	{
		seqform->seqincrement = 1;
	}

	/* CYCLE */
	if (is_cycled != NULL)
	{
		seqform->seqcycle = boolVal(is_cycled->arg);
		Assert(BoolIsValid(seqform->seqcycle));
		*reset_state = true;
	}
	else if (isInit)
	{
		seqform->seqcycle = false;
	}

	old_maxvalue = seqform->seqmax;

	/* MAXVALUE (null arg means NO MAXVALUE) */
	if (max_value != NULL && max_value->arg)
	{
		if (compatible_db == ORA_PARSER)
		{
			PG_TRY();
			{
				seqform->seqmax = defGetInt64(max_value);
				*reset_state = true;
			}
			PG_CATCH();
			{
				int		errcod;

				errcod = geterrcode();
				if (errcod == ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)
				{
					if(internal_warning)	
						ereport(WARNING,
								(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
								errmsg("Maxvalue is out of range for data type bigint")));

					if (seqform->seqincrement < 0)
						seqform->seqmax = PG_INT64_MIN;
					else
						seqform->seqmax = PG_INT64_MAX;
					*reset_state = true;
				}
				else if (errcod == ERRCODE_INVALID_TEXT_REPRESENTATION)
				{
					PG_RE_THROW();
				}
				FlushErrorState();
			}
			PG_END_TRY();
		}
		else
		{
			seqform->seqmax = defGetInt64(max_value);
			*reset_state = true;
		}
	}
	else if (isInit || max_value != NULL || reset_max_value)
	{
		if (seqform->seqincrement > 0 || reset_max_value)
		{
			/* ascending seq */
			if (seqform->seqtypid == INT2OID)
				seqform->seqmax = PG_INT16_MAX;
			else if (seqform->seqtypid == INT4OID)
				seqform->seqmax = PG_INT32_MAX;
			else
				seqform->seqmax = PG_INT64_MAX;
		}
		else
			seqform->seqmax = -1;	/* descending seq */
		*reset_state = true;
	}

	/* Validate maximum value.  No need to check INT8 as seqmax is an int64 */
	if ((seqform->seqtypid == INT2OID && (seqform->seqmax < PG_INT16_MIN || seqform->seqmax > PG_INT16_MAX))
		|| (seqform->seqtypid == INT4OID && (seqform->seqmax < PG_INT32_MIN || seqform->seqmax > PG_INT32_MAX)))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("MAXVALUE (%" PRId64 ") is out of range for sequence data type %s",
						seqform->seqmax,
						format_type_be(seqform->seqtypid))));

	/* MINVALUE (null arg means NO MINVALUE) */
	if (min_value != NULL && min_value->arg)
	{
		if (compatible_db == ORA_PARSER)
		{
			PG_TRY();
			{
				seqform->seqmin = defGetInt64(min_value);
				*reset_state = true;
			}
			PG_CATCH();
			{
				int		errcod;

				errcod = geterrcode();
				if (errcod == ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)
				{
					if(internal_warning)	
						ereport(WARNING,
								(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
								errmsg("Minvalue is out of range for data type bigint")));

					if (seqform->seqincrement < 0)
						seqform->seqmin = PG_INT64_MIN;
					else
						seqform->seqmin = PG_INT64_MAX;
					*reset_state = true;
				}
				else if (errcod == ERRCODE_INVALID_TEXT_REPRESENTATION)
				{
					PG_RE_THROW();
				}
				FlushErrorState();
			}
			PG_END_TRY();
		}
		else
		{
			seqform->seqmin = defGetInt64(min_value);
			*reset_state = true;
		}
	}
	else if (isInit || min_value != NULL || reset_min_value)
	{
		if (seqform->seqincrement < 0 || reset_min_value)
		{
			/* descending seq */
			if (seqform->seqtypid == INT2OID)
				seqform->seqmin = PG_INT16_MIN;
			else if (seqform->seqtypid == INT4OID)
				seqform->seqmin = PG_INT32_MIN;
			else
				seqform->seqmin = PG_INT64_MIN;
		}
		else
			seqform->seqmin = 1;	/* ascending seq */
		*reset_state = true;
	}

	/* Validate minimum value.  No need to check INT8 as seqmin is an int64 */
	if ((seqform->seqtypid == INT2OID && (seqform->seqmin < PG_INT16_MIN || seqform->seqmin > PG_INT16_MAX))
		|| (seqform->seqtypid == INT4OID && (seqform->seqmin < PG_INT32_MIN || seqform->seqmin > PG_INT32_MAX)))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("MINVALUE (%" PRId64 ") is out of range for sequence data type %s",
						seqform->seqmin,
						format_type_be(seqform->seqtypid))));

	/* crosscheck min/max */
	if (seqform->seqmin >= seqform->seqmax)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("MINVALUE (%" PRId64 ") must be less than MAXVALUE (%" PRId64 ")",
						seqform->seqmin,
						seqform->seqmax)));

	/* START WITH */
	if (start_value != NULL)
	{
		if (compatible_db == ORA_PARSER)
		{
			PG_TRY();
			{
				seqform->seqstart = defGetInt64(start_value);
				*reset_state = true;;
				*last_value = seqform->seqstart;
				*is_called = false;
			}
			PG_CATCH();
			{
				int		errcod;
				errcod = geterrcode();
				if(errcod == ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)
				{
					if(internal_warning)	
						ereport(WARNING,
								(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
								errmsg("Start value is out of range for data type bigint")));

					if (seqform->seqincrement < 0)
						seqform->seqstart = PG_INT64_MIN;
					else
						seqform->seqstart = PG_INT64_MAX;
					*reset_state = true;;
					*last_value = seqform->seqstart;
					*is_called = false;
				}
				else if (errcod == ERRCODE_INVALID_TEXT_REPRESENTATION)
				{
					PG_RE_THROW();
				}
				FlushErrorState();
			}
			PG_END_TRY();
		}
		else
			seqform->seqstart = defGetInt64(start_value);
	}
	else if (isInit)
	{
		if (seqform->seqincrement > 0)
			seqform->seqstart = seqform->seqmin;	/* ascending seq */
		else
			seqform->seqstart = seqform->seqmax;	/* descending seq */
	}

	if (isInit)
		seqform->flags = 0;

	if (scale_flag)
	{
		seqform->flags |= SCALE_FLAG;
		if (extend_flag)
		{
			/* Change sequence maxvavalue/minvalue */
			seqform->flags |= EXTEND_FLAG;
			if(seqform->seqmax > PG_SCALE_MAX && seqform->seqincrement > 0)
			{
				if(internal_warning)	
					ereport(WARNING,
						(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
						errmsg("Scale extend value is greater than 9999999999999")));

				seqform->seqmax = PG_SCALE_MAX;
			}
			else if(seqform->seqmin < PG_SCALE_MIN&& seqform->seqincrement < 0)
			{
				if(internal_warning)
					ereport(WARNING,
						(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
						errmsg("Scale extend value is less than -9999999999999")));

				seqform->seqmin = PG_SCALE_MIN;
			}
		}
		else if (!isInit && !extend_flag)
		{
			/*
			 * Only SCALE EXTEND caps MAXVALUE at PG_SCALE_MAX and MINVALUE at
			 * PG_SCALE_MIN, so lift the cap only when leaving SCALE EXTEND,
			 * and never over an explicit MAXVALUE or MINVALUE.
			 */
			bool		was_extend = seq_is_extend(seqform->flags);

			seqform->flags &= ~(EXTEND_FLAG);
			if (was_extend && max_value == NULL &&
				seqform->seqmax == PG_SCALE_MAX && seqform->seqincrement > 0)
				seqform->seqmax = PG_INT64_MAX;
			else if (was_extend && min_value == NULL &&
					 seqform->seqmin == PG_SCALE_MIN && seqform->seqincrement < 0)
				seqform->seqmin = PG_INT64_MIN;
		}
	}
	else if (noscale_flag && isInit)
	{
		seqform->flags &= ~(SCALE_FLAG);
	}
	else if (noscale_flag && !isInit)
	{
		char		maxstr[MAXINT8LEN + 1];
		int 		maxvalue_bits;

		maxvalue_bits = pg_lltoa(old_maxvalue, maxstr);
		if (seq_is_scale(seqform->flags))
			seqform->flags &= ~(SCALE_FLAG);
		if (*is_called)
		{
			if (seq_is_extend(seqform->flags))
			{
				if (*last_value >= 0 && !seqelm)
					*last_value = 199999 * (int64)pow(10, maxvalue_bits) + *last_value;
				else if (*last_value >= 0 && seqelm && seqelm->last != seqelm->cached)
					*last_value = 199999 * (int64)pow(10, maxvalue_bits) + seqelm->last;
				else if (*last_value < 0 && !seqelm)
					*last_value = -199999 * (int64)pow(10, maxvalue_bits) + *last_value;
				else if (*last_value < 0 && seqelm && seqelm->last != seqelm->cached)
					*last_value = -199999 * (int64)pow(10, maxvalue_bits) + seqelm->last;
				*is_called = true;
				*reset_state = true;
			}
			else
			{
				if (*last_value >= 0 && !seqelm)
					*last_value = 199999 * (int64)pow(10, maxvalue_bits - 6) + *last_value;
				else if (*last_value >= 0 && seqelm && seqelm->last != seqelm->cached)
					*last_value = 199999 * (int64)pow(10, maxvalue_bits - 6) + seqelm->last;
				else if (*last_value < 0 && !seqelm)
					*last_value = -199999 * (int64)pow(10, maxvalue_bits - 6) + *last_value;
				else if (*last_value < 0 && seqelm && seqelm->last != seqelm->cached)
					*last_value = -199999 * (int64)pow(10, maxvalue_bits - 6) + seqelm->last;
				*is_called = true;
				*reset_state = true;
			}
		}
	}
	else if (!isInit && seq_is_scale(seqform->flags) &&
			 seq_is_extend(seqform->flags))
	{
		/* A sequence that stays SCALE EXTEND keeps its MAXVALUE/MINVALUE cap */
		if (seqform->seqmax > PG_SCALE_MAX && seqform->seqincrement > 0)
		{
			if (internal_warning)
				ereport(WARNING,
						(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
						 errmsg("Scale extend value is greater than 9999999999999")));

			seqform->seqmax = PG_SCALE_MAX;
		}
		else if (seqform->seqmin < PG_SCALE_MIN && seqform->seqincrement < 0)
		{
			if (internal_warning)
				ereport(WARNING,
						(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
						 errmsg("Scale extend value is less than -9999999999999")));

			seqform->seqmin = PG_SCALE_MIN;
		}
	}

	/* crosscheck START, against the MAXVALUE and MINVALUE SCALE EXTEND leaves */
	if (seqform->seqstart < seqform->seqmin)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("START value (%" PRId64 ") cannot be less than MINVALUE (%" PRId64 ")",
						seqform->seqstart,
						seqform->seqmin)));
	if (seqform->seqstart > seqform->seqmax && (compatible_db == PG_PARSER || !for_identity))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("START value (%" PRId64 ") cannot be greater than MAXVALUE (%" PRId64 ")",
						seqform->seqstart,
						seqform->seqmax)));

	if (session_flag)
	{
		int64	instanc_id;
		int64	sessionid;
		int 		maxvalue_bits;
		int			minvalue_bits;
		char		maxstr[MAXINT8LEN + 1];

		seqform->flags |= SESSION_FLAG;
		if (!isInit && seq_is_scale(seqform->flags))
		{
			maxvalue_bits = pg_lltoa((int64)Abs(seqform->seqmax), maxstr);
			minvalue_bits = pg_lltoa((int64)Abs(seqform->seqmin), maxstr);
			maxvalue_bits = minvalue_bits > maxvalue_bits ? minvalue_bits : maxvalue_bits;
			if (!seqelm->scale_value)
			{
				instanc_id = GetSystemIdentifier();
				instanc_id = instanc_id%100 + 100;
				if (!session_id)
					session_id = get_sessionid();
				sessionid = session_id;
				sessionid = sessionid%1000;
				last_used_seq = seqelm;
				if (seq_scale_fixed)
					scale_value = 199999;
				else
					scale_value = instanc_id * pow(10, 3) + sessionid;
			}

			if (seq_is_extend(seqform->flags))
			{
				if (seqelm->last >= 0)
					seqelm->scale_value = (int64)(scale_value * (int64)pow(10, maxvalue_bits));
				else
					seqelm->scale_value = -(int64)(scale_value * (int64)pow(10, maxvalue_bits));
			}
			else
			{
				if(seqelm->last >= 0)
					seqelm->scale_value = scale_value * (int64)pow(10, maxvalue_bits - 6);
				else
					seqelm->scale_value = -(scale_value * (int64)pow(10, maxvalue_bits - 6));
			}
			seqelm->scale_extend = seq_is_extend(seqform->flags);
			seqelm->scale_bits = maxvalue_bits;
			seqelm->last += seqelm->scale_value;
			seqelm->last_offset = 0;
		}
	}
	else if(global_flag)
	{
		if (seq_is_session(seqform->flags))
			*is_called = false;

		seqform->flags &= ~(SESSION_FLAG);
	}

	/* RESTART [WITH] */
	if (restart_value != NULL)
	{
		if (restart_value->arg != NULL)
			*last_value = defGetInt64(restart_value);
		else if (!restart_value->arg && compatible_db == PG_PARSER)
			*last_value = seqform->seqstart;
		else if (!restart_value->arg && compatible_db == ORA_PARSER && seqform->seqincrement > 0 && !start_value)
			*last_value = seqform->seqmin;
		else if (!restart_value->arg && compatible_db == ORA_PARSER && seqform->seqincrement < 0 && !start_value)
			*last_value = seqform->seqmax;
		else if (start_value && compatible_db == ORA_PARSER)
			*last_value = defGetInt64(start_value);

		*is_called = false;
		*reset_state = true;
	}
	else if (isInit)
	{
		*last_value = seqform->seqstart;
		*is_called = false;
	}

	/* crosscheck RESTART (or current value, if changing MIN/MAX) */
	if (*last_value < seqform->seqmin)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("RESTART value (%" PRId64 ") cannot be less than MINVALUE (%" PRId64 ")",
						*last_value,
						seqform->seqmin)));
	if (*last_value > seqform->seqmax)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("RESTART value (%" PRId64 ") cannot be greater than MAXVALUE (%" PRId64 ")",
						*last_value,
						seqform->seqmax)));

	/* CACHE */
	if (cache_value != NULL)
	{
		if (compatible_db == ORA_PARSER)
		{
			PG_TRY();
			{
				seqform->seqcache = defGetInt64(cache_value);
				if (seqform->seqcache <= 1)
				{
					char		buf[100];

					snprintf(buf, sizeof(buf), INT64_FORMAT, seqform->seqcache);
					ereport(ERROR,
							(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
							errmsg("the number of values to CACHE must be greater than 1")));
				}
				*reset_state = true;
			}
			PG_CATCH();
			{
				int		errcod;
				
				errcod = geterrcode();
				if (errcod == ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE)
				{
					if(internal_warning)	
						ereport(WARNING,
								(errcode(ERRCODE_NUMERIC_VALUE_OUT_OF_RANGE),
								errmsg("Cache value is out of range for data type bigint")));

					if (seqform->seqincrement < 0)
						seqform->seqcache = PG_INT64_MIN;
					else
						seqform->seqcache = PG_INT64_MAX;
					if (seqform->seqcache <= 0)
					{
						char		buf[100];

						snprintf(buf, sizeof(buf), INT64_FORMAT, seqform->seqcache);
						ereport(ERROR,
								(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
								errmsg("CACHE (%s) must be greater than zero",
										buf)));
					}
					*reset_state = true;
				}
				else if (errcod == ERRCODE_INVALID_TEXT_REPRESENTATION || errcod == ERRCODE_INVALID_PARAMETER_VALUE)
				{
					PG_RE_THROW();
				}
				FlushErrorState();
			}
			PG_END_TRY();
		}
		else
		{
			seqform->seqcache = defGetInt64(cache_value);
			if (seqform->seqcache <= 0)
			{
				char		buf[100];

				snprintf(buf, sizeof(buf), INT64_FORMAT, seqform->seqcache);
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						errmsg("CACHE (%s) must be greater than zero",
								buf)));
			}
			*reset_state = true;
		}
	}
	else if (isInit)
	{
		if (no_cache_flag)
			seqform->seqcache = 1;
		else if (seq_type == ATTRIBUTE_IDENTITY_DEFAULT_ON_NULL || seq_type == ATTRIBUTE_ORA_IDENTITY_ALWAYS
						|| seq_type == ATTRIBUTE_ORA_IDENTITY_BY_DEFAULT)
			seqform->seqcache = 20;
		else if (compatible_db == ORA_PARSER && !for_identity)
			seqform->seqcache = 20;
		else
			seqform->seqcache = 1;
	}
}

/*
 * Process an OWNED BY option for CREATE/ALTER SEQUENCE
 *
 * Ownership permissions on the sequence are already checked,
 * but if we are establishing a new owned-by dependency, we must
 * enforce that the referenced table has the same owner and namespace
 * as the sequence.
 */
static void
process_owned_by(Relation seqrel, List *owned_by, bool for_identity)
{
	DependencyType deptype;
	int			nnames;
	Relation	tablerel;
	AttrNumber	attnum = InvalidAttrNumber;
	char		*seqname;

	deptype = for_identity ? DEPENDENCY_INTERNAL : DEPENDENCY_AUTO;

	nnames = list_length(owned_by);

	seqname = RelationGetRelationName(seqrel);

	Assert(nnames > 0);
	if (nnames == 1)
	{
		/* Must be OWNED BY NONE */
		if (strcmp(strVal(linitial(owned_by)), "none") != 0)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("invalid OWNED BY option"),
					 errhint("Specify OWNED BY table.column or OWNED BY NONE.")));
		tablerel = NULL;
		attnum = 0;
	}
	else
	{
		List	   *relname;
		char	   *attrname;
		RangeVar   *rel;

		/* Separate relname and attr name */
		relname = list_copy_head(owned_by, nnames - 1);
		attrname = strVal(llast(owned_by));

		/* Open and lock rel to ensure it won't go away meanwhile */
		rel = makeRangeVarFromNameList(relname);
		tablerel = relation_openrv(rel, AccessShareLock);

		/* Must be a regular or foreign table */
		if (!(tablerel->rd_rel->relkind == RELKIND_RELATION ||
			  tablerel->rd_rel->relkind == RELKIND_FOREIGN_TABLE ||
			  tablerel->rd_rel->relkind == RELKIND_VIEW ||
			  tablerel->rd_rel->relkind == RELKIND_PARTITIONED_TABLE))
			ereport(ERROR,
					(errcode(ERRCODE_WRONG_OBJECT_TYPE),
					 errmsg("sequence cannot be owned by relation \"%s\"",
							RelationGetRelationName(tablerel)),
					 errdetail_relkind_not_supported(tablerel->rd_rel->relkind)));

		/* We insist on same owner and schema */
		if (seqrel->rd_rel->relowner != tablerel->rd_rel->relowner)
			ereport(ERROR,
					(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
					 errmsg("sequence must have same owner as table it is linked to")));
		if (RelationGetNamespace(seqrel) != RelationGetNamespace(tablerel))
			ereport(ERROR,
					(errcode(ERRCODE_OBJECT_NOT_IN_PREREQUISITE_STATE),
					 errmsg("sequence must be in same schema as table it is linked to")));

		/* Now, fetch the attribute number from the system cache */
		if (compatible_db == ORA_PARSER && strcmp(seqname, attrname) != 0)
		{
			attnum = get_attnum(RelationGetRelid(tablerel), attrname);
			if (attnum == InvalidAttrNumber)
				ereport(ERROR,
						(errcode(ERRCODE_UNDEFINED_COLUMN),
						 errmsg("column \"%s\" of relation \"%s\" does not exist",
								attrname, RelationGetRelationName(tablerel))));
		}
		else if (compatible_db == PG_PARSER)
		{
			attnum = get_attnum(RelationGetRelid(tablerel), attrname);
			if (attnum == InvalidAttrNumber)
				ereport(ERROR,
						(errcode(ERRCODE_UNDEFINED_COLUMN),
						 errmsg("column \"%s\" of relation \"%s\" does not exist",
								attrname, RelationGetRelationName(tablerel))));
		}
	}

	/*
	 * Catch user explicitly running OWNED BY on identity sequence.
	 */
	if (deptype == DEPENDENCY_AUTO)
	{
		Oid			tableId;
		int32		colId;

		if (sequenceIsOwned(RelationGetRelid(seqrel), DEPENDENCY_INTERNAL, &tableId, &colId))
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("cannot change ownership of identity sequence"),
					 errdetail("Sequence \"%s\" is linked to table \"%s\".",
							   RelationGetRelationName(seqrel),
							   get_rel_name(tableId))));
	}

	/*
	 * OK, we are ready to update pg_depend.  First remove any existing
	 * dependencies for the sequence, then optionally add a new one.
	 */
	deleteDependencyRecordsForClass(RelationRelationId, RelationGetRelid(seqrel),
									RelationRelationId, deptype);

	if (tablerel)
	{
		ObjectAddress refobject,
					depobject;

		refobject.classId = RelationRelationId;
		refobject.objectId = RelationGetRelid(tablerel);
		refobject.objectSubId = attnum;
		depobject.classId = RelationRelationId;
		depobject.objectId = RelationGetRelid(seqrel);
		depobject.objectSubId = 0;
		recordDependencyOn(&depobject, &refobject, deptype);
	}

	/* Done, but hold lock until commit */
	if (tablerel)
		relation_close(tablerel, NoLock);
}


/*
 * Return sequence parameters in a list of the form created by the parser.
 */
List *
sequence_options(Oid relid)
{
	HeapTuple	pgstuple;
	Form_pg_sequence pgsform;
	List	   *options = NIL;

	pgstuple = SearchSysCache1(SEQRELID, ObjectIdGetDatum(relid));
	if (!HeapTupleIsValid(pgstuple))
		elog(ERROR, "cache lookup failed for sequence %u", relid);
	pgsform = (Form_pg_sequence) GETSTRUCT(pgstuple);

	/* Use makeFloat() for 64-bit integers, like gram.y does. */
	options = lappend(options,
					  makeDefElem("cache", (Node *) makeFloat(psprintf(INT64_FORMAT, pgsform->seqcache)), -1));
	options = lappend(options,
					  makeDefElem("cycle", (Node *) makeBoolean(pgsform->seqcycle), -1));
	options = lappend(options,
					  makeDefElem("increment", (Node *) makeFloat(psprintf(INT64_FORMAT, pgsform->seqincrement)), -1));
	options = lappend(options,
					  makeDefElem("maxvalue", (Node *) makeFloat(psprintf(INT64_FORMAT, pgsform->seqmax)), -1));
	options = lappend(options,
					  makeDefElem("minvalue", (Node *) makeFloat(psprintf(INT64_FORMAT, pgsform->seqmin)), -1));
	options = lappend(options,
					  makeDefElem("start", (Node *) makeFloat(psprintf(INT64_FORMAT, pgsform->seqstart)), -1));

	ReleaseSysCache(pgstuple);

	return options;
}

/*
 * Return sequence parameters (formerly for use by information schema)
 */
Datum
pg_sequence_parameters(PG_FUNCTION_ARGS)
{
	Oid			relid = PG_GETARG_OID(0);
	TupleDesc	tupdesc;
	Datum		values[7];
	bool		isnull[7];
	HeapTuple	pgstuple;
	Form_pg_sequence pgsform;

	if (pg_class_aclcheck(relid, GetUserId(), ACL_SELECT | ACL_UPDATE | ACL_USAGE) != ACLCHECK_OK)
		ereport(ERROR,
				(errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
				 errmsg("permission denied for sequence %s",
						get_rel_name(relid))));

	if (get_call_result_type(fcinfo, NULL, &tupdesc) != TYPEFUNC_COMPOSITE)
		elog(ERROR, "return type must be a row type");

	memset(isnull, 0, sizeof(isnull));

	pgstuple = SearchSysCache1(SEQRELID, ObjectIdGetDatum(relid));
	if (!HeapTupleIsValid(pgstuple))
		elog(ERROR, "cache lookup failed for sequence %u", relid);
	pgsform = (Form_pg_sequence) GETSTRUCT(pgstuple);

	values[0] = Int64GetDatum(pgsform->seqstart);
	values[1] = Int64GetDatum(pgsform->seqmin);
	values[2] = Int64GetDatum(pgsform->seqmax);
	values[3] = Int64GetDatum(pgsform->seqincrement);
	values[4] = BoolGetDatum(pgsform->seqcycle);
	values[5] = Int64GetDatum(pgsform->seqcache);
	values[6] = ObjectIdGetDatum(pgsform->seqtypid);

	ReleaseSysCache(pgstuple);

	return HeapTupleGetDatum(heap_form_tuple(tupdesc, values, isnull));
}


/*
 * Return the sequence tuple along with its page LSN.
 *
 * This is primarily used by pg_dump to efficiently collect sequence data
 * without querying each sequence individually, and is also leveraged by
 * logical replication while synchronizing sequences.
 */
Datum
pg_get_sequence_data(PG_FUNCTION_ARGS)
{
#define PG_GET_SEQUENCE_DATA_COLS	3
	Oid			relid = PG_GETARG_OID(0);
	Relation	seqrel;
	Datum		values[PG_GET_SEQUENCE_DATA_COLS] = {0};
	bool		isnull[PG_GET_SEQUENCE_DATA_COLS] = {0};
	TupleDesc	resultTupleDesc;
	HeapTuple	resultHeapTuple;
	Datum		result;

	resultTupleDesc = CreateTemplateTupleDesc(PG_GET_SEQUENCE_DATA_COLS);
	TupleDescInitEntry(resultTupleDesc, (AttrNumber) 1, "last_value",
					   INT8OID, -1, 0);
	TupleDescInitEntry(resultTupleDesc, (AttrNumber) 2, "is_called",
					   BOOLOID, -1, 0);
	TupleDescInitEntry(resultTupleDesc, (AttrNumber) 3, "page_lsn",
					   LSNOID, -1, 0);
	TupleDescFinalize(resultTupleDesc);
	resultTupleDesc = BlessTupleDesc(resultTupleDesc);

	seqrel = try_relation_open(relid, AccessShareLock);

	/*
	 * Return all NULLs for missing sequences, sequences for which we lack
	 * privileges, other sessions' temporary sequences, and unlogged sequences
	 * on standbys.
	 */
	if (seqrel && seqrel->rd_rel->relkind == RELKIND_SEQUENCE &&
		pg_class_aclcheck(relid, GetUserId(), ACL_SELECT) == ACLCHECK_OK &&
		!RELATION_IS_OTHER_TEMP(seqrel) &&
		(RelationIsPermanent(seqrel) || !RecoveryInProgress()))
	{
		Buffer		buf;
		HeapTupleData seqtuple;
		Form_pg_sequence_data seq;
		Page		page;

		seq = read_seq_tuple(seqrel, &buf, &seqtuple);
		page = BufferGetPage(buf);

		values[0] = Int64GetDatum(seq->last_value);
		values[1] = BoolGetDatum(seq->is_called);
		values[2] = LSNGetDatum(PageGetLSN(page));

		UnlockReleaseBuffer(buf);
	}
	else
		memset(isnull, true, sizeof(isnull));

	if (seqrel)
		relation_close(seqrel, AccessShareLock);

	resultHeapTuple = heap_form_tuple(resultTupleDesc, values, isnull);
	result = HeapTupleGetDatum(resultHeapTuple);
	PG_RETURN_DATUM(result);
#undef PG_GET_SEQUENCE_DATA_COLS
}


/*
 * Return the last value from the sequence
 *
 * Note: This has a completely different meaning than lastval().
 */
Datum
pg_sequence_last_value(PG_FUNCTION_ARGS)
{
	Oid			relid = PG_GETARG_OID(0);
	SeqTable	elm;
	Relation	seqrel;
	bool		is_called = false;
	int64		result = 0;

	/* open and lock sequence */
	init_sequence(relid, &elm, &seqrel);

	/*
	 * We return NULL for other sessions' temporary sequences.  The
	 * pg_sequences system view already filters those out, but this offers a
	 * defense against ERRORs in case someone invokes this function directly.
	 *
	 * Also, for the benefit of the pg_sequences view, we return NULL for
	 * unlogged sequences on standbys and for sequences for which the current
	 * user lacks privileges instead of throwing an error.
	 */
	if (pg_class_aclcheck(relid, GetUserId(), ACL_SELECT | ACL_USAGE) == ACLCHECK_OK &&
		!RELATION_IS_OTHER_TEMP(seqrel) &&
		(RelationIsPermanent(seqrel) || !RecoveryInProgress()))
	{
		Buffer		buf;
		HeapTupleData seqtuple;
		Form_pg_sequence_data seq;

		seq = read_seq_tuple(seqrel, &buf, &seqtuple);

		is_called = seq->is_called;
		result = seq->last_value;

		UnlockReleaseBuffer(buf);
	}
	sequence_close(seqrel, NoLock);

	if (is_called)
		PG_RETURN_INT64(result);
	else
		PG_RETURN_NULL();
}

/*
 * Flush cached sequence information.
 */
void
ResetSequenceCaches(void)
{
	if (seqhashtab)
	{
		hash_destroy(seqhashtab);
		seqhashtab = NULL;
	}

	last_used_seq = NULL;
}

static bool
seq_is_scale(int16 seq_flag)
{
	if ((seq_flag & SCALE_FLAG) == SCALE_FLAG)
		return true;
	return false;
}

static bool
seq_is_extend(int16 seq_flag)
{
	if ((seq_flag & EXTEND_FLAG) == EXTEND_FLAG)
		return true;
	return false;
}

static bool
seq_is_session(int16 seq_flag)
{
	if ((seq_flag & SESSION_FLAG) == SESSION_FLAG)
		return true;
	return false;
}

int64
get_sessionid(void)
{
	Oid		session_seq_oid;
	SeqTable	elm;
	Relation	seqrel;
	int64		result;

	session_seq_oid = get_relname_relid("userenv_sessionid_sequence", PG_SYS_NAMESPACE);
	init_sequence(session_seq_oid, &elm, &seqrel);
	if (pg_class_aclcheck(elm->relid, GetUserId(),
						  ACL_SELECT | ACL_USAGE) != ACLCHECK_OK)
		ereport(ERROR,
				(errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
				 errmsg("permission denied for sequence %s",
						RelationGetRelationName(seqrel))));
	relation_close(seqrel, NoLock);
	if (!elm->last_valid)
		PG_RETURN_INT64(nextval_internal(session_seq_oid, true));
	result = elm->last;
	PG_RETURN_INT64(result);
}
