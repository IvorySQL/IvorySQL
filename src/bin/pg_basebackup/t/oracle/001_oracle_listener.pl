# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $primary = PostgreSQL::Test::Cluster->new('oracle_backup_primary');
$primary->init(allows_streaming => 1);
$primary->start;
$primary->safe_psql(
	'postgres',
	q{
	CREATE TABLE oracle_backup_payload (id integer, payload varchar2(40));
	INSERT INTO oracle_backup_payload VALUES (1, q'[it's in the base backup]');
	},
	connect_to_oraport => 1);

# Exercise both the base backup and WAL stream over the Oracle listener.
$primary->backup('oracle_listener',
	backup_options => [ '--port', $primary->oraport, '--wal-method=stream' ]);

my $standby = PostgreSQL::Test::Cluster->new('oracle_backup_standby');
$standby->init_from_backup($primary, 'oracle_listener', has_streaming => 1);
$standby->start;
$primary->wait_for_catchup($standby);

is(
	$standby->safe_psql('postgres', 'SHOW ivorysql.compatible_mode',
		connect_to_oraport => 1),
	'oracle',
	'the restored standby accepts Oracle connections');
is(
	$standby->safe_psql(
		'postgres',
		'SELECT payload FROM oracle_backup_payload WHERE id = 1',
		connect_to_oraport => 1),
	"it's in the base backup",
	'Oracle table data survives the streamed backup');
is($standby->safe_psql('postgres', 'SHOW ivorysql.compatible_mode'),
	'pg', 'the restored standby also accepts PostgreSQL connections');

$primary->safe_psql(
	'postgres',
	q{INSERT INTO oracle_backup_payload VALUES (2, q'[it's from WAL]')},
	connect_to_oraport => 1);
$primary->wait_for_catchup($standby);
is(
	$standby->safe_psql(
		'postgres',
		'SELECT payload FROM oracle_backup_payload WHERE id = 2',
		connect_to_oraport => 1),
	"it's from WAL",
	'the restored standby replays subsequent Oracle writes');

$standby->stop;
$primary->stop;
done_testing();
