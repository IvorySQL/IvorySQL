# Copyright (c) 2026, IvorySQL Global Development Team

# The Oracle-compatible DATE and TIMESTAMP types are printed and read
# according to nls_date_format, nls_timestamp_format and
# nls_timestamp_tz_format, not DateStyle.  The default nls_date_format has no
# time of day and formats such as DD-MON-RR drop the century, so logical
# replication must use lossless formats on both the publisher and the
# subscriber, or DATE values silently lose their time of day (and century).

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node_publisher = PostgreSQL::Test::Cluster->new('publisher');
$node_publisher->init(allows_streaming => 'logical');
$node_publisher->start;

my $node_subscriber = PostgreSQL::Test::Cluster->new('subscriber');
$node_subscriber->init;
$node_subscriber->start;

my $ddl = q{
CREATE TABLE dt (id int PRIMARY KEY, d date, t timestamp,
                 tz timestamp with time zone, lt timestamp with local time zone);
CREATE TABLE trg_log (id int, txt varchar2(100));
};
$node_publisher->safe_psql('postgres', $ddl, connect_to_oraport => 1);
$node_subscriber->safe_psql('postgres', $ddl, connect_to_oraport => 1);

# Rows present before the subscription is created go through the initial
# table synchronization (COPY).
$node_publisher->safe_psql('postgres', q{
INSERT INTO dt VALUES
  (1, to_date('2049-06-01 10:11:12', 'YYYY-MM-DD HH24:MI:SS'),
      to_timestamp('2049-06-01 10:11:12.345678', 'YYYY-MM-DD HH24:MI:SS.FF6'),
      to_timestamp_tz('2024-06-01 10:00:00.987654 +05:30', 'YYYY-MM-DD HH24:MI:SS.FF6 TZH:TZM'),
      to_timestamp('2024-06-01 10:00:00.5', 'YYYY-MM-DD HH24:MI:SS.FF')),
  (2, to_date('-4712-01-01 12:00:00', 'SYYYY-MM-DD HH24:MI:SS'), NULL, NULL, NULL);
CREATE PUBLICATION pub FOR TABLE dt;
}, connect_to_oraport => 1);

# A trigger on the subscriber must still see the subscriber's own NLS
# settings: the lossless formats are only used to read incoming values.
$node_subscriber->safe_psql('postgres', q{
CREATE FUNCTION log_dt() RETURNS trigger AS $$
BEGIN
  INSERT INTO public.trg_log VALUES (NEW.id, NEW.d);
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER log_dt BEFORE INSERT OR UPDATE ON dt
  FOR EACH ROW EXECUTE FUNCTION log_dt();
ALTER TABLE dt ENABLE ALWAYS TRIGGER log_dt;
}, connect_to_oraport => 1);

my $pubconn = $node_publisher->connstr . ' dbname=postgres';
$node_subscriber->safe_psql('postgres',
	"CREATE SUBSCRIPTION sub CONNECTION '$pubconn' PUBLICATION pub");
$node_subscriber->wait_for_subscription_sync($node_publisher, 'sub');

# Rows changed afterwards go through the streaming apply path.
$node_publisher->safe_psql('postgres', q{
INSERT INTO dt VALUES
  (3, to_date('2075-12-31 23:59:59', 'YYYY-MM-DD HH24:MI:SS'),
      to_timestamp('1999-12-31 23:59:59.999999', 'YYYY-MM-DD HH24:MI:SS.FF6'),
      NULL, NULL);
UPDATE dt SET d = d + interval '1' hour WHERE id = 1;
}, connect_to_oraport => 1);
$node_publisher->wait_for_catchup('sub');

my $check = q{
SELECT id, to_char(d, 'SYYYY-MM-DD HH24:MI:SS'),
       to_char(t, 'YYYY-MM-DD HH24:MI:SS.FF6'),
       to_char(tz AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI:SS.FF6'),
       to_char(lt, 'YYYY-MM-DD HH24:MI:SS.FF6')
  FROM dt ORDER BY id;
};

my $expected = $node_publisher->safe_psql('postgres', $check, connect_to_oraport => 1);
is( $expected,
	qq{1|2049-06-01 11:11:12|2049-06-01 10:11:12.345678|2024-06-01 04:30:00.987654|2024-06-01 10:00:00.500000
2|-4712-01-01 12:00:00|||
3|2075-12-31 23:59:59|1999-12-31 23:59:59.999999||},
	'publisher data');
is($node_subscriber->safe_psql('postgres', $check, connect_to_oraport => 1),
	$expected, 'replicated with default NLS formats');

is( $node_subscriber->safe_psql('postgres',
		'SELECT id, txt FROM trg_log ORDER BY id, txt',
		connect_to_oraport => 1),
	qq{1|2049-06-01
1|2049-06-01
2|4712-01-01
3|2075-12-31},
	'subscriber triggers see the subscriber NLS settings');

# Now let both sides use DD-MON-RR, a common Oracle setting.  Before the
# fix, 2060-07-08 09:10:11 arrived as 1960-07-08 00:00:00 without any error
# (and with the default formats -4712-01-01 12:00:00 arrived as
# 4712-01-01 00:00:00).
$node_publisher->append_conf('postgresql.conf', "nls_date_format = 'DD-MON-RR'");
$node_publisher->restart;
$node_subscriber->append_conf('postgresql.conf', "nls_date_format = 'DD-MON-RR'");
$node_subscriber->restart;

$node_publisher->safe_psql('postgres', q{
INSERT INTO dt(id, d) VALUES
  (4, to_date('2060-07-08 09:10:11', 'YYYY-MM-DD HH24:MI:SS'));
}, connect_to_oraport => 1);
$node_publisher->wait_for_catchup('sub');

$expected = $node_publisher->safe_psql('postgres', $check, connect_to_oraport => 1);
like($expected, qr/^4\|2060-07-08 09:10:11\|\|\|$/m, 'publisher data with DD-MON-RR');
is($node_subscriber->safe_psql('postgres', $check, connect_to_oraport => 1),
	$expected, 'replicated with DD-MON-RR on both sides');

# Binary mode does not go through the text formats; make sure it still works.
$node_subscriber->safe_psql('postgres', q{
ALTER SUBSCRIPTION sub DISABLE;
ALTER SUBSCRIPTION sub SET (binary = true);
ALTER SUBSCRIPTION sub ENABLE;
}, connect_to_oraport => 1);
$node_publisher->safe_psql('postgres', q{
INSERT INTO dt(id, d) VALUES
  (5, to_date('2061-01-02 03:04:05', 'YYYY-MM-DD HH24:MI:SS'));
}, connect_to_oraport => 1);
$node_publisher->wait_for_catchup('sub');
my $check5 = q{SELECT to_char(d, 'SYYYY-MM-DD HH24:MI:SS') FROM dt WHERE id = 5};
is($node_subscriber->safe_psql('postgres', $check5, connect_to_oraport => 1),
	'2061-01-02 03:04:05', 'replicated in binary mode');

# Domain constraints must be checked with the subscriber's own NLS settings,
# not with the lossless formats used to read the values: with DD-MON-RR,
# to_char(VALUE) is 9 characters long on both sides.
$node_publisher->safe_psql('postgres', q{
CREATE TABLE dom (id int PRIMARY KEY, d date);
INSERT INTO dom VALUES
  (1, to_date('2060-07-08 09:10:11', 'YYYY-MM-DD HH24:MI:SS'));
CREATE PUBLICATION pub_dom FOR TABLE dom;
}, connect_to_oraport => 1);
$node_subscriber->safe_psql('postgres', q{
CREATE DOMAIN rr_date AS date NOT NULL CHECK (length(to_char(VALUE)) = 9);
CREATE TABLE dom (id int PRIMARY KEY, d rr_date);
}, connect_to_oraport => 1);
$node_subscriber->safe_psql('postgres',
	"CREATE SUBSCRIPTION sub_dom CONNECTION '$pubconn' PUBLICATION pub_dom");
$node_subscriber->wait_for_subscription_sync($node_publisher, 'sub_dom');
$node_publisher->safe_psql('postgres', q{
INSERT INTO dom VALUES
  (2, to_date('2061-01-02 03:04:05', 'YYYY-MM-DD HH24:MI:SS'));
UPDATE dom SET d = d + 1 WHERE id = 1;
}, connect_to_oraport => 1);
$node_publisher->wait_for_catchup('sub_dom');
$node_subscriber->safe_psql('postgres', q{
ALTER SUBSCRIPTION sub_dom DISABLE;
ALTER SUBSCRIPTION sub_dom SET (binary = true);
ALTER SUBSCRIPTION sub_dom ENABLE;
}, connect_to_oraport => 1);
$node_publisher->safe_psql('postgres', q{
INSERT INTO dom VALUES
  (3, to_date('2062-03-04 05:06:07', 'YYYY-MM-DD HH24:MI:SS'));
}, connect_to_oraport => 1);
$node_publisher->wait_for_catchup('sub_dom');
is( $node_subscriber->safe_psql(
		'postgres',
		q{SELECT id, to_char(d, 'YYYY-MM-DD HH24:MI:SS') FROM dom ORDER BY id},
		connect_to_oraport => 1),
	qq{1|2060-07-09 09:10:11
2|2061-01-02 03:04:05
3|2062-03-04 05:06:07},
	'domain constraints see the subscriber NLS settings');

# Only the domain's constraints are checked after the values are read, so a
# domain over a type without a binary receive function (aclitem) must still
# replicate in text mode, in the initial synchronization and when streaming.
$node_publisher->safe_psql('postgres', q{
CREATE TABLE acl (id int PRIMARY KEY, a aclitem);
INSERT INTO acl VALUES
  (1, makeaclitem(0, (SELECT oid FROM pg_roles WHERE rolname = current_user),
                  'SELECT', false));
CREATE PUBLICATION pub_acl FOR TABLE acl;
}, connect_to_oraport => 1);
$node_subscriber->safe_psql('postgres', q{
CREATE DOMAIN acl_dom AS aclitem NOT NULL CHECK (VALUE IS NOT NULL);
CREATE TABLE acl (id int PRIMARY KEY, a acl_dom);
}, connect_to_oraport => 1);
$node_subscriber->safe_psql('postgres',
	"CREATE SUBSCRIPTION sub_acl CONNECTION '$pubconn' PUBLICATION pub_acl");
$node_subscriber->wait_for_subscription_sync($node_publisher, 'sub_acl');
$node_publisher->safe_psql('postgres', q{
INSERT INTO acl VALUES
  (2, makeaclitem(0, (SELECT oid FROM pg_roles WHERE rolname = current_user),
                  'UPDATE', false));
UPDATE acl SET a = makeaclitem(0,
  (SELECT oid FROM pg_roles WHERE rolname = current_user), 'INSERT', true)
  WHERE id = 1;
}, connect_to_oraport => 1);
$node_publisher->wait_for_catchup('sub_acl');
my $check_acl = q{SELECT id, a::text FROM acl ORDER BY id};
$expected = $node_publisher->safe_psql('postgres', $check_acl, connect_to_oraport => 1);
like($expected, qr/^1\|=a\*\/.*\n2\|=w\/.*$/, 'publisher aclitem data');
is($node_subscriber->safe_psql('postgres', $check_acl, connect_to_oraport => 1),
	$expected, 'domain over a type without binary input replicated');

done_testing();
