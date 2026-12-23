# Copyright (c) 2026, IvorySQL Global Development Team

# Run vacuumlo through the Oracle port.  Every reference to a large object must
# be found, even if another table's name differs only in case.
use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('main');
$node->init(extra => [ '-m', 'oracle', '-C', 'interchange' ]);
$node->start;
my $oraport = $node->safe_psql('postgres', 'SHOW ivorysql.port');

# "S"."IMG"("DATA") has the names of s.img(data) in the opposite case, but its
# values are not references.
$node->safe_psql(
	'postgres', q{
	CREATE SCHEMA s;
	CREATE SCHEMA "S";
	CREATE TABLE s.img (data oid);
	CREATE TABLE "S"."IMG" ("DATA" int);
	INSERT INTO s.img VALUES (lo_from_bytea(5001, 'used'));
	INSERT INTO "S"."IMG" VALUES (1);
	SELECT lo_from_bytea(5002, 'orphan');
});
$node->command_ok([ 'vacuumlo', '--port' => $oraport, 'postgres' ],
	'vacuumlo with table names that differ only in case');
is( $node->safe_psql(
		'postgres', 'SELECT oid FROM pg_largeobject_metadata ORDER BY oid'),
	'5001', 'only the orphaned large object is removed');

$node->safe_psql(
	'postgres', q{
	CREATE TABLE tab (lo oid);
	INSERT INTO tab VALUES (lo_from_bytea(5003, 'used'));
	SELECT lo_from_bytea(5004, 'orphan');
});
$node->command_ok([ 'vacuumlo', '--port' => $oraport, 'postgres' ],
	'vacuumlo with a table in the public schema');
is( $node->safe_psql(
		'postgres', 'SELECT oid FROM pg_largeobject_metadata ORDER BY oid'),
	"5001\n5003", 'only the orphaned large object is removed');

$node->stop;
done_testing();
