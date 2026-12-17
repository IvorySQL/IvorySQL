# system_stats on Windows

Build EnterpriseDB's [system_stats](https://github.com/EnterpriseDB/system_stats)
against the x64 IvorySQL installation that will load it. The upstream Visual
Studio project expects the parent of the **server** include directory and a
`postgres.lib` import library. The build entry point obtains both from the
selected `pg_config.exe`; it doesn't use a PostgreSQL SDK found on `PATH`.
It also enables C11 for this build, as required by the server headers.

In an x64 Visual Studio 2022 Developer PowerShell with the v143 C++ tools and
a Windows 10/11 SDK, run from the IvorySQL source root:

```powershell
git clone --depth 1 --branch v4.1 https://github.com/EnterpriseDB/system_stats.git ..\system_stats-v4.1
$config = 'C:\IvorySQL\bin\pg_config.exe'
.\contrib\system_stats\build-windows.ps1 -PgConfig $config -SourceDir ..\system_stats-v4.1 -BuildDir ..\build-system-stats -Install
```

Use a fresh build directory. Without `-Install` the DLL stays in its `bin`
subdirectory. With `-Install` the DLL, control file and installation/upgrade
SQL scripts are copied into that IvorySQL installation. Use a disposable SDK
for testing, not a server with the DLL already loaded. Upstream tag `v4.1`
ships SQL extension version `4.0`.

Run the smoke test in a scratch database on the PostgreSQL-compatible listener
as a user allowed to create the extension. It calls the native Windows memory
collector without printing machine details, then rolls back. The database
must not already have `system_stats` installed.

```powershell
$psql = Join-Path (Split-Path -Parent $config) 'psql.exe'
& $psql -X -h localhost -p 5432 -U postgres -d postgres -f .\contrib\system_stats\smoke.sql
```
