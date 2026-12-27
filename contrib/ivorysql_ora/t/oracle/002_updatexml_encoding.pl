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

# Exercise UPDATEXML output in databases with different server encodings.
use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

plan skip_all => 'requires libxml'
  unless check_pg_config(qr/^#define USE_LIBXML 1/);

my $node = PostgreSQL::Test::Cluster->new('updatexml');
$node->init;
$node->start;

for my $enc (qw(LATIN1 LATIN9 EUC_JP KOI8R))
{
	my $db = lc $enc;
	$node->safe_psql('postgres',
		"CREATE DATABASE $db TEMPLATE template0 ENCODING '$enc' LOCALE 'C'");

	is($node->safe_psql($db,
			q{SELECT updatexml(XMLType('<r>old</r>'), '/r/text()', 'new')::text},
			connect_to_oraport => 1),
		'<r>new</r>', "$enc accepts a simple text replacement");

	is($node->safe_psql($db,
			q{SELECT existsnode(updatexml(XMLType('<r><x/></r>'), '/r/x',
				'<b a="&#x4E2D;">&#233;</b>'),
				'/r/b[string-length(@a)=1 and string-length(.)=1]')},
			connect_to_oraport => 1),
		'1', "$enc can read the replacement back");
}

# Compare the surviving comment in the database, before client conversion.
is($node->safe_psql('latin1',
		q{SELECT updatexml(XMLType('<!--' || chr(233) || '--><r/>'), '/', '')::text
			= '<!--' || chr(233) || '-->'},
		connect_to_oraport => 1),
	't', 'removing the root preserves the LATIN1 comment');

is($node->safe_psql('latin1',
		q{SELECT length(updatexml(XMLType('<r/>'), '/', '')::text)},
		connect_to_oraport => 1),
	'0', 'removing the only element leaves no XML declaration');

is($node->safe_psql('latin1',
		q{SELECT updatexml(XMLType('<!DOCTYPE r [<!ATTLIST r a CDATA "&#x4e2d;">]><r/>'),
			'/', '')::text LIKE '%&#20013;%'},
		connect_to_oraport => 1),
	't', 'root removal keeps a DTD default outside the LATIN1 repertoire');

is($node->safe_psql('postgres',
		q{SELECT updatexml(XMLType('<r><x/></r>'), '/ | /r/x', '<s/>',
			'/s', '<done/>')::text},
		connect_to_oraport => 1),
	'<done/>', 'replace the document element while retaining later XPath targets');

is($node->safe_psql('postgres',
		q{SELECT updatexml(XMLType('<r/>'), '/', '', '/', '<s/>')::text},
		connect_to_oraport => 1),
	'<s/>', 'install a new root after removing the previous one');

is($node->safe_psql('postgres',
		q{SELECT updatexml(XMLType('<r><x/></r>'), '/ | /r', '<s/>',
			'/s', '<done/>')::text},
		connect_to_oraport => 1),
	'<done/>', 'skip the old root when XPath selects both document and root');

# Even when libxml lacks an EUC-JP converter, a DTD default can be escaped.
is($node->safe_psql('euc_jp',
		q{SELECT updatexml(XMLType('<!DOCTYPE r [<!ATTLIST r a CDATA "x&#x1f600;y">]><r/>'),
			'/', '')::text LIKE '%"x&#128512;y"%'},
		connect_to_oraport => 1),
	't', 'preserve a DTD default outside the EUC-JP repertoire');

is($node->safe_psql('postgres',
		q{SELECT existsnode(updatexml(XMLType('<r/>'), '/', '<s xml:lang="en"/>'),
			'/s[@xml:lang="en"]')},
		connect_to_oraport => 1),
	'1', 'document replacement retains the reserved XML namespace');

is($node->safe_psql('postgres',
		q{SELECT existsnode(updatexml(XMLType('<r><x/></r>'), '/r/x',
			'<s><c xml:space="preserve"/></s>', '/r/s/c/@xml:space', 'default'),
			'/r/s/c[@xml:space="default"]')},
		connect_to_oraport => 1),
	'1', 'a later XPath pair can update a nested xml:space attribute');

$node->stop;
done_testing();
