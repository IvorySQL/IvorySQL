# ivorymigrate_lint



Zero-dependency static compatibility linter, SQL pre-processor and verification

baseline generator for migrating Oracle SQL / PL/SQL workloads to IvorySQL

Oracle-compatible mode.



## Motivation



When migrating Oracle scripts to IvorySQL, two classes of issues frequently cause

confusing cutover failures:



1. **Session GUC vs cluster/database mode**: `ivorysql.compatible_mode` switches the

   SQL parser, but per `check_compatible_mode()` in `src/backend/utils/misc/ivy_guc.c`,

   it cannot be switched to `oracle` inside a native PG-mode database

   (`ivorysql.database_mode = pg`). Scripts must connect to an Oracle-mode database

   (default Oracle port `1521`) or run in a database initialized with

   `ivorysql.database_mode = oracle`.

2. **Exact GUC names**: Oracle's empty-string-is-NULL semantics are controlled by

   `ivorysql.enable_emptystring_to_NULL` (default `off` in PG mode), not

   `enable_empty_varchar_to_null`.



`ivorymigrate_lint.py` scans `.sql` files with 14 deterministic rules across three

action tiers (`NATIVE_ORACLE_MODE`, `GUC_REQUIRED`, `AUTO_REWRITE`) and emits JSON findings,

pre-conditioned SQL, and a fixed Oracle-mode sanity-check baseline header with a detected-rule count. Rules IVR-09 (`CONNECT BY`,

which is not in IvorySQL's `ora_gram.y` grammar and should be rewritten with

`WITH RECURSIVE`) and outer-join review markers are flagged for manual review.



## Usage



```bash

# JSON findings report

python3 contrib/ivorymigrate_lint/ivorymigrate_lint.py my_oracle_script.sql



# Pre-conditioned SQL rewrite (adds verified GUC header; preserves (+) and native DBMS_OUTPUT)

python3 contrib/ivorymigrate_lint/ivorymigrate_lint.py --rewrite my_oracle_script.sql



# Opt-in: also convert non-CALL DBMS_OUTPUT.PUT_LINE statements to RAISE NOTICE

python3 contrib/ivorymigrate_lint/ivorymigrate_lint.py --rewrite --convert-dbms-output my_oracle_script.sql



# Emit fixed Oracle-mode sanity-check baseline SQL (NVL/DECODE/empty-string checks) plus detected-rule count

python3 contrib/ivorymigrate_lint/ivorymigrate_lint.py --baseline my_oracle_script.sql



# Run unit tests

cd contrib/ivorymigrate_lint && python3 -m unittest -v test_ivorymigrate_lint.py

```



No external packages or build changes are required (`contrib/Makefile` is left

untouched; the tool runs standalone with Python 3.8+ stdlib).



## License



Apache License, Version 2.0 (consistent with IvorySQL).

