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
	ora_sql(qq{
		SET nls_length_semantics = $other;
		ALTER EXTENSION ivorysql_ora UPDATE TO '1.2';
	});
	is(ora_sql(q{SELECT extversion FROM pg_extension WHERE extname = 'ivorysql_ora'}),
		'1.2', "$unit: upgrade from 1.1 to 1.2");
	# The current source installs the fixed declarations even for 1.0. Reset
	# them here to emulate a database created by the released 1.2 extension.
	ora_sql(q{
		DO $upgrade$
		DECLARE
			func record;
		BEGIN
			FOR func IN
				SELECT DISTINCT p.oid::regprocedure::text AS signature
				FROM pg_operator o JOIN pg_proc p ON p.oid = o.oprcode
				WHERE p.pronamespace = 'sys'::regnamespace
				  AND p.prosrc IN ('oradate_mi_oratimestampltz',
					'oratimestampltz_mi_oradate', 'oratimestamptz_mi_number',
					'oratimestamptz_pl_number', 'number_pl_oratimestamptz')
			LOOP
				EXECUTE pg_catalog.format('ALTER FUNCTION %s IMMUTABLE', func.signature);
			END LOOP;
		END;
		$upgrade$;
	});
	my $zoned_immutable = q{
		SELECT count(*) FROM pg_operator o JOIN pg_proc p ON p.oid = o.oprcode
		WHERE p.pronamespace = 'sys'::regnamespace
		  AND p.provolatile = 'i'
		  AND p.prosrc IN ('oradate_mi_oratimestampltz',
			'oratimestampltz_mi_oradate', 'oratimestamptz_mi_number',
			'oratimestamptz_pl_number', 'number_pl_oratimestamptz')
	};
	is(ora_sql($zoned_immutable), '14',
		"$unit: 1.2 retains the old immutable zoned arithmetic declarations");
	ora_sql('ALTER EXTENSION ivorysql_ora UPDATE');
	is(ora_sql(q{SELECT extversion FROM pg_extension WHERE extname = 'ivorysql_ora'}),
		'1.3', "$unit: upgrade from 1.2 to the default version");
	is(ora_sql($zoned_immutable), '0',
		"$unit: 1.3 changes all zoned arithmetic declarations");
	is(ora_sql($signature), $before, "$unit: preserve OIDs and signatures");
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
