# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('remote_names');
$node->init;
$node->start;
my $host = $node->host;
my $port = $node->oraport;

$node->safe_psql('postgres', qq{
	CREATE EXTENSION postgres_fdw;
	CREATE TABLE public."REMOTE_TAB" (v integer);
	CREATE TABLE public.remote_tab (v integer);
	INSERT INTO public."REMOTE_TAB" VALUES (11);
	INSERT INTO public.remote_tab VALUES (22);
	CREATE SERVER remote_names FOREIGN DATA WRAPPER postgres_fdw
		OPTIONS (host '$host', port '$port', dbname 'postgres',
				 options '-c ivorysql.identifier_case_switch=interchange');
	CREATE USER MAPPING FOR CURRENT_USER SERVER remote_names;
	CREATE FOREIGN TABLE ft (v integer) SERVER remote_names
		OPTIONS (schema_name 'public', table_name 'REMOTE_TAB');
});

is($node->safe_psql('postgres', 'SELECT v FROM ft'), '11',
	'the foreign table selects its exact catalog name on the Oracle listener');
$node->safe_psql('postgres', 'UPDATE ft SET v = v + 100');
is($node->safe_psql('postgres',
	'SELECT v FROM public."REMOTE_TAB" UNION ALL SELECT v FROM public.remote_tab ORDER BY 1'),
	"22\n111", 'foreign writes change only the mapped table');

done_testing();
