# Copyright (c) 2022-2026, PostgreSQL Global Development Group

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Utils;
use Test::More;

program_help_ok('pg_upgrade');
program_version_ok('pg_upgrade');
program_options_handling_ok('pg_upgrade');

foreach my $option (qw(old-port new-port old-oraport new-oraport))
{
	foreach my $value ('-1', '65537', '1521junk')
	{
		command_fails_like(
			['pg_upgrade', "--$option=$value"],
			qr/--$option/,
			"reject invalid $option value $value");
	}
}

done_testing();
