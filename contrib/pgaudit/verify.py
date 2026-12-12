from contextlib import suppress
import csv
from itertools import chain
from pathlib import Path
import re
import subprocess
import sys
import time
from uuid import uuid4


AUDIT_HEADER = re.compile(
    r'^(?:.*\bLOG:[ \t]*(?:[0-9A-Z]{5}:[ \t]+)?)?AUDIT: (?=(?:SESSION|OBJECT),\d+,\d+,)'
)
REQUIRED_EVENTS = {('DDL', 'CREATE TABLE'), ('WRITE', 'INSERT'), ('WRITE', 'UPDATE'),
                   ('READ', 'SELECT'), ('DDL', 'DROP TABLE')}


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


def audit_rows(log_text):
    payload = []
    # Ignore the unterminated tail of an in-progress collector write.
    for raw_line in chain(log_text.split('\n')[:-1], ('',)):
        # On Windows an SQL CRLF and the text-log terminator can leave two CRs.
        line = raw_line.rstrip('\r') + '\n'
        if payload and line.startswith('\t'):
            # PostgreSQL's text logger inserts one tab after every message newline.
            payload.append(line[1:])
            continue
        if payload:
            # A collector may still be writing the last message.
            with suppress(csv.Error):
                # Statement and parameter fields are always present in pgAudit's CSV.
                yield from (row for row in csv.reader(payload, strict=True) if len(row) >= 9)
            payload.clear()
        match = AUDIT_HEADER.match(line)
        if match:
            payload.append(line[match.end():])


def audit_targets():
    suffix = uuid4().hex[:12]
    pg_table = f'pgaudit_probe_pg_{suffix}'
    ora_table = f'pgaudit_probe_ora_{suffix}'
    return [
        (55437, f'audit_pg_{suffix}', pg_table, f'public.{pg_table}'),
        (55438, f'audit_ora_{suffix}', ora_table, f'public."{ora_table.upper()}"'),
    ]


def wait_for_audit_records(log_file, identities, timeout=10):
    deadline = time.monotonic() + timeout
    while True:
        missing = {identity: REQUIRED_EVENTS.copy() for identity in identities}
        try:
            log_text = log_file.read_bytes().decode('utf-8', errors='replace')
        except FileNotFoundError:
            log_text = ''
        for row in audit_rows(log_text):
            if row[0] == 'SESSION' and row[5] == 'TABLE' and row[6] in missing:
                missing[row[6]].discard((row[3], row[4]))
        pending = {identity: sorted(events) for identity, events in missing.items() if events}
        if not pending:
            return
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise AssertionError(f'{log_file}: missing audit events {pending!r}')
        time.sleep(min(0.1, remaining))


if __name__ == '__main__':
    bin_dir, log_file = map(Path, sys.argv[1:])
    targets = audit_targets()
    for port, database, table, _identity in targets:
        exercise_audit(bin_dir, port, database, table)
    wait_for_audit_records(log_file, [identity for _port, _database, _table, identity in targets])
    for port, database, _table, _identity in targets:
        print(f'{database} port {port}: pgAudit 19.0 and all five audit events passed')
