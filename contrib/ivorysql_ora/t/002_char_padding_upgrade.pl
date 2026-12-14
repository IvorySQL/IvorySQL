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

my $node = PostgreSQL::Test::Cluster->new('char_padding');
$node->init;
$node->start;
$node->safe_psql('postgres',
	"CREATE DATABASE padding TEMPLATE template0 ENCODING 'UTF8' LOCALE 'C'");

sub ora_sql
{
	my ($sql) = @_;
	return $node->safe_psql('padding',
		"SET ivorysql.identifier_case_switch = interchange; $sql",
		connect_to_oraport => 1);
}

ora_sql(q{
	DROP EXTENSION ivorysql_ora CASCADE;
	CREATE EXTENSION ivorysql_ora VERSION '1.0';
	CREATE TABLE pad_source (b char(5 byte), c char(5 char));
	INSERT INTO pad_source VALUES ('A', 'A');
});

# Fresh 1.0 installs already preserve padding. Restore the old bindings
# before building the index, as on a database created before the fix.
for my $type (qw(oracharbyte oracharchar))
{
	for my $suffix ('', 'byte')
	{
		my $result = $suffix eq 'byte' ? 'oravarcharbyte' : 'oravarcharchar';
		ora_sql(qq{
			CREATE OR REPLACE FUNCTION sys.orachar_oravarchar$suffix(sys.$type)
			RETURNS sys.$result AS '\$libdir/ivorysql_ora', 'rtrim'
			LANGUAGE C STRICT IMMUTABLE;
		});
	}
}

my $lengths = q{
	SELECT length(sys.orachar_oravarchar(b)), length(sys.orachar_oravarchar(c)),
	       length(sys.orachar_oravarcharbyte(b)), length(sys.orachar_oravarcharbyte(c))
	FROM pad_source
};
is(ora_sql($lengths), '1|1|1|1', 'legacy conversions trim all four inputs');
ora_sql(q{
	CREATE INDEX pad_ix ON pad_source (sys.orachar_oravarchar(b));
	ALTER EXTENSION ivorysql_ora UPDATE TO '1.1';
});
is(ora_sql($lengths), '5|5|5|5', 'upgrade restores all four padded conversions');

# Follow the documented upgrade procedure before using the existing index.
ora_sql('REINDEX INDEX public.pad_ix');
my $lookup = q{SELECT count(*) FROM pad_source
	WHERE sys.orachar_oravarchar(b) = 'A    '::sys.oravarcharchar};
is(ora_sql("SET enable_indexscan = off; SET enable_bitmapscan = off; $lookup"),
	'1', 'sequential scan finds the padded value');
my $use_index = 'SET enable_seqscan = off; SET enable_bitmapscan = off;';
like(ora_sql("$use_index EXPLAIN (COSTS OFF) $lookup"),
	qr/Index (?:Only )?Scan using pad_ix/, 'lookup uses the rebuilt index');
is(ora_sql("$use_index $lookup"), '1', 'index lookup finds the same row');

$node->stop;
done_testing();
