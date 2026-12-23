# Copyright (c) 2026, IvorySQL Global Development Team

# Run the scripts through the Oracle port, with pairs of objects whose names
# differ only in case.  Each script must work on the object that it was given.
use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('main');
$node->init(extra => [ '-m', 'oracle', '-C', 'interchange' ]);
$node->start;
my $oraport = $node->safe_psql('postgres', 'SHOW ivorysql.port');

sub names
{
	my ($catalog, $column) = @_;
	return $node->safe_psql('postgres',
		"SELECT string_agg($column, ' ' ORDER BY $column COLLATE \"C\")
		 FROM $catalog WHERE $column ILIKE 'case_%'");
}

$node->safe_psql('postgres', 'CREATE DATABASE case_db');
$node->command_ok([ 'createdb', '--port' => $oraport, 'CASE_DB' ],
	'createdb with an upper-case name');
is(names('pg_database', 'datname'),
	'CASE_DB case_db', 'createdb keeps the case of the name');
$node->command_ok([ 'dropdb', '--port' => $oraport, 'CASE_DB' ],
	'dropdb with an upper-case name');
is(names('pg_database', 'datname'),
	'case_db', 'dropdb drops the named database');

$node->safe_psql('postgres', 'CREATE ROLE case_role');
$node->command_ok([ 'createuser', '--port' => $oraport, 'CASE_ROLE' ],
	'createuser with an upper-case name');
is(names('pg_roles', 'rolname'),
	'CASE_ROLE case_role', 'createuser keeps the case of the name');
$node->command_ok([ 'dropuser', '--port' => $oraport, 'CASE_ROLE' ],
	'dropuser with an upper-case name');
is(names('pg_roles', 'rolname'),
	'case_role', 'dropuser drops the named role');

$node->safe_psql(
	'postgres', q{
	CREATE TABLE case_tab (a int CONSTRAINT case_pkey PRIMARY KEY);
	CREATE TABLE "CASE_TAB" ("A" int CONSTRAINT "CASE_PKEY" PRIMARY KEY);
	ALTER TABLE case_tab CLUSTER ON case_pkey;
	ALTER TABLE "CASE_TAB" CLUSTER ON "CASE_PKEY";
	INSERT INTO case_tab VALUES (1);
	INSERT INTO "CASE_TAB" VALUES (1), (2);
});

# Return which of the given relations changed their storage in a command.
sub rewritten
{
	my ($relations, @cmd) = @_;
	my $query = "SELECT relname, pg_relation_filenode(oid) FROM pg_class
		WHERE relname IN ($relations)";
	my %before = map { split /\|/ } split /\n/,
	  $node->safe_psql('postgres', $query);
	$node->command_ok(\@cmd, "@cmd[0, 3 .. $#cmd]");
	my %after = map { split /\|/ } split /\n/,
	  $node->safe_psql('postgres', $query);
	return join ' ', grep { $before{$_} ne $after{$_} } sort keys %after;
}

my $indexes = q{'case_pkey', 'CASE_PKEY'};
my $tables = q{'case_tab', 'CASE_TAB'};
is( rewritten(
		$indexes, 'reindexdb',
		'--port' => $oraport,
		'--table' => '"CASE_TAB"',
		'postgres'),
	'CASE_PKEY',
	'reindexdb rebuilds the index of the named table');
is( rewritten(
		$indexes, 'reindexdb',
		'--port' => $oraport,
		'--jobs' => '2',
		'--schema' => 'public',
		'postgres'),
	'CASE_PKEY case_pkey',
	'reindexdb rebuilds every index in the schema');
is( rewritten(
		$tables, 'clusterdb',
		'--port' => $oraport,
		'--table' => '"CASE_TAB"',
		'postgres'),
	'CASE_TAB',
	'clusterdb rewrites the named table');

$node->command_ok(
	[
		'vacuumdb',
		'--port' => $oraport,
		'--analyze-only',
		'--table' => '"CASE_TAB"',
		'postgres'
	],
	'vacuumdb with a quoted table name');
is( $node->safe_psql(
		'postgres',
		"SELECT relname, reltuples FROM pg_class
		 WHERE relname = 'CASE_TAB'"),
	'CASE_TAB|2',
	'vacuumdb analyzes the named table');

$node->stop;
done_testing();
