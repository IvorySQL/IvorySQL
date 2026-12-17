# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('parallel_names');
$node->init;
$node->start;
my $port = $node->oraport;
my $tmp = PostgreSQL::Test::Utils::tempdir;

$node->safe_psql('postgres', q{
	SET ivorysql.identifier_case_switch = normal;
	CREATE SCHEMA dump_names;
	CREATE TABLE dump_names."UPPER_NAME" (i int);
	INSERT INTO dump_names."UPPER_NAME" VALUES (719);
}, connect_to_oraport => 1);

{
	local $ENV{PGOPTIONS} = '-c ivorysql.identifier_case_switch=interchange';
	$node->command_ok(
		[ 'pg_dump', '-p', $port, '-Fd', '-j2', '-n', 'dump_names',
		  '--file', "$tmp/archive", 'postgres' ],
		'the worker can read an uppercase quoted table');
}
$node->command_ok(
	[ 'pg_restore', '--data-only', '--file', "$tmp/data", "$tmp/archive" ],
	'extract the parallel archive data');
like(slurp_file("$tmp/data"), qr/^719$/m, 'the archive contains the table row');

done_testing();
