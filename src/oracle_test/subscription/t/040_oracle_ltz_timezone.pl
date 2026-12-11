# Copyright (c) 2026, IvorySQL Global Development Team

# TIMESTAMP WITH LOCAL TIME ZONE values are printed in the session time zone
# without any offset.  Logical replication in text mode must therefore send
# them in a time zone that the subscriber reads back the same way, or every
# value silently moves by the difference between the publisher's and the
# subscriber's time zones (and values in a repeated daylight-saving hour move
# by an hour even when both sides use the same zone).

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node_publisher = PostgreSQL::Test::Cluster->new('publisher');
$node_publisher->init(allows_streaming => 'logical');
$node_publisher->append_conf('postgresql.conf', "timezone = 'Asia/Shanghai'");
$node_publisher->start;

my $node_subscriber = PostgreSQL::Test::Cluster->new('subscriber');
$node_subscriber->init;
$node_subscriber->append_conf('postgresql.conf', "timezone = 'America/New_York'");
$node_subscriber->start;

# The domain check runs on the subscriber and must see the subscriber's own
# time zone, not the one used to read the incoming value.
my $ddl = q{
CREATE DOMAIN ltz_d AS timestamp with local time zone
  CHECK (current_setting('TimeZone') <> 'UTC');
CREATE TABLE t (id int PRIMARY KEY, lt timestamp with local time zone,
                tz timestamp with time zone, d ltz_d);
};
$node_publisher->safe_psql('postgres', $ddl, connect_to_oraport => 1);
$node_subscriber->safe_psql('postgres', $ddl, connect_to_oraport => 1);

# Rows present before the subscription is created go through the initial
# table synchronization (COPY).
$node_publisher->safe_psql('postgres', q{
INSERT INTO t VALUES
  (1, to_timestamp('2024-01-02 12:00:00', 'YYYY-MM-DD HH24:MI:SS'),
      to_timestamp('2024-01-02 12:00:00', 'YYYY-MM-DD HH24:MI:SS'),
      to_timestamp('2024-01-02 12:00:00', 'YYYY-MM-DD HH24:MI:SS')),
  (2, NULL, NULL, NULL);
CREATE PUBLICATION pub FOR TABLE t;
}, connect_to_oraport => 1);

my $pubconn = $node_publisher->connstr . ' dbname=postgres';
$node_subscriber->safe_psql('postgres',
	"CREATE SUBSCRIPTION sub CONNECTION '$pubconn' PUBLICATION pub");
$node_subscriber->wait_for_subscription_sync($node_publisher, 'sub');

my $check = q{
SELECT id, extract(epoch from cast(lt as timestamptz)),
       extract(epoch from cast(tz as timestamptz)),
       extract(epoch from cast(d as timestamptz))
  FROM t ORDER BY id;
};

my $expected = $node_publisher->safe_psql('postgres', $check, connect_to_oraport => 1);
is( $expected,
	qq{1|1704168000.000000|1704168000.000000|1704168000.000000
2|||},
	'publisher data after initial sync');
is($node_subscriber->safe_psql('postgres', $check, connect_to_oraport => 1),
	$expected, 'initial sync keeps the instants');

# Rows changed afterwards go through the streaming apply path.
$node_publisher->safe_psql('postgres', q{
INSERT INTO t VALUES
  (3, to_timestamp('2024-07-01 08:00:00', 'YYYY-MM-DD HH24:MI:SS'),
      NULL,
      to_timestamp('2024-07-01 08:00:00', 'YYYY-MM-DD HH24:MI:SS'));
UPDATE t SET lt = lt + interval '1' hour, d = d + interval '1' hour WHERE id = 1;
}, connect_to_oraport => 1);
$node_publisher->wait_for_catchup('sub');

$expected = $node_publisher->safe_psql('postgres', $check, connect_to_oraport => 1);
is( $expected,
	qq{1|1704171600.000000|1704168000.000000|1704171600.000000
2|||
3|1719792000.000000||1719792000.000000},
	'publisher data after streaming changes');
is($node_subscriber->safe_psql('postgres', $check, connect_to_oraport => 1),
	$expected, 'streaming apply keeps the instants');

# Same time zone on both sides: a value in the hour that is repeated when
# daylight saving time ends (01:30 EDT, 2024-11-03 05:30 UTC) used to come
# back as 01:30 EST, one hour later.
$node_publisher->append_conf('postgresql.conf', "timezone = 'America/New_York'");
$node_publisher->restart;

my $dst = q{cast(to_timestamp_tz('2024-11-03 05:30:00 +00:00',
	'YYYY-MM-DD HH24:MI:SS TZH:TZM') as timestamp with local time zone)};
$node_publisher->safe_psql('postgres', qq{
INSERT INTO t VALUES (4, $dst, NULL, $dst);
}, connect_to_oraport => 1);
$node_publisher->wait_for_catchup('sub');

$expected = $node_publisher->safe_psql('postgres', $check, connect_to_oraport => 1);
like($expected, qr/^4\|1730611800.000000\|\|1730611800.000000$/m,
	'publisher data in the repeated hour');
is($node_subscriber->safe_psql('postgres', $check, connect_to_oraport => 1),
	$expected, 'streaming apply keeps a value in the repeated hour');

# The same value through the initial table synchronization.
my $ddl2 = q{
CREATE TABLE t2 (id int PRIMARY KEY, lt timestamp with local time zone);
};
$node_subscriber->safe_psql('postgres', $ddl2, connect_to_oraport => 1);
$node_publisher->safe_psql('postgres', qq{
$ddl2
INSERT INTO t2 VALUES (1, $dst);
ALTER PUBLICATION pub ADD TABLE t2;
}, connect_to_oraport => 1);
$node_subscriber->safe_psql('postgres',
	'ALTER SUBSCRIPTION sub REFRESH PUBLICATION');
$node_subscriber->wait_for_subscription_sync($node_publisher, 'sub');
my $check2 = q{SELECT id, extract(epoch from cast(lt as timestamptz)) FROM t2};
is($node_subscriber->safe_psql('postgres', $check2, connect_to_oraport => 1),
	'1|1730611800.000000', 'initial sync keeps a value in the repeated hour');

# Binary mode sends the internal value; make sure it still works.
$node_subscriber->safe_psql('postgres', q{
ALTER SUBSCRIPTION sub DISABLE;
ALTER SUBSCRIPTION sub SET (binary = true);
ALTER SUBSCRIPTION sub ENABLE;
});
$node_publisher->safe_psql('postgres', qq{
INSERT INTO t VALUES (5, $dst, NULL, $dst);
}, connect_to_oraport => 1);
$node_publisher->wait_for_catchup('sub');
my $check5 = q{SELECT extract(epoch from cast(lt as timestamptz)),
	extract(epoch from cast(d as timestamptz)) FROM t WHERE id = 5};
is($node_subscriber->safe_psql('postgres', $check5, connect_to_oraport => 1),
	'1730611800.000000|1730611800.000000', 'replicated in binary mode');

done_testing();
