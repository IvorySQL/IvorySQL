# PgBouncer on Windows with IvorySQL

This optional integration does not change the server or register a service.
One native x64 PgBouncer listener exposes two names for the same database.
The target port selects the SQL mode. No client-side SET command is needed.

| Client database | IvorySQL endpoint | Pool | Use |
| --- | --- | --- | --- |
| `ivory_pg` | `127.0.0.1:5432/postgres` | transaction | A backend can serve another client after a transaction. Do not rely on session-local state across transactions. |
| `ivory_ora` | `127.0.0.1:1521/postgres` | session | Preserve Oracle session state across commits. Reset the backend on disconnect. |

## Build the Windows executable

Use a Unix host with the x86_64-w64-mingw32 GCC and binutils toolchain,
make, Perl, Bash, pkg-config and tar. Use a short build path without
spaces. Download and verify the release tarballs for
[PgBouncer 1.26.1](https://www.pgbouncer.org/downloads/),
[libevent 2.1.12-stable](https://github.com/libevent/libevent/releases/tag/release-2.1.12-stable)
and [OpenSSL 3.5.10](https://github.com/openssl/openssl/releases/tag/openssl-3.5.10).
Start in the directory containing the three archives. Set `integration`
to the absolute path to this directory in the IvorySQL tree.

```bash
set -e
prefix="$PWD/win-deps"
output="$PWD/out"
tar xf openssl-3.5.10.tar.gz
(
  cd openssl-3.5.10
  perl Configure mingw64 --cross-compile-prefix=x86_64-w64-mingw32- \
    --prefix="$prefix" --libdir=lib no-shared no-tests no-apps
  make -j2 build_sw
  make install_dev
)
tar xf libevent-2.1.12-stable.tar.gz
(
  cd libevent-2.1.12-stable
  ./configure --host=x86_64-w64-mingw32 --prefix="$prefix" \
    --disable-shared --enable-static --disable-openssl --disable-samples \
    --disable-libevent-regress --disable-debug-mode
  make -j2
  make install
)
tar xf pgbouncer-1.26.1.tar.gz
(
  cd pgbouncer-1.26.1
  bash "$integration/build-windows.sh" "$prefix" "$output"
)
```

The OpenSSL option on libevent disables its optional wrapper, not
PgBouncer TLS support. The helper links PgBouncer to OpenSSL and prints
the imported DLLs and the executable's SHA-256. Copy `out/pgbouncer.exe`
and `ivorysql.ini` to the same Windows directory. Verify the binary with
`.\pgbouncer.exe -V` there. No Linux runtime is needed on Windows.

## Connect

Use an IvorySQL installation initialized in Oracle-compatible mode with
both listeners enabled. Adjust the target ports and database in
`ivorysql.ini` if needed. The sample binds to loopback and uses SCRAM;
provide a local administrator-managed `userlist.txt` according to the
[PgBouncer authentication file documentation](https://www.pgbouncer.org/config.html#authentication-file-format).
Do not put the file in the source tree.

From the Windows deployment directory run `.\pgbouncer.exe ivorysql.ini`
in the foreground. From another terminal use your authorized database role:

```powershell
psql -X -h 127.0.0.1 -p 6432 -d ivory_pg  -c "SHOW ivorysql.compatible_mode;"
psql -X -h 127.0.0.1 -p 6432 -d ivory_ora -c "SHOW ivorysql.compatible_mode;"
```

The first reports `pg` and the second reports `oracle`. See also
[IvorySQL pool modes](https://docs.ivorysql.org/cn/ivorysql-doc/master/ecosystem_components/pgbouncer)
and [upstream Windows build and runtime notes](https://www.pgbouncer.org/install.html#building-on-windows).

## Run the isolated integration test

Run from a writable, short, ASCII Windows directory with Python 3.11+
and a native IvorySQL installation. Pass the server bin directory and
the path to the Windows proxy. No existing cluster or user list is used.

```powershell
python C:\src\IvorySQL\contrib\pgbouncer\test_windows.py C:\IvorySQL\bin C:\pool\pgbouncer.exe
```

The test creates a disposable cluster and a temporary copy of the sample
with random loopback ports, two backends per pool and local trust for a
test-only role. Run only on an isolated test host. It compares direct and
pooled port and mode, checks transaction reuse between live clients,
and verifies state isolation across Oracle sessions and cleanup on reuse.
It stops its own processes and removes its temporary directory.
It does not test service registration, TLS negotiation or production authentication.
