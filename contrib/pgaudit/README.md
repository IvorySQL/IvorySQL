# Build pgAudit with IvorySQL

The optional Meson target builds [pgAudit](https://github.com/pgaudit/pgaudit)
against IvorySQL's PostgreSQL 19 development sources. The default build has
no pgAudit dependency.

From the IvorySQL source directory, stage the tested pgAudit 19.0 source and
build with MSVC and Meson. Supply any other options needed by your IvorySQL
build as usual.

```powershell
git clone https://github.com/pgaudit/pgaudit.git ../pgaudit-src
git -C ../pgaudit-src checkout --detach 62e7f8154835f99e356c58431a681610f75b94b2
Copy-Item -LiteralPath ../pgaudit-src/pgaudit.c,../pgaudit-src/pgaudit.control,../pgaudit-src/pgaudit--19.0.sql -Destination contrib/pgaudit
meson setup build --vsenv -Dpgaudit=true
meson compile -C build
meson install -C build
```

Append `pgaudit` to the existing `shared_preload_libraries` list and restart
the server. Run `CREATE EXTENSION pgaudit` in each database where you plan to
enable audit classes. See the [pgAudit documentation](https://github.com/pgaudit/pgaudit/blob/62e7f8154835f99e356c58431a681610f75b94b2/README.md)
for configuring those classes and their logging options.

## Windows smoke test

Run `python contrib/pgaudit/verify.py <install-bin-directory> <server-log>`
against a disposable cluster with pgAudit preloaded and both listeners bound
to loopback on ports 55437 (PostgreSQL) and 55438 (Oracle compatibility).
Pass the active PostgreSQL text log. The script needs a `postgres` role and
creates two uniquely named test databases on each invocation. It waits up
to ten seconds for the current run's table creation, table removal,
INSERT, UPDATE, and SELECT messages.
