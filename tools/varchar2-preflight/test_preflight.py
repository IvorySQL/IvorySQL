import copy
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from preflight import scan


ROOT = Path(__file__).resolve().parent
MANIFEST = json.loads((ROOT / "example/limits.json").read_text(encoding="utf-8"))


def check(text, **kwargs):
    return scan(MANIFEST, io.StringIO(text, newline=""), **kwargs)


class PreflightTest(unittest.TestCase):
    def test_multibyte_units_and_exact_boundary(self):
        report = check("label,region_code\n北京北京,😀\n北京北京北,北京\n")
        self.assertEqual(report["records"], 2)
        self.assertEqual(report["affected_records"], 1)
        self.assertEqual(report["by_column"], {"region_code": 1, "label": 1})
        self.assertEqual([sample["actual"] for sample in report["samples"]], [6, 5])

    def test_no_normalization_or_trimming(self):
        report = check("region_code,label\nabcd ,e\u0301e\u0301e\n")
        self.assertEqual([sample["actual"] for sample in report["samples"]], [5, 5])

    def test_csv_multiline_and_escaped_quotes(self):
        report = check('region_code,label\r\n,"a,""b\r\nc"\r\n')
        self.assertEqual(report["samples"], [dict(record=1, end_line=3, column="label",
                                                  actual=7, limit=4, unit="CHAR")])

    def test_aggregate_even_when_samples_disabled(self):
        report = check("region_code,label\n" + "oversize,secret\n" * 100, sample_limit=0)
        self.assertEqual((report["violations"], report["affected_records"]), (200, 100))
        self.assertNotIn("secret", json.dumps(report))
        self.assertEqual(report["samples"], [])

    def test_rejects_partial_or_ambiguous_data(self):
        for text in ("", "region_code\n", "label,label,region_code\n",
                     "region_code,label\nUS\n", 'region_code,label\nUS,"unfinished\n'):
            with self.subTest(text=text), self.assertRaises((ValueError, __import__("csv").Error)):
                check(text)

    def test_rejects_unusable_metadata(self):
        for changes in ({"encoding": "LATIN1"}, {"columns": []}, {"version": True},
                        {"columns": MANIFEST["columns"] * 2},
                        {"columns": [{"name": "label", "unit": "CHAR", "limit": False}]}):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                scan(dict(MANIFEST, **changes), io.StringIO(""))

    def test_cli_exit_codes_and_privacy(self):
        with tempfile.TemporaryDirectory() as folder:
            data = Path(folder) / "data.csv"
            for payload, expected in (
                    (b"\xef\xbb\xbfregion_code,label\nUS,ok\n", 0),
                    (b"region_code,label\nUS,private-name\n", 1),
                    (b"region_code,label\nUS,\xff\n", 2),
                    (b"region_code,label\nUS,ok\nshort\n", 2)):
                data.write_bytes(payload)
                process = subprocess.run(
                    [sys.executable, str(ROOT / "preflight.py"),
                     str(ROOT / "example/limits.json"), str(data)], capture_output=True)
                self.assertEqual(process.returncode, expected, process.stderr)
                self.assertNotIn(b"private-name", process.stdout + process.stderr)
                if expected == 2:
                    self.assertFalse(process.stdout)
                else:
                    self.assertEqual(json.loads(process.stdout)["violations"], expected)

    def test_large_field(self):
        with tempfile.TemporaryDirectory() as folder:
            data = Path(folder) / "large.csv"
            data.write_text("region_code,label\nUS," + "a" * 200000, encoding="utf-8")
            process = subprocess.run([sys.executable, str(ROOT / "preflight.py"),
                                      str(ROOT / "example/limits.json"), str(data)], capture_output=True)
            self.assertEqual(process.returncode, 1, process.stderr)
            self.assertEqual(json.loads(process.stdout)["samples"][0]["actual"], 200000)


@unittest.skipUnless(os.getenv("IVORYSQL_LIVE_TEST") == "1", "requires a UTF8 IvorySQL connection")
class LiveTest(unittest.TestCase):
    def test_export_and_server_assignments(self):
        sql = """
BEGIN;
CREATE TEMP TABLE shipment (region_code sys.oravarcharbyte(4), label sys.oravarcharchar(4));
SELECT nspname AS schema FROM pg_namespace WHERE oid = pg_my_temp_schema() \\gset
\\set table shipment
""" + (ROOT / "export_limits.sql").read_text(encoding="utf-8") + """
CREATE FUNCTION pg_temp.accepts(region text, descr text) RETURNS boolean
LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO shipment VALUES (region, descr);
    RETURN true;
EXCEPTION WHEN string_data_right_truncation THEN RETURN false;
END $$;
SELECT json_agg(pg_temp.accepts(region, descr) ORDER BY seq)
FROM (VALUES (1, '😀', '北京北京'), (2, '北京', 'OK'), (3, 'US', '北京北京北'))
     AS cases(seq, region, descr);
ROLLBACK;
"""
        proc = subprocess.run(["psql", "-XqAt", "-v", "ON_ERROR_STOP=1"], input=sql,
                              capture_output=True, encoding="utf-8", timeout=30,
                              env=dict(os.environ, PGCLIENTENCODING="UTF8"))
        self.assertEqual(proc.returncode, 0, proc.stderr)
        manifest, end = json.JSONDecoder().raw_decode(proc.stdout.lstrip())
        accepted = json.loads(proc.stdout.lstrip()[end:])
        self.assertEqual(manifest["columns"], MANIFEST["columns"])
        self.assertEqual(accepted, [True, False, False])
        for row, valid in zip(("😀,北京北京", "北京,OK", "US,北京北京北"), accepted):
            report = scan(manifest, io.StringIO("region_code,label\n" + row))
            self.assertEqual(report["violations"] == 0, valid)


if __name__ == "__main__":
    unittest.main()
