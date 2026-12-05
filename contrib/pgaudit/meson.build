pgaudit_version = '19.0'
pgaudit_sql = 'pgaudit--' + pgaudit_version + '.sql'
pgaudit_fs = import('fs')
foreach pgaudit_input : ['pgaudit.c', 'pgaudit.control', pgaudit_sql]
  if not pgaudit_fs.is_file(pgaudit_input)
    error(pgaudit_input + ' is missing. See contrib/pgaudit/README.md for source setup.')
  endif
endforeach

pgaudit_sources = files('pgaudit.c')
if host_system == 'windows'
  pgaudit_sources += rc_lib_gen.process(win32ver_rc, extra_args: [
    '--NAME', 'pgaudit',
    '--FILEDESC', 'pgAudit - An audit logging extension for PostgreSQL',])
endif

pgaudit = shared_module('pgaudit',
  pgaudit_sources,
  kwargs: contrib_mod_args + {
    'c_args': contrib_mod_args.get('c_args', []) + ['-DPGAUDIT_VERSION="' + pgaudit_version + '"'],
  },
)
contrib_targets += pgaudit

install_data('pgaudit.control', pgaudit_sql, kwargs: contrib_data_args)
