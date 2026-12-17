# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('listener');
$node->init;
$node->start;
my $oldport = $node->oraport;
my $newport = PostgreSQL::Test::Cluster::get_free_port();
my $mode = 'SHOW ivorysql.compatible_mode';
my $settings = q{FROM pg_settings WHERE name = 'ivorysql.port'};

$node->safe_psql('postgres', "ALTER SYSTEM SET ivorysql.port = $newport");
$node->reload;
ok($node->poll_query_until('postgres', "SELECT pending_restart $settings"),
	'server reports that the Oracle port change needs a restart');
is($node->safe_psql('postgres', "SELECT setting $settings"), $oldport,
	'reload retains the active port');
is($node->safe_psql('postgres', $mode, connect_to_oraport => 1), 'oracle',
	'the original Oracle listener still serves sessions');

$node->restart;
is($node->safe_psql('postgres', "SELECT setting, pending_restart $settings"),
	"$newport|f", 'restart activates the new port and clears the pending flag');
is($node->safe_psql('postgres', $mode,
		connstr => $node->connstr('postgres') . " port=$newport"),
	'oracle', 'the replacement listener selects Oracle compatibility');
is($node->safe_psql('postgres', $mode), 'pg',
	'the PostgreSQL listener continues to select its original dialect');
command_exit_is([ 'pg_isready', '-h', $node->host, '-p', $oldport ], 2,
	'old Oracle listener no longer accepts connections');
$node->stop;

done_testing();
