# Test the initial copy and streamed changes for an Oracle invisible column.
use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $publisher = PostgreSQL::Test::Cluster->new('publisher');
$publisher->init(allows_streaming => 'logical', extra => [ '--dbmode', 'oracle' ]);
$publisher->start;
my $subscriber = PostgreSQL::Test::Cluster->new('subscriber');
$subscriber->init(extra => [ '--dbmode', 'oracle' ]);
$subscriber->start;

for my $node ($publisher, $subscriber)
{
	$node->safe_psql('postgres',
		'CREATE TABLE readings (id int PRIMARY KEY, calibration int INVISIBLE, value int)',
		connect_to_oraport => 1);
}
$publisher->safe_psql('postgres',
	q{INSERT INTO readings (id, calibration, value) VALUES (1, 17, 42);
	  CREATE PUBLICATION readings_pub FOR TABLE readings},
	connect_to_oraport => 1);
my $connstr = $publisher->connstr . ' dbname=postgres';
$subscriber->safe_psql('postgres',
	"CREATE SUBSCRIPTION readings_sub CONNECTION '$connstr' PUBLICATION readings_pub");
$subscriber->wait_for_subscription_sync($publisher, 'readings_sub');

is($subscriber->safe_psql('postgres', 'SELECT * FROM readings',
		connect_to_oraport => 1),
	'1|42', 'the initial copy preserves the visible projection');
is($subscriber->safe_psql('postgres', 'SELECT calibration FROM readings'),
	'17', 'the initial copy includes the hidden value');

$publisher->safe_psql('postgres',
	q{UPDATE readings SET calibration = 21 WHERE id = 1;
	  INSERT INTO readings (id, calibration, value) VALUES (2, 23, 36)},
	connect_to_oraport => 1);
$publisher->wait_for_catchup('readings_sub');
is($subscriber->safe_psql('postgres',
		'SELECT id, calibration, value FROM readings ORDER BY id'),
	"1|21|42\n2|23|36", 'streamed updates and inserts keep columns in order');

$subscriber->safe_psql('postgres', 'DROP SUBSCRIPTION readings_sub');
$subscriber->stop;
$publisher->stop;
done_testing();
