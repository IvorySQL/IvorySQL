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
#
# MEDIAN extension upgrade path (1.2 -> 1.3): the aggregate appears on
# upgrade, and an aggregate the user already defined with the same name and
# signature is left alone.  Also checks the binary_float -> NUMBER precision
# that median relies on.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('median_upgrade');
$node->init;
$node->start;

my $db = 'ivorysql';

# Statements run in Oracle parser mode (the extension script uses Oracle
# syntax, and the parser mode follows the session setting).  The extension
# script installs tables that COLLATE "c", which resolves under the
# interchange identifier case switch (the initdb default; the test cluster
# is initialized with -C normal).
sub ora_sql
{
	my ($sql) = @_;
	return $node->safe_psql(
		$db,
		"SET ivorysql.compatible_mode = oracle;\n"
		  . "SET ivorysql.identifier_case_switch = interchange;\n"
		  . $sql);
}

# 1.2 -> 1.3 upgrade creates the median aggregate.
ora_sql(q{DROP EXTENSION IF EXISTS ivorysql_ora CASCADE});
ora_sql(q{CREATE EXTENSION ivorysql_ora VERSION '1.2'});
is(ora_sql(q{SELECT count(*) FROM pg_proc WHERE proname = 'median' AND pronamespace = 'sys'::regnamespace}),
   '0', '1.2 install has no median aggregate');
ora_sql(q{ALTER EXTENSION ivorysql_ora UPDATE TO '1.3'});
is(ora_sql(q{SELECT count(*) FROM pg_proc WHERE proname = 'median' AND pronamespace = 'sys'::regnamespace}),
   '3', '1.3 upgrade creates the three median aggregates');
is(ora_sql(q{SELECT median(x) FROM (VALUES (100::sys.number), (200::sys.number), (400::sys.number)) AS t(x)}),
   '200', 'median works after a 1.2 -> 1.3 upgrade');
is(ora_sql(q{SELECT median('1234567'::binary_float)}),
   '1.234567E+006', 'median over binary_float keeps the value and the type');

# A user-defined aggregate with the same name and signature must survive the
# upgrade: the 1.2 -> 1.3 script creates sys.median only when no object with
# that signature exists and never drops anything.
ora_sql(q{DROP EXTENSION ivorysql_ora CASCADE});
ora_sql(q{CREATE EXTENSION ivorysql_ora VERSION '1.2'});
ora_sql(q{CREATE AGGREGATE sys.median(sys.number) (SFUNC = pg_catalog.array_append, STYPE = sys.number[], INITCOND = '{}')});
ora_sql(q{ALTER EXTENSION ivorysql_ora UPDATE TO '1.3'});
is(ora_sql(q{SELECT count(*) FROM pg_aggregate a JOIN pg_proc p ON p.oid = a.aggfnoid WHERE p.proname = 'median' AND p.pronamespace = 'sys'::regnamespace AND a.aggfinalfn = 0}),
   '1', 'pre-existing user aggregate is left alone');
is(ora_sql(q{SELECT count(*) FROM pg_proc WHERE proname = 'median_finalfn'}),
   '1', 'median_finalfn is still created by the upgrade');

done_testing();
