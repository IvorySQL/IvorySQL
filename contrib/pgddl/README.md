# DDL extraction with pgddl on Windows

The optional Meson target installs `ddlx`, the SQL-only extension from
[pgddl](https://github.com/lacanoid/pgddl). It runs the upstream Perl
preprocessor for the target server's PostgreSQL major version. Installing the
raw `ddlx.sql` instead would leave preprocessor directives in the SQL script.
There is no DLL to compile or preload.

From an IvorySQL build environment with Perl available, check out the extension
separately and pass its absolute path to Meson. For example, in PowerShell:

```powershell
git clone --branch 0.32 --depth 1 https://github.com/lacanoid/pgddl.git ..\pgddl-0.32
$source = (Resolve-Path ..\pgddl-0.32).Path
meson setup --reconfigure build "-Dpgddl_source=$source"
meson compile -C build ddlx-sql
meson install -C build
```

`build` must already be configured for the IvorySQL installation you want
to use. Without `pgddl_source`, Meson neither builds nor installs `ddlx`.
Connect to a scratch database on the PostgreSQL-compatible listener and check
that the installed extension can reconstruct a table definition:

```sql
BEGIN;
CREATE EXTENSION ddlx;
CREATE TABLE ddlx_example (id integer, label text);
SELECT ddlx_create('ddlx_example'::regclass);
ROLLBACK;
```
