# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use Test::More;

my $primary = PostgreSQL::Test::Cluster->new('primary');
$primary->init(allows_streaming => 1);
$primary->start;
$primary->backup('base');

my $standby = PostgreSQL::Test::Cluster->new('standby');
$standby->init_from_backup($primary, 'base', has_streaming => 1);
$standby->start;

# Both the ROWID sequence and its owning table must be created by WAL
# replay, rather than copied from the base backup.
$primary->safe_psql('postgres', q{
	CREATE TABLE numbered (k int PRIMARY KEY) WITH ROWID;
	INSERT INTO numbered SELECT generate_series(1, 25);
}, connect_to_oraport => 1);
my $mapping = 'SELECT k, (rowid).rowno FROM numbered WHERE k <= 25 ORDER BY k';
my $original = $primary->safe_psql('postgres', $mapping, connect_to_oraport => 1);
$primary->wait_for_replay_catchup($standby);
is($standby->safe_psql('postgres', $mapping, connect_to_oraport => 1),
	$original, 'replayed rows retain their original ROWIDs on standby');

$primary->stop;
$standby->promote;
$standby->safe_psql('postgres',
	'INSERT INTO numbered SELECT generate_series(26, 70)',
	connect_to_oraport => 1);
is($standby->safe_psql('postgres', $mapping, connect_to_oraport => 1),
	$original, 'promotion preserves existing ROWIDs');
is($standby->safe_psql('postgres',
		'SELECT count(*), count(DISTINCT (rowid).rowno) FROM numbered',
		connect_to_oraport => 1),
	'70|70', 'the promoted node allocates distinct ROWIDs across cache refills');
$standby->stop;
done_testing();
