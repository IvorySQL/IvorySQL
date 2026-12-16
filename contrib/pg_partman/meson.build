# Copyright (c) 2026, IvorySQL Global Development Team

pg_partman_version = '5.5.1'
pg_partman_dir = get_option('pg_partman_dir')
if not fs.is_absolute(pg_partman_dir)
  error('pg_partman_dir must be an absolute path to the unpacked pg_partman source')
endif

pg_partman_prepare = files('prepare_sql.py')
pg_partman_layout = run_command(
  python, pg_partman_prepare, 'list', pg_partman_dir, pg_partman_version,
  check: false,
)
if pg_partman_layout.returncode() != 0
  error(pg_partman_layout.stderr().strip())
endif

pg_partman_sql_files = []
pg_partman_updates = []
foreach sql : pg_partman_layout.stdout().strip().split('\n')
  if sql.startswith('sql/')
    pg_partman_sql_files += pg_partman_dir / sql
  else
    pg_partman_updates += pg_partman_dir / sql
  endif
endforeach

pg_partman_sql = custom_target('pg_partman_sql',
  input: pg_partman_sql_files,
  output: 'pg_partman--' + pg_partman_version + '.sql',
  command: [python, pg_partman_prepare, 'generate', '@OUTPUT@', '@INPUT@'],
  install: true,
  install_dir: contrib_data_dir,
)
contrib_targets += pg_partman_sql

install_data(pg_partman_dir / 'pg_partman.control', pg_partman_updates,
  kwargs: contrib_data_args,
)
install_data(pg_partman_dir / 'LICENSE.txt',
  install_dir: contrib_doc_dir / 'pg_partman',
)

pg_partman_bgw_sources = [pg_partman_dir / 'src/pg_partman_bgw.c']
if host_system == 'windows'
  pg_partman_bgw_sources += rc_lib_gen.process(win32ver_rc, extra_args: [
    '--NAME', 'pg_partman_bgw',
    '--FILEDESC', 'pg_partman_bgw - maintain partitions in the background',])
endif

pg_partman_bgw = shared_module('pg_partman_bgw',
  pg_partman_bgw_sources,
  kwargs: contrib_mod_args,
)
contrib_targets += pg_partman_bgw

tests += {
  'name': 'pg_partman',
  'sd': meson.current_source_dir(),
  'bd': meson.current_build_dir(),
  'tap': {
    'tests': ['t/001_partman.pl'],
  },
}
