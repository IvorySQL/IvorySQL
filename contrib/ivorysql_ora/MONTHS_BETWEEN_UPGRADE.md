# Opting in to Oracle NUMBER precision for MONTHS_BETWEEN

Extension 1.3 is an explicit, per-database upgrade. The default remains 1.2:
a new cluster or a restore into a database with the usual default should
continue to bind old SQL to the float8 interface. Do not change the default
until the intended logical dump/restore compatibility policy is agreed.

Check the installed extension version before taking or restoring a backup:

```sql
SELECT extversion FROM pg_catalog.pg_extension WHERE extname = 'ivorysql_ora';
```

Record this result with each backup; regular `pg_dump` does not capture the
required version. Restore into an empty database prepared with that same
extension version. In particular, do not restore a 1.2 backup into a database
already at 1.3: the stored SQL for a view can name the old function without an
explicit return type, and the same text binds to NUMBER at 1.3. Check affected
views' output types against the original database or its schema manifest after
restoring. If the old extension version cannot be established, validate a test
restore before using the archive. Do not drop the extension in an active
database to try to downgrade it.

After restoring a 1.2 backup and checking its objects, or after preparing an
existing 1.2 database for a planned result-type change, opt in with:

```sql
ALTER EXTENSION ivorysql_ora UPDATE TO '1.3';
```

In-place upgrade preserves float8 for the views and other stored expressions
that were already bound to the original function. Recreate those expressions
to opt in where their surrounding schema can accept a column type change. New
calls return `sys.number` and preserve the prior EXECUTE grant graph. Clients
that intentionally require the old result type should test their result type
expectations before opt-in. For an archive from 1.3, prepare a 1.3 target
explicitly before restore; a default 1.2 target is not equivalent.
