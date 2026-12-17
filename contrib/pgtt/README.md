# Build pgtt with IvorySQL

The optional Meson target builds [pgtt](https://github.com/darold/pgtt), an
extension for global temporary tables, alongside IvorySQL. The default build
does not require pgtt source. The recipe installs the pgtt 4.5 extension
scripts and upgrade paths from the upstream release.

From the IvorySQL source directory in PowerShell, stage the pgtt 4.5 files and
build with MSVC and Meson. Add the options required by your IvorySQL build.

```powershell
git clone --branch v4.5 --depth 1 https://github.com/darold/pgtt.git ../pgtt-4.5
Copy-Item -LiteralPath ../pgtt-4.5/pgtt.c,../pgtt-4.5/pgtt.control -Destination contrib/pgtt
Copy-Item -LiteralPath ../pgtt-4.5/sql,../pgtt-4.5/updates -Destination contrib/pgtt -Recurse
meson setup build --vsenv -Dpgtt=true
meson compile -C build
meson install -C build
```

On a disposable test cluster, create a fresh database and run
`psql -X -v ON_ERROR_STOP=1 -Atq -d <database> -f contrib/pgtt/verify.sql`.
It installs and loads pgtt, then verifies both commit modes. The expected
row counts before commit are 2 and 3, and after commit they are 2 and 0.
In a new connection to the same database, run `LOAD 'pgtt'` followed by
`SELECT count(*) FROM gtt_keep`. This returns 0. The table definition is
shared across sessions and its rows are private to each session.

See the [pgtt 4.5 documentation](https://github.com/darold/pgtt/tree/v4.5)
for configuration and usage.
