# -*- coding: utf-8 -*-
"""IvoryMigrate-Lint: static Oracle-to-IvorySQL compatibility linter.

Apache License, Version 2.0.
Pure Python standard library utility for pre-migration review of Oracle SQL
and PL/SQL scripts against IvorySQL Oracle-compatible mode (ivy_guc.c).
"""
import argparse
import json
import re
from dataclasses import dataclass, asdict
from typing import List

COMPATIBLE_MODE_ADVICE = (
    "Requires an Oracle-mode database (ivorysql.database_mode = oracle, or connect to "
    "ivorysql.port = 1521). SET ivorysql.compatible_mode = oracle only switches the parser "
    "inside an Oracle-mode database; it cannot switch a native PG-mode database."
)


@dataclass
class Finding:
    rule_id: str
    feature: str
    status: str  # NATIVE_ORACLE_MODE | GUC_REQUIRED | AUTO_REWRITE | MANUAL_REVIEW
    line_no: int
    snippet: str
    advice: str


RULES = [
    ("IVR-01", "NVL / NVL2 Function", "NATIVE_ORACLE_MODE", r"(?i)\bNVL2?\s*\(",
     "IvorySQL Oracle mode natively supports NVL/NVL2; keep as-is. Use COALESCE only in PG mode."),
    ("IVR-02", "DECODE Expression", "NATIVE_ORACLE_MODE", r"(?i)\bDECODE\s*\(",
     "Natively supported by IvorySQL Oracle parser."),
    ("IVR-03", "VARCHAR2 / NUMBER(p,s)", "NATIVE_ORACLE_MODE", r"(?i)\b(VARCHAR2|NVARCHAR2)\s*\(|\bNUMBER\s*\(",
     "Mapped natively; verify ivorysql.nls_length_semantics (byte/char) for VARCHAR2 sizing."),
    ("IVR-04", "SYSDATE / ADD_MONTHS / TO_DATE", "NATIVE_ORACLE_MODE", r"(?i)\b(SYSDATE|ADD_MONTHS|TO_DATE)\b",
     "Built-in Oracle date semantics are available in Oracle-compatible mode."),
    ("IVR-05", "FROM DUAL Table", "NATIVE_ORACLE_MODE", r"(?i)\bFROM\s+DUAL\b",
     "DUAL view is built-in in IvorySQL; no need to strip FROM DUAL."),
    ("IVR-06", "PACKAGE / PACKAGE BODY", "NATIVE_ORACLE_MODE", r"(?i)\bCREATE\s+(?:OR\s+REPLACE\s+)?PACKAGE\b",
     "PL/iSQL packages are supported on the Oracle-compatible port (default 1521)."),
    ("IVR-07", "Sequence NEXTVAL/CURRVAL", "NATIVE_ORACLE_MODE", r"(?i)\b[A-Za-z0-9_]+\.(NEXTVAL|CURRVAL)\b",
     "seq.NEXTVAL / seq.CURRVAL syntax is supported natively."),
    ("IVR-08", "ROWNUM Pagination", "GUC_REQUIRED", r"(?i)\bROWNUM\b",
     "Execute in an Oracle-mode database (port 1521 or ivorysql.database_mode=oracle); check ORDER BY in subqueries for stable pagination."),
    ("IVR-09", "CONNECT BY Hierarchical Query", "GUC_REQUIRED", r"(?i)\bCONNECT\s+BY\b",
     "Requires Oracle parser mode; verify NOCYCLE / CONNECT_BY_ROOT / LEVEL boundary behavior."),
    ("IVR-10", "Empty String '' vs NULL", "GUC_REQUIRED", r"(?i)(?:=|!=|<>)\s*''|''\s*(?:=|!=|<>)",
     "Oracle treats '' as NULL; enable `ivorysql.enable_emptystring_to_NULL = on` (default off in PG mode)."),
    ("IVR-11", "Legacy (+) Outer Join", "AUTO_REWRITE", r"\(\+\)",
     "Flagged for ANSI LEFT/RIGHT OUTER JOIN conversion. Automated marker added; review join order manually."),
    ("IVR-12", "Trigger :NEW / :OLD Syntax", "GUC_REQUIRED", r"(?i):(?:NEW|OLD)\.[A-Za-z_]",
     "PL/iSQL triggers support :NEW/:OLD; create them on the Oracle port with BEFORE FOR EACH ROW semantics checked."),
    ("IVR-13", "MERGE INTO Upsert", "NATIVE_ORACLE_MODE", r"(?i)\bMERGE\s+INTO\b",
     "Supported via ora_transform_merge_stmt_hook in Oracle mode; add regression cases for DELETE branches."),
    ("IVR-14", "DBMS_OUTPUT.PUT_LINE", "AUTO_REWRITE", r"(?i)\bDBMS_OUTPUT\.PUT_LINE\s*\(",
     "ivorysql_ora provides DBMS_OUTPUT; for lightweight porting to plain PL/pgSQL use RAISE NOTICE."),
]


def scan_sql(sql_text: str) -> List[Finding]:
    findings: List[Finding] = []
    for idx, line in enumerate(sql_text.splitlines(), 1):
        stripped = line.strip()
        if not stripped or stripped.startswith("--"):
            continue
        for rid, feat, st, pat, adv in RULES:
            hits = list(re.finditer(pat, line))
            for hit in hits:
                snippet = line.strip()
                if len(hits) > 1:
                    snippet = f"{snippet} [match {hit.group(0)}]"
                findings.append(Finding(rid, feat, st, idx, snippet[:110], adv))
    return findings


def rewrite_sql_for_ivorysql(sql_text: str) -> str:
    out = [
        "-- Prepared by IvoryMigrate-Lint (review GUC settings before running)",
        "-- Requires an Oracle-mode database (ivorysql.database_mode = oracle)",
        "SET ivorysql.enable_emptystring_to_NULL = on;",
    ]
    for line in sql_text.splitlines():
        new_line = line
        if "(+)" in new_line:
            new_line = re.sub(
                r"(\b\w+\.\w+\s*=\s*\w+\.\w+)\(\+\)",
                r"\1 /* [IvoryMigrate-Lint: convert to ANSI LEFT OUTER JOIN] */",
                new_line,
            )
        new_line = re.sub(
            r"(?i)DBMS_OUTPUT\.PUT_LINE\s*\((.+?)\)\s*;",
            r"RAISE NOTICE '%', \1;",
            new_line,
        )
        out.append(new_line)
    return "\n".join(out) + "\n"


def generate_oracle_regression_sql(findings: List[Finding]) -> str:
    covered = len(set(f.rule_id for f in findings))
    return "\n".join([
        "-- Verification baseline for an IvorySQL Oracle-mode instance (port 1521)",
        "-- Connect with psql -p 1521 (or an ivorysql.database_mode=oracle database)",
        "SET ivorysql.enable_emptystring_to_NULL = on;",
        "SELECT NVL(NULL, 'IVORY_OK') FROM DUAL;",
        "SELECT DECODE(1, 1, 'MATCH', 'MISS') FROM DUAL;",
        "SELECT '' IS NULL AS oracle_empty_is_null FROM DUAL;",
        f"-- Rules detected in source script: {covered}/{len(RULES)}",
        "",
    ])


def main() -> None:
    parser = argparse.ArgumentParser(description="Static Oracle-to-IvorySQL compatibility linter")
    parser.add_argument("sql_file", nargs="?", help="Path to an Oracle .sql file")
    parser.add_argument("--rewrite", action="store_true", help="Emit pre-conditioned SQL instead of JSON findings")
    args = parser.parse_args()
    if args.sql_file:
        with open(args.sql_file, encoding="utf-8") as fh:
            sql = fh.read()
    else:
        sql = (
            "SELECT NVL(e.nick, 'N/A') FROM employees e, departments d\n"
            "WHERE e.dept_id = d.dept_id(+) AND e.status <> '' AND ROWNUM <= 20;\n"
            "CALL DBMS_OUTPUT.PUT_LINE('done');\n"
        )
    findings = scan_sql(sql)
    if args.rewrite:
        print(rewrite_sql_for_ivorysql(sql), end="")
    else:
        print(json.dumps([asdict(f) for f in findings], indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
