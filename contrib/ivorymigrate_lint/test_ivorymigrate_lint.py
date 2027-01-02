# -*- coding: utf-8 -*-
"""Unit tests for ivorymigrate_lint (stdlib unittest, no external dependencies)."""
import unittest
from ivorymigrate_lint import RULES, scan_sql, rewrite_sql_for_ivorysql, generate_oracle_regression_sql


class TestIvoryMigrateLint(unittest.TestCase):
    def setUp(self):
        self.sample = """
-- comment with NVL(1,2) and DBMS_OUTPUT.PUT_LINE('x'); must be ignored
SELECT NVL(e.nick, 'N/A'), NVL2(e.id, 1, 2), DECODE(e.lvl, 1, 'JR', 'SR'), SYSDATE
FROM employees e, departments d
WHERE e.dept_id = d.dept_id(+) AND e.status <> '' AND ROWNUM <= 20 AND ADD_MONTHS(SYSDATE, 1) > TO_DATE('2026-01-01','YYYY-MM-DD');
SELECT emp_seq.NEXTVAL, emp_seq.CURRVAL FROM DUAL;
CREATE OR REPLACE PACKAGE emp_pkg AS PROCEDURE p(a NUMBER(10), b VARCHAR2(20)); END emp_pkg;
SELECT emp_id FROM employees START WITH mgr_id IS NULL CONNECT BY PRIOR emp_id = mgr_id;
CREATE TRIGGER trg_u BEFORE UPDATE ON t_note FOR EACH ROW BEGIN :NEW.memo := 'x'; END;
MERGE INTO t_note t USING DUAL ON (t.id = 1) WHEN NOT MATCHED THEN INSERT (id, memo) VALUES (1, 'ok');
BEGIN DBMS_OUTPUT.PUT_LINE('updated'); END;
"""

    def test_all_14_rules_detected(self):
        ids = {f.rule_id for f in scan_sql(self.sample)}
        self.assertEqual(ids, {f"IVR-{i:02d}" for i in range(1, 15)})

    def test_comments_skipped(self):
        findings = scan_sql("-- NVL(1, 2)\n   -- ROWNUM <= 5\n")
        self.assertEqual(findings, [])

    def test_empty_input(self):
        self.assertEqual(scan_sql(""), [])

    def test_line_numbers_one_based(self):
        findings = scan_sql("\n\nSELECT NVL(NULL, 'a') FROM DUAL;")
        self.assertTrue(all(f.line_no == 3 for f in findings))

    def test_real_guc_name_used(self):
        guc_advices = " ".join(f.advice for f in scan_sql(self.sample) if f.rule_id == "IVR-10")
        self.assertIn("ivorysql.enable_emptystring_to_NULL", guc_advices)
        self.assertNotIn("enable_empty_varchar_to_null", guc_advices)

    def test_rewrite_sets_real_guc_not_fake_mode_switch(self):
        out = rewrite_sql_for_ivorysql(self.sample)
        self.assertIn("SET ivorysql.enable_emptystring_to_NULL = on;", out)
        self.assertNotIn("SET ivorysql.compatible_mode", out)

    def test_rewrite_dbms_output_to_raise_notice(self):
        out = rewrite_sql_for_ivorysql("DBMS_OUTPUT.PUT_LINE('hello');")
        self.assertIn("RAISE NOTICE '%', 'hello';", out)
        self.assertNotIn("DBMS_OUTPUT.PUT_LINE", out)

    def test_rewrite_outer_join_marks_review_anchor(self):
        out = rewrite_sql_for_ivorysql("WHERE a.id = b.id(+)")
        self.assertIn("ANSI LEFT OUTER JOIN", out)

    def test_status_values_valid(self):
        allowed = {"NATIVE_ORACLE_MODE", "GUC_REQUIRED", "AUTO_REWRITE", "MANUAL_REVIEW"}
        self.assertTrue(all(f.status in allowed for f in scan_sql(self.sample)))

    def test_rule_ids_unique_and_ordered(self):
        ids = [r[0] for r in RULES]
        self.assertEqual(ids, [f"IVR-{i:02d}" for i in range(1, 15)])

    def test_regression_sql_uses_valid_session_settings(self):
        reg = generate_oracle_regression_sql(scan_sql(self.sample))
        self.assertIn("ivorysql.enable_emptystring_to_NULL = on", reg)
        self.assertNotIn("SET ivorysql.compatible_mode", reg)
        self.assertIn("14/14", reg)

    def test_oracle_only_compat_warning_on_nvl(self):
        # NVL is native in Oracle mode, should not be misclassified as rewrite
        f = [x for x in scan_sql("SELECT NVL(a, 0) FROM t;") if x.rule_id == "IVR-01"]
        self.assertEqual(f[0].status, "NATIVE_ORACLE_MODE")

    def test_empty_string_comparison_variants(self):
        ids = [f.rule_id for f in scan_sql("SELECT * FROM t WHERE a = '' OR '' <> b;")]
        self.assertEqual(ids.count("IVR-10"), 2)

    def test_varchar2_requires_parens_or_number_parens(self):
        ids = {f.rule_id for f in scan_sql("CREATE TABLE t (a VARCHAR2(10), b NUMBER(5));")}
        self.assertIn("IVR-03", ids)

    def test_snippet_truncated(self):
        long_line = "SELECT NVL(a, '" + "x" * 300 + "') FROM DUAL;"
        f = [x for x in scan_sql(long_line) if x.rule_id == "IVR-01"][0]
        self.assertLessEqual(len(f.snippet), 110)


if __name__ == "__main__":
    unittest.main()
