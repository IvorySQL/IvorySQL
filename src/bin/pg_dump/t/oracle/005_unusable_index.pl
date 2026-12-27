# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('unusable_index');
$node->init;
$node->start;

my $dir = PostgreSQL::Test::Utils::tempdir;
for my $db (qw(idx_src idx_plain idx_serial idx_parallel))
{
	$node->safe_psql('postgres', "CREATE DATABASE $db");
}

# Rebuilding these indexes after loading data would fail.  The expression
# and the partial unique index must both stay inactive while rows are read.
$node->safe_psql(
	'idx_src',
	q{
		CREATE TABLE items (id int PRIMARY KEY, k int, v text);
		CREATE UNIQUE INDEX "item's key" ON items (lower(v)) WHERE k >= 0;
		CREATE INDEX expr_idx ON items ((100 / k));
		ALTER INDEX "item's key" UNUSABLE;
		ALTER INDEX expr_idx UNUSABLE;
		INSERT INTO items VALUES (1, 0, 'one'), (2, 0, 'ONE');

		CREATE TABLE parts (k int PRIMARY KEY) PARTITION BY RANGE (k);
		CREATE TABLE leaf PARTITION OF parts FOR VALUES FROM (0) TO (10);
		CREATE TABLE sibling PARTITION OF parts FOR VALUES FROM (10) TO (20);
		ALTER INDEX leaf_pkey UNUSABLE;
		INSERT INTO parts VALUES (1), (1), (11);

		-- A foreign key may have been added before the referenced index
		-- was disabled.  It must still be possible to restore the FK.
		CREATE TABLE parent (k int PRIMARY KEY);
		CREATE TABLE child (p int REFERENCES parent(k));
		INSERT INTO parent VALUES (42);
		INSERT INTO child VALUES (42);
		ALTER INDEX parent_pkey UNUSABLE;

		-- REFRESH rebuilds indexes. Restore this flag after the refresh.
		CREATE MATERIALIZED VIEW summary AS SELECT k FROM parent;
		CREATE INDEX summary_idx ON summary (k);
		ALTER INDEX summary_idx UNUSABLE;
	},
	connect_to_oraport => 1);

my $check = q{
	SELECT indexrelid::regclass, indisunusable, indisvalid
	FROM pg_catalog.pg_index
	WHERE indrelid IN ('items'::regclass, 'parts'::regclass,
	                   'leaf'::regclass, 'sibling'::regclass,
	                   'parent'::regclass, 'summary'::regclass)
	ORDER BY indexrelid::regclass::text;
	SELECT id, k, v FROM items ORDER BY id;
	SELECT k FROM parts ORDER BY k;
	SELECT conname, convalidated FROM pg_catalog.pg_constraint
	WHERE conrelid = 'child'::regclass AND contype = 'f';
	SELECT p FROM child;
	SELECT k FROM summary;
};
my $expected = $node->safe_psql('idx_src', $check);

$node->command_ok(
	[ 'pg_dump', '-d', 'idx_src', '-f', "$dir/index.sql" ],
	'dump disabled indexes as plain SQL');
$node->command_ok(
	[ 'psql', '-X', '-v', 'ON_ERROR_STOP=1', '-p', $node->oraport,
	  '-d', 'idx_plain', '-f', "$dir/index.sql" ],
	'load rows without enforcing disabled indexes');
is($node->safe_psql('idx_plain', $check), $expected,
	'plain restore preserves data, usable siblings and disabled indexes');

# Event triggers must not see ALTER INDEX commands issued by the restore.
$node->safe_psql(
	'idx_src',
	q{
		CREATE FUNCTION reject_alter_index() RETURNS event_trigger
		LANGUAGE plpgsql AS $$
		BEGIN
			RAISE EXCEPTION 'unexpected ALTER INDEX during restore';
		END;
		$$;
		CREATE EVENT TRIGGER index_guard ON ddl_command_start
			WHEN TAG IN ('ALTER INDEX') EXECUTE FUNCTION reject_alter_index();
		COMMENT ON EVENT TRIGGER index_guard IS 'restored last';
	});
$check .= q{
	SELECT evtenabled, obj_description(oid, 'pg_event_trigger')
	FROM pg_event_trigger WHERE evtname = 'index_guard';
};
$expected = $node->safe_psql('idx_src', $check);

$node->command_ok(
	[ 'pg_dump', '-Fc', '-d', 'idx_src', '-f', "$dir/index.dump" ],
	'dump disabled indexes in custom format');
$node->safe_psql('idx_src', 'DROP EVENT TRIGGER index_guard');

$node->command_ok(
	[ 'pg_restore', '--exit-on-error', '-d', 'idx_serial', "$dir/index.dump" ],
	'restore deferred index states before event triggers');
is($node->safe_psql('idx_serial', $check), $expected,
	'serial restore preserves index states, event trigger and comment');

$node->command_ok(
	[ 'pg_restore', '--exit-on-error', '-j', '2', '-d', 'idx_parallel',
	  "$dir/index.dump" ],
	'restore through the PostgreSQL listener with parallel workers');
is($node->safe_psql('idx_parallel', $check), $expected,
	'parallel restore preserves data, index states and event trigger metadata');

# WITH ROWID creates an index with the new table OID in its name.  Do
# not confuse it with a user-created index on the same system column.
$node->safe_psql(
	'idx_src',
	q{
		CREATE TABLE rid (id int) WITH ROWID;
		SELECT indexrelid::regclass AS auto_idx
		FROM pg_catalog.pg_index WHERE indrelid = 'rid'::regclass \gset
		ALTER INDEX :auto_idx UNUSABLE;
		CREATE INDEX rid_extra ON rid (rowid);
		INSERT INTO rid VALUES (1), (2);
	},
	connect_to_oraport => 1);
$node->command_ok(
	[ 'pg_dump', '-Fc', '-d', 'idx_src', '-t', 'public.rid',
	  '-f', "$dir/rid.dump" ],
	'dump a table with a disabled automatic ROWID index');
$node->command_ok(
	[ 'pg_restore', '--exit-on-error', '-j', '2', '-p', $node->oraport,
	  '-d', 'idx_plain', "$dir/rid.dump" ],
	'restore the ROWID table with parallel workers');
my $rid_check = q{
	SELECT c.relname = 'rid_extra' AS manual, i.indisunusable
	FROM pg_catalog.pg_index i JOIN pg_catalog.pg_class c ON c.oid = i.indexrelid
	WHERE i.indrelid = 'rid'::regclass ORDER BY manual;
	SELECT id, (rowid).rowno, (rowid).rowoid = tableoid FROM rid ORDER BY id;
};
is($node->safe_psql('idx_plain', $rid_check, connect_to_oraport => 1),
	$node->safe_psql('idx_src', $rid_check, connect_to_oraport => 1),
	'only the automatic ROWID index stays unusable and both rows survive');

# A comment on the items data entry must not make this a schema dump.
# Check the effect on both the marked table and an ordinary table.
$node->command_ok(
	[ 'pg_dump', '-Fc', '--data-only', '-d', 'idx_src', '-t', 'public.items',
	  '-t', 'public.sibling', '-f', "$dir/data.dump" ],
	'dump only data, including a table with unusable indexes');
$node->safe_psql(
	'idx_plain',
	q{
		CREATE TABLE load_log (t text);
		CREATE FUNCTION log_load() RETURNS trigger LANGUAGE plpgsql AS $$
		BEGIN
			INSERT INTO public.load_log VALUES (TG_TABLE_NAME);
			RETURN NEW;
		END;
		$$;
		CREATE TRIGGER log_items AFTER INSERT ON items
			FOR EACH ROW EXECUTE FUNCTION log_load();
		CREATE TRIGGER log_sibling AFTER INSERT ON sibling
			FOR EACH ROW EXECUTE FUNCTION log_load();
	});

for my $jobs (1, 2)
{
	$node->safe_psql('idx_plain',
		'DELETE FROM items; DELETE FROM sibling; DELETE FROM load_log;');
	# Deliberately omit --data-only so pg_restore must infer it.
	$node->command_ok(
		[ 'pg_restore', '--exit-on-error', '--disable-triggers', '-j', $jobs,
		  '-d', 'idx_plain', "$dir/data.dump" ],
		"restore a data-only archive with $jobs job(s)");
	is($node->safe_psql(
			'idx_plain',
			q{
				SELECT count(*) FROM items;
				SELECT count(*) FROM sibling;
				SELECT count(*) FROM load_log;
				SELECT count(*) FROM pg_trigger
				WHERE tgname IN ('log_items', 'log_sibling') AND tgenabled = 'O';
			}),
		"2\n1\n0\n2",
		"both triggers were disabled during load and re-enabled ($jobs job(s))");
}

$node->stop;
done_testing();
