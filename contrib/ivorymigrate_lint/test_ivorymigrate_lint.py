# -*- coding: utf-8 -*-

"""Unit tests for ivorymigrate_lint (stdlib unittest, no external dependencies)."""

import unittest
import ivorymigrate_lint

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



    def test_rewrite_dbms_output_preserves_native_by_default(self):

        sql = "BEGIN DBMS_OUTPUT.PUT_LINE('hello'); END;"

        self.assertEqual(rewrite_sql_for_ivorysql(sql), "-- Prepared by IvoryMigrate-Lint (review GUC settings before running)\n-- Requires an Oracle-mode database (ivorysql.database_mode = oracle)\nSET ivorysql.enable_emptystring_to_NULL = on;\n" + sql + "\n")

        out = rewrite_sql_for_ivorysql("DBMS_OUTPUT.PUT_LINE('hello');", convert_dbms_output=True)

        self.assertIn("RAISE NOTICE '%', 'hello';", out)

        self.assertNotIn("DBMS_OUTPUT.PUT_LINE", out)



    def test_rewrite_dbms_output_skips_call_and_quoted_delimiters(self):

        out = rewrite_sql_for_ivorysql("CALL DBMS_OUTPUT.PUT_LINE('done');", convert_dbms_output=True)

        self.assertIn("CALL DBMS_OUTPUT.PUT_LINE('done');", out)

        self.assertNotIn("CALL RAISE NOTICE", out)

        out2 = rewrite_sql_for_ivorysql("BEGIN DBMS_OUTPUT.PUT_LINE('x); y'); END;", convert_dbms_output=True)

        self.assertIn("RAISE NOTICE '%', 'x); y';", out2)



    def test_connect_by_classified_manual_review(self):

        f = [x for x in scan_sql("SELECT 1 FROM dual CONNECT\nBY PRIOR a = b;") if x.rule_id == "IVR-09"]

        self.assertTrue(f)

        self.assertTrue(all(x.status == "MANUAL_REVIEW" for x in f))

        self.assertTrue(all("WITH RECURSIVE" in x.advice for x in f))



    def test_multiline_and_comments_and_literals_ignored(self):

        self.assertEqual(len(scan_sql("SELECT NVL\n(a, 0) FROM\nDUAL;") ), 2)

        self.assertEqual(scan_sql("SELECT 1; /* ROWNUM */ -- NVL(x, 1)"), [])

        self.assertEqual(scan_sql("SELECT 'ROWNUM' AS label;"), [])

        self.assertEqual(scan_sql("INSERT INTO t VALUES ('a.id = b.id(+)');"), [])

        out = rewrite_sql_for_ivorysql("INSERT INTO t VALUES ('a.id = b.id(+)');\nINSERT INTO t VALUES ('DBMS_OUTPUT.PUT_LINE(x);');")

        self.assertIn("INSERT INTO t VALUES ('a.id = b.id(+)');", out)

        self.assertIn("INSERT INTO t VALUES ('DBMS_OUTPUT.PUT_LINE(x);');", out)



    def test_outer_join_keeps_plus_operator(self):

        out = rewrite_sql_for_ivorysql("WHERE a.id = b.id(+)")

        self.assertIn("(+)", out)

        self.assertIn("ANSI JOIN", out)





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





    def test_oracle_q_quote_masked(self):

        self.assertEqual(len(scan_sql("SELECT q'[a'b]' FROM d; SELECT NVL(a,0) FROM dual;")), 2)

        self.assertEqual(scan_sql("INSERT INTO t VALUES (q'[it's a.id = b.id(+)]');\nSELECT 1 FROM DUAL;")[0].rule_id, "IVR-05")

        out = rewrite_sql_for_ivorysql("INSERT INTO t VALUES (q'[it's a.id = b.id(+)]');")

        self.assertIn("q'[it's a.id = b.id(+)]'", out)



    def test_double_quoted_identifiers_masked(self):

        self.assertIn("IVR-01", [f.rule_id for f in scan_sql('SELECT "O\'Reilly", NVL(a, 0) FROM DUAL;')])

        out = rewrite_sql_for_ivorysql('CREATE TABLE t ("x(+)" NUMBER);')

        self.assertIn('"x(+)"', out)

        self.assertNotIn('x(+)', out.replace('"x(+)"', ''))



    def test_sys_qualified_and_commented_dbms_output(self):

        out = rewrite_sql_for_ivorysql("BEGIN SYS.DBMS_OUTPUT.PUT_LINE('x'); END;", convert_dbms_output=True)

        self.assertIn("BEGIN RAISE NOTICE '%', 'x'; END;", out)

        self.assertNotIn("SYS.", out)

        out_call = rewrite_sql_for_ivorysql("CALL SYS.DBMS_OUTPUT.PUT_LINE('done');", convert_dbms_output=True)

        self.assertIn("CALL SYS.DBMS_OUTPUT.PUT_LINE('done');", out_call)

        out_c = rewrite_sql_for_ivorysql("BEGIN DBMS_OUTPUT.PUT_LINE(1 -- note\n); END;", convert_dbms_output=True)

        self.assertIn("1 -- note\n;", out_c)

        out_s = rewrite_sql_for_ivorysql("BEGIN DBMS_OUTPUT.PUT_LINE('x')/*note*/; END;", convert_dbms_output=True)

        self.assertNotIn("*note*/", out_s)

        self.assertIn("RAISE NOTICE '%', 'x'; END;", out_s)





    def test_empty_literal_variants_detected_and_offsets_kept(self):
        for lit in ["''", "N''", "n''", "q'[]'", "nq'[]'", "q'!!'", "nq'{}'"]:
            sql = f"SELECT 1 FROM dual WHERE x = {lit};"
            ids = [f.rule_id for f in scan_sql(sql)]
            self.assertIn("IVR-10", ids, f"failed for {lit}: {ids}")
        masked = ivorymigrate_lint.mask_non_code("SELECT N'ROWNUM', q'[ROWNUM]' FROM t;")
        self.assertEqual(len(masked), len("SELECT N'ROWNUM', q'[ROWNUM]' FROM t;"))
        self.assertNotIn("ROWNUM", masked)
        ids2 = [f.rule_id for f in scan_sql("SELECT N'ROWNUM' FROM dual;")]
        self.assertNotIn("IVR-08", ids2)

    def test_exec_put_line_not_rewritten(self):
        out_exec = rewrite_sql_for_ivorysql("EXEC DBMS_OUTPUT.PUT_LINE('done');", convert_dbms_output=True)
        self.assertIn("EXEC DBMS_OUTPUT.PUT_LINE('done');", out_exec)
        self.assertNotIn("EXEC RAISE NOTICE", out_exec)

    def test_ivr12_trigger_manual_review_and_ivr03_guc_name(self):
        f12 = [f for f in scan_sql("CREATE TRIGGER trg BEFORE UPDATE ON t FOR EACH ROW BEGIN :NEW.a := 1; END;") if f.rule_id == "IVR-12"]
        self.assertTrue(f12)
        self.assertEqual(f12[0].status, "MANUAL_REVIEW")
        self.assertIn("NEW.col", f12[0].advice)
        f3 = [f for f in scan_sql("SELECT CAST(x AS VARCHAR2(10)) FROM t;") if f.rule_id == "IVR-03"]
        self.assertTrue(f3)
        self.assertIn("nls_length_semantics", f3[0].advice)
        self.assertNotIn("ivorysql.nls_length_semantics", f3[0].advice)

    def test_quoted_trigger_field_detected_and_single_pass_rewrite(self):
        f = [x for x in scan_sql('BEGIN :NEW."MyCol" := 1; :OLD."a""b" := 2; -- :NEW.c') if x.rule_id == "IVR-12"]
        self.assertEqual(len(f), 2)
        self.assertFalse([x for x in scan_sql("SELECT ':NEW.x' FROM dual;") if x.rule_id == "IVR-12"])
        self.assertFalse([x for x in scan_sql('SELECT 1 AS ":NEW.memo" FROM t;') if x.rule_id == "IVR-12"])
        self.assertEqual(len([x for x in scan_sql(':NEW."My Col" := 1; x := :OLD."a-b";') if x.rule_id == "IVR-12"]), 2)
        tricky = 'SELECT 1 AS ":NEW.""" FROM dual;\nBEGIN :NEW."real" := 1; END;'
        self.assertEqual(len([x for x in scan_sql(tricky) if x.rule_id == "IVR-12"]), 1)
        sql = "\n".join(["SELECT a(+) FROM t;"] * 500)
        out = rewrite_sql_for_ivorysql(sql)
        self.assertEqual(out.count("[IvoryMigrate-Lint: review outer join"), 500)

    def test_named_argument_put_line_stripped_only_at_top_level(self):
        out = rewrite_sql_for_ivorysql("BEGIN DBMS_OUTPUT.PUT_LINE(a => 'x'); END;", convert_dbms_output=True)
        self.assertIn("RAISE NOTICE '%', 'x';", out)
        self.assertNotIn("a =>", out)
        out2 = rewrite_sql_for_ivorysql("BEGIN DBMS_OUTPUT.PUT_LINE(f(a => 'x')); END;", convert_dbms_output=True)
        self.assertIn("RAISE NOTICE '%', f(a => 'x');", out2)
        out3 = rewrite_sql_for_ivorysql("BEGIN DBMS_OUTPUT.PUT_LINE(p1 => f(q => 'a => b')); END;", convert_dbms_output=True)
        self.assertIn("RAISE NOTICE '%', f(q => 'a => b');", out3)

if __name__ == "__main__":

    unittest.main()

