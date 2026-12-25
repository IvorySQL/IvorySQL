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

for my $unit (qw(byte char))
{
	my $other = $unit eq 'byte' ? 'char' : 'byte';
	ora_sql(qq{
		SET nls_length_semantics = $unit;
		CREATE EXTENSION ivorysql_ora VERSION '1.0';
		ALTER EXTENSION ivorysql_ora UPDATE TO '1.1';
	});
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
	my $view_signature = q{
		SELECT c.oid, a.atttypid, c.relacl
		FROM pg_class c JOIN pg_attribute a ON a.attrelid = c.oid
		WHERE c.relnamespace = 'sys'::regnamespace
		  AND c.relname IN ('dba_arguments', 'all_arguments', 'user_arguments')
		  AND a.attname = 'object_name' ORDER BY c.oid
	};
	ora_sql(q{
		REVOKE SELECT ON sys.dba_arguments FROM PUBLIC;
		GRANT SELECT ON sys.dba_arguments TO "1234567";
		CREATE DOMAIN public.int4 AS text;
		CREATE FUNCTION public.arg_upgrade(a public.int4)
			RETURNS text LANGUAGE sql AS 'SELECT $1::text';
	});
	my $views_before = ora_sql($view_signature);
	ora_sql(qq{
		SET nls_length_semantics = $other;
		ALTER EXTENSION ivorysql_ora UPDATE;
	});
	is(ora_sql(q{SELECT extversion FROM pg_extension WHERE extname = 'ivorysql_ora'}),
		'1.3', "$unit: upgrade from 1.1 to the default version");
	is(ora_sql($signature), $before, "$unit: preserve OIDs and signatures");
	is(ora_sql($view_signature), $views_before,
		"$unit: preserve argument view OIDs, VARCHAR2 semantics and grants");
	is(ora_sql(q{
		SELECT count(*) FROM sys.dba_arguments
		WHERE object_name = 'ARG_UPGRADE' AND position = 1
		  AND data_type <> 'NUMBER' AND data_length IS NULL
		  AND data_precision IS NULL AND radix IS NULL;
	}), '1', "$unit: a text domain named int4 has no numeric metadata");
	ora_sql('DROP FUNCTION public.arg_upgrade; DROP DOMAIN public.int4');
	is(ora_sql(q{SELECT sys.sys_context('ok'::text, 'test'::text)}),
		'ok', "$unit: leave the text overload alone");
	is(ora_sql(qq{
		SET ROLE "1234567";
		SELECT sys.sys_context('USERENV'::$type, 'CURRENT_USERID'::$type)::text
			= oid::text FROM pg_roles WHERE rolname = current_user;
	}), 't', "$unit: numeric role resolves to its actual OID");
	ora_sql('DROP EXTENSION ivorysql_ora CASCADE');
}

$node->stop;
done_testing();
