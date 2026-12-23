
# Copyright (c) 2021-2026, PostgreSQL Global Development Group

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

program_help_ok('pg_isready');
program_version_ok('pg_isready');
program_options_handling_ok('pg_isready');

my $node = PostgreSQL::Test::Cluster->new('main');
$node->init;

$node->command_fails(['pg_isready'], 'fails with no server running');

$node->start;

$node->command_ok(
	[
		'pg_isready',
		'--timeout' => $PostgreSQL::Test::Utils::timeout_default,
	],
	'succeeds with server running');

my $oracle_default = $node->safe_psql('postgres',
	q{SELECT boot_val FROM pg_settings WHERE name = 'ivorysql.port'});
{
	local $ENV{PGPORT};
	delete $ENV{PGPORT};
	# An invalid sslmode reports the resolved port without contacting a server.
	command_checks_all(
		[ 'pg_isready', '-m', 'oracle', '-d', 'sslmode=invalid' ],
		3, [qr/:$oracle_default - no attempt/], [],
		'Oracle mode uses the compiled Oracle port');
}
$node->command_ok([ 'pg_isready', '--mode=oracle' ],
	'PGPORT overrides the mode default');
$node->command_ok([ 'pg_isready', '--mode=oracle', '-p', $node->port ],
	'an explicit port overrides the mode default');
command_checks_all([ 'pg_isready', '--mode=invalid' ],
	3, [], [qr/unrecognized database mode/], 'invalid mode makes no attempt');

done_testing();
