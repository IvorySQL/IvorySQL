# Copyright (c) 2026, IvorySQL Global Development Team

tests += {
  'name': 'pg_dump',
  'sd': meson.current_source_dir(),
  'bd': meson.project_build_root() / 'src/bin/pg_dump',
  'tap': {
    'tests': [
      '../../bin/pg_dump/t/oracle/001_pg_dump_ora_specific.pl',
      '../../bin/pg_dump/t/oracle/002_force_view.pl',
      '../../bin/pg_dump/t/oracle/002_ref_type_dump.pl',
      '../../bin/pg_dump/t/oracle/003_ref_safety.pl',
      '../../bin/pg_dump/t/oracle/003_rowid_index.pl',
      '../../bin/pg_dump/t/oracle/004_rowid_restore.pl',
    ],
  },
}
