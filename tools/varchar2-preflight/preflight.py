"""Check UTF-8 CSV fields against bounded IvorySQL VARCHAR2 input types."""

import argparse
from collections import Counter
import csv
import json
import sys


def load_limits(manifest):
    if not isinstance(manifest, dict) or type(manifest.get("version")) is not int or manifest["version"] != 1:
        raise ValueError("expected manifest version 1")
    if manifest.get("encoding") != "UTF8":
        raise ValueError("only UTF8 server encoding is supported")
    if not all(isinstance(manifest.get(key), str) and manifest[key] for key in ("schema", "table")):
        raise ValueError("expected a schema and table name")
    if not isinstance(manifest.get("columns"), list) or not manifest["columns"]:
        raise ValueError("no bounded VARCHAR2 columns in manifest")
    limits = {}
    for item in manifest["columns"]:
        if not isinstance(item, dict):
            raise ValueError("invalid column definition")
        name, unit, limit = (item.get(key) for key in ("name", "unit", "limit"))
        if (not isinstance(name, str) or not name or name in limits or
                unit not in ("BYTE", "CHAR") or type(limit) is not int or limit < 1):
            raise ValueError("invalid or duplicate column definition")
        limits[name] = (unit, limit)
    return limits


def scan(manifest, source, sample_limit=20):
    limits = load_limits(manifest)
    if sample_limit < 0:
        raise ValueError("sample limit cannot be negative")
    reader = csv.reader(source, strict=True)
    header = next(reader, [])
    if not header or not all(header) or len(set(header)) != len(header):
        raise ValueError("missing, empty or duplicate CSV header")
    positions = {name: index for index, name in enumerate(header)}
    missing = limits.keys() - positions.keys()
    if missing:
        raise ValueError("missing CSV columns: " + json.dumps(sorted(missing)))
    checks = [(positions[name], name, unit, limit) for name, (unit, limit) in limits.items()]
    rows = bad_rows = 0
    counts = Counter()
    samples = []
    for record in reader:
        rows += 1
        if len(record) != len(header):
            raise ValueError(f"wrong field count at data record {rows} (ends at line {reader.line_num})")
        invalid = False
        for index, name, unit, limit in checks:
            value = record[index]
            length = len(value) if unit == "CHAR" else len(value.encode("utf-8"))
            if length > limit:
                invalid = True
                counts[name] += 1
                if len(samples) < sample_limit:
                    samples.append(dict(record=rows, end_line=reader.line_num, column=name,
                                        actual=length, limit=limit, unit=unit))
        bad_rows += invalid
    return dict(schema=manifest["schema"], table=manifest["table"], records=rows,
                checked_columns=list(limits), affected_records=bad_rows,
                violations=sum(counts.values()), by_column=dict(counts), samples=samples)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", help="target schema JSON from export_limits.sql")
    parser.add_argument("csv_file", help="UTF-8 comma-separated data with a header")
    parser.add_argument("--samples", type=int, default=20, help="maximum examples across all columns")
    args = parser.parse_args(argv)
    try:
        csv.field_size_limit(2**31 - 1)
        with open(args.manifest, encoding="utf-8-sig") as metadata:
            manifest = json.load(metadata)
        with open(args.csv_file, encoding="utf-8-sig", newline="") as source:
            report = scan(manifest, source, args.samples)
    except (OSError, ValueError, csv.Error) as error:
        print(f"preflight: {error}", file=sys.stderr)
        return 2
    print(json.dumps(report, indent=2))
    return int(report["violations"] != 0)


if __name__ == "__main__":
    sys.exit(main())
