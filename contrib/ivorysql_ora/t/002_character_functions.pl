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
# Character function cases outside the default UTF8 regression database.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('characters');
$node->init(extra => ['-m', 'oracle', '--no-locale', '--encoding=LATIN1']);
$node->start;

my $db = 'ivorysql';

# Use ASCII-only SQL so the client encoding does not affect these cases.
is( $node->safe_psql(
		$db,
		q{SELECT sys.asciistr('AB'::text || chr(196) || 'CDE'::text),
		         sys.asciistr(chr(196))},
		connect_to_oraport => 1),
	q{AB\00C4CDE|\00C4},
	'ASCIISTR converts LATIN1 characters in the middle and at the end');

SKIP:
{
	skip 'ICU collations unavailable', 1
	  unless $node->safe_psql($db,
		q{SELECT count(*) FROM pg_catalog.pg_collation
		  WHERE collprovider = 'i' AND collencoding IN (-1, pg_char_to_encoding('LATIN1'))});

	$node->safe_psql($db,
		q{CREATE COLLATION replace_ci
		  (provider = icu, locale = 'und-u-ks-level2', deterministic = false)});

	is( $node->safe_psql(
			$db,
			q{SELECT sys.replace('A'::text COLLATE replace_ci, 'a'::text, 'a'::text)
			         COLLATE "C" = 'a'::text},
			connect_to_oraport => 1),
		't',
		'REPLACE matches different bytes under a case-insensitive collation');
}

$node->stop;
done_testing();
