# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('numeric_star');
$node->init;
$node->start;
my $dir = PostgreSQL::Test::Utils::tempdir;

# Keep the alias in a separate table so NUMBER cannot mask a missed NUMERIC.
$node->safe_psql('postgres', q{
	CREATE TABLE public.star_alias (a NUMERIC(*,2), b pg_catalog.timestamp(3));
	CREATE TABLE public.star_number (a NUMBER(*,0), b NUMBER(*,-2), c NUMBER(38,2));
	INSERT INTO public.star_alias (a) VALUES (123.456);
	INSERT INTO public.star_number VALUES (1.6, 12345.6, 1.236);
}, connect_to_oraport => 1);

my $attrs = q{
	SELECT attrelid::regclass, attnum, atttypid, atttypmod
	FROM pg_catalog.pg_attribute
	WHERE attrelid IN ('public.star_alias'::regclass, 'public.star_number'::regclass)
	  AND attnum > 0 AND NOT attisdropped
	ORDER BY attrelid::regclass::text, attnum
};
my $expected = $node->safe_psql('postgres', $attrs);

for my $port ($node->port, $node->oraport)
{
	for my $format ('plain', 'custom')
	{
		my $db = "restore_${port}_$format";
		my $file = "$dir/$db";
		$node->safe_psql('postgres', "CREATE DATABASE $db");
		$node->command_ok(
			[ 'pg_dump', "--port=$port", '--dbname=postgres', '--table=public.star_*',
			  "--format=$format", "--file=$file", '--no-sync' ],
			"dump $format on port $port");

		my @target = ('--port=' . $node->port, "--dbname=$db", '--single-transaction');
		if ($format eq 'plain')
		{
			# Check the setting before commit, while SET LOCAL is still in effect.
			$node->command_ok(
				[ 'psql', '-X', @target, '--set=ON_ERROR_STOP=1', "--file=$file",
				  '-c', q{SELECT 1 / ((current_setting('ivorysql.compatible_mode') = 'pg')::int)} ],
				"restore $db on PG port without leaking Oracle mode");
		}
		else
		{
			$node->command_ok(
				[ 'pg_restore', @target, '--exit-on-error', $file ],
				"restore $db on PG port");
		}

		is($node->safe_psql($db, $attrs), $expected, "$db preserves types and typmods");
		is($node->safe_psql($db, q{
			SELECT count(*) FROM public.star_alias x, public.star_number y
			WHERE x.a = 123.46 AND y.a = 2 AND y.b = 12300 AND y.c = 1.24
		}), '1', "$db preserves rounded values");
	}
}

$node->stop;
done_testing();
