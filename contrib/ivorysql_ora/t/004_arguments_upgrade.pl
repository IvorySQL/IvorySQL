# Copyright 2026 IvorySQL Global Development Team
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('arguments');
$node->init(extra => [qw(-m oracle -E UTF8 --no-locale)]);
$node->start;
$node->safe_psql('postgres', q{
	SET ivorysql.compatible_mode = oracle;
	SET ivorysql.identifier_case_switch = interchange;
	DROP EXTENSION ivorysql_ora CASCADE;
	CREATE EXTENSION ivorysql_ora VERSION '1.0';
	ALTER VIEW sys._ora_arguments RENAME TO unused_arguments;
});

# Reproduce the two projections used before package support. A dependent
# view checks that the upgrade preserves the original object and its filter.
my @views = qw(dba_arguments all_arguments user_arguments);
for my $view (@views)
{
	my $cases = $view ne 'all_arguments'
	  ? q{WHEN t.typtype = 'b'}
	  : q{WHEN (t.typtype = 'b' OR t.typtype = 'c') AND arg.pls_type IS NOT NULL
			 THEN sys.ora_case_trans(arg.pls_type::sys.oravarcharbyte)
		 WHEN t.typtype = 'b' AND arg.pls_type IS NULL};
	$node->safe_psql('postgres', qq{
		SET ivorysql.compatible_mode = pg;
		ALTER VIEW sys.$view RENAME TO unused_$view;
		CREATE VIEW sys.$view AS
		SELECT t.typname, CASE
			$cases THEN sys.ora_case_trans(t.oid::regtype::sys.oravarcharbyte(4000))
			WHEN t.typtype = 'd' AND t.typname = 'raw' THEN 'RAW'
			WHEN t.typtype = 'd' AND t.typname = 'blob' THEN 'BLOB'
			WHEN t.typtype = 'd' AND t.typname = 'clob' THEN 'CLOB'
			WHEN t.typtype = 'd' AND t.typname = 'nclob' THEN 'CLOB'
			WHEN t.typtype = 'd' AND t.typname = 'long' THEN 'LONG'
			WHEN t.typtype = 'd' AND t.typname = 'long_raw' THEN 'LONG_RAW'
			ELSE NULL END::sys.oravarcharbyte(30) AS pls_type, t.oid
		FROM pg_catalog.pg_type t CROSS JOIN (VALUES (NULL::text)) arg(pls_type)
		WHERE t.oid IN ('int4'::regtype, 'text'::regtype, 'sys.raw'::regtype);
		ALTER EXTENSION ivorysql_ora ADD VIEW sys.$view;
		CREATE VIEW public.check_$view AS SELECT typname, pls_type FROM sys.$view;
	});
}

sub argument_types
{
	my ($view) = @_;
	return $node->safe_psql('postgres', qq{
		SET ivorysql.compatible_mode = pg;
		SELECT typname, pls_type FROM public.check_$view ORDER BY typname;
	});
}

for my $view (@views)
{
	is(argument_types($view), "int4|INTEGER\nraw|RAW\ntext|TEXT",
		"$view reports legacy type names");
}
$node->safe_psql('postgres', q{
	SET ivorysql.compatible_mode = oracle;
	SET ivorysql.identifier_case_switch = interchange;
	ALTER EXTENSION ivorysql_ora UPDATE TO '1.1';
});
for my $view (@views)
{
	is(argument_types($view), "int4|INTEGER\nraw|\ntext|",
		"$view keeps only numeric PLS_TYPE after upgrade");
}

$node->stop;
done_testing();
