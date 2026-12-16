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
		connstr => 'postgres',
		extra_params => [ '--username', $user ]);
	# psql() chomps LF, but IPC::Run can leave CR on Windows.
	$owners =~ s/\r\z// if $windows_os;
	is($owners, qq{plisql="$user",plpgsql="$user"},
		"superuser $user, case mode $casemode: languages owned by the superuser");

	$node->stop;
}

# Use both spellings so that choosing the wrong owner can succeed silently.
my $node = PostgreSQL::Test::Cluster->new('owner_probe');
$node->init(extra => [ '-m', 'oracle', '-C', 'interchange' ]);
$node->start;
my $dir = PostgreSQL::Test::Utils::tempdir();
mkdir "$dir/extension" or die "mkdir: $!";
append_to_file("$dir/extension/owner_probe.control",
	"default_version = '1.0'\nrelocatable = true\n");
append_to_file("$dir/extension/owner_probe--1.0.sql", q{
	CREATE TABLE direct_owner AS SELECT '@extowner@'::text AS who;
	ALTER TABLE direct_owner OWNER TO @extowner@;
	CREATE TABLE sql_owner(i int);
	CREATE FUNCTION set_owner() RETURNS void LANGUAGE sql AS $$
		ALTER TABLE sql_owner OWNER TO @extowner@;
	$$;
	SELECT set_owner();
	CREATE TABLE dynamic_owner(i int);
	DO LANGUAGE plpgsql $$ BEGIN
		EXECUTE 'ALTER TABLE dynamic_owner OWNER TO @extowner@';
	END $$;
});
append_to_file("$dir/extension/owner_explicit.control",
	"default_version = '1.0'\nrelocatable = true\n");
append_to_file("$dir/extension/owner_explicit--1.0.sql", q{
	CREATE TABLE explicit_owner(i int);
	ALTER TABLE explicit_owner OWNER TO @extowner@;
	GRANT SELECT ON explicit_owner TO "ci-runner";
});
$dir =~ s!\\!/!g if $windows_os;
my $port = $node->safe_psql('postgres', 'SHOW ivorysql.port', connstr => 'postgres');
$port =~ s/\r\z// if $windows_os;
my $result = $node->safe_psql(
	'postgres', q{
		SET extension_control_path = :'dir';
		CREATE ROLE U&"ci-runner" SUPERUSER;
		CREATE ROLE U&"CI-RUNNER";
		SET ROLE U&"ci-runner";
		CREATE EXTENSION owner_probe;
		SELECT count(*) = 3 AND bool_and(pg_get_userbyid(relowner) = current_user)
			AND (SELECT who = quote_ident(current_user) FROM direct_owner)
		FROM pg_class WHERE relname IN ('direct_owner', 'sql_owner', 'dynamic_owner');
	},
	connstr => 'postgres',
	extra_params => [ '-p', $port, '--set', "dir=$dir" ]);
$result =~ s/\r\z// if $windows_os;
is($result, 't', 'preserve the extension owner in role names and literal data');

# An explicit quoted role must still follow the session's case rules.
$result = $node->safe_psql(
	'postgres', q{
		SET extension_control_path = :'dir';
		SET ROLE U&"ci-runner";
		CREATE EXTENSION owner_explicit;
		SELECT pg_get_userbyid(relowner) = current_user
			AND has_table_privilege('CI-RUNNER', oid, 'SELECT')
		FROM pg_class WHERE oid = 'explicit_owner'::regclass;
	},
	connstr => 'postgres',
	extra_params => [ '-p', $port, '--set', "dir=$dir" ]);
$result =~ s/\r\z// if $windows_os;
is($result, 't', 'do not change a literal grantee with the same spelling');
$node->stop;

done_testing();
