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
	ora_sql('DROP EXTENSION ivorysql_ora CASCADE');
}

# Start at the last released definitions, with a trigger clone already present.
ora_sql(q{
	CREATE EXTENSION ivorysql_ora VERSION '1.2';
	CREATE TABLE deliveries (id int) PARTITION BY RANGE (id);
	CREATE TABLE deliveries_p PARTITION OF deliveries DEFAULT;
	CREATE FUNCTION mark_delivery() RETURNS trigger LANGUAGE plpgsql
		AS $$ BEGIN RETURN NEW; END $$;
	CREATE TRIGGER delivery_parent BEFORE INSERT ON deliveries
		FOR EACH ROW EXECUTE FUNCTION mark_delivery();
	CREATE TRIGGER delivery_local BEFORE INSERT ON deliveries_p
		FOR EACH ROW EXECUTE FUNCTION mark_delivery();
	REVOKE EXECUTE ON FUNCTION mark_delivery() FROM PUBLIC;
});

my $counts = q{
	SELECT count(*) FILTER (WHERE object_name = 'DELIVERY_PARENT'),
		   count(*) FILTER (WHERE object_name = 'DELIVERY_LOCAL')
	FROM sys.%s WHERE object_type = 'TRIGGER'
};
my @views = qw(user_procedures all_procedures dba_procedures);
for my $view (@views)
{
	is(ora_sql(sprintf($counts, $view)), '2|1', "$view shows the clone at 1.2");
}
ora_sql('ALTER EXTENSION ivorysql_ora UPDATE');
for my $view (@views)
{
	my $query = sprintf($counts, $view);
	is(ora_sql($query), '1|1', "$view keeps both declarations after upgrade");
	is(ora_sql(qq{SET ROLE "1234567"; $query}),
		$view eq 'dba_procedures' ? '1|1' : '0|0',
		"$view respects visibility for a non-owner without EXECUTE");
}

$node->stop;
done_testing();
