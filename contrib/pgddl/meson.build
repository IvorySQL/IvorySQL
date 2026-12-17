pgddl_src = get_option('pgddl_source')
if not fs.is_absolute(pgddl_src)
  error('pgddl_source must be an absolute path to the pgddl 0.32 source directory')
endif

ddlx_control = pgddl_src / 'ddlx.control'
if import('keyval').load(ddlx_control).get('default_version') != '0.32'
  error('Expected pgddl 0.32 in pgddl_source')
endif

custom_target('ddlx-sql',
  input: [pgddl_src / 'ddlx.sql', pgddl_src / 'bin/pgsqlpp'],
  output: 'ddlx--0.32.sql',
  command: [perl, '@INPUT1@', '@INPUT0@'],
  env: {'VERSION': pg_version_major.to_string()},
  capture: true,
  install: true,
  install_dir: dir_data_extension,
)
install_data(ddlx_control, install_dir: dir_data_extension)
