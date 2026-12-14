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

use Cwd qw(abs_path);
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('binary_zero');
$node->init(extra => [qw(-m oracle -E UTF8 --no-locale)]);
$node->start;

# Seed negative zero via binary-compatible casts, bypassing Oracle text input.
# Compare the stored bits because the display format can hide a zero's sign.
my $file = abs_path(PostgreSQL::Test::Utils::tempdir()) . '/floats.bin';
my $result = $node->safe_psql(
	'postgres',
	q{
		SET ivorysql.compatible_mode = pg;
		COPY (SELECT id, f::sys.binary_float, d::sys.binary_double, f, d
			FROM (VALUES
				(1, '-0'::float4, '-0'::float8),
				(2, '-2'::float4, '-2'::float8),
				(3, NULL, NULL)
			) AS src(id, f, d)) TO :'file' WITH (FORMAT binary);
		CREATE TEMP TABLE floats (
			id int, f sys.binary_float, d sys.binary_double, pf float4, pd float8);
		COPY floats FROM :'file' WITH (FORMAT binary);
		SELECT id, encode(sys.binary_float_send(f), 'hex'),
			encode(sys.binary_double_send(d), 'hex'),
			encode(float4send(pf), 'hex'), encode(float8send(pd), 'hex')
		FROM floats ORDER BY id;
	},
	extra_params => [ '-v', "file=$file" ]);

is($result, join("\n",
		'1|80000000|8000000000000000|80000000|8000000000000000',
		'2|c0000000|c000000000000000|c0000000|c000000000000000',
		'3||||'),
	'binary COPY preserves negative zero in Oracle and PostgreSQL floats');

# A database upgraded from 1.0 must resolve the same unary operators as a
# fresh installation. Use stored IEEE negative zero as input to unary plus.
$node->safe_psql('postgres', q{
	SET ivorysql.compatible_mode = oracle;
	SET ivorysql.identifier_case_switch = interchange;
	DROP EXTENSION ivorysql_ora CASCADE;
	CREATE EXTENSION ivorysql_ora VERSION '1.0';
	ALTER EXTENSION ivorysql_ora UPDATE TO '1.1';
});
is($node->safe_psql('postgres', q{
	SET ivorysql.compatible_mode = pg;
	SET search_path = sys, pg_catalog;
	SELECT pg_typeof(-f) = 'sys.binary_float'::regtype,
		pg_typeof(+f) = 'sys.binary_float'::regtype,
		pg_typeof(-d) = 'sys.binary_double'::regtype,
		pg_typeof(+d) = 'sys.binary_double'::regtype,
		encode(sys.binary_float_send(+f), 'hex'),
		encode(sys.binary_double_send(+d), 'hex'),
		encode(float4send(-0::float4), 'hex'),
		encode(float8send(-0::float8), 'hex')
	FROM (SELECT '-0'::float4::sys.binary_float AS f,
	             '-0'::float8::sys.binary_double AS d) s;
}), 't|t|t|t|00000000|0000000000000000|80000000|8000000000000000',
	'upgraded unary operators normalize Oracle zero and preserve native float behavior');

$node->stop;
done_testing();
