# Install pg_track_settings with IvorySQL

[pg_track_settings](https://github.com/rjuju/pg_track_settings) stores a
history of configuration changes. The optional Meson rule installs the
extension's SQL and control files. The default IvorySQL build leaves it disabled.

From the IvorySQL source directory in PowerShell, stage the 2.1.2 release
files, then configure and install the server. Add any options required by
your usual IvorySQL build.

```powershell
git clone --branch 2.1.2 --depth 1 https://github.com/rjuju/pg_track_settings.git ../pg-track-settings
$files = Get-ChildItem -LiteralPath ../pg-track-settings -File |
    Where-Object Name -Match '^pg_track_settings(\.control|--.*\.sql)$'
Copy-Item -LiteralPath $files.FullName -Destination contrib/pg_track_settings
meson setup build --vsenv -Dpg_track_settings=true
meson install -C build
```

Use a fresh disposable database for the smoke test. Connect as a role that
can create the extension and change a database setting. Replace `test_db`
with your test database name.

```powershell
psql -X -v ON_ERROR_STOP=1 -At -d test_db -v dbname=test_db -v upgrade=false -f contrib/pg_track_settings/verify.sql
```

The output should include `version=2.1.2`, `recorded=1`, and `reset=1`.
Use `upgrade=true` with a separate fresh database to install 2.1.0 first,
capture a setting change, and verify it after updating to 2.1.2.
