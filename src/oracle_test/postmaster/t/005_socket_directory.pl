# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

plan skip_all => 'test requires Unix sockets' unless $use_unix_sockets;

my $node = PostgreSQL::Test::Cluster->new('sockets');
my $pgdir = PostgreSQL::Test::Utils::tempdir_short();
my $oradir = PostgreSQL::Test::Utils::tempdir_short();
$node->init;
$node->append_conf('postgresql.conf',
	"unix_socket_directories = '$pgdir,$oradir'");

# Make each listener able to bind in exactly one directory.
mkdir "$pgdir/.s.PGSQL." . $node->oraport or die $!;
mkdir "$oradir/.s.PGSQL." . $node->port or die $!;
$node->start;

# pg_upgrade --check reads these fields together to reach a live cluster.
my @lines = split /\n/, slurp_file($node->data_dir . '/postmaster.pid');
is($lines[3], $node->port, 'postmaster.pid records the PostgreSQL port');
is($lines[4], $pgdir, 'postmaster.pid records the corresponding directory');
$node->connect_ok("host=$lines[4] port=$lines[3] dbname=postgres",
	'can connect using the published endpoint');
$node->stop;

done_testing();
