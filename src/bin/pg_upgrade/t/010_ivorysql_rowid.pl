# Copyright (c) 2026, IvorySQL Global Development Team
# Exercise Oracle ROWID storage, auxiliary objects, packages and sequences.
# Set IVORYSQL_OLD_INSTALL to test an older IvorySQL installation.
use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $old = PostgreSQL::Test::Cluster->new('old',
	install_path => $ENV{IVORYSQL_OLD_INSTALL});
my $new = PostgreSQL::Test::Cluster->new('new');
my $oldora = PostgreSQL::Test::Cluster::get_free_port();
my $newora = PostgreSQL::Test::Cluster::get_free_port();
$old->init(extra => ['-m', 'oracle']);
$new->init(extra => ['-m', 'oracle']);
$old->append_conf('postgresql.conf', "ivorysql.port = $oldora");
$new->append_conf('postgresql.conf', "ivorysql.port = $newora");
$old->start;
sub ora_sql
{
	my ($node, $port, $sql) = @_;
	return $node->safe_psql('ivorysql', $sql,
	 connstr => $node->connstr('ivorysql') . " port=$port");
}
ora_sql($old, $oldora, q{
	CREATE SCHEMA upgrade_test;
	SET search_path = upgrade_test, public, sys, pg_catalog;
	CREATE TABLE items(id integer PRIMARY KEY, label varchar2(20)) WITH ROWID;
	INSERT INTO items VALUES(1,'before');
	CREATE TABLE saved AS SELECT id,rowid AS rid FROM items;
	CREATE SEQUENCE cached_seq START WITH 100 INCREMENT BY 5 CACHE 7;
	CREATE SEQUENCE scaled_seq SCALE EXTEND CACHE 9;
	CREATE SEQUENCE session_seq SESSION;
	CREATE FORCE VIEW pending_view AS SELECT id FROM future_table;
	SELECT cached_seq.nextval FROM dual;
	CREATE ROLE package_reader;
	CREATE PACKAGE sample_pkg AS
	 FUNCTION twice(n integer) RETURN integer;
	END;
	/
	CREATE PACKAGE BODY sample_pkg AS
	 FUNCTION twice(n integer) RETURN integer IS
	 BEGIN RETURN n*2; END;
	END;
	/
	GRANT USAGE ON SCHEMA upgrade_test TO package_reader;
	GRANT EXECUTE ON PACKAGE sample_pkg TO package_reader;
});
# Explicit composite values, including an array, must retain their type IDs.
$old->safe_psql('ivorysql', q{
	CREATE TABLE upgrade_test.rid_values(r sys.rowid, u sys.urowid, a sys.rowid[]);
	INSERT INTO upgrade_test.rid_values
	SELECT rid, ROW((rid).rowoid,(rid).rowno)::sys.urowid, ARRAY[rid]
	FROM upgrade_test.saved;
});
my $saved_rid = ora_sql($old, $oldora,
	'SELECT rid FROM upgrade_test.saved;');
ora_sql($old, $oldora,
	"CREATE VIEW upgrade_test.rid_const AS SELECT '$saved_rid'::sys.rowid AS r;");
my $snapshot = q{
	SELECT c.oid,c.relname,c.relkind,c.relhasrowid,c.relowner
	FROM pg_class c JOIN pg_namespace n ON c.relnamespace=n.oid
	WHERE n.nspname='upgrade_test' ORDER BY c.oid;
	SELECT s.* FROM pg_sequence s JOIN pg_class c ON c.oid=s.seqrelid
	JOIN pg_namespace n ON n.oid=c.relnamespace
	WHERE n.nspname='upgrade_test' ORDER BY s.seqrelid;
	SELECT d.objid,d.refobjid,d.refobjsubid,d.deptype FROM pg_depend d
	JOIN pg_class c ON c.oid=d.objid JOIN pg_namespace n ON n.oid=c.relnamespace
	WHERE d.classid='pg_class'::regclass AND d.refclassid='pg_class'::regclass
	AND c.relkind='S' AND n.nspname='upgrade_test' ORDER BY d.objid,d.refobjid;
	SELECT t.oid,a.attnum,a.attoptions FROM pg_type t
	JOIN pg_attribute a ON a.attrelid=t.typrelid
	WHERE t.oid IN (9538,9539) AND a.attnum>0 ORDER BY t.oid,a.attnum;
	SELECT * FROM upgrade_test.rid_const;
	SELECT * FROM upgrade_test.rid_values;
	SELECT rowid,id,label FROM upgrade_test.items ORDER BY id;
};
my $before = ora_sql($old, $oldora, $snapshot);
my $seqbefore = ora_sql($old, $oldora,
	'SELECT last_value,is_called FROM upgrade_test.cached_seq;');
$old->safe_psql('ivorysql',
	'CREATE TABLE upgrade_test.blocked AS SELECT d AS value FROM pg_database d LIMIT 1;');
$old->stop;
my @upgrade = ('pg_upgrade', '--no-sync', '--retain',
	'--old-datadir', $old->data_dir, '--new-datadir', $new->data_dir,
	'--old-bindir', $old->config_data('--bindir'),
	'--new-bindir', $new->config_data('--bindir'),
	'--socketdir', $new->host, '--old-port', $old->port,
	'--new-port', $new->port, '--old-oraport', $oldora,
	'--new-oraport', $newora);
command_checks_all([@upgrade, '--check'], 1,
	[qr/system-defined composite types/], [qr/^$/],
	'other system composites remain blocked');
$old->start;
$old->safe_psql('ivorysql', 'DROP TABLE upgrade_test.blocked;');
$old->stop;
command_ok([@upgrade, '--check'], 'ROWID types pass compatibility checks');
command_ok(\@upgrade, 'upgrade Oracle cluster with ROWID and package');
$new->start;
is(ora_sql($new, $newora, $snapshot), $before,
	'relation OIDs, sequence settings, dependencies and ROWID values preserved');
is(ora_sql($new, $newora,
	'SELECT last_value,is_called FROM upgrade_test.cached_seq;'), $seqbefore,
	'cached sequence state preserved');
is(ora_sql($new, $newora,
	'SELECT count(*) FROM upgrade_test.items i JOIN upgrade_test.saved s ON i.rowid=s.rid;'),
	'1', 'saved ROWID still locates its row');
is(ora_sql($new, $newora, q{
	SET ROLE package_reader;
	SELECT upgrade_test.sample_pkg.twice(21) FROM dual;
}), '42', 'package body, owner and EXECUTE grant restored');
ora_sql($new, $newora,
	"INSERT INTO upgrade_test.items VALUES(2,'after');");
is(ora_sql($new, $newora,
	'SELECT count(*),count(DISTINCT rowid) FROM upgrade_test.items;'),
	'2|2', 'new insert generates a distinct ROWID');
my $plan = ora_sql($new, $newora, q{
	SET enable_seqscan=off;
	EXPLAIN (COSTS OFF) SELECT * FROM upgrade_test.items
	WHERE rowid=(SELECT rid FROM upgrade_test.saved WHERE id=1);
});
like($plan, qr/Index.*Scan.*rowid_idx/s, 'restored ROWID index is usable');
ora_sql($new, $newora,
	'CREATE TABLE upgrade_test.fresh(id integer) WITH ROWID; INSERT INTO upgrade_test.fresh VALUES(1);');
is(ora_sql($new, $newora,
	'SELECT count(*) FROM upgrade_test.fresh WHERE rowid IS NOT NULL;'),
	'1', 'ordinary CREATE TABLE still generates ROWID auxiliary objects');
is(ora_sql($new, $newora, 'SHOW composite_type_mismatch;'),
	'error', 'composite version safety check remains enabled');
ora_sql($new, $newora, q{
	SET search_path = upgrade_test, public, sys, pg_catalog;
	CREATE TABLE future_table(id integer);
	INSERT INTO future_table VALUES(42);
	ALTER VIEW pending_view COMPILE;
});
is(ora_sql($new, $newora, 'SELECT id FROM upgrade_test.pending_view;'),
	'42', 'invalid FORCE VIEW restored and can compile after dependency appears');
$new->stop;
done_testing();
