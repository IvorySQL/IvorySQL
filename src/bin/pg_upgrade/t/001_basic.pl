# Copyright (c) 2022-2026, PostgreSQL Global Development Group

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Utils;
use Test::More;

program_help_ok('pg_upgrade');
program_version_ok('pg_upgrade');
program_options_handling_ok('pg_upgrade');

foreach my $option (qw(--old-port --new-port --old-oraport --new-oraport))
{
	command_fails_like(
		[ 'pg_upgrade', $option, '65537' ],
		qr/\Q$option\E must be in range 1\.\.65535/,
		"$option rejects ports that would wrap to 1");
	command_fails_like(
		[ 'pg_upgrade', $option, '5432abc' ],
		qr/invalid value "5432abc"/,
		"$option rejects trailing characters");
}

{
	local $ENV{ORAPORTNEW} = '-1';
	command_fails_like([ 'pg_upgrade', '--check' ],
		qr/ORAPORTNEW must be in range/, 'validate environment defaults');
	local $ENV{PGPORTOLD} = 'bad';
	command_fails_like([ 'pg_upgrade', '--old-port', '65535' ],
		qr/ORAPORTNEW must be in range/,
		'an explicit port overrides an invalid environment default');
}

done_testing();
