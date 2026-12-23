# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

sub query_value
{
	my ($node, $sql) = @_;
	my $result = $node->safe_psql('postgres', $sql);

	# The Windows client can leave a carriage return after chomp.
	$result =~ s/\r\z//;
	return $result;
}

my $node = PostgreSQL::Test::Cluster->new('pg_partman');
$node->init;
$node->start;

$node->safe_psql('postgres', q{
    CREATE ROLE partman_worker LOGIN;
    GRANT CREATE ON DATABASE postgres TO partman_worker;
    CREATE SCHEMA partman AUTHORIZATION partman_worker;
    CREATE SCHEMA app AUTHORIZATION partman_worker;

    SET ROLE partman_worker;
    CREATE EXTENSION pg_partman SCHEMA partman;
    CREATE TABLE app.events (id bigint NOT NULL) PARTITION BY RANGE (id);
});

is(query_value($node, q{
    SELECT extversion FROM pg_extension WHERE extname = 'pg_partman';
}), '5.5.1', 'installed the expected extension version');

is(query_value($node, q{
    SELECT path FROM pg_extension_update_paths('pg_partman')
      WHERE source = '5.5.0' AND target = '5.5.1';
}), '5.5.0--5.5.1', 'installed the upgrade path');

is(query_value($node, q{
    SET ROLE partman_worker;
    SELECT partman.create_partition('app.events', 'id', '10', p_premake => 1,
       p_start_partition => '0', p_default_table => false, p_jobmon => false);
}), 't', 'registered an integer partition set');

is(query_value($node, q{
    SET ROLE partman_worker;
    INSERT INTO app.events VALUES (19) RETURNING tableoid::regclass;
}), 'app.events_p10', 'routed a row into an initial partition');

is(query_value($node, q{
    SELECT to_regclass('app.events_p20') IS NULL;
}), 't', 'the next partition is absent before maintenance');

# CALL needs to be a top-level statement so the procedure can commit.
$node->safe_psql('postgres', q{
    SET ROLE partman_worker;
    CALL partman.run_maintenance_proc(p_jobmon => false);
});
is(query_value($node, q{
    SET ROLE partman_worker;
    INSERT INTO app.events VALUES (29) RETURNING tableoid::regclass;
}), 'app.events_p20', 'manual maintenance created the next partition');

is(query_value($node, q{
    SELECT to_regclass('app.events_p30') IS NULL;
}), 't', 'the following partition is absent before the worker starts');

$node->append_conf('postgresql.conf', q{
    shared_preload_libraries = 'pg_partman_bgw'
    pg_partman_bgw.dbname = 'postgres'
    pg_partman_bgw.role = 'partman_worker'
    pg_partman_bgw.interval = 1
    pg_partman_bgw.jobmon = 'off'
});
$node->restart;

# Match the native client's line ending when polling for automatic maintenance.
my $true = $node->safe_psql('postgres', 'SELECT true;');
ok($node->poll_query_until('postgres', q{
    SELECT to_regclass('app.events_p30') IS NOT NULL;
}, $true), 'background maintenance created a partition');
is(query_value($node, q{
    SET ROLE partman_worker;
    INSERT INTO app.events VALUES (39) RETURNING tableoid::regclass;
}), 'app.events_p30', 'routed a row into the partition created by the worker');

$node->stop;
done_testing();
