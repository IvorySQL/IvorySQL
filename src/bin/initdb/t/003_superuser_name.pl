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
	[ 'ci-@extschema@', 'interchange' ],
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
# The operating system user may itself be named ci-runner.
my $node = PostgreSQL::Test::Cluster->new('owner_probe');
my $admin = 'owner_admin';
my $connstr = "dbname=postgres user=$admin";
$node->init(
	extra => [ '-m', 'oracle', '-C', 'interchange', '-U', $admin ],
	auth_extra => [ '--create-role', $admin ]);
$node->start;
my $dir = PostgreSQL::Test::Utils::tempdir();
mkdir "$dir/extension" or die "mkdir: $!";
append_to_file("$dir/extension/owner_probe.control",
	"default_version = '1.0'\nrequires = 'plpgsql'\nmodule_pathname = 'probe'\n");
append_to_file("$dir/extension/owner_probe--1.0.sql", q{
	SELECT 'MODULE_PATHNAME', '@extschema:plpgsql@';
	CREATE TABLE @extschema@.direct_owner AS SELECT '@extowner@'::text AS who;
	ALTER TABLE @extschema@.direct_owner OWNER TO U&"CI-RUNNER";
	ALTER TABLE @extschema@.direct_owner OWNER TO @extowner@;
	GRANT SELECT ON direct_owner TO "ci-runner";
	GRANT @extowner@ TO keep_member;
	GRANT U&"ci-runner" TO drop_member;
	REVOKE @extowner@ FROM drop_member;
	GRANT "ci-runner" TO literal_member;
	-- The adjacent double quotes form one longer identifier.
	CREATE TABLE joined_name AS SELECT 1 AS @extowner@"z";
});
# Separately parsed SQL must not inherit the outer script's substitutions.
append_to_file("$dir/extension/owner_nested.control",
	"default_version = '1.0'\nrelocatable = true\n");
append_to_file("$dir/extension/owner_nested--1.0.sql", q{
	SELECT '@extowner@';
	CREATE TABLE prior_result AS SELECT read_prior() AS val;
	DO LANGUAGE plpgsql $$ BEGIN
		EXECUTE 'CREATE TABLE "' || 'ci-runner' || '" (i int)';
	END $$;
});
append_to_file("$dir/extension/owner_nested--1.0--1.1.sql", q{
	-- SELECT @extowner@::text FROM source_table;
	CREATE FUNCTION read_local() RETURNS text LANGUAGE sql AS
		$$SELECT "ci-runner"::text FROM source_table;$$;
	CREATE TABLE local_result AS SELECT read_local() AS val;
});
# In lowercase mode both explicit identifiers should read the lower column.
append_to_file("$dir/extension/owner_lower.control", "default_version = '1.0'\n");
append_to_file("$dir/extension/owner_lower--1.0.sql", q{
	CREATE TABLE lower_result AS
		SELECT "CI-RUNNER" AS folded, "ci-runner" AS unchanged FROM source_table;
	ALTER TABLE lower_result OWNER TO U&"ci-runner";
	ALTER TABLE lower_result OWNER TO @extowner@;
});
$dir =~ s!\\!/!g if $windows_os;
my $port = $node->safe_psql('postgres', 'SHOW ivorysql.port', connstr => $connstr);
$port =~ s/\r\z// if $windows_os;
my $result = $node->safe_psql(
	'postgres', q{
		SET extension_control_path = :'dir';
		CREATE ROLE U&"ci-runner" SUPERUSER;
		CREATE ROLE U&"CI-RUNNER";
		CREATE ROLE keep_member;
		CREATE ROLE drop_member;
		CREATE ROLE literal_member;
		SET ROLE U&"ci-runner";
		CREATE TABLE source_table(U&"ci-runner" text, U&"CI-RUNNER" text);
		INSERT INTO source_table VALUES ('lower', 'upper');
		CREATE FUNCTION read_prior() RETURNS text LANGUAGE sql AS
			$$SELECT "ci-runner"::text FROM source_table;$$;
		CREATE EXTENSION owner_probe;
		SELECT pg_get_userbyid(relowner) = current_user
			AND has_table_privilege('CI-RUNNER', oid, 'SELECT')
			AND (SELECT who = quote_ident(current_user) FROM direct_owner)
		FROM pg_class WHERE oid = 'direct_owner'::regclass;
		SELECT pg_has_role('keep_member', current_user, 'MEMBER')
			AND NOT pg_has_role('keep_member', 'CI-RUNNER', 'MEMBER')
			AND pg_has_role('literal_member', 'CI-RUNNER', 'MEMBER')
			AND NOT pg_has_role('literal_member', current_user, 'MEMBER');
		SELECT NOT pg_has_role('drop_member', current_user, 'MEMBER')
			AND NOT pg_has_role('drop_member', 'CI-RUNNER', 'MEMBER');
		CREATE EXTENSION owner_nested;
		SELECT val FROM prior_result;
		SELECT relname FROM pg_class WHERE relname IN ('ci-runner', 'CI-RUNNER');
		SELECT attname FROM pg_attribute
		WHERE attrelid = 'joined_name'::regclass AND attnum = 1;
	},
	connstr => $connstr,
	extra_params => [ '-p', $port, '--set', "dir=$dir" ]);
$result =~ s/\r\z// if $windows_os;
my @checks = split /\r?\n/, $result;
is($checks[0], 't', 'owner and explicit grantee after schema and module substitutions');
is($checks[1], 't', 'grant the substituted role and the explicit role separately');
is($checks[2], 't', 'revoke membership of the substituted role');
is($checks[3], 'upper', 'an existing SQL function keeps its case rules');
is($checks[4], 'CI-RUNNER', 'computed identifiers follow normal case conversion');
is($checks[5], 'CI-RUNNER"Z', 'a partial token match does not suppress case conversion');

# The function body matches the comment only after substitution.
$result = $node->safe_psql(
	'postgres', q{
		SET extension_control_path = :'dir';
		SET ROLE U&"ci-runner";
		ALTER EXTENSION owner_nested UPDATE TO '1.1';
		SELECT val FROM local_result;
	},
	connstr => $connstr,
	extra_params => [ '-p', $port, '--set', "dir=$dir" ]);
$result =~ s/\r\z// if $windows_os;
is($result, 'upper', 'a matching comment cannot affect a function body');

# initdb downcases all-uppercase user names, so exercise this case at run time.
$result = $node->safe_psql(
	'postgres', q{
		SET extension_control_path = :'dir';
		ALTER ROLE U&"CI-RUNNER" SUPERUSER;
		SET ivorysql.identifier_case_switch = lowercase;
		SET ROLE U&"CI-RUNNER";
		CREATE EXTENSION owner_lower;
		SELECT pg_get_userbyid(relowner), folded, unchanged
		FROM pg_class, lower_result WHERE oid = 'lower_result'::regclass;
	},
	connstr => $connstr,
	extra_params => [ '-p', $port, '--set', "dir=$dir" ]);
$result =~ s/\r\z// if $windows_os;
is($result, 'CI-RUNNER|lower|lower',
	'lowercase mode folds explicit identifiers but preserves the uppercase owner');
$node->stop;

done_testing();
