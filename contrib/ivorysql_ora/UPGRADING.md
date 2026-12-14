# Upgrading ivorysql_ora from 1.0 to 1.1

## Indexes on CHAR to VARCHAR2 conversions

Earlier installations of 1.0 trimmed trailing spaces when converting CHAR to
VARCHAR2. The updated conversions preserve padding for both BYTE and CHAR
length semantics. Replacing the functions leaves existing index entries
unchanged. For example, an index may still store `'A'` for a CHAR(5) value
that now converts to `'A    '`. An index lookup can then miss a matching row.

1. Before upgrading, identify expression indexes and partial index predicates
   that use these conversions, including implicit casts and calls through
   other functions. Check both CHAR input types (`sys.oracharbyte` and
   `sys.oracharchar`) for `sys.orachar_oravarchar` and
   `sys.orachar_oravarcharbyte`.
2. Keep application traffic paused during the upgrade. After updating the
   extension, run `REINDEX INDEX` on **each affected index** before resuming
   reads or writes. Use the schema-qualified index name. If a predicate
   changes which rows belong to a unique index, resolve any reported
   uniqueness conflicts and finish rebuilding before resuming traffic.
3. Check representative padded values using both an index scan and a
   sequential scan. Use `EXPLAIN` to confirm the plans and verify that both
   return the same rows.

Fresh installations using the padding-preserving conversions do not need
this step. An installation already at 1.1 will not run the 1.0 to 1.1
upgrade script again.
