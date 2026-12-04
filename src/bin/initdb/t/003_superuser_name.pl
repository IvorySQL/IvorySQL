# Copyright (c) 2026, IvorySQL Global Development Team

# An Oracle-mode cluster can be initialized with a bootstrap superuser whose
# name needs quotes.  initdb creates the procedural languages with
# CREATE EXTENSION, whose scripts name their owner through @extowner@; the
# Oracle parser must not switch the case of that name, in any identifier
# case mode.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

for my $settings (
	[ 'ci-runner', 'interchange' ],
	[ 'ci-runner', 'normal' ],
	[ 'ci-runner', 'lowercase' ],
	[ 'john.doe', 'interchange' ])
{
	my ($user, $casemode) = @$settings;
	my $name = "${user}_${casemode}";
	$name =~ s/\W/_/g;

	my $node = PostgreSQL::Test::Cluster->new($name);
	$node->init(
		extra => [
			'--dbmode', 'oracle',
			'--case-conversion-mode', $casemode,
			'--username', $user
		],
		auth_extra => [ '--create-role', $user ]);
	$node->start;

	my $owners = $node->safe_psql(
		'postgres',
		"SELECT string_agg(lanname || '=' || lanowner::regrole::text, ',' ORDER BY lanname)"
		  . " FROM pg_language WHERE lanname IN ('plisql', 'plpgsql')",
		extra_params => [ '--username', $user ]);
	# psql output may keep a trailing carriage return on Windows
	$owners =~ s/\r\z//;
	is($owners, qq{plisql="$user",plpgsql="$user"},
		"superuser $user, case mode $casemode: languages owned by the superuser");

	$node->stop;
}

done_testing();
