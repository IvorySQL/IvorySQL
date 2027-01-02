# -*- coding: utf-8 -*-

"""IvoryMigrate-Lint: static Oracle-to-IvorySQL compatibility linter.



Apache License, Version 2.0.

Pure Python standard library utility for pre-migration review of Oracle SQL

and PL/SQL scripts against IvorySQL Oracle-compatible mode (ivy_guc.c).

"""

import argparse

import bisect

import json

import re

from dataclasses import dataclass, asdict

from typing import List, Optional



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

     "Mapped natively; verify nls_length_semantics (byte/char) for VARCHAR2 sizing."),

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

    ("IVR-09", "CONNECT BY Hierarchical Query", "MANUAL_REVIEW", r"(?i)\bCONNECT\s+BY\b",

     "IvorySQL ora_gram.y does not parse CONNECT BY in either mode; rewrite hierarchies with SQL-standard WITH RECURSIVE."),

    ("IVR-10", "Empty String '' vs NULL", "GUC_REQUIRED", r"(?i)(?:=|!=|<>)\s*''|''\s*(?:=|!=|<>)",

     "Oracle treats '' as NULL; enable `ivorysql.enable_emptystring_to_NULL = on` (default off in PG mode)."),

    ("IVR-11", "Legacy (+) Outer Join", "AUTO_REWRITE", r"\(\+\)",

     "Flagged for ANSI LEFT/RIGHT OUTER JOIN conversion. Review marker added with (+) preserved so outer-join semantics are not lost."),

    ("IVR-12", "Trigger :NEW / :OLD Syntax", "MANUAL_REVIEW", r'(?i):(?:NEW|OLD)\s*\.\s*(?:"(?:[^"]|"")+"(?:\s*"(?:[^"]|"")+")*|[A-Za-z_]\w*)',

     "IvorySQL PL/iSQL triggers use NEW.col/OLD.col inside a RETURNS trigger function attached via CREATE TRIGGER ... EXECUTE FUNCTION; move inline trigger bodies manually."),

    ("IVR-13", "MERGE INTO Upsert", "NATIVE_ORACLE_MODE", r"(?i)\bMERGE\s+INTO\b",

     "Supported via ora_transform_merge_stmt_hook in Oracle mode; add regression cases for DELETE branches."),

    ("IVR-14", "DBMS_OUTPUT.PUT_LINE", "NATIVE_ORACLE_MODE", r"(?i)\bDBMS_OUTPUT\.PUT_LINE\s*\(",

     "ivorysql_ora provides native DBMS_OUTPUT buffering; keep by default (opt-in RAISE NOTICE conversion via --convert-dbms-output)."),

]



_COMPILED_RULES = [(rid, feat, st, re.compile(pat), adv) for rid, feat, st, pat, adv in RULES]





def mask_non_code(sql_text: str, keep_empty_literals: bool = True, keep_quoted_identifiers: bool = False) -> str:
    """Mask comments, string literals and quoted identifiers, preserving offsets and newlines."""
    chars = list(sql_text)
    n = len(chars)
    i = 0
    paired = {"[": "]", "{": "}", "(": ")", "<": ">"}

    def blank(a: int, b: int) -> None:
        for j in range(max(0, a), min(n, b)):
            if chars[j] != "\n":
                chars[j] = " "

    def consume_plain_string(open_quote: int, span_start: int) -> int:
        i_local = open_quote + 1
        content_has_char = False
        while i_local < n:
            if chars[i_local] == "'":
                if i_local + 1 < n and chars[i_local + 1] == "'":
                    content_has_char = True
                    i_local += 2
                    continue
                i_local += 1
                break
            if chars[i_local] != "\n":
                content_has_char = True
            i_local += 1
        if keep_empty_literals and not content_has_char:
            blank(span_start, open_quote)
        else:
            blank(span_start, i_local)
        return i_local

    while i < n:
        ch = chars[i]
        if ch in ("q", "Q") and i + 2 < n and chars[i + 1] == "'":
            open_d = chars[i + 2]
            close_d = paired.get(open_d, open_d)
            j = i + 3
            while j + 1 < n and not (chars[j] == close_d and chars[j + 1] == "'"):
                j += 1
            end = j + 2 if j + 1 < n else n
            if keep_empty_literals and j + 1 < n and j == i + 3:
                blank(i, end - 2)
                chars[end - 2] = "'"
                chars[end - 1] = "'"
            else:
                blank(i, end)
            i = end
        elif ch in ("n", "N") and i + 3 < n and chars[i + 1] in ("q", "Q") and chars[i + 2] == "'":
            open_d = chars[i + 3]
            close_d = paired.get(open_d, open_d)
            j = i + 4
            while j + 1 < n and not (chars[j] == close_d and chars[j + 1] == "'"):
                j += 1
            end = j + 2 if j + 1 < n else n
            if keep_empty_literals and j + 1 < n and j == i + 4:
                blank(i, end - 2)
                chars[end - 2] = "'"
                chars[end - 1] = "'"
            else:
                blank(i, end)
            i = end
        elif ch in ("n", "N") and i + 1 < n and chars[i + 1] == "'":
            i = consume_plain_string(i + 1, i)
        elif ch == "-" and i + 1 < n and chars[i + 1] == "-":
            while i < n and chars[i] != "\n":
                chars[i] = " "
                i += 1
        elif ch == "/" and i + 1 < n and chars[i + 1] == "*":
            start = i
            i += 2
            while i + 1 < n and not (chars[i] == "*" and chars[i + 1] == "/"):
                i += 1
            i = min(n, i + 2)
            blank(start, i)
        elif ch == '"':
            if keep_quoted_identifiers:
                i += 1
                while i < n:
                    if chars[i] == '"':
                        if i + 1 < n and chars[i + 1] == '"':
                            i += 2
                            continue
                        i += 1
                        break
                    i += 1
                continue
            start = i
            i += 1
            while i < n:
                if chars[i] == '"':
                    if i + 1 < n and chars[i + 1] == '"':
                        i += 2
                        continue
                    i += 1
                    break
                i += 1
            blank(start, i)
        elif ch == "'":
            i = consume_plain_string(i, i)
        else:
            i += 1
    return "".join(chars)


def scan_sql(sql_text: str) -> List[Finding]:

    masked = mask_non_code(sql_text, keep_empty_literals=True)

    line_starts = [0]

    for m in re.finditer("\n", sql_text):

        line_starts.append(m.end())



    masked_dq = mask_non_code(sql_text, keep_empty_literals=True, keep_quoted_identifiers=True) if any(r[0] == "IVR-12" for r in _COMPILED_RULES) else masked

    findings: List[Finding] = []

    for rid, feat, st, rx, adv in _COMPILED_RULES:

        target = masked_dq if rid == "IVR-12" else masked

        for hit in rx.finditer(target):

            if rid == "IVR-12" and masked[hit.start()] != ":":

                continue

            line_idx = bisect.bisect_right(line_starts, hit.start()) - 1

            line_end = sql_text.find("\n", line_starts[line_idx])

            if line_end == -1:

                line_end = len(sql_text)

            snippet = sql_text[line_starts[line_idx]:line_end].strip()

            findings.append(Finding(rid, feat, st, line_idx + 1, snippet[:110], adv))

    findings.sort(key=lambda f: (f.line_no, f.rule_id))

    return findings





def _extract_call_arg(masked: str, open_paren_pos: int) -> Optional[tuple]:

    """Return ``(close_paren_idx, semicolon_idx)`` for the call starting at ``open_paren_pos``, or None."""

    depth = 0

    i = open_paren_pos

    n = len(masked)

    while i < n:

        ch = masked[i]

        if ch == "(":

            depth += 1

        elif ch == ")":

            depth -= 1

            if depth == 0:

                # Masked text has comments/whitespace as spaces; find terminating semicolon.

                j = i + 1

                while j < n and masked[j] != ";" and masked[j] != "\n" and masked[j] != "\r":

                    j += 1

                while j < n and masked[j].isspace():

                    j += 1

                if j < n and masked[j] == ";":

                    return i, j

                return None

        i += 1

    return None





def _strip_top_level_named_arg(arg_raw: str, arg_masked: str) -> str:
    """Strip a leading ``name =>`` on the outermost argument only (preserving nested named args)."""
    depth = 0
    for idx in range(len(arg_masked) - 1):
        c = arg_masked[idx]
        if c == "(":
            depth += 1
        elif c == ")":
            depth = max(0, depth - 1)
        elif c == "=" and arg_masked[idx + 1] == ">" and depth == 0:
            head = arg_masked[:idx].strip()
            if re.fullmatch(r"(?i)[A-Za-z_][A-Za-z0-9_$#]*", head):
                return arg_raw[idx + 2:].strip()
    return arg_raw.strip()


def rewrite_sql_for_ivorysql(sql_text: str, convert_dbms_output: bool = False) -> str:

    out = [

        "-- Prepared by IvoryMigrate-Lint (review GUC settings before running)",

        "-- Requires an Oracle-mode database (ivorysql.database_mode = oracle)",

        "SET ivorysql.enable_emptystring_to_NULL = on;",

    ]

    body = sql_text

    masked_oj = mask_non_code(body, keep_empty_literals=False)

    oj_edits = []

    for m in re.finditer(r"\(\+\)", masked_oj):

        oj_edits.append((m.start(), m.end(), "(+) /* [IvoryMigrate-Lint: review outer join; convert to ANSI JOIN when verified] */"))

    if oj_edits:
        parts = []
        last = 0
        for s, e, rep in sorted(oj_edits):
            if s < last:
                continue
            parts.extend([body[last:s], rep])
            last = e
        parts.append(body[last:])
        body = "".join(parts)



    if convert_dbms_output:

        masked = mask_non_code(body, keep_empty_literals=True)

        call_rx = re.compile(r"(?i)\b(?:SYS\.)?DBMS_OUTPUT\.PUT_LINE\s*\(")

        replacements = []

        for m in call_rx.finditer(masked):

            pos = m.start() - 1

            while pos >= 0 and masked[pos].isspace():

                pos -= 1

            end_word = pos + 1

            while pos >= 0 and (masked[pos].isalnum() or masked[pos] == "_"):

                pos -= 1

            prev_word = masked[pos + 1:end_word]

            if prev_word.upper() in ("CALL", "EXEC"):

                continue

            open_pos = m.end() - 1

            bounds = _extract_call_arg(masked, open_pos)

            if bounds is None:

                continue

            close_pos, semi_pos = bounds

            raw_arg = body[open_pos + 1:close_pos]
            masked_arg = masked[open_pos + 1:close_pos]
            arg_clean = _strip_top_level_named_arg(raw_arg, masked_arg)
            has_line_comment = "--" in arg_clean

            if not arg_clean:

                continue

            suffix = "\n;" if has_line_comment else ";"

            replacements.append((m.start(), semi_pos + 1, f"RAISE NOTICE '%', {arg_clean}{suffix}"))

        if replacements:
            parts = []
            last = 0
            for s, e, rep in sorted(replacements):
                if s < last:
                    continue
                parts.extend([body[last:s], rep])
                last = e
            parts.append(body[last:])
            body = "".join(parts)



    out.append(body.rstrip("\n"))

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

    parser.add_argument("--convert-dbms-output", action="store_true",

                        help="Opt-in conversion of non-CALL DBMS_OUTPUT.PUT_LINE statements to RAISE NOTICE (used with --rewrite)")

    parser.add_argument("--baseline", action="store_true", help="Emit a fixed Oracle-mode sanity-check baseline SQL plus the count of detected rules")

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

    if args.baseline:

        print(generate_oracle_regression_sql(findings), end="")

    elif args.rewrite:

        print(rewrite_sql_for_ivorysql(sql, convert_dbms_output=args.convert_dbms_output), end="")

    else:

        print(json.dumps([asdict(f) for f in findings], indent=2, ensure_ascii=False))





if __name__ == "__main__":

    main()

