# Building plpgsql_check for IvorySQL on Windows

`plpgsql_check` inspects **PL/pgSQL** functions; it is not a checker for
Oracle PL/iSQL. Build its DLL against the same IvorySQL SDK as the server
which will load it. A PostgreSQL installation of the same major version is
not a substitute: the extension uses PL/pgSQL internals.

## Build and install

For IvorySQL 6.0, obtain a working x64 MSVC build of IvorySQL with server
headers, `postgres.lib`, `plpgsql.dll`, and `pg_regress.exe`. The latter is
required by the extension's Meson project even if you only run the smoke
test. Start an x64 Visual Studio developer shell with Meson, Ninja, Python,
and Git on `PATH`. Run the following in PowerShell from the IvorySQL source
root. Adjust the installation path to your own SDK.

```powershell
git clone --depth 1 --branch v2.12.1 https://github.com/okbob/plpgsql_check.git ..\plpgsql_check-2.12.1
$pgConfig = 'C:\IvorySQL\bin\pg_config.exe'
.\contrib\plpgsql_check\build-windows.ps1 -PgConfig $pgConfig -SourceDir ..\plpgsql_check-2.12.1 -BuildDir ..\build-plpgsql-check -Install
```

Omit `-Install` for a build only. Use a fresh build directory each time.
Installation writes to the extension and library directories reported by the
selected `pg_config.exe`; use a disposable installation, not a running
production installation. No upstream extension sources are vendored here.

## Verify loading and diagnostics

Connect to a scratch database on the **PostgreSQL-compatible listener**
using an account allowed to create the extension. The database must not
already contain `plpgsql_check`. For example, adjust the
port, user, and database in this command:

```powershell
$psql = Join-Path (Split-Path -Parent $pgConfig) 'psql.exe'
& $psql -X -h localhost -p 5432 -U ivorysql -d postgres -f .\contrib\plpgsql_check\smoke.sql
```

The script must reach `ROLLBACK` and `psql` must exit with status zero. It
checks that a valid function has no error diagnostic and that a different
function referencing an absent column reports SQLSTATE `42703`, without
executing either function. The transaction rolls back the extension and
the test objects, so the same test can be repeated in that database.
