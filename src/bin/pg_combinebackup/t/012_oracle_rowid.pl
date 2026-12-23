# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $primary = PostgreSQL::Test::Cluster->new('primary');
$primary->init(allows_streaming => 1, extra => ['-m', 'oracle']);
$primary->append_conf('postgresql.conf', 'summarize_wal = on');
$primary->start;

sub oracle_connection
{
	my ($node) = @_;
	my $port = $node->safe_psql('postgres', 'SHOW ivorysql.port');
	return $node->connstr('postgres') . " port=$port";
}

my $source = oracle_connection($primary);
$primary->safe_psql('postgres', q{
	CREATE TABLE addresses (id int PRIMARY KEY, label text) WITH ROWID;
	INSERT INTO addresses VALUES (1, 'first'), (2, 'second');
}, connstr => $source);
my $identity = $primary->safe_psql('postgres',
	'SELECT rowid FROM addresses WHERE id = 1', connstr => $source);
$primary->backup('full');

$primary->safe_psql('postgres', q{
	UPDATE addresses SET label = 'changed' WHERE id = 1;
	DELETE FROM addresses WHERE id = 2;
	INSERT INTO addresses VALUES (3, 'third');
}, connstr => $source);
my $snapshot = 'SELECT id, label, rowid FROM addresses ORDER BY id';
my $expected = $primary->safe_psql('postgres', $snapshot, connstr => $source);
my $last_number = $primary->safe_psql('postgres',
	'SELECT max((rowid).rowno) FROM addresses', connstr => $source);
my $manifest = $primary->backup_dir . '/full/backup_manifest';
$primary->backup('incremental',
	backup_options => ['--incremental', $manifest]);
$primary->stop;

my $restored = PostgreSQL::Test::Cluster->new('restored');
$restored->init_from_backup($primary, 'incremental',
	combine_with_prior => ['full']);
$restored->start;
my $recovered = oracle_connection($restored);
is($restored->safe_psql('postgres', $snapshot, connstr => $recovered),
	$expected, 'combined backup restores row changes and their ROWIDs');
is($restored->safe_psql('postgres',
	"SELECT label FROM addresses WHERE rowid = '$identity'::rowid",
	connstr => $recovered),
	'changed', 'ROWID from the full backup still addresses the updated row');
my $new_number = $restored->safe_psql('postgres',
	q{INSERT INTO addresses VALUES (4, 'after recovery') RETURNING (rowid).rowno},
	connstr => $recovered);
cmp_ok($new_number, '>', $last_number,
	'recovered allocator advances past restored ROWIDs');

done_testing();
