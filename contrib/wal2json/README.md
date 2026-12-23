# Build wal2json with IvorySQL

The optional Meson target builds [wal2json](https://github.com/eulerto/wal2json)
as a logical decoding output plugin against the same server headers and
library as the rest of IvorySQL. The default build has no wal2json dependency.

From the IvorySQL source directory, use PowerShell to stage the tested wal2json
2.7 source and build it with MSVC and Meson. Supply any other options needed by
your IvorySQL build as usual.

```powershell
git clone --branch wal2json_2_7 --depth 1 https://github.com/eulerto/wal2json.git ../wal2json-2.7
Copy-Item -LiteralPath ../wal2json-2.7/wal2json.c -Destination contrib/wal2json/wal2json.c
meson setup build --vsenv -Dwal2json=true
meson compile -C build
meson install -C build
```

Set `wal_level = logical` and keep at least one replication slot available.
If the server exposes `output_plugin_libraries`, append `wal2json` to the
existing list. Apply the server configuration, then use `wal2json` as the
output plugin when creating a logical replication slot. The pinned version
and example decoding commands are in the [wal2json 2.7 README](https://github.com/eulerto/wal2json/tree/wal2json_2_7).

## Windows smoke test

Run `python contrib/wal2json/verify.py <install-bin-directory>` against a fresh
temporary cluster. It expects local PostgreSQL and Oracle-compatible listeners
on ports 55437 and 55438 and a `postgres` role. It creates two databases and
checks the order and contents of decoded events, table filtering, and slot
progress. Use a disposable cluster because the script creates databases.
