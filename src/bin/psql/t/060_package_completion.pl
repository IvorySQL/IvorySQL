# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

if (!defined($ENV{with_readline}) || $ENV{with_readline} ne 'yes')
{
	plan skip_all => 'readline is not supported by this build';
}
if (defined($ENV{SKIP_READLINE_TESTS}))
{
	plan skip_all => 'SKIP_READLINE_TESTS is set';
}
eval { require IO::Pty; };
if ($@)
{
	plan skip_all => 'IO::Pty is needed to run this test';
}

my $node = PostgreSQL::Test::Cluster->new('package_completion');
$node->init(extra => [ '-m', 'oracle', '-C', 'normal' ]);
$node->start;

my $ora_port = $node->safe_psql('postgres', 'SHOW ivorysql.port');
my $ora_connstr = $node->connstr('postgres') . " port=$ora_port";
$node->safe_psql('postgres',
	q{CREATE PACKAGE ship_pkg AS item integer; END ship_pkg;},
	extra_params => [ '--dbname', $ora_connstr ]);
$node->safe_psql('postgres',
	q{CREATE TYPE ship_type AS OBJECT (id integer, MEMBER FUNCTION total RETURN integer);},
	extra_params => [ '--dbname', $ora_connstr ]);

# A type with methods has a pg_package entry.  If that entry is offered,
# the shared prefix is ambiguous and one Tab cannot complete the package.
my $h = $node->interactive_psql('postgres',
	extra_params => [ '--dbname', $ora_connstr ]);
$h->set_query_timer_restart();
my $out = $h->query("GRANT EXECUTE ON PACKAGE ship\t\n\\p\n\\r", verbose => 0);
like($out, qr/^GRANT EXECUTE ON PACKAGE ship_pkg\s*$/m,
	'package completion ignores the method namespace of an object type');
$h->quit;
$node->stop;
done_testing();
