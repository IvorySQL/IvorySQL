# Copyright (c) 2026, IvorySQL Global Development Team

"""List and concatenate the SQL files used by pg_partman's Makefile."""

import re
import sys
from pathlib import Path


def list_sql(source, version):
    control = source / "pg_partman.control"
    if not control.is_file():
        sys.exit("pg_partman.control is missing from {}".format(source))
    match = re.search(
        r"^default_version\s*=\s*'([^']+)'",
        control.read_text(encoding="utf-8"),
        re.MULTILINE,
    )
    if not match or match[1] != version:
        sys.exit("pg_partman_dir must contain pg_partman {}".format(version))

    files = []
    # Match the order of the four wildcard patterns in the upstream Makefile.
    for group in ("types", "tables", "functions", "procedures"):
        fragments = sorted((source / "sql" / group).glob("*.sql"))
        if not fragments:
            sys.exit("pg_partman SQL fragments are missing from sql/{}".format(group))
        files.extend(fragments)

    updates = sorted((source / "updates").glob("pg_partman--*--*.sql"))
    if not any(path.name.endswith("--{}.sql".format(version)) for path in updates):
        sys.exit("pg_partman upgrade scripts are missing from updates/")

    for path in files + updates:
        print(path.relative_to(source).as_posix())


def generate_sql(output, inputs):
    # Preserve the input bytes and avoid shell-specific redirection on Windows.
    with output.open("wb") as stream:
        for path in inputs:
            stream.write(Path(path).read_bytes())


if __name__ == "__main__":
    if sys.argv[1] == "list":
        list_sql(Path(sys.argv[2]), sys.argv[3])
    elif sys.argv[1] == "generate":
        generate_sql(Path(sys.argv[2]), sys.argv[3:])
    else:
        sys.exit("unknown command: {}".format(sys.argv[1]))
