# Upgrading ivorysql_ora from 1.0 to 1.1

## Indexes and stored generated columns using CHAR to VARCHAR2 conversions

Earlier installations of 1.0 trimmed trailing spaces when converting CHAR to
VARCHAR2. The updated conversions preserve padding for both BYTE and CHAR
length semantics. Replacing the functions leaves existing index entries and
stored generated values unchanged. For example, an index may still store
`'A'` for a CHAR(5) value that now converts to `'A    '`. An index lookup
can then miss a matching row.

1. Before upgrading, identify expression indexes, partial index predicates
   and `STORED` generated columns that use these conversions, including
   implicit casts and calls through other functions. Check both CHAR input
   types (`sys.oracharbyte` and `sys.oracharchar`) for
   `sys.orachar_oravarchar` and `sys.orachar_oravarcharbyte`.
2. Keep application traffic paused during the upgrade. After updating the
   extension, run `REINDEX INDEX` on **each affected index** before resuming
   reads or writes. Use the schema-qualified index name. If a predicate
   changes which rows belong to a unique index, resolve any reported
   uniqueness conflicts and finish rebuilding before resuming traffic.
3. Recompute each affected stored generated column for all existing rows.
   `REINDEX` reads the stored values without recomputing them. For a column
   generated from `sys.orachar_oravarchar(b)`, updating its source column
   with `SET b = b` forces recomputation. Plan for a full table update,
   including row locks, update triggers and constraint checks.
4. Before resuming traffic, compare stored values with their generation
   expressions. Check representative padded values using both an index scan
   and a sequential scan. Use `EXPLAIN` to confirm the plans and verify
   that both return the same rows.

Fresh installations using the padding-preserving conversions do not need
this step. An installation already at 1.1 will not run the 1.0 to 1.1
upgrade script again.
