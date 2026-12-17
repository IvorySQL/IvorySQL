# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('invisible_dump');
$node->init(extra => [ '--dbmode', 'oracle' ]);
$node->start;

my $tempdir = PostgreSQL::Test::Utils::tempdir;
$node->safe_psql(
	'postgres', 'CREATE DATABASE invisible_source',
	connect_to_oraport => 1);
$node->safe_psql(
	'invisible_source',
	q{
	CREATE TABLE visibility_fixture (id integer, hidden text INVISIBLE,
									 displayed integer, later_hidden text);
	ALTER TABLE visibility_fixture MODIFY later_hidden INVISIBLE;
	INSERT INTO visibility_fixture (id, hidden, displayed, later_hidden)
	VALUES (1, 'stored at creation', 23, 'hidden after creation');
	},
	connect_to_oraport => 1);

for my $mode ('pg', 'oracle')
{
	my $source_port = $mode eq 'oracle' ? $node->oraport : $node->port;
	my $target = "invisible_$mode";
	my $archive = "$tempdir/$target.dump";
	$node->safe_psql('postgres', "CREATE DATABASE $target",
		connect_to_oraport => 1);

	$node->command_ok(
		[
			'pg_dump', '--no-sync', '-Fc', '-p', $source_port,
			'-t', 'public.visibility_fixture', '-f', $archive,
			'invisible_source'
		],
		"$mode listener can dump a table with invisible columns");
	$node->command_ok(
		[
			'pg_restore', '--exit-on-error', '-p', $node->oraport,
			'-d', $target, $archive
		],
		"$mode listener archive restores on the Oracle listener");

	is(
		$node->safe_psql(
			$target, 'SELECT * FROM visibility_fixture',
			connect_to_oraport => 1),
		'1|23',
		"$mode listener archive preserves wildcard column visibility");
	is(
		$node->safe_psql(
			$target, 'SELECT hidden, later_hidden FROM visibility_fixture',
			connect_to_oraport => 1),
		'stored at creation|hidden after creation',
		"$mode listener archive retains invisible column data");
}

$node->stop;
done_testing();
