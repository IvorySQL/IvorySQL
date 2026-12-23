"""Build pgvector 1.0.0 for a native three-argument IvorySQL Windows SDK."""
import argparse
import hashlib
from pathlib import Path
import subprocess
import tarfile


COMMIT = "5ffa949c3f286ec8fe3b37ec4c17dd24d2522afc"
SHA256 = "da29e434fa3eca443878bd6f7995b1ed9479130185a83d5e8dd7214e940dc247"


def configure(config):
    def location(key):
        result = subprocess.check_output([config, "--" + key], text=True)
        return Path(result.strip()).resolve(strict=True)

    server = location("includedir-server")
    private = location("pkglibdir")
    shared = location("sharedir")
    if (private / "vector.dll").exists() or (shared / "extension/vector.control").exists():
        raise FileExistsError("Use an SDK copy without an installed vector extension")
    pg = (server / "pg_config.h").read_text(encoding="utf-8")
    optimizer = (server / "optimizer/optimizer.h").read_text(encoding="utf-8")
    signature = "plan_create_index_workers(Oid tableOid, Oid indexOid, int override_workers);"
    if "#define PACKAGE_IVORYSQL_VERSION " not in pg or signature not in " ".join(optimizer.split()):
        raise ValueError("Expected IvorySQL with the override_workers argument")
    return {
        "PGROOT": location("bindir").parent,
        "INCLUDEDIR": location("includedir"),
        "INCLUDEDIR_SERVER": server,
        "LIBDIR": location("libdir"),
        "PKGLIBDIR": private,
        "SHAREDIR": shared,
        "PG_REGRESS": private / "pgxs/src/test/regress/pg_regress",
    }


def build(config, archive, output):
    directories = configure(config)
    with archive.open("rb") as f:
        if hashlib.file_digest(f, "sha256").hexdigest() != SHA256:
            raise ValueError("Unexpected pgvector archive; see README for the pinned commit")
    output.mkdir()
    with tarfile.open(archive) as t:
        t.extractall(output, filter="data")
    source = output / f"pgvector-{COMMIT}"
    # IvorySQL uses zero to request automatic worker selection. Keep the
    # server and its headers intact; change only these two extension calls.
    for name, prefix in (("hnswbuild.c", ""), ("ivfbuild.c", "buildstate->")):
        path = source / "src" / name
        original = path.read_bytes()
        args = f"RelationGetRelid({prefix}heap), RelationGetRelid({prefix}index)"
        old = f"plan_create_index_workers({args})".encode("ascii")
        new = f"plan_create_index_workers({args}, 0)".encode("ascii")
        if original.count(old) != 1:
            raise ValueError(f"Expected one worker selection call in {name}")
        path.write_bytes(original.replace(old, new))
    macros = [f"{key}={value}" for key, value in directories.items()]
    subprocess.run(["nmake", "/nologo", "/f", "Makefile.win", *macros, "install"],
                   cwd=source, check=True)
    print("Installed", directories["PKGLIBDIR"] / "vector.dll")
    print("Build tree", source)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pg_config", type=Path, help="path to the SDK's pg_config.exe")
    parser.add_argument("archive", type=Path, help="pinned pgvector source .tar.gz")
    parser.add_argument("output", type=Path, help="new build directory")
    args = parser.parse_args()
    build(args.pg_config.resolve(strict=True), args.archive.resolve(strict=True), args.output.resolve())
