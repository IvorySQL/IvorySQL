import json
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


def verify(bin_dir, connect_port, database):
    psql(bin_dir, 55437, 'postgres', f'CREATE DATABASE {database}')
    psql(bin_dir, connect_port, database, '''
        CREATE TABLE public.walprobe (id integer PRIMARY KEY, label varchar(32));
        ALTER TABLE public.walprobe REPLICA IDENTITY FULL;
        CREATE TABLE public.untracked (id integer PRIMARY KEY);
    ''')
    psql(bin_dir, connect_port, database,
         f"SELECT slot_name FROM pg_create_logical_replication_slot('{database}', 'wal2json')")
    try:
        psql(bin_dir, connect_port, database, '''
            BEGIN;
            INSERT INTO public.walprobe VALUES (42, 'old');
            UPDATE public.walprobe SET label = 'new' WHERE id = 42;
            INSERT INTO public.untracked VALUES (42);
            DELETE FROM public.walprobe WHERE id = 42;
            COMMIT;
        ''')
        changes = f"'{database}', NULL, NULL, 'format-version', '2', 'add-tables', 'public.walprobe'"
        rows = psql(bin_dir, connect_port, database,
                    f'SELECT data FROM pg_logical_slot_get_changes({changes})')
        events = [json.loads(row) for row in rows]
        actions = [event['action'] for event in events]
        if actions != ['B', 'I', 'U', 'D', 'C']:
            raise AssertionError(f'{database}: unexpected event sequence {events!r}')
        insert, update, delete = events[1:4]
        for event in (insert, update, delete):
            if (event['schema'], event['table']) != ('public', 'walprobe'):
                raise AssertionError(f'{database}: table filter failed: {event!r}')

        def values(event, key):
            return {column['name']: column['value'] for column in event[key]}

        expected_old = {'id': 42, 'label': 'old'}
        expected_new = {'id': 42, 'label': 'new'}
        if (values(insert, 'columns'), values(update, 'columns'),
                values(update, 'identity'), values(delete, 'identity')) != (
                expected_old, expected_new, expected_old, expected_new):
            raise AssertionError(f'{database}: unexpected column or identity values {events!r}')
        remaining = psql(bin_dir, connect_port, database,
                         f'SELECT count(*) FROM pg_logical_slot_get_changes({changes})')
        if remaining != ['0']:
            raise AssertionError(f'{database}: decoded events were returned twice: {remaining!r}')
        print(f'{database} port {connect_port}: B,I,U,D,C, values, identity, filter and slot progress passed')
    finally:
        psql(bin_dir, connect_port, database, f"SELECT pg_drop_replication_slot('{database}')")


if __name__ == '__main__':
    for port, database_name in ((55437, 'walprobe_pg'), (55438, 'walprobe_ora')):
        verify(Path(sys.argv[1]), port, database_name)
