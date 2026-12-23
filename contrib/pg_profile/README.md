# pg_profile on Windows

IvorySQL can install the SQL and control files from the upstream pg_profile
4.16 release alongside its other extensions. Set `pg_profile_dir` to the
absolute path of the unpacked release when configuring the Meson build.
The default is an empty path, so the extension is opt-in.

## Install the release files

From the IvorySQL source directory, run the following in PowerShell with a
configured Meson build directory named `build`. The checksum identifies the
upstream extension archive under the PostgreSQL License.

```powershell
$archive = Join-Path $PWD 'pg_profile--4.16.tar.gz'
$release = Join-Path $PWD 'pg_profile-4.16'
$url = 'https://github.com/zubkov-andrei/pg_profile/releases/download/4.16/pg_profile--4.16.tar.gz'
Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $archive -ErrorAction Stop
if ((Get-FileHash -Algorithm SHA256 $archive).Hash -ne '7c415215681521a2fdbdbe4621add054f9f3f1ce4bd22e7aa7ef7a838de2385f') {
    throw 'pg_profile release checksum mismatch'
}
New-Item -ItemType Directory -Force $release | Out-Null
tar -xf $archive -C $release
if ($LASTEXITCODE) { throw 'Could not extract pg_profile' }
meson configure build "-Dpg_profile_dir=$release"
if ($LASTEXITCODE) { throw 'Could not configure pg_profile' }
meson install -C build
```

The install places `pg_profile.control`, `pg_profile--4.16.sql` and
`pg_profile--4.15--4.16.sql` in the server's `share/extension` directory.
For a prebuilt Windows installation, use its own `pg_config` to install the
same verified archive directly.

```powershell
$sharedir = pg_config --sharedir
if ($LASTEXITCODE) { throw 'Could not locate the IvorySQL share directory' }
tar -xf $archive -C (Join-Path $sharedir 'extension')
```

To upgrade an existing 4.15 database, run
`ALTER EXTENSION pg_profile UPDATE TO '4.16';` after installing the files.

## Verify sampling and reports

Add `pg_stat_statements` to the cluster's current `shared_preload_libraries`
and restart IvorySQL to include statement statistics in the report. Use the
`psql` and `createdb` executables from the tested installation. Run the smoke
test as the cluster owner against a fresh database for each listener. Adjust
the ports and supply the connection credentials for your cluster.

```powershell
$env:PGHOST = '127.0.0.1'
createdb -p 5432 profile_pg
psql -X -p 5432 -d profile_pg -f contrib/pg_profile/verify.sql
createdb -p 5432 profile_ora
psql -X -p 1521 -d profile_ora -f contrib/pg_profile/verify.sql
```

The script installs `dblink`, `pg_stat_statements` and `pg_profile`, takes
two samples around a small SQL workload, and checks that the resulting HTML
contains the workload. It prints the two sample IDs and the report size.
pg_profile's default `local` server connects back through `dblink` using the
database name and the PostgreSQL port. Configure authentication for that
server-side connection as well, for example with a libpq password file
readable by the Windows account running IvorySQL.

To save the report, use the sample IDs printed by the smoke test.

```powershell
psql -X -qAt -p 5432 -d profile_pg -o profile.html -c 'SELECT profile.get_report(1, 2)'
```
