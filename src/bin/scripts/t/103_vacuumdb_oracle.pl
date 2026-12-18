# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('main');
$node->init(extra => ['-m', 'oracle']);
$node->start;
my $port = $node->safe_psql('postgres', 'SHOW ivorysql.port');

# MAP is reserved in the Oracle parser and is an ordinary PostgreSQL identifier.
$node->safe_psql('postgres', q{
	CREATE SCHEMA "map";
	CREATE TABLE "map".readings (v integer);
	INSERT INTO "map".readings VALUES (1), (2);
});
$node->command_ok(
	['vacuumdb', '-p', $port, '-d', 'postgres', '-Z', '-n', 'map'],
	'vacuumdb analyzes an Oracle schema named after a reserved word');
is($node->safe_psql('postgres', q{
	SELECT reltuples FROM pg_class WHERE oid = '"map".readings'::regclass
}), '2', 'statistics were updated for the requested table');

done_testing();
