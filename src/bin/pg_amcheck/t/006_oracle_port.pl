# Copyright (c) 2026, IvorySQL Global Development Team

# Run pg_amcheck through the Oracle port.  It quotes the schema of the amcheck
# functions, which the Oracle grammar must not change to upper case.
use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('main');
$node->init(extra => [ '-m', 'oracle', '-C', 'interchange' ]);
$node->start;
my $oraport = $node->safe_psql('postgres', 'SHOW ivorysql.port');

$node->safe_psql(
	'postgres', q{
	CREATE EXTENSION amcheck;
	CREATE TABLE tab (a int PRIMARY KEY);
	INSERT INTO tab SELECT generate_series(1, 100);
});

$node->command_checks_all(
	[ 'pg_amcheck', '--port' => $oraport, 'postgres' ],
	0, [qr/^$/], [qr/^$/], 'no corruption is reported for a healthy database');

$node->stop;
done_testing();
