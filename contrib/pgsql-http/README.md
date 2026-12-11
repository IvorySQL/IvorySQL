# pgsql-http for IvorySQL on Windows

This standalone build compiles the original [pgsql-http](https://github.com/pramsey/pgsql-http)
source against an installed IvorySQL SDK. It does not change the default server
build, download source during configuration, or require a Unix PGXS environment.

Use an x64 MSVC developer PowerShell, CMake 3.20 or newer, Ninja, vcpkg in
classic mode, and an x64 IvorySQL SDK with server headers and `postgres.lib`.
From the root of this repository:

```powershell
git clone --branch v1.7.2 --depth 1 https://github.com/pramsey/pgsql-http.git http-src
& "$env:VCPKG_ROOT/vcpkg.exe" install 'curl[core,ssl]:x64-windows-static-md' 'rxspencer:x64-windows-static-md'
cmake -S contrib/pgsql-http -B build-http -G Ninja -DCMAKE_BUILD_TYPE=Release `
  "-DCMAKE_TOOLCHAIN_FILE=$env:VCPKG_ROOT/scripts/buildsystems/vcpkg.cmake" `
  -DVCPKG_TARGET_TRIPLET=x64-windows-static-md `
  "-DPG_CONFIG=C:/IvorySQL/bin/pg_config.exe" "-DHTTP_SOURCE_DIR=$PWD/http-src"
cmake --build build-http
cmake --install build-http
```

The static dependency triplet supplies libcurl and the POSIX regex library for
response headers without requiring additional DLLs in the server's search path.
The MSVC build declares the SQL functions with the SDK's export attribute
before pgsql-http's plain forward declarations so their DLL linkage agrees.
Installation writes the module, control file and upgrade scripts into the SDK
selected by `PG_CONFIG`; use a disposable installation when testing.

With a test database on the same machine and `PGHOST`, `PGPORT`, `PGUSER` and
`PGDATABASE` set for its owner, run:

```powershell
python contrib/pgsql-http/test-loopback.py C:/IvorySQL/bin/psql.exe
```

The test needs Python 3 and a database without `http` installed. It checks the
response status, body and a custom header using only a local HTTP fixture and
rolls back extension creation.
