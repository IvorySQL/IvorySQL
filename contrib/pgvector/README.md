# pgvector 1.0.0 on Windows with IvorySQL

Use this optional build only for an IvorySQL SDK whose
`plan_create_index_workers` takes a third integer `override_workers`.
The upstream Windows makefile assumes PostgreSQL's directory layout,
and its HNSW and IVFFlat builds pass two arguments. Here the SDK's
`pg_config.exe` supplies the header, library, and extension paths. A
fresh copy of the two index builders passes zero for automatic worker
selection. No database server or header is patched.

From an x64 Visual Studio developer shell with Python 3.12+ and NMAKE:

1. Prepare a **disposable writable copy** of the native SDK with no
   existing vector extension. Use short ASCII paths without spaces.
2. Download the [pinned v1.0.0 source archive](https://codeload.github.com/pgvector/pgvector/tar.gz/5ffa949c3f286ec8fe3b37ec4c17dd24d2522afc)
   as `pgvector.tar.gz`. Use that exact commit archive, not a tag ZIP.
3. Run this command in the directory containing this README. The last
   argument is a new build directory. NMAKE installs the DLL, control,
   SQL, and headers into the SDK copy, not into an unrelated PostgreSQL
   installation.

```powershell
python build_windows.py C:\ivtest\sdk\bin\pg_config.exe C:\ivtest\pgvector.tar.gz C:\ivtest\build
```

Start an isolated server from that copy in PG mode, connected only to
loopback. In an empty test database run the following with psql and
`ON_ERROR_STOP` enabled. Both queries must return the same pairs:
`(42,0), (8,2), (11,5)`. The analyzed plan should show an executed
index scan on `iv_l2` with three rows. Rollback also removes the
extension from the test database; it does not remove installed files.

```sql
BEGIN;
CREATE EXTENSION vector;
CREATE TEMP TABLE iv_items (id integer, embedding vector(3));
INSERT INTO iv_items VALUES
    (11, '[4,6,3]'), (2, '[1,2,12]'), (42, '[1,2,3]'), (8, '[1,4,3]');
SELECT id, embedding <-> '[1,2,3]' FROM iv_items
  ORDER BY embedding <-> '[1,2,3]' LIMIT 3;
CREATE INDEX iv_l2 ON iv_items USING hnsw (embedding vector_l2_ops);
SET LOCAL enable_seqscan = off;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF)
SELECT id, embedding <-> '[1,2,3]' FROM iv_items
  ORDER BY embedding <-> '[1,2,3]' LIMIT 3;
SELECT id, embedding <-> '[1,2,3]' FROM iv_items
  ORDER BY embedding <-> '[1,2,3]' LIMIT 3;
ROLLBACK;
```

For the complete extension regression suite use the SDK's PG-mode
`pg_regress.exe` in the generated source directory with
`--bindir=C:\ivtest\sdk\bin --inputdir=test --load-extension=vector`,
the isolated server's host, port and test role, and the `REGRESS` list
from `Makefile.win`. Set `--bindir` to the SDK copy's `bin` directory
so the driver runs its `psql` instead of the original installation's.
The driver creates a regression database. Do not point it at an existing
deployment. This integration does not target stock PostgreSQL or a
different IvorySQL function signature.
