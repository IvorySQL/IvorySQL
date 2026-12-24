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
	CREATE ROLE "regress-App";
	CREATE FUNCTION sys.sys_context(text, text) RETURNS text
		LANGUAGE sql AS 'SELECT $1';
});

# IvorySQL 6.0.1 has version 1.2 without the role lookup fixes, so databases at
# that version must receive them too.
for my $case ([ 'byte', '1.1' ], [ 'char', '1.1' ],
	[ 'byte', '1.2' ], [ 'char', '1.2' ])
{
	my ($unit, $from) = @$case;
	my $name = "$unit, $from";
	my $other = $unit eq 'byte' ? 'char' : 'byte';
	ora_sql(qq{
		SET nls_length_semantics = $unit;
		CREATE EXTENSION ivorysql_ora VERSION '1.0';
		ALTER EXTENSION ivorysql_ora UPDATE TO '$from';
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
	}), '1', "$name: installed the expected VARCHAR2 signature");
	is(ora_sql(q{
		SELECT count(*) FROM pg_proc
		WHERE pronamespace = 'sys'::regnamespace AND proname = 'sys_context'
		  AND pronargs = 2 AND prosrc LIKE '%current_user::regrole%';
	}), '1', "$name: released version has the old role lookup");
	my $before = ora_sql($signature);
	ora_sql(qq{
		SET nls_length_semantics = $other;
		ALTER EXTENSION ivorysql_ora UPDATE;
	});
	is(ora_sql(q{SELECT extversion FROM pg_extension WHERE extname = 'ivorysql_ora'}),
		'1.3', "$name: upgrade to the default version");
	is(ora_sql($signature), $before, "$name: preserve OIDs and signatures");
	is(ora_sql(q{SELECT sys.sys_context('ok'::text, 'test'::text)}),
		'ok', "$name: leave the text overload alone");
	is(ora_sql(qq{
		SET ROLE "1234567";
		SELECT sys.sys_context('USERENV'::$type, 'CURRENT_USERID'::$type)::text
			= oid::text FROM pg_roles WHERE rolname = current_user;
	}), 't', "$name: numeric role resolves to its actual OID");
	is(ora_sql(qq{
		SET ROLE "regress-App";
		SELECT sys.sys_context('USERENV'::$type, 'CURRENT_USERID'::$type)::text
			= (SELECT oid::text FROM pg_roles WHERE rolname = current_user),
			(SELECT count(*) FROM sys.user_procedures);
	}), 't|0', "$name: role name that is not a valid identifier");
	ora_sql('DROP EXTENSION ivorysql_ora CASCADE');
}

$node->stop;
done_testing();
