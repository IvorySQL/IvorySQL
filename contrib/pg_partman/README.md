# pg_partman on Windows

The optional Meson build integrates pg_partman 5.5.1 with IvorySQL in
PostgreSQL mode (`initdb -m pg`). It installs the extension control file,
installation and upgrade SQL, and the `pg_partman_bgw` background worker.

## Build and install

Use the Windows toolchain required to build IvorySQL with Meson. Obtain
[pg_partman v5.5.1](https://github.com/pgpartman/pg_partman/releases/tag/v5.5.1)
(commit `e0a6c384a6c77846d2560f9251089339c9637814`) and pass the absolute path
to the unpacked source tree. Keep that tree in place through installation.
Run from the root of the IvorySQL checkout.

```powershell
$partman = (Resolve-Path '..\pg_partman-5.5.1').Path
meson setup build "-Dpg_partman_dir=$partman"
meson compile -C build
meson install -C build
```

For an existing build directory, run `meson setup --reconfigure build` with
the same option. Set the installation prefix and other IvorySQL build options
as needed for your toolchain.

`pg_config --sharedir` locates the directory containing `extension`, which
holds `pg_partman.control`, `pg_partman--5.5.1.sql`, and the upstream upgrade
scripts. `pg_config --pkglibdir` locates `pg_partman_bgw.dll`. The installed
package includes the upstream PostgreSQL License under the extension
documentation directory.

## Create and maintain partitions

In a PostgreSQL-mode database named `mydb`, use an administrator to set up a
role that owns the extension and the managed table. The role also runs
background maintenance.

```sql
CREATE ROLE partman_maintainer LOGIN;
GRANT CREATE ON DATABASE mydb TO partman_maintainer;
CREATE SCHEMA partman AUTHORIZATION partman_maintainer;
CREATE SCHEMA app AUTHORIZATION partman_maintainer;

SET ROLE partman_maintainer;
CREATE EXTENSION pg_partman WITH SCHEMA partman;
CREATE TABLE app.events (id bigint NOT NULL) PARTITION BY RANGE (id);
SELECT partman.create_partition('app.events', 'id', '10',
    p_premake => 1, p_start_partition => '0', p_default_table => false);
INSERT INTO app.events VALUES (19) RETURNING tableoid::regclass;
CALL partman.run_maintenance_proc();
INSERT INTO app.events VALUES (29) RETURNING tableoid::regclass;
RESET ROLE;
```

Run the `CALL` outside an explicit transaction, as the procedure manages its
own transactions. The example routes the two rows to `app.events_p10` and
`app.events_p20`.

For automatic maintenance, add `pg_partman_bgw` to your existing
`shared_preload_libraries` in `postgresql.conf`, configure the database and
role, then restart the server.

```conf
pg_partman_bgw.dbname = 'mydb'
pg_partman_bgw.role = 'partman_maintainer'
pg_partman_bgw.interval = 3600
```

After installing an extension update, run the upgrade as the extension owner
in each database that uses it. For a database that has pg_partman 5.5.0
installed, run `ALTER EXTENSION pg_partman UPDATE TO '5.5.1';`.

## Run the regression test

With Perl and IPC::Run available, configure Meson with `-Dtap_tests=enabled`
and run the test.

```powershell
meson test -C build --suite setup --suite pg_partman --print-errorlogs
```

The test exercises fresh installation, upgrade script discovery, row routing,
and manual and background maintenance.
