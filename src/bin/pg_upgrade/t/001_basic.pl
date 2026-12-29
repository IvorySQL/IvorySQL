# Copyright (c) 2022-2026, PostgreSQL Global Development Group

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Utils;
use Test::More;

foreach my $jobs ('0', '-2', '3.5', '2workers', '2147483648')
{
	command_fails_like(
		['pg_upgrade', "--jobs=$jobs"],
		qr/--jobs/,
		"reject invalid job count $jobs");
}

if ($windows_os)
{
	command_fails_like(
		['pg_upgrade', '-j', '65'],
		qr/--jobs/,
		'reject more than 64 concurrent upgrade jobs on Windows');
}

program_help_ok('pg_upgrade');
program_version_ok('pg_upgrade');
program_options_handling_ok('pg_upgrade');

done_testing();
