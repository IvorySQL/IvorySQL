#!/usr/bin/env bash
# Run from an unpacked PgBouncer release on a Unix host with MinGW-w64.
set -euo pipefail
if [[ $# != 2 ]]; then
    echo "usage: bash build-windows.sh ABSOLUTE_DEPENDENCY_PREFIX OUTPUT_DIRECTORY" >&2
    exit 2
fi
prefix=$(realpath "$1")
out=$2
triplet=x86_64-w64-mingw32
unset PKG_CONFIG_PATH
export PKG_CONFIG_LIBDIR=$prefix/lib/pkgconfig
pkg-config --modversion libevent openssl
# Static libevent references if_nametoindex from the Windows IP Helper API.
LIBS="-liphlpapi -lws2_32 -lcrypt32 -lbcrypt -lgdi32 -ladvapi32" \
LDFLAGS="-static -Wl,--no-insert-timestamp" \
    ./configure --host="$triplet" --without-cares --with-openssl="$prefix"
make -j2 pgbouncer.exe
mkdir -p "$out"
"$triplet-strip" -o "$out/pgbouncer.exe" pgbouncer.exe
"$triplet-objdump" -p "$out/pgbouncer.exe" | grep 'DLL Name'
sha256sum "$out/pgbouncer.exe"
