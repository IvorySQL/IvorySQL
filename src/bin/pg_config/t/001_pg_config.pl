
# Copyright (c) 2021-2026, PostgreSQL Global Development Group

use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Utils;
use Test::More;

program_help_ok('pg_config');
program_version_ok('pg_config');
program_options_handling_ok('pg_config');
command_like([ 'pg_config', '--bindir' ], qr/bin/, 'pg_config single option')
  ;    # XXX might be wrong
command_like([ 'pg_config', '--bindir', '--libdir' ],
	qr/bin.*\n.*lib/, 'pg_config two options');
command_like([ 'pg_config', '--libdir', '--bindir' ],
	qr/lib.*\n.*bin/, 'pg_config two options different order');
command_like(['pg_config'], qr/.*\n.*\n.*/,
	'pg_config without options prints many lines');
command_like([ 'pg_config', '--version', '--ivorysql-version' ],
	qr/^PostgreSQL [^\n]+\nIvorySQL \d+\.\d+/,
	'can request both core and distribution versions in order');
command_like(['pg_config'], qr/^IVORYSQL_VERSION = IvorySQL \d+\.\d+/m,
	'configuration listing includes the IvorySQL release');

done_testing();
