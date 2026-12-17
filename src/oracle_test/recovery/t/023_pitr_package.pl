# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use Test::More;

my $primary = PostgreSQL::Test::Cluster->new('primary');
$primary->init(has_archiving => 1, allows_streaming => 1);
$primary->start;
$primary->backup('base');

my $package = q{
CREATE PACKAGE pitr_pkg AS
	FUNCTION revision RETURN integer;
END;
/
};
$primary->safe_psql('postgres', $package, connect_to_oraport => 1);
my $read_revision = 'SELECT pitr_pkg.revision() FROM dual';
for my $revision (1, 2)
{
	$primary->safe_psql('postgres', qq{
CREATE OR REPLACE PACKAGE BODY pitr_pkg AS
	FUNCTION revision RETURN integer IS
	BEGIN
		RETURN $revision;
	END;
END;
/
}, connect_to_oraport => 1);
	is($primary->safe_psql('postgres', $read_revision, connect_to_oraport => 1),
		$revision, "source runs package revision $revision");
	$primary->safe_psql('postgres',
		q{SELECT pg_create_restore_point('first_package_body')})
		if $revision == 1;
}

my $wal = $primary->safe_psql('postgres',
	'SELECT pg_walfile_name(pg_current_wal_lsn())');
$primary->safe_psql('postgres', 'SELECT pg_switch_wal()');
$primary->poll_query_until('postgres',
	"SELECT last_archived_wal >= '$wal' FROM pg_stat_archiver")
	or die 'timed out waiting for the package changes to be archived';
$primary->stop;

my $restored = PostgreSQL::Test::Cluster->new('restored');
$restored->init_from_backup($primary, 'base', has_restoring => 1, standby => 0);
$restored->append_conf('postgresql.conf', q{
recovery_target_name = 'first_package_body'
recovery_target_action = 'promote'
});
$restored->start;
$restored->poll_query_until('postgres', 'SELECT NOT pg_is_in_recovery()')
	or die 'recovery did not reach the named restore point';
is($restored->safe_psql('postgres', $read_revision, connect_to_oraport => 1),
	1, 'the restored specification resolves to the body at the recovery target');
$restored->stop;
done_testing();
