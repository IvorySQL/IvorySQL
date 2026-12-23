# Portions Copyright (c) 2026, IvorySQL Global Development Team

# Reuse the contrib suites that GNU Make runs with ORA_REGRESS.
ora_btree_tests = [
  'init', 'number', 'varchar2', 'binary_float', 'binary_double',
  'date', 'timestamp', 'timestamptz', 'timestampltz',
]
foreach extension, extra_tests : {'ora_btree_gin': [], 'ora_btree_gist': ['yminterval', 'dsinterval']}
  extension_srcdir = meson.project_source_root() / 'contrib' / extension
  tests += {
    'name': extension,
    'sd': meson.current_source_dir(),
    'bd': meson.project_build_root() / 'contrib' / extension,
    # The SQL scripts open their data fixtures relative to psql's directory.
    'workdir': extension_srcdir,
    'regress': {
      'inputdir': extension_srcdir,
      'expecteddir': extension_srcdir,
      'sql': ora_btree_tests + extra_tests,
    },
  }
endforeach
