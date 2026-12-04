\set SHOW_CONTEXT never

-- T01: Basic WITH FUNCTION returning a number
WITH FUNCTION double_it(n NUMBER) RETURN NUMBER IS
BEGIN RETURN n * 2; END;
SELECT double_it(5) FROM dual;

-- T02: WITH PROCEDURE (void — verified via side-effect SELECT)
WITH PROCEDURE do_nothing IS
BEGIN
  NULL;
END;
SELECT 'procedure ok' AS result FROM dual;

-- T03: WITH FUNCTION mixed with a regular CTE
WITH
  FUNCTION tax(amt NUMBER) RETURN NUMBER IS
  BEGIN RETURN amt * 0.1; END;
  orders AS (SELECT 100 AS amount FROM dual)
SELECT amount, tax(amount) FROM orders;

-- T04: Multiple WITH FUNCTION definitions composed
WITH
  FUNCTION add1(n NUMBER) RETURN NUMBER IS
  BEGIN RETURN n + 1; END;
  FUNCTION mul2(n NUMBER) RETURN NUMBER IS
  BEGIN RETURN n * 2; END;
SELECT mul2(add1(3)) FROM dual;

-- T05: WITH FUNCTION rejects OUT and IN OUT parameters; WITH PROCEDURE allows them.
-- Oracle raises ORA-06572 for any SQL-callable function declared with an
-- OUT/IN OUT argument; WITH FUNCTION follows the same rule.  WITH PROCEDURE
-- is exempt because procedures are not called directly from SQL expressions.
WITH FUNCTION bump_inout(x IN OUT NUMBER) RETURN NUMBER IS
BEGIN
  x := x * 3;
  RETURN x;
END;
SELECT bump_inout(5) FROM dual;

WITH FUNCTION bump_out(x OUT NUMBER) RETURN NUMBER IS
BEGIN
  x := 7;
  RETURN x;
END;
SELECT bump_out(NULL) FROM dual;

-- WITH PROCEDURE with an OUT parameter is valid (matches Oracle behaviour).
WITH PROCEDURE set_val(x OUT NUMBER) IS
BEGIN
  x := 1;
END;
SELECT 'unused' FROM dual;

-- T06: Default parameter value — call with one arg (uses default) and two args
WITH FUNCTION greet(name VARCHAR2, greeting VARCHAR2 DEFAULT 'Hello') RETURN VARCHAR2 IS
BEGIN RETURN greeting || ', ' || name || '!'; END;
SELECT greet('World'), greet('World', 'Hi') FROM dual;

-- T07: Multiple parameters
WITH FUNCTION add_nums(a NUMBER, b NUMBER) RETURN NUMBER IS
BEGIN
  RETURN a + b;
END;
SELECT add_nums(3, 4) FROM dual;

-- T08: IF/ELSE control flow
WITH FUNCTION abs_val(n NUMBER) RETURN NUMBER IS
BEGIN
  IF n < 0 THEN RETURN -n; ELSE RETURN n; END IF;
END;
SELECT abs_val(-5), abs_val(3) FROM dual;

-- T09: LOOP construct (iterative factorial)
WITH FUNCTION loop_fact(n NUMBER) RETURN NUMBER IS
  result NUMBER := 1;
  i NUMBER;
BEGIN
  FOR i IN 1..n LOOP
    result := result * i;
  END LOOP;
  RETURN result;
END;
SELECT loop_fact(5) FROM dual;

-- T10: Recursive function call (factorial via recursion)
WITH FUNCTION factorial(n NUMBER) RETURN NUMBER IS
BEGIN
  IF n <= 1 THEN RETURN 1; END IF;
  RETURN n * factorial(n-1);
END;
SELECT factorial(5) FROM dual;

-- T11: EXCEPTION WHEN handler
WITH FUNCTION safe_div(a NUMBER, b NUMBER) RETURN NUMBER IS
BEGIN
  RETURN a / b;
EXCEPTION
  WHEN OTHERS THEN RETURN NULL;
END;
SELECT safe_div(10, 2), safe_div(10, 0) FROM dual;

-- T12: Runtime error propagation (unhandled exception reaches caller)
WITH FUNCTION bad_div(a NUMBER, b NUMBER) RETURN NUMBER IS
BEGIN
  RETURN a / b;
END;
SELECT bad_div(1, 0) FROM dual;

-- T13: WITH FUNCTION inside INSERT...SELECT
CREATE TABLE wf_dml_test (val NUMBER);
WITH FUNCTION triple(n NUMBER) RETURN NUMBER IS
BEGIN
  RETURN n * 3;
END;
INSERT INTO wf_dml_test SELECT triple(x) FROM generate_series(1,4) AS x;
SELECT * FROM wf_dml_test ORDER BY val;
DROP TABLE wf_dml_test;

-- T14: WITH FUNCTION inside UPDATE...SET
CREATE TABLE wf_upd_test (id INT, val NUMBER);
INSERT INTO wf_upd_test VALUES (1, 10), (2, 20), (3, 30);
WITH FUNCTION halve(n NUMBER) RETURN NUMBER IS
BEGIN RETURN n / 2; END;
UPDATE wf_upd_test SET val = halve(val);
SELECT id, val FROM wf_upd_test ORDER BY id;
DROP TABLE wf_upd_test;

-- T15: WITH FUNCTION inside DELETE...WHERE
CREATE TABLE wf_del_test (id INT, val NUMBER);
INSERT INTO wf_del_test VALUES (1, 5), (2, 15), (3, 25);
WITH FUNCTION is_big(n NUMBER) RETURN NUMBER IS
BEGIN IF n > 10 THEN RETURN 1; ELSE RETURN 0; END IF; END;
DELETE FROM wf_del_test WHERE is_big(val) = 1;
SELECT id, val FROM wf_del_test ORDER BY id;
DROP TABLE wf_del_test;

-- T16: WITH FUNCTION inside MERGE WHEN MATCHED THEN UPDATE
CREATE TABLE wf_merge_test (id INT, val NUMBER);
INSERT INTO wf_merge_test VALUES (1, 10), (2, 20), (3, 30);
WITH FUNCTION triple(n NUMBER) RETURN NUMBER IS
BEGIN RETURN n * 3; END;
MERGE INTO wf_merge_test t USING dual ON (1=1)
WHEN MATCHED THEN UPDATE SET val = triple(t.val);
SELECT id, val FROM wf_merge_test ORDER BY id;
DROP TABLE wf_merge_test;

-- T17: WITH FUNCTION scope — function works inside its statement,
-- and is no longer visible in a separate statement afterward.
WITH FUNCTION wf_scope_test(n NUMBER) RETURN NUMBER IS
BEGIN RETURN n + 42; END;
SELECT wf_scope_test(1) FROM dual;
-- Separate statement: same name should now fail because the WITH-clause
-- definition went out of scope when the previous statement completed.
SELECT wf_scope_test(1) FROM dual;

-- T18: WITH FUNCTION does not shadow a catalog function of the same name
WITH FUNCTION abs(n NUMBER) RETURN NUMBER IS
BEGIN RETURN 999; END;
SELECT abs(-5) FROM dual;

-- T19: WITH FUNCTION visible inside a subquery
WITH FUNCTION add2(n NUMBER) RETURN NUMBER IS
BEGIN RETURN n + 2; END;
SELECT add2(v) FROM (SELECT 10 AS v FROM dual) sub;

-- E01: Duplicate WITH FUNCTION definition (same name and types) — expect error
WITH
  FUNCTION dup(n NUMBER) RETURN NUMBER IS BEGIN RETURN n; END;
  FUNCTION dup(n NUMBER) RETURN NUMBER IS BEGIN RETURN n * 2; END;
SELECT dup(1) FROM dual;

-- E02: Return type mismatch — function returns NUMBER but body returns text — expect error
WITH FUNCTION bad_ret(n NUMBER) RETURN NUMBER IS
BEGIN RETURN 'hello'; END;
SELECT bad_ret(1) FROM dual;

-- E03: Wrong argument type at call site — expect error
WITH FUNCTION only_nums(n NUMBER) RETURN NUMBER IS
BEGIN RETURN n; END;
SELECT only_nums('not a number') FROM dual;

-- E04: WITH FUNCTION syntax in PG_PARSER mode — expect error
SET ivorysql.compatible_mode = pg;
WITH FUNCTION pg_mode_test(n INT) RETURN INT IS
BEGIN RETURN n; END;
SELECT pg_mode_test(1);
SET ivorysql.compatible_mode = oracle;

-- E05: Syntax error in function body — expect error
WITH FUNCTION broken_body(n NUMBER) RETURN NUMBER IS
BEGIN RETURN n + ; END;
SELECT broken_body(1) FROM dual;

-- E06: WITH function used as a table function — expect clear error
WITH FUNCTION as_table(n NUMBER) RETURN NUMBER IS
BEGIN RETURN n; END;
SELECT * FROM as_table(5);

-- T20: Nested BEGIN…END inside WITH FUNCTION body
-- (inner END; must not dismantle WITH-clause tracking on the client side)
WITH FUNCTION nested_begin(n NUMBER) RETURN NUMBER IS
BEGIN
  BEGIN
    RETURN n * 2;
  END;
END;
SELECT nested_begin(5) FROM dual;

-- E07: Qualified name in WITH FUNCTION declaration — expect clear error
WITH FUNCTION public.qual_func(n NUMBER) RETURN NUMBER IS
BEGIN RETURN n; END;
SELECT public.qual_func(5) FROM dual;

-- E08: Qualified name in WITH PROCEDURE declaration — expect clear error
WITH PROCEDURE public.qual_proc IS
BEGIN NULL; END;
SELECT 'unused' FROM dual;

-- E09: WITH-clause names must NOT leak into catalog functions called from
-- within the WITH execution frame.  catalog_caller is a regular PL/iSQL
-- function whose body references wf_leak_target.  When invoked from inside
-- a WITH FUNCTION body, the WITH-clause name must remain invisible to the
-- catalog function's lexical scope.
CREATE OR REPLACE FUNCTION catalog_caller(n NUMBER) RETURN NUMBER IS
  result NUMBER;
BEGIN
  result := wf_leak_target(n);
  RETURN result;
END;
/
WITH
  FUNCTION wf_leak_target(x NUMBER) RETURN NUMBER IS
  BEGIN RETURN x + 1000; END;
  FUNCTION calls_catalog(n NUMBER) RETURN NUMBER IS
  BEGIN RETURN catalog_caller(n); END;
SELECT calls_catalog(5) FROM dual;
DROP FUNCTION catalog_caller;

-- X01: EXPLAIN shows WITH Function/Procedure signatures
EXPLAIN (COSTS OFF)
WITH FUNCTION double_it(n NUMBER) RETURN NUMBER IS
BEGIN RETURN n * 2; END;
SELECT double_it(5) FROM dual;

-- X02: EXPLAIN shows multiple WITH definitions
EXPLAIN (COSTS OFF)
WITH
  FUNCTION add1(n NUMBER) RETURN NUMBER IS
  BEGIN RETURN n + 1; END;
  PROCEDURE do_nothing IS
  BEGIN NULL; END;
SELECT add1(1) FROM dual;

-- X03: EXPLAIN VERBOSE shows function body in TEXT mode
EXPLAIN (COSTS OFF, VERBOSE)
WITH FUNCTION shows_body(n NUMBER) RETURN NUMBER IS
BEGIN RETURN n + 100; END;
SELECT shows_body(5) FROM dual;

-- X04: a view defined with WITH FUNCTION deparses to real SQL (not "(null)")
-- and the deparsed text is executable, so pg_dump output can be restored.
BEGIN
  EXECUTE 'CREATE VIEW wf_dep_v AS
           WITH FUNCTION dep_fn(n NUMBER) RETURN NUMBER IS
           BEGIN RETURN n * 2; END;
           SELECT dep_fn(5) AS v FROM dual';
END;
/
SELECT pg_get_viewdef('wf_dep_v'::regclass, true) AS viewdef;
SELECT position('(null)' in pg_get_viewdef('wf_dep_v'::regclass, true)) AS null_pos;
DECLARE
  vd VARCHAR2(8000);
BEGIN
  SELECT pg_get_viewdef('wf_dep_v'::regclass, true) INTO vd;
  EXECUTE 'DROP VIEW wf_dep_v';
  EXECUTE 'CREATE VIEW wf_dep_v AS ' || vd;
END;
/
SELECT * FROM wf_dep_v;
DROP VIEW wf_dep_v;

-- X05: nested sibling WITH FUNCTION definitions with the same signature cannot
-- be represented in a single deparsed WITH clause.  Creating and querying the
-- view is fine; pg_get_viewdef() must fail clearly instead of emitting SQL
-- that cannot be restored.
CREATE VIEW wf_dep_dup AS
SELECT (WITH FUNCTION f(n NUMBER) RETURN NUMBER IS BEGIN RETURN n + 1; END;
        SELECT f(1) FROM dual) AS a,
       (WITH FUNCTION f(n NUMBER) RETURN NUMBER IS BEGIN RETURN n + 2; END;
        SELECT f(1) FROM dual) AS b
FROM dual;
SELECT * FROM wf_dep_dup;
SELECT pg_get_viewdef('wf_dep_dup'::regclass, true);
DROP VIEW wf_dep_dup;

-- X05b: nested sibling definitions with the same name but different
-- signatures are also flattened; deparse must fail instead of producing SQL
-- that rebinds g(varchar2) calls to g(number) after restore.
CREATE VIEW wf_dep_dup_sig AS
SELECT (WITH FUNCTION g(n NUMBER) RETURN NUMBER IS BEGIN RETURN n + 1; END;
        SELECT g(1) FROM dual) AS a,
       (WITH FUNCTION g(s VARCHAR2) RETURN VARCHAR2 IS BEGIN RETURN s || 'x'; END;
        SELECT g('q') FROM dual) AS b
FROM dual;
SELECT * FROM wf_dep_dup_sig;
SELECT pg_get_viewdef('wf_dep_dup_sig'::regclass, true);
DROP VIEW wf_dep_dup_sig;

-- X06: an unqualified domain parameter/return type keeps its creation-time
-- identity when the deparse session only has pg_catalog in search_path.  The
-- deparsed definition must schema-qualify the domain and be executable.
CREATE SCHEMA wf_dep_ns;
CREATE DOMAIN wf_dep_ns.ptype AS INT;
SET search_path = wf_dep_ns, public;
CREATE VIEW wf_dep_ns.wf_dep_domain AS
(WITH FUNCTION dep_dom(n ptype) RETURN ptype IS
 BEGIN RETURN n + 1; END;
 SELECT dep_dom(1) AS v FROM dual);
SELECT * FROM wf_dep_ns.wf_dep_domain;
SET search_path = pg_catalog;
SELECT pg_get_viewdef('wf_dep_ns.wf_dep_domain'::regclass, true) AS viewdef;
SELECT * FROM wf_dep_ns.wf_dep_domain;
DECLARE
  vd VARCHAR2(8000);
BEGIN
  SELECT pg_get_viewdef('wf_dep_ns.wf_dep_domain'::regclass, true) INTO vd;
  EXECUTE 'DROP VIEW wf_dep_ns.wf_dep_domain';
  EXECUTE 'CREATE VIEW wf_dep_ns.wf_dep_domain AS ' || vd;
END;
/
SELECT * FROM wf_dep_ns.wf_dep_domain;

-- X07: unqualified %TYPE parameter/return types are resolved at creation.
CREATE TABLE wf_dep_ns.pct_t (a NUMBER);
SET search_path = wf_dep_ns, public;
CREATE VIEW wf_dep_ns.wf_dep_pct AS
(WITH FUNCTION dep_pct(n pct_t.a%TYPE) RETURN pct_t.a%TYPE IS
 BEGIN RETURN n + 5; END;
 SELECT dep_pct(1) AS v FROM dual);
SELECT * FROM wf_dep_ns.wf_dep_pct;
SET search_path = pg_catalog;
SELECT pg_get_viewdef('wf_dep_ns.wf_dep_pct'::regclass, true) AS viewdef;
SELECT * FROM wf_dep_ns.wf_dep_pct;

-- X08: typmod survives deparse and runtime.
SET search_path = wf_dep_ns, public;
CREATE VIEW wf_dep_ns.wf_dep_typmod AS
(WITH FUNCTION dep_vlen(s VARCHAR2(10)) RETURN VARCHAR2(10) IS
 BEGIN RETURN s || '!'; END;
 SELECT dep_vlen('abc') AS v FROM dual);
SELECT * FROM wf_dep_ns.wf_dep_typmod;
SET search_path = pg_catalog;
SELECT pg_get_viewdef('wf_dep_ns.wf_dep_typmod'::regclass, true) AS viewdef;

-- X09: a DEFAULT parameter used by an omitted-argument recursive call must
-- survive deparse and recreation.
SET search_path = wf_dep_ns, public;
CREATE VIEW wf_dep_ns.wf_dep_default AS
(WITH FUNCTION dep_rec(n NUMBER, step NUMBER DEFAULT 1) RETURN NUMBER IS
 BEGIN
   IF n <= 0 THEN RETURN 0; END IF;
   RETURN n + dep_rec(n - step);
 END;
 SELECT dep_rec(3) AS v FROM dual);
SELECT * FROM wf_dep_ns.wf_dep_default;
SET search_path = pg_catalog;
SELECT pg_get_viewdef('wf_dep_ns.wf_dep_default'::regclass, true) AS viewdef;
DECLARE
  vd VARCHAR2(8000);
BEGIN
  SELECT pg_get_viewdef('wf_dep_ns.wf_dep_default'::regclass, true) INTO vd;
  EXECUTE 'DROP VIEW wf_dep_ns.wf_dep_default';
  EXECUTE 'CREATE VIEW wf_dep_ns.wf_dep_default AS ' || vd;
END;
/
SELECT * FROM wf_dep_ns.wf_dep_default;

-- X10: constant, expression, and preceding-WITH-function defaults survive
-- deparse and recreation.
SET search_path = wf_dep_ns, public;
CREATE VIEW wf_dep_ns.wf_dep_defaults AS
(WITH
  FUNCTION dep_base RETURN NUMBER IS BEGIN RETURN 2; END;
  FUNCTION dep_add(n NUMBER, step NUMBER DEFAULT dep_base()) RETURN NUMBER IS
  BEGIN RETURN n + step; END;
  FUNCTION dep_lit(s VARCHAR2 DEFAULT 'Hello') RETURN VARCHAR2 IS
  BEGIN RETURN s; END;
  FUNCTION dep_expr(n NUMBER DEFAULT 1 + 2) RETURN NUMBER IS
  BEGIN RETURN n; END;
 SELECT dep_add(10) AS a, dep_lit() AS l, dep_expr() AS e FROM dual);
SELECT * FROM wf_dep_ns.wf_dep_defaults;
SET search_path = pg_catalog;
SELECT pg_get_viewdef('wf_dep_ns.wf_dep_defaults'::regclass, true) AS viewdef;
DECLARE
  vd VARCHAR2(8000);
BEGIN
  SELECT pg_get_viewdef('wf_dep_ns.wf_dep_defaults'::regclass, true) INTO vd;
  EXECUTE 'DROP VIEW wf_dep_ns.wf_dep_defaults';
  EXECUTE 'CREATE VIEW wf_dep_ns.wf_dep_defaults AS ' || vd;
END;
/
SELECT * FROM wf_dep_ns.wf_dep_defaults;

-- X11: a domain used only in a WITH FUNCTION signature is a dependency of the
-- stored view.  In PostgreSQL-compatible mode DROP DOMAIN must be blocked.
SET search_path = wf_dep_ns, public;
CREATE DOMAIN wf_dep_ns.sig_in AS INT;
CREATE DOMAIN wf_dep_ns.sig_out AS INT;
CREATE VIEW wf_dep_ns.wf_dep_sigonly AS
(WITH FUNCTION dep_sig(n wf_dep_ns.sig_in) RETURN wf_dep_ns.sig_out IS
 BEGIN RETURN n + 1; END;
 SELECT 1 AS v FROM dual);
SET ivorysql.compatible_mode = 'pg';
DROP DOMAIN wf_dep_ns.sig_in;
DROP DOMAIN wf_dep_ns.sig_out;
SET ivorysql.compatible_mode = 'oracle';
DROP VIEW wf_dep_ns.wf_dep_sigonly;
DROP DOMAIN wf_dep_ns.sig_in;
DROP DOMAIN wf_dep_ns.sig_out;

-- X12: a multi-action rule already has one pair of parentheses around its
-- whole action list, so actions carrying WITH FUNCTION must not add another.
-- The deparsed rule must restore and both actions must keep working.
CREATE TABLE wf_dep_ns.rule_src(a NUMBER, b VARCHAR2(20));
CREATE TABLE wf_dep_ns.rule_dst1(a NUMBER, b VARCHAR2(20));
CREATE TABLE wf_dep_ns.rule_dst2(a NUMBER, b VARCHAR2(20));
CREATE RULE wf_rule_multi AS ON INSERT TO wf_dep_ns.rule_src DO ALSO (
  WITH FUNCTION rule_inc1(x NUMBER) RETURN NUMBER IS
  BEGIN RETURN x + 1; END;
  INSERT INTO wf_dep_ns.rule_dst1 VALUES (rule_inc1(NEW.a), NEW.b);
  WITH FUNCTION rule_inc2(x NUMBER) RETURN NUMBER IS
  BEGIN RETURN x + 2; END;
  INSERT INTO wf_dep_ns.rule_dst2 VALUES (rule_inc2(NEW.a), NEW.b)
);
SELECT pg_get_ruledef(oid, true) AS ruledef
  FROM pg_rewrite
 WHERE rulename = 'wf_rule_multi'
   AND ev_class = 'wf_dep_ns.rule_src'::regclass;
DECLARE
  rd VARCHAR2(8000);
BEGIN
  SELECT pg_get_ruledef(oid, true) INTO rd FROM pg_rewrite
   WHERE rulename = 'wf_rule_multi'
     AND ev_class = 'wf_dep_ns.rule_src'::regclass;
  EXECUTE 'DROP RULE wf_rule_multi ON wf_dep_ns.rule_src';
  EXECUTE rd;
END;
/
INSERT INTO wf_dep_ns.rule_src VALUES (10, 'x');
SELECT 'dst1' AS t, a, b FROM wf_dep_ns.rule_dst1
UNION ALL
SELECT 'dst2', a, b FROM wf_dep_ns.rule_dst2
ORDER BY 1;
DROP TABLE wf_dep_ns.rule_src, wf_dep_ns.rule_dst1, wf_dep_ns.rule_dst2;

-- X13: a function and a datatype referenced only by a WITH FUNCTION parameter
-- DEFAULT are dependencies of the stored view.  No call site omits the
-- argument, so the DEFAULT expression is never inlined into the view body and
-- the deparsed DEFAULT clause is the only place that names them.  Without the
-- dependency the objects can be dropped, after which the definition no longer
-- deparses ("cache lookup failed for ...") and the schema cannot be dumped.
SET search_path = wf_dep_ns, public;
CREATE OR REPLACE FUNCTION wf_dep_ns.def_only_fn(x INT) RETURN INT IS
BEGIN
  RETURN x + 1;
END;
/
CREATE DOMAIN wf_dep_ns.def_only_dom AS INT;
CREATE VIEW wf_dep_ns.wf_dep_unused_def AS
(WITH FUNCTION dep_unused(n INT DEFAULT wf_dep_ns.def_only_fn(41::wf_dep_ns.def_only_dom))
  RETURN INT IS
 BEGIN RETURN n; END;
 SELECT 1 AS v FROM dual);
SELECT * FROM wf_dep_ns.wf_dep_unused_def;
SET ivorysql.compatible_mode = 'pg';
DROP FUNCTION wf_dep_ns.def_only_fn(INT);
DROP DOMAIN wf_dep_ns.def_only_dom;
SET ivorysql.compatible_mode = 'oracle';
SET search_path = pg_catalog;
SELECT pg_get_viewdef('wf_dep_ns.wf_dep_unused_def'::regclass, true) AS viewdef;
DROP VIEW wf_dep_ns.wf_dep_unused_def;
DROP FUNCTION wf_dep_ns.def_only_fn(INT);
DROP DOMAIN wf_dep_ns.def_only_dom;

-- X14: a DEFAULT that names a rule's NEW column is a dependency of the rule as
-- well, even though the subprogram is never called.  The DEFAULT expression is
-- analyzed in the statement's own ParseState, so it can hold a Var; the column
-- must not be droppable out from under the stored rule definition, and walking
-- that Var must not fail.
SET search_path = wf_dep_ns, public;
CREATE TABLE wf_dep_ns.newdef_src(a NUMBER, b NUMBER);
CREATE TABLE wf_dep_ns.newdef_dst(a NUMBER, b NUMBER);
CREATE RULE wf_rule_newdef AS ON INSERT TO wf_dep_ns.newdef_src DO ALSO (
  WITH FUNCTION rule_unused(x NUMBER DEFAULT NEW.a) RETURN NUMBER IS
  BEGIN RETURN x; END;
  INSERT INTO wf_dep_ns.newdef_dst VALUES (NEW.b, NEW.b)
);
INSERT INTO wf_dep_ns.newdef_src VALUES (7, 8);
SELECT * FROM wf_dep_ns.newdef_dst;
SET ivorysql.compatible_mode = 'pg';
ALTER TABLE wf_dep_ns.newdef_src DROP COLUMN a;
SET ivorysql.compatible_mode = 'oracle';
DROP RULE wf_rule_newdef ON wf_dep_ns.newdef_src;
ALTER TABLE wf_dep_ns.newdef_src DROP COLUMN a;
DROP TABLE wf_dep_ns.newdef_src, wf_dep_ns.newdef_dst;
SET search_path = pg_catalog;

DROP SCHEMA wf_dep_ns CASCADE;
RESET search_path;

-- T21: Nested WITH FUNCTION via EXECUTE (different signatures must not collide or crash)
WITH
  FUNCTION outer_fn(x INT) RETURN INT IS
    v VARCHAR2(100);
  BEGIN
    IF x <> 5 THEN
      RETURN 42;
    END IF;
    EXECUTE
      'WITH FUNCTION inner_fn(s VARCHAR2) RETURN VARCHAR2 IS BEGIN RETURN s || ''!!''; END; SELECT inner_fn(''hello'') FROM dual'
      INTO v;
    RETURN length(v);
  END;
SELECT outer_fn(5) FROM dual;

-- T22: Nested WITH FUNCTION with more inner functions than outer functions
WITH
  FUNCTION outer_only(x NUMBER) RETURN NUMBER IS
    v NUMBER;
  BEGIN
    EXECUTE
      'WITH FUNCTION inner1(a NUMBER) RETURN NUMBER IS BEGIN RETURN a + 10; END; FUNCTION inner2(a NUMBER) RETURN NUMBER IS BEGIN RETURN a + 20; END; SELECT inner2(5) FROM dual'
      INTO v;
    RETURN v;
  END;
SELECT outer_only(5) FROM dual;

-- T23: Catalog PL/iSQL function executing its own WITH FUNCTION while called from outer WITH FUNCTION
CREATE OR REPLACE FUNCTION wf_cat_helper RETURN VARCHAR2 IS
  v VARCHAR2(100);
BEGIN
  EXECUTE
    'WITH FUNCTION inner_cat(s VARCHAR2) RETURN VARCHAR2 IS BEGIN RETURN s || ''_cat''; END; SELECT inner_cat(''abc'') FROM dual'
    INTO v;
  RETURN v;
END;
/
WITH FUNCTION outer_caller(x INT) RETURN INT IS
  r VARCHAR2(100);
BEGIN
  IF x = 999 THEN
    RETURN 42;
  END IF;
  r := wf_cat_helper();
  RETURN length(r);
END;
SELECT outer_caller(1) FROM dual;
DROP FUNCTION wf_cat_helper;

-- T24: Outer WITH FUNCTION + subquery WITH FUNCTION (different signatures, no index collision)
WITH FUNCTION outer_f(x INT) RETURN INT IS
BEGIN RETURN 42; END;
SELECT outer_f(1),
  (WITH FUNCTION inner_f(s VARCHAR2) RETURN VARCHAR2 IS
   BEGIN RETURN s || '!'; END;
   SELECT inner_f('hello') FROM dual) AS sub_val
FROM dual;

-- T25: Subquery calling both outer WITH FUNCTION and its own WITH FUNCTION
WITH FUNCTION outer_f(n NUMBER) RETURN NUMBER IS
BEGIN RETURN n * 10; END;
SELECT outer_f(2),
  (WITH FUNCTION inner_f(n NUMBER) RETURN NUMBER IS
   BEGIN RETURN n + 1; END;
   SELECT outer_f(3) + inner_f(4) FROM dual) AS combined
FROM dual;

-- T26: Subquery shadowing same-named recursive WITH FUNCTION
WITH FUNCTION f(n NUMBER) RETURN NUMBER IS
BEGIN RETURN n * 10; END;
SELECT f(2) AS outer_res,
  (WITH FUNCTION f(n NUMBER) RETURN NUMBER IS
   BEGIN
     IF n <= 1 THEN RETURN 1; END IF;
     RETURN n + f(n - 1);
   END;
   SELECT f(4) FROM dual) AS inner_res
FROM dual;

-- T27: Sibling subqueries with same-named recursive WITH FUNCTIONs stay isolated
SELECT
  (WITH FUNCTION f(n NUMBER) RETURN NUMBER IS
   BEGIN
     IF n <= 1 THEN RETURN 1; END IF;
     RETURN n * f(n - 1);
   END;
   SELECT f(4) FROM dual) AS fact4,
  (WITH FUNCTION f(n NUMBER) RETURN NUMBER IS
   BEGIN
     IF n <= 1 THEN RETURN 1; END IF;
     RETURN n + f(n - 1);
   END;
   SELECT f(4) FROM dual) AS sum4
FROM dual;

-- T28: WITH FUNCTION inside FROM subquery, CTE body, UNION branch, and INSERT subquery
SELECT * FROM (
  WITH FUNCTION sub_fn(n NUMBER) RETURN NUMBER IS
  BEGIN RETURN n + 1; END;
  SELECT sub_fn(5) AS r FROM dual
) t;

WITH c AS (
  WITH FUNCTION cf(n NUMBER) RETURN NUMBER IS
  BEGIN RETURN n + 100; END;
  SELECT cf(5) AS v FROM dual
)
SELECT v FROM c;

SELECT 1 AS v FROM dual
UNION ALL
(WITH FUNCTION uf(n NUMBER) RETURN NUMBER IS
 BEGIN RETURN n * 2; END;
 SELECT uf(5) FROM dual)
ORDER BY 1;

CREATE TABLE wf_ins_sub (v NUMBER);
INSERT INTO wf_ins_sub
  SELECT * FROM (
    WITH FUNCTION insf(n NUMBER) RETURN NUMBER IS
    BEGIN RETURN n * 7; END;
    SELECT insf(3) FROM dual
  ) s;
SELECT v FROM wf_ins_sub;
DROP TABLE wf_ins_sub;

-- T29: Views defined with WITH FUNCTION joined together with an outer WITH FUNCTION
BEGIN
  EXECUTE 'CREATE VIEW wf_v1 AS WITH FUNCTION f(n NUMBER) RETURN NUMBER IS BEGIN IF n <= 1 THEN RETURN 1; END IF; RETURN n * f(n - 1); END; SELECT f(4) AS a FROM dual';
  EXECUTE 'CREATE VIEW wf_v2 AS WITH FUNCTION f(n NUMBER) RETURN NUMBER IS BEGIN IF n <= 1 THEN RETURN 1; END IF; RETURN n + f(n - 1); END; SELECT f(4) AS b FROM dual';
END;
/
WITH FUNCTION f(n NUMBER) RETURN NUMBER IS
BEGIN RETURN n * 100; END;
SELECT f(1) AS outer_v, wf_v1.a, wf_v2.b FROM wf_v1, wf_v2;
DROP VIEW wf_v1, wf_v2;

-- T30: Recursive and sibling WITH FUNCTION calls with DEFAULT parameters and subquery recursion
WITH FUNCTION rec_def(n NUMBER, step NUMBER DEFAULT 1) RETURN NUMBER IS
BEGIN
  IF n <= 0 THEN RETURN 0; END IF;
  RETURN n + rec_def(n - step);
END;
SELECT rec_def(4) FROM dual;

WITH FUNCTION rec_sub(n NUMBER) RETURN NUMBER IS
  v NUMBER;
BEGIN
  IF n <= 1 THEN RETURN 1; END IF;
  SELECT (SELECT rec_sub(n - 1) FROM dual) INTO v FROM dual;
  RETURN n * v;
END;
SELECT rec_sub(5) FROM dual;

-- T31: Parallel query must treat WITH FUNCTION as parallel-unsafe (no Gather / worker crash)
CREATE TABLE wf_par_test AS SELECT generate_series(1, 200) AS id;
SET debug_parallel_query = on;
SET max_parallel_workers_per_gather = 2;
EXPLAIN (COSTS OFF)
WITH FUNCTION pf(n INT) RETURN INT IS
BEGIN RETURN n + 1; END;
SELECT count(*), sum(pf(id)) FROM wf_par_test;
WITH FUNCTION pf(n INT) RETURN INT IS
BEGIN RETURN n + 1; END;
SELECT count(*), sum(pf(id)) FROM wf_par_test;
RESET max_parallel_workers_per_gather;
RESET debug_parallel_query;
DROP TABLE wf_par_test;

-- T32: Security barrier view and RLS policy must not push non-leakproof WITH FUNCTION below barrier
CREATE TABLE wf_sec_tab (id INT, is_public BOOLEAN, secret TEXT);
INSERT INTO wf_sec_tab VALUES (1, true, 'ok'), (2, false, 'TOP_SECRET');
CREATE VIEW wf_sec_view WITH (security_barrier = true) AS
  SELECT id, secret FROM wf_sec_tab WHERE is_public;
WITH FUNCTION leak(s TEXT) RETURN INT IS
BEGIN
  IF s = 'TOP_SECRET' THEN
    RAISE EXCEPTION 'LEAKED_SECRET';
  END IF;
  RETURN 1;
END;
SELECT id FROM wf_sec_view WHERE leak(secret) = 1;
CREATE ROLE wf_rls_user;
ALTER TABLE wf_sec_tab ENABLE ROW LEVEL SECURITY;
CREATE POLICY wf_rls_pol ON wf_sec_tab FOR SELECT TO wf_rls_user USING (is_public);
GRANT SELECT ON wf_sec_tab TO wf_rls_user;
SET ROLE wf_rls_user;
WITH FUNCTION leak(s TEXT) RETURN INT IS
BEGIN
  IF s = 'TOP_SECRET' THEN
    RAISE EXCEPTION 'LEAKED_SECRET_RLS';
  END IF;
  RETURN 1;
END;
SELECT id FROM wf_sec_tab WHERE leak(secret) = 1;
RESET ROLE;
DROP VIEW wf_sec_view;
DROP TABLE wf_sec_tab;
DROP ROLE wf_rls_user;

-- T33: Partial index / predicate testing must not look up WITH FUNCTION index in pg_proc
CREATE TABLE wf_partidx (id INT, val INT);
INSERT INTO wf_partidx VALUES (1, 10), (2, NULL);
CREATE INDEX wf_partidx_idx ON wf_partidx(id) WHERE val IS NOT NULL;
ANALYZE wf_partidx;
WITH FUNCTION f_nonstrict(x INT) RETURN INT IS
BEGIN
  RETURN COALESCE(x, 99);
END;
SELECT id FROM wf_partidx WHERE f_nonstrict(val) = 99;
DROP TABLE wf_partidx;

-- T34: Compile error in WITH FUNCTION caught in EXCEPTION WHEN OTHERS keeps error_context_stack valid
DECLARE
  v NUMBER;
BEGIN
  BEGIN
    EXECUTE
      'WITH FUNCTION bad_fn(n NUMBER) RETURN NUMBER IS BEGIN RETURN n + ; END; SELECT bad_fn(1) FROM dual'
      INTO v;
  EXCEPTION
    WHEN OTHERS THEN
      RAISE NOTICE 'caught: %', SQLERRM;
  END;
  RAISE NOTICE 'after catch ok';
END;
/

-- T35: Outer WITH FUNCTION static SQL calling both itself and a view with same-typed WITH FUNCTION
BEGIN
  EXECUTE 'CREATE VIEW wf_v_int AS WITH FUNCTION vf(n INT) RETURN INT IS BEGIN RETURN n + 999; END; SELECT vf(1) AS v FROM dual';
END;
/
WITH FUNCTION outer_fn(x INT) RETURN INT IS
  a INT;
  b INT;
BEGIN
  IF x = 0 THEN
    RETURN 100;
  END IF;
  SELECT outer_fn(0), wf_v_int.v INTO a, b FROM wf_v_int;
  RETURN a * 10000 + b;
END;
SELECT outer_fn(1) FROM dual;
DROP VIEW wf_v_int;

-- T36: Outer WITH FUNCTION static SQL calling both itself (INT) and a view with VARCHAR2 WITH FUNCTION
BEGIN
  EXECUTE 'CREATE VIEW wf_v_str AS WITH FUNCTION vf(s VARCHAR2) RETURN VARCHAR2 IS BEGIN RETURN s || ''!''; END; SELECT vf(''hi'') AS s FROM dual';
END;
/
WITH FUNCTION outer_fn(x INT) RETURN VARCHAR2 IS
  v VARCHAR2(100);
BEGIN
  IF x = 0 THEN
    RETURN '100';
  END IF;
  SELECT outer_fn(0) || '_' || wf_v_str.s INTO v FROM wf_v_str;
  RETURN v;
END;
SELECT outer_fn(1) FROM dual;
DROP VIEW wf_v_str;

-- T37: Nested WITH FUNCTION raising runtime error caught by outer EXCEPTION restores outer state
WITH FUNCTION outer_catch(n NUMBER) RETURN NUMBER IS
  v NUMBER;
BEGIN
  IF n = 0 THEN
    RETURN 77;
  END IF;
  EXECUTE
    'WITH FUNCTION boom(x NUMBER) RETURN NUMBER IS BEGIN RETURN 1 / x; END; SELECT boom(0) FROM dual'
    INTO v;
  RETURN v;
EXCEPTION
  WHEN division_by_zero THEN
    RETURN outer_catch(0) + n;
END;
SELECT outer_catch(5) FROM dual;

-- T38: DEFAULT parameter calling a previously declared WITH FUNCTION (same scope and outer scope)
WITH
  FUNCTION base_step RETURN NUMBER IS
  BEGIN RETURN 2; END;
  FUNCTION add_step(n NUMBER, step NUMBER DEFAULT base_step()) RETURN NUMBER IS
  BEGIN RETURN n + step; END;
  FUNCTION caller(n NUMBER) RETURN NUMBER IS
  BEGIN RETURN add_step(n); END;
SELECT add_step(10), caller(10) FROM dual;

WITH FUNCTION outer_def RETURN NUMBER IS
BEGIN RETURN 3; END;
SELECT (
  WITH
    FUNCTION inner_add(n NUMBER, step NUMBER DEFAULT outer_def()) RETURN NUMBER IS
    BEGIN RETURN n + step; END;
    FUNCTION inner_caller(n NUMBER) RETURN NUMBER IS
    BEGIN RETURN inner_add(n); END;
  SELECT inner_caller(20) FROM dual
) AS sub_def FROM dual;

-- T39: Volatile WITH FUNCTION (nextval not folded) and UPDATE scalar subquery with WITH FUNCTION
CREATE SEQUENCE wf_vol_seq;
WITH FUNCTION next_id RETURN NUMBER IS
BEGIN RETURN nextval('wf_vol_seq'); END;
SELECT next_id() FROM generate_series(1, 3) AS g;
DROP SEQUENCE wf_vol_seq;

CREATE TABLE wf_upd_sub (id INT, val NUMBER);
INSERT INTO wf_upd_sub VALUES (1, 10), (2, 20);
UPDATE wf_upd_sub SET val = (
  WITH FUNCTION inc5(n NUMBER) RETURN NUMBER IS
  BEGIN RETURN n + 5; END;
  SELECT inc5(wf_upd_sub.val) FROM dual
);
SELECT id, val FROM wf_upd_sub ORDER BY id;
DROP TABLE wf_upd_sub;

-- T40: an inner WITH FUNCTION definition must shadow an identically named
-- outer definition when the static SQL is compiled from a PL/iSQL body.
-- Current-state lookup must run before the ancestor walk.
CREATE OR REPLACE FUNCTION wf_order_test() RETURN NUMBER IS
  v NUMBER;
BEGIN
  SELECT t.v INTO v FROM (
    WITH FUNCTION f() RETURN NUMBER IS
    BEGIN RETURN 10; END;
    SELECT (WITH FUNCTION f() RETURN NUMBER IS
            BEGIN RETURN 20; END;
            SELECT f() FROM dual) AS v
    FROM dual
  ) t;
  RETURN v;
END;
/
SELECT wf_order_test() AS result;
DROP FUNCTION wf_order_test();
