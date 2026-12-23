# Build pg_bigm with IvorySQL

This optional Meson target builds [pg_bigm](https://github.com/pgbigm/pg_bigm)
for indexed bigram searches and text similarity. The default build leaves
the target disabled. The target installs the extension and upgrade scripts
from the upstream release.

From the IvorySQL source directory in PowerShell, stage the tested release
and build with MSVC and Meson. Add the options required by your IvorySQL build.

```powershell
git clone --branch v1.2-20261118 --depth 1 https://github.com/pgbigm/pg_bigm.git ../pg-bigm
$files = @('bigm_gin.c', 'bigm_op.c', 'bigm.h', 'pg_bigm.control',
           'pg_bigm--1.2.sql', 'pg_bigm--1.1--1.2.sql', 'pg_bigm--1.0--1.1.sql')
Copy-Item -LiteralPath ($files | ForEach-Object { Join-Path '../pg-bigm' $_ }) -Destination contrib/pg_bigm
meson setup build --vsenv -Dpg_bigm=true
meson compile -C build
meson install -C build
```

In a fresh UTF-8 test database, set `PGCLIENTENCODING=UTF8` in the client
environment and run `psql -X -v ON_ERROR_STOP=1 -At -d <database> -f contrib/pg_bigm/verify.sql`.
The script installs the extension and checks a bigram search over Chinese
text. The query plan uses `bigm_documents_idx`, the matched IDs are 1 and 3,
and the similarity check returns `similarity=ok`.
