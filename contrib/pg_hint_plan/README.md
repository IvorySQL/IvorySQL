# Build pg_hint_plan with IvorySQL

The optional Meson target builds [pg_hint_plan](https://github.com/ossc-db/pg_hint_plan)
and its Flex query scanner. It is disabled by default. The target installs
the control and upgrade scripts from the upstream PostgreSQL 19 release.

From the IvorySQL source directory in PowerShell, stage the tested release
and build with MSVC and Meson. Add the options required for your IvorySQL build.

```powershell
git clone --branch REL19_1_9_0 --depth 1 https://github.com/ossc-db/pg_hint_plan.git ../pg-hint-plan
$release = Get-ChildItem -LiteralPath ../pg-hint-plan -File | Where-Object {
    $_.Extension -in '.c', '.h' -or $_.Name -in 'query_scan.l', 'pg_hint_plan.control' -or $_.Name -like 'pg_hint_plan--*.sql'
}
Copy-Item -LiteralPath $release.FullName -Destination contrib/pg_hint_plan
meson setup build --vsenv -Dpg_hint_plan=true
meson compile -C build
meson install -C build
```

In a fresh test database, use a role that can install and load the extension.
Run `psql -X -v ON_ERROR_STOP=1 -At -d <database> -f contrib/pg_hint_plan/planner.sql`.
The baseline should use `hint_target_pkey`, and the `SeqScan` hint should
change the plan to a sequential scan. The query should return `row-42`.
