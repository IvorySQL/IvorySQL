pgtt_fs = import('fs')
foreach pgtt_input : ['pgtt.c', 'pgtt.control']
  if not pgtt_fs.is_file(pgtt_input)
    error(pgtt_input + ' is missing. See contrib/pgtt/README.md for source setup.')
  endif
endforeach

pgtt_sources = files('pgtt.c')

if host_system == 'windows'
  pgtt_sources += rc_lib_gen.process(win32ver_rc, extra_args: [
    '--NAME', 'pgtt',
    '--FILEDESC', 'pgtt - global temporary tables',])
endif

pgtt = shared_module('pgtt',
  pgtt_sources,
  kwargs: contrib_mod_args + {
    'dependencies': contrib_mod_args['dependencies'] + [libpq],
  },
)
contrib_targets += pgtt

install_data(
  'pgtt.control',
  'sql/pgtt--2.0.0.sql',
  'sql/pgtt--2.1.0.sql',
  'sql/pgtt--2.10.0.sql',
  'sql/pgtt--2.2.0.sql',
  'sql/pgtt--2.3.0.sql',
  'sql/pgtt--2.4.0.sql',
  'sql/pgtt--2.5.0.sql',
  'sql/pgtt--2.6.0.sql',
  'sql/pgtt--2.7.0.sql',
  'sql/pgtt--2.8.0.sql',
  'sql/pgtt--2.9.0.sql',
  'sql/pgtt--3.0.0.sql',
  'sql/pgtt--3.1.0.sql',
  'sql/pgtt--3.2.0.sql',
  'sql/pgtt--4.0.0.sql',
  'sql/pgtt--4.1.0.sql',
  'sql/pgtt--4.2.0.sql',
  'sql/pgtt--4.3.0.sql',
  'sql/pgtt--4.4.0.sql',
  'sql/pgtt--4.5.0.sql',
  'updates/pgtt--2.0.0--2.1.0.sql',
  'updates/pgtt--2.1.0--2.2.0.sql',
  'updates/pgtt--2.10.0--3.0.0.sql',
  'updates/pgtt--2.2.0--2.3.0.sql',
  'updates/pgtt--2.3.0--2.4.0.sql',
  'updates/pgtt--2.4.0--2.5.0.sql',
  'updates/pgtt--2.5.0--2.6.0.sql',
  'updates/pgtt--2.6.0--2.7.0.sql',
  'updates/pgtt--2.7.0--2.8.0.sql',
  'updates/pgtt--2.8.0--2.9.0.sql',
  'updates/pgtt--2.9.0--2.10.0.sql',
  'updates/pgtt--3.0.0--3.1.0.sql',
  'updates/pgtt--3.1.0--3.2.0.sql',
  'updates/pgtt--3.2.0--4.0.0.sql',
  'updates/pgtt--4.0.0--4.1.0.sql',
  'updates/pgtt--4.1.0--4.2.0.sql',
  'updates/pgtt--4.2.0--4.3.0.sql',
  'updates/pgtt--4.3.0--4.4.0.sql',
  'updates/pgtt--4.4.0--4.5.0.sql',
  kwargs: contrib_data_args,
)
