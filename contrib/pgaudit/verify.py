import csv
from pathlib import Path
import subprocess
import sys


def psql(bin_dir, port, database, statement):
    result = subprocess.run(
        [str(bin_dir / 'psql.exe'), '-X', '-v', 'ON_ERROR_STOP=1', '-Atq',
         '-h', '127.0.0.1', '-p', str(port), '-U', 'postgres', '-d', database,
         '-c', statement],
        check=False, capture_output=True, text=True, encoding='utf-8',
    )
    if result.returncode:
        raise RuntimeError(f'psql {database} on port {port}: {result.stderr.strip()}')
    return result.stdout.splitlines()


def exercise_audit(bin_dir, port, database, table):
    psql(bin_dir, 55437, 'postgres', f'CREATE DATABASE {database}')
    psql(bin_dir, port, database, 'CREATE EXTENSION pgaudit')
    version = psql(bin_dir, port, database,
                   "SELECT extversion FROM pg_extension WHERE extname = 'pgaudit'")
    if version != ['19.0']:
        raise AssertionError(f'{database}: unexpected pgAudit version {version!r}')
    rows = psql(bin_dir, port, database, f'''
        SET pgaudit.log = 'ddl,write,read';
        SET pgaudit.log_relation = on;
        CREATE TABLE public."{table}" (id int PRIMARY KEY, label varchar(16));
        INSERT INTO public."{table}" VALUES (42, 'before');
        UPDATE public."{table}" SET label = 'after' WHERE id = 42;
        SELECT label FROM public."{table}" WHERE id = 42;
    ''')
    if rows != ['after']:
        raise AssertionError(f'{database}: unexpected query result {rows!r}')
    psql(bin_dir, port, database, f'''SET pgaudit.log = 'ddl'; DROP TABLE public."{table}";''')


def check_audit_records(log_text, identity):
    prefix = 'AUDIT: '
    records = csv.reader(line.partition(prefix)[2] for line in log_text.splitlines() if prefix in line)
    events = {(row[3], row[4]) for row in records
              if len(row) >= 7 and row[0] == 'SESSION' and row[5:7] == ['TABLE', identity]}
    missing = {('DDL', 'CREATE TABLE'), ('WRITE', 'INSERT'), ('WRITE', 'UPDATE'),
               ('READ', 'SELECT'), ('DDL', 'DROP TABLE')} - events
    if missing:
        raise AssertionError(f'{identity}: missing audit events {sorted(missing)!r}')


if __name__ == '__main__':
    bin_dir, log_file = map(Path, sys.argv[1:])
    targets = [
        (55437, 'audit_pg', 'pgaudit_probe_pg', 'public.pgaudit_probe_pg'),
        (55438, 'audit_ora', 'pgaudit_probe_ora', 'public."PGAUDIT_PROBE_ORA"'),
    ]
    for port, database, table, _identity in targets:
        exercise_audit(bin_dir, port, database, table)
    log_text = log_file.read_text(encoding='utf-8', errors='replace')
    for port, database, _table, identity in targets:
        check_audit_records(log_text, identity)
        print(f'{database} port {port}: pgAudit 19.0 and all five audit events passed')
