# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('package_filter');
$node->init;
$node->start;
my $tempdir = PostgreSQL::Test::Utils::tempdir;
my $port = $node->oraport;

$node->safe_psql('postgres', 'CREATE DATABASE dst');
$node->safe_psql('postgres',
	q{CREATE PACKAGE keep_pkg AS FUNCTION get_value RETURN integer; END;},
	connect_to_oraport => 1);
$node->safe_psql('postgres', q{CREATE PACKAGE BODY keep_pkg AS
	FUNCTION get_value RETURN integer IS BEGIN RETURN 73; END;
	END;}, connect_to_oraport => 1);
$node->safe_psql('postgres', q{CREATE PACKAGE "Other Pkg" AS v integer; END;},
	connect_to_oraport => 1);
my $archive = "$tempdir/packages.dump";
$node->command_ok([ 'pg_dump', '-p', $port, '-Fc', '-n', 'public',
	'-f', $archive, 'postgres' ], 'archive both packages');
$node->command_ok([ 'pg_restore', '-p', $port, '-d', 'dst', '--exit-on-error',
	'--strict-names', '--package=keep_pkg', $archive ], 'restore the named package');
is($node->safe_psql('dst', 'SELECT keep_pkg.get_value()',
	connect_to_oraport => 1), '73', 'restored package body executes');
is($node->safe_psql('dst',
	q{SELECT count(*) FROM pg_catalog.pg_package WHERE pkgname = 'Other Pkg'}),
	'0', 'unselected package is absent');

append_to_file("$tempdir/filter", qq{include package "Other Pkg"\n});
$node->command_ok([ 'pg_restore', '-p', $port, '-d', 'dst', '--exit-on-error',
	'--strict-names', "--filter=$tempdir/filter", $archive ],
	'select a quoted package name using a filter file');
$node->command_fails_like([ 'pg_restore', '--list', '--strict-names',
	'--package=absent', $archive ], qr/package "absent" not found/,
	'strict archive listing diagnoses a missing package');

done_testing();
