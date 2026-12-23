pg_track_settings_files = [
  'pg_track_settings.control',
  'pg_track_settings--1.0.0.sql',
  'pg_track_settings--1.0.0--1.0.1.sql',
  'pg_track_settings--1.0.1.sql',
  'pg_track_settings--1.0.1--1.1.0.sql',
  'pg_track_settings--1.1.0.sql',
  'pg_track_settings--2.0.0.sql',
  'pg_track_settings--2.0.0--2.0.1.sql',
  'pg_track_settings--2.0.1.sql',
  'pg_track_settings--2.0.1--2.1.0.sql',
  'pg_track_settings--2.1.0.sql',
  'pg_track_settings--2.1.0--2.1.2.sql',
  'pg_track_settings--2.1.2.sql',
]

pg_track_settings_fs = import('fs')
foreach pg_track_settings_file : pg_track_settings_files
  if not pg_track_settings_fs.is_file(pg_track_settings_file)
    error(pg_track_settings_file + ' is missing. See contrib/pg_track_settings/README.md for source setup.')
  endif
endforeach

install_data(pg_track_settings_files, kwargs: contrib_data_args)
