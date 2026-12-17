# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('oracle_echo');
$node->init(extra => ['-m', 'oracle']);
$node->start;

my $ora_port = $node->safe_psql('postgres', 'SHOW ivorysql.port');
my $ora_connstr = $node->connstr('postgres') . " port=$ora_port";
my $tempdir = PostgreSQL::Test::Utils::tempdir;
my $script = "$tempdir/echo.sql";
my $invalid_script = "$tempdir/invalid.sql";
my @psql = ('psql', '-XAtq', '-v', 'ON_ERROR_STOP=1');

append_to_file($script, <<'SQL');
select 101;
SET ECHO ON
select 102;
set echo off;
select 103;
\if false
SET ECHO ON
\endif
select 104;
SQL

$node->command_checks_all(
	[@psql, '-d', $ora_connstr, '-f', $script],
	0,
	[qr/\A101\r?\nselect 102;\r?\n102\r?\nset echo off;\r?\n103\r?\n104\r?\n\z/],
	[qr/\A\z/], 'Oracle scripts can turn echo on and off');

$node->command_like(
	[@psql, '-d', $ora_connstr, '-a', '-f', $script],
	qr/^select 103;\r?$/m, 'SET ECHO OFF leaves native --echo-all enabled');

is($node->safe_psql('postgres', "SET ECHO ON\nselect 105;\n",
		connstr => $ora_connstr),
	'105', 'SET ECHO does not echo commands read from standard input');

append_to_file($invalid_script, "SET ECHO MAYBE;\n");
$node->command_fails_like(
	[@psql, '-d', $ora_connstr, '-f', $invalid_script],
	qr/Usage: SET ECHO \[=\] \{ON \| OFF\}/,
	'Oracle scripts reject an invalid SET ECHO value');

$node->command_fails_like(
	[@psql, '-d', $node->connstr('postgres'), '-f', $invalid_script],
	qr/(?:syntax error|unrecognized configuration parameter)/,
	'PG-mode scripts still send SET ECHO to the server');

$node->stop;
done_testing();
