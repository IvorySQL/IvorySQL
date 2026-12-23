# Copyright (c) 2026, IvorySQL Global Development Team

use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

plan skip_all => 'readline required'
  if ($ENV{with_readline} // '') ne 'yes' || defined $ENV{SKIP_READLINE_TESTS};
eval { require IO::Pty; };
plan skip_all => 'IO::Pty required' if $@;

my $node = PostgreSQL::Test::Cluster->new('packages');
$node->init;
$node->start;
$node->safe_psql('postgres',
	q{CREATE PACKAGE "MixedPackage" AS value integer; END;},
	connect_to_oraport => 1);

my $h = $node->interactive_psql('postgres',
	extra_params => [ '--dbname', $node->connstr('postgres', 1) ]);
$h->set_query_timer_restart();
my $out = $h->query_until(qr/MixedPackage" /, "\\dk+ public.\"MixedP\t");
like($out, qr/public\."MixedPackage" /,
	'complete a quoted package name in a schema-qualified pattern');
ok($h->quit, 'interactive psql exits successfully');

done_testing();
