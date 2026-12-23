"""Exercise an isolated native Windows IvorySQL and PgBouncer pair, without services."""
import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import queue
import socket
import subprocess as sp
import tempfile
import threading
import time


def ports():
    with socket.socket() as pg, socket.socket() as ora, socket.socket() as proxy:
        for s in (pg, ora, proxy):
            s.bind(("127.0.0.1", 0))
        return tuple(s.getsockname()[1] for s in (pg, ora, proxy))


def expect(observed, expected):
    if observed != expected:
        raise AssertionError(f"expected {expected!r}, got {observed!r}")


@contextmanager
def client(bindir, port, database, work, env):
    """Leave psql open between statements so we can test actual pool lifetimes."""
    cmd = [bindir / "psql.exe", "-X", "-w", "-qAt", "-v", "ON_ERROR_STOP=1",
           "-h", "127.0.0.1", "-p", str(port), "-U", "ivtest", "-d", database, "-f", "-"]
    with sp.Popen(cmd, cwd=work, env=env, creationflags=sp.CREATE_NO_WINDOW,
                  stdin=sp.PIPE, stdout=sp.PIPE, text=True, encoding="utf-8") as proc:
        output = queue.Queue()

        def read():
            for line in proc.stdout:
                output.put(line.rstrip("\r\n"))
            output.put(None)

        reader = threading.Thread(target=read)
        reader.start()

        def execute(sql):
            proc.stdin.write(sql + "\n\\echo end-of-check\n")
            proc.stdin.flush()
            rows = []
            while True:
                row = output.get(timeout=15)
                if row is None:
                    raise RuntimeError(f"psql exited while executing {sql!r}: {rows!r}")
                if row == "end-of-check":
                    return rows
                rows.append(row)

        try:
            yield execute
        finally:
            if proc.poll() is None:
                proc.stdin.close()
                try:
                    proc.wait(timeout=8)
                except sp.TimeoutExpired:
                    proc.kill()
                    proc.wait()
                    raise
            reader.join()
        expect(proc.returncode, 0)


def verify(bindir, work, env, pg, ora, proxy):
    def connect(port, name="postgres"):
        return client(bindir, port, name, work, env)

    mode = "SHOW ivorysql.compatible_mode;\nSELECT current_database(), inet_server_port();"
    pid = "SELECT pg_backend_pid();"
    for db, port, name in [("ivory_pg", pg, "pg"), ("ivory_ora", ora, "oracle")]:
        with connect(port) as direct, connect(proxy, db) as pool:
            reference = direct(mode)
            pooled = pool(mode)
            expect(reference, [name, f"postgres|{port}"])
            expect(pooled, reference)
            version, = direct("SELECT version();")
            expect(pool("SELECT version();"), [version])
            print(json.dumps(dict(alias=db, direct=reference, pooled=pooled, version=version)),
                  flush=True)

    with connect(proxy, "ivory_pg") as first:
        backend, = first("BEGIN;\n" + pid + "\nCOMMIT;")
        with connect(proxy, "ivory_pg") as second:
            expect(second(pid), [backend])
            expect(second("BEGIN;\nSELECT 6 * 7;\nROLLBACK;"), ["42"])
        expect(first(pid), [backend])
        print("PG transaction reuse while first client remains connected:", backend, flush=True)

    temp_count = ("SELECT count(*) FROM pg_catalog.pg_class WHERE relname='ivprobe' "
                  "AND relnamespace=pg_catalog.pg_my_temp_schema();")
    with connect(proxy, "ivory_ora") as other:
        other_pid, = other(pid)
        with connect(proxy, "ivory_ora") as owner:
            owner_pid, = owner(pid)
            if len({backend, other_pid, owner_pid}) != 3:
                raise AssertionError("separate sessions or modes shared a backend")
            expect(owner("""BEGIN;
CREATE TEMP TABLE ivprobe (n NUMBER(10), label VARCHAR2(8)) ON COMMIT PRESERVE ROWS;
INSERT INTO ivprobe VALUES (1, 'keep');
COMMIT;"""), [])
            expect(other("SELECT NVL(NULL, 'other') FROM DUAL;"), ["other"])
            expect(owner(temp_count), ["1"])
            expect(other(temp_count), ["0"])
            expect(owner(pid + "\nSELECT n, NVL(label, 'lost') FROM ivprobe;"),
                   [owner_pid, "1|keep"])
            print("Oracle session isolation and state across COMMIT:", owner_pid, other_pid,
                  flush=True)

        # Keep the second session occupied. A different, already clean backend
        # would not prove that DISCARD ALL removed the original temp table.
        with connect(proxy, "ivory_ora") as next_client:
            expect(next_client(pid), [owner_pid])
            expect(next_client(temp_count), ["0"])
            expect(other(pid), [other_pid])
            print("Oracle clean session after disconnect:", owner_pid, flush=True)


def run(bindir, executable, work):
    pg, ora, proxy = ports()
    env = {name: os.environ[name] for name in ("SystemRoot", "WINDIR", "COMSPEC")}
    env.update(PATH=f"{bindir};{env['SystemRoot']}\\System32", TEMP=str(work), TMP=str(work),
               APPDATA=str(work), USERPROFILE=str(work), PGCLIENTENCODING="UTF8",
               PGCONNECT_TIMEOUT="5", PGSSLMODE="disable", PGPASSFILE=str(work / "unused"))
    data = work / "data"

    def call(*args):
        sp.run(args, cwd=work, env=env, stdin=sp.DEVNULL, check=True, timeout=120,
               creationflags=sp.CREATE_NO_WINDOW)

    call(bindir / "postgres.exe", "--version")
    call(executable, "-V")
    call(bindir / "initdb.exe", "-D", data, "-m", "oracle", "-C", "normal", "-U", "ivtest",
         "--locale=C", "--encoding=UTF8", "--no-sync", "--no-instructions", "-A", "trust")
    with (data / "postgresql.auto.conf").open("a", encoding="ascii") as f:
        f.write(f"""
listen_addresses='127.0.0.1'
ivorysql.listen_addresses='127.0.0.1'
port={pg}
ivorysql.port={ora}
shared_buffers='24MB'
max_connections=16
autovacuum=off
max_parallel_workers=0
""")
    # Only an empty, isolated test cluster uses local trust. Never read user files.
    sample = Path(__file__).with_name("ivorysql.ini").read_text(encoding="ascii")
    for old, new in (("port=5432", f"port={pg}"), ("port=1521", f"port={ora}"),
                     ("listen_port = 6432", f"listen_port = {proxy}"),
                     ("default_pool_size = 20", "default_pool_size = 2"),
                     ("auth_type = scram-sha-256", "auth_type = trust")):
        expect(sample.count(old), 1)
        sample = sample.replace(old, new)
    (work / "test.ini").write_text(sample, encoding="ascii")
    (work / "userlist.txt").write_text('"ivtest" ""\n', encoding="ascii")

    ctl = bindir / "pg_ctl.exe"
    server_log, proxy_log = work / "ivory.log", work / "bouncer.log"
    try:
        call(ctl, "-D", data, "-l", server_log, "-w", "start")
        with proxy_log.open("xb") as log, sp.Popen(
            [executable, "test.ini"], cwd=work, env=env, stdin=sp.DEVNULL,
            stdout=log, stderr=sp.STDOUT, creationflags=sp.CREATE_NO_WINDOW
        ) as pool:
            try:
                deadline = time.monotonic() + 15
                while b"process up:" not in proxy_log.read_bytes():
                    if pool.poll() is not None or time.monotonic() >= deadline:
                        raise RuntimeError("PgBouncer did not start")
                    time.sleep(0.1)
                verify(bindir, work, env, pg, ora, proxy)
            finally:
                if pool.poll() is None:
                    pool.terminate()
                pool.wait(timeout=10)
    finally:
        if (data / "postmaster.pid").exists():
            call(ctl, "-D", data, "-m", "fast", "-w", "stop")
        for log in (server_log, proxy_log):
            if log.exists():
                print(log.name, log.read_text(encoding="locale", errors="replace")[-2400:])


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("bindir", type=Path, help="IvorySQL bin directory")
    parser.add_argument("pgbouncer", type=Path, help="native pgbouncer.exe")
    opts = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=Path.cwd(), prefix="ivpool-") as tmp:
        run(opts.bindir.resolve(strict=True), opts.pgbouncer.resolve(strict=True), Path(tmp))
    print("PASS: Windows dual-mode pooling, shutdown and cleanup")
