# The upstream release ships ready-to-install SQL. Keep it outside the tree.
pg_profile_dir = get_option('pg_profile_dir')
if not fs.is_absolute(pg_profile_dir)
  error('pg_profile_dir must be an absolute path to the unpacked pg_profile 4.16 release')
endif

install_data(
  pg_profile_dir / 'pg_profile.control',
  pg_profile_dir / 'pg_profile--4.16.sql',
  pg_profile_dir / 'pg_profile--4.15--4.16.sql',
  kwargs: contrib_data_args,
)
