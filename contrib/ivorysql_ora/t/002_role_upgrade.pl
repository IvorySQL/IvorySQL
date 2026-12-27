# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('role_upgrade');
$node->init(extra => [ '-m', 'oracle', '-C', 'interchange' ]);
$node->start;

sub ora_sql
{
	my ($sql) = @_;
	return $node->safe_psql('postgres', $sql, connect_to_oraport => 1);
}

# Rebuild the extension in this disposable cluster at the old version.
ora_sql(q{
	DROP EXTENSION ivorysql_ora CASCADE;
	CREATE ROLE "1234567";
	CREATE FUNCTION sys.sys_context(text, text) RETURNS text
		LANGUAGE sql AS 'SELECT $1';
});

# The upgrade must read the options after a concurrent ALTER VIEW commits.
ora_sql(q{CREATE EXTENSION ivorysql_ora VERSION '1.2'});
my $admin = $node->background_psql('postgres');
my $upgrade = $node->background_psql('postgres');
$admin->query_safe(q{BEGIN; ALTER VIEW sys.v$session SET (security_invoker = true)});
my $pid = $upgrade->query_safe('SELECT pg_backend_pid()');
$upgrade->query_until(qr/starting upgrade/,
	"\\echo starting upgrade\nALTER EXTENSION ivorysql_ora UPDATE;\n");
ok($node->poll_query_until('postgres',
		qq{SELECT EXISTS (SELECT FROM pg_locks
			WHERE pid = $pid AND relation = 'sys.v\$session'::regclass
			AND NOT granted)}),
	'upgrade waits for the pending session view change');
$admin->query_safe('COMMIT');
$admin->quit;
is($upgrade->query_safe(q{SELECT reloptions FROM pg_class
	WHERE oid = 'sys.v$session'::regclass}), '{security_invoker=true}',
	'upgrade keeps the concurrently committed option');
$upgrade->quit;
ora_sql('DROP EXTENSION ivorysql_ora CASCADE');

for my $unit (qw(byte char))
{
	my $other = $unit eq 'byte' ? 'char' : 'byte';
	ora_sql(qq{
		SET nls_length_semantics = $unit;
		CREATE EXTENSION ivorysql_ora VERSION '1.0';
		ALTER EXTENSION ivorysql_ora UPDATE TO '1.1';
	});
	# Exercise both locally configured and default view options.
	if ($unit eq 'byte')
	{
		ora_sql(q{ALTER VIEW sys.v$session SET
			(security_invoker = true, security_barrier = true)});
	}
	my $options = q{SELECT reloptions FROM pg_class
		WHERE oid = 'sys.v$session'::regclass};
	my $old_options = ora_sql($options);
	my $signature = q{
		SELECT oid, proargtypes, prorettype FROM pg_proc
		WHERE pronamespace = 'sys'::regnamespace AND proname = 'sys_context'
		  AND pronargs = 2 ORDER BY oid
	};
	my $type = "sys.oravarchar$unit";
	is(ora_sql(qq{
		SELECT count(*) FROM pg_proc
		WHERE pronamespace = 'sys'::regnamespace AND proname = 'sys_context'
		  AND pronargs = 2 AND proargtypes[0] = '$type'::regtype
		  AND proargtypes[1] = '$type'::regtype AND prorettype = '$type'::regtype;
	}), '1', "$unit: installed the expected VARCHAR2 signature");
	my $before = ora_sql($signature);
	ora_sql(qq{
		SET nls_length_semantics = $other;
		ALTER EXTENSION ivorysql_ora UPDATE;
	});
	is(ora_sql(q{SELECT extversion FROM pg_extension WHERE extname = 'ivorysql_ora'}),
		'1.3', "$unit: upgrade from 1.1 to the default version");
	is(ora_sql($signature), $before, "$unit: preserve OIDs and signatures");
	is(ora_sql(q{SELECT sys.sys_context('ok'::text, 'test'::text)}),
		'ok', "$unit: leave the text overload alone");
	is(ora_sql(qq{
		SET ROLE "1234567";
		SELECT sys.sys_context('USERENV'::$type, 'CURRENT_USERID'::$type)::text
			= oid::text FROM pg_roles WHERE rolname = current_user;
	}), 't', "$unit: numeric role resolves to its actual OID");
	is(ora_sql($options), $old_options,
		"$unit: preserve session view options across the upgrade");
	ora_sql('DROP EXTENSION ivorysql_ora CASCADE');
}

$node->stop;
done_testing();
