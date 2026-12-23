# Copyright (c) 2026, IvorySQL Global Development Team

# Subscribe through the publisher's Oracle port.  The subscriber's own queries
# must still be parsed with the PostgreSQL grammar.  The Oracle grammar would
# switch the case of quoted identifiers, turn empty strings into NULLs, and take
# a column named rownum for the pseudocolumn.
use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $publisher = PostgreSQL::Test::Cluster->new('publisher');
$publisher->init(allows_streaming => 'logical');
# The test framework initializes clusters with "normal"; use the default.
$publisher->append_conf('postgresql.conf',
	'ivorysql.identifier_case_switch = interchange');
$publisher->start;
my $subscriber = PostgreSQL::Test::Cluster->new('subscriber');
$subscriber->init;
$subscriber->start;

# "TAB_CASE" and tab_case differ only in case, so switching the case of either
# name would silently copy the other table.
my $ddl = q{
	CREATE TABLE tab_case (id int PRIMARY KEY, note text);
	CREATE TABLE "TAB_CASE" ("ID" int PRIMARY KEY, "NOTE" text);
	CREATE TABLE "Tab Mixed" ("Id" int PRIMARY KEY, "select" text);
	CREATE TABLE tab_filter (id int PRIMARY KEY, note text);
	CREATE TABLE tab_rownum (id int PRIMARY KEY, rownum text);
	CREATE SEQUENCE seq_case;
};
$publisher->safe_psql('postgres', $ddl);
$subscriber->safe_psql('postgres', $ddl);

$publisher->safe_psql(
	'postgres', q{
	INSERT INTO tab_case VALUES (1, 'lower');
	INSERT INTO "TAB_CASE" VALUES (1, 'UPPER');
	INSERT INTO "Tab Mixed" VALUES (1, 'mixed');
	INSERT INTO tab_filter VALUES (1, 'kept'), (2, '');
	INSERT INTO tab_rownum VALUES (1, '100'), (2, '1');
	ALTER TABLE tab_rownum REPLICA IDENTITY FULL;
	SELECT setval('seq_case', 42);
	CREATE PUBLICATION pub_tables FOR TABLE tab_case, "TAB_CASE", "Tab Mixed",
	  tab_filter WHERE (note <> ''), tab_rownum WHERE (rownum = '1');
	CREATE PUBLICATION pub_sequences FOR ALL SEQUENCES;
});

is( $publisher->safe_psql(
		'postgres', q{SELECT '' IS NULL, "note" FROM "tab_case"},
		connect_to_oraport => 1),
	't|UPPER',
	'the Oracle port switches quoted identifiers and reads empty strings as NULL'
);

my $connstr = $publisher->connstr(undef, 1) . ' dbname=postgres';

$subscriber->safe_psql('postgres',
	"CREATE SUBSCRIPTION sub CONNECTION '$connstr' PUBLICATION pub_tables, pub_sequences"
);
$subscriber->wait_for_subscription_sync($publisher, 'sub');

my $contents = q{
	SELECT 'tab_case' COLLATE "C" AS tab, id, note FROM tab_case
	UNION ALL SELECT 'TAB_CASE', "ID", "NOTE" FROM "TAB_CASE"
	UNION ALL SELECT 'Tab Mixed', "Id", "select" FROM "Tab Mixed"
	UNION ALL SELECT 'tab_filter', id, note FROM tab_filter
	UNION ALL SELECT 'tab_rownum', id, rownum FROM tab_rownum
	ORDER BY 1, 2;
};
is( $subscriber->safe_psql('postgres', $contents),
	"TAB_CASE|1|UPPER\nTab Mixed|1|mixed\ntab_case|1|lower\ntab_filter|1|kept\ntab_rownum|2|1",
	'initial copy reads the tables that were published');

ok( $subscriber->poll_query_until(
		'postgres', 'SELECT last_value = 42 FROM seq_case'),
	'sequence is synchronized');

$publisher->safe_psql(
	'postgres', q{
	UPDATE "TAB_CASE" SET "NOTE" = 'UPPER 2';
	DELETE FROM tab_case;
	INSERT INTO "Tab Mixed" VALUES (2, '');
	INSERT INTO tab_filter VALUES (3, ''), (4, 'kept');
	INSERT INTO tab_rownum VALUES (3, '100'), (4, '1');
});
$publisher->wait_for_catchup('sub');
is( $subscriber->safe_psql('postgres', $contents),
	"TAB_CASE|1|UPPER 2\nTab Mixed|1|mixed\nTab Mixed|2|\ntab_filter|1|kept\ntab_filter|4|kept\ntab_rownum|2|1\ntab_rownum|4|1",
	'changes are applied to the matching tables');

# ALTER SUBSCRIPTION queries the publisher again.
$publisher->safe_psql(
	'postgres', q{
	CREATE TABLE "TAB_NEW" ("ID" int PRIMARY KEY);
	INSERT INTO "TAB_NEW" VALUES (7);
	ALTER PUBLICATION pub_tables ADD TABLE "TAB_NEW";
});
$subscriber->safe_psql(
	'postgres', q{
	CREATE TABLE "TAB_NEW" ("ID" int PRIMARY KEY);
	ALTER SUBSCRIPTION sub REFRESH PUBLICATION;
});
$subscriber->wait_for_subscription_sync($publisher, 'sub');
is($subscriber->safe_psql('postgres', 'SELECT "ID" FROM "TAB_NEW"'),
	'7', 'table added by REFRESH PUBLICATION is copied');

$subscriber->safe_psql('postgres', 'DROP SUBSCRIPTION sub');
is( $publisher->safe_psql(
		'postgres', 'SELECT count(*) FROM pg_replication_slots'),
	'0', 'DROP SUBSCRIPTION removes the slot on the publisher');

$subscriber->stop;
$publisher->stop;
done_testing();
