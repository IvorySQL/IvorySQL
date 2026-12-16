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

# Exercise identifier and literal substitutions in the same script.
my $dir = PostgreSQL::Test::Utils::tempdir();
mkdir "$dir/extension" or die "mkdir: $!";
append_to_file("$dir/extension/owner_probe.control",
	"default_version = '1.0'\nrelocatable = true\n");
append_to_file("$dir/extension/owner_probe--1.0.sql", q{
	-- An apostrophe here shouldn't affect the next substitution.
	CREATE TABLE owner_probe AS
		SELECT '@extowner@'::text AS owner_name,
			   $tag$@extowner@$tag$::text AS owner_dollar,
			   q'[it's @extowner@]'::text AS owner_oracle;
	ALTER TABLE owner_probe OWNER TO @extowner@;
	-- A quoted identifier can immediately follow TO without whitespace.
	ALTER TABLE owner_probe OWNER TO@extowner@;
});
$dir =~ s!\\!/!g if $windows_os;

my $probe = PostgreSQL::Test::Cluster->new('owner_probe');
# The Unicode probes below need a server encoding that supports U+3A800.
$probe->init(extra => [ '-m', 'oracle', '-C', 'interchange', '--encoding=UTF8' ]);
$probe->start;
# Cluster supplies PGHOST and PGPORT in the environment. A plain dbname
# avoids reparsing socket paths and overriding the Oracle port with the PG port.
my $port = $probe->safe_psql('postgres', 'SHOW ivorysql.port', connstr => 'postgres');
$port =~ s/\r\z// if $windows_os;
for my $role ('Mixed-Owner', 'ci-runner')
{
	# regrole itself switches the case of a quoted all-lowercase name.
	my $check = $role eq 'Mixed-Owner'
	  ? 'owner_name::regrole = relowner AND owner_dollar::regrole = relowner'
	  : 'owner_name = quote_ident(current_user) AND owner_dollar = owner_name';
	my $result = $probe->safe_psql(
		'postgres', qq{
			SET extension_control_path = :'probe_dir';
			CREATE ROLE U&"$role" SUPERUSER;
			SET ROLE U&"$role";
			CREATE EXTENSION owner_probe;
			SELECT $check
				AND owner_oracle = 'it''s ' || owner_name
				AND pg_get_userbyid(relowner) = current_user
			FROM owner_probe JOIN pg_class ON oid = 'owner_probe'::regclass;
			DROP EXTENSION owner_probe;
		},
		connstr => 'postgres',
		extra_params => [ '-p', $port, '--set', "probe_dir=$dir" ]);
	$result =~ s/\r\z// if $windows_os;
	is($result, 't', "owner substitution in identifiers and literals for $role");
}

# Exercise each script separately so a parser error cannot hide another.
sub install_probe
{
	my ($name, $script, $role, $check, $requires, $mode, $fixed_schema, $schema) = @_;
	$mode //= 'interchange';
	my $relocatable = $fixed_schema ? 'false' : 'true';
	my $control = "default_version = '1.0'\nrelocatable = $relocatable\n";
	$control .= "requires = '$requires'\n" if defined $requires;
	$control .= "schema = '$schema'\n" if defined $schema;
	append_to_file("$dir/extension/$name.control", $control);
	append_to_file("$dir/extension/$name--1.0.sql", $script);
	my ($status, $out, $err) = $probe->psql(
		'postgres', qq{
			SET extension_control_path = :'probe_dir';
			SET ROLE U&"$role";
			SET ivorysql.identifier_case_switch = '$mode';
			CREATE EXTENSION U&"$name";
			$check
		},
		on_error_stop => 1,
		connstr => 'postgres',
		extra_params => [ '-p', $port, '--set', "probe_dir=$dir" ]);
	$out =~ s/\r\z// if $windows_os;
	ok($status == 0 && $out eq 't', $name) or diag("$err\n$out");
}

install_probe('owner_function', q{
	CREATE TABLE function_probe(i int);
	CREATE FUNCTION owner_set() RETURNS void LANGUAGE sql AS $body$
		ALTER TABLE function_probe OWNER TO @extowner@;
	$body$;
	SELECT owner_set();
	COMMENT ON FUNCTION owner_set() IS 'owner: @extowner@';
}, 'ci-runner', q{
	DO LANGUAGE plpgsql $$ BEGIN PERFORM owner_set(); END $$;
	SELECT pg_get_userbyid(relowner) = current_user
		AND obj_description('owner_set()'::regprocedure, 'pg_proc')
			= 'owner: ' || quote_ident(current_user)
	FROM pg_class
	WHERE oid = 'function_probe'::regclass;
});

install_probe('owner_dynamic', q{
	CREATE TABLE dynamic_probe(i int);
	DO LANGUAGE plpgsql $body$
	BEGIN
		EXECUTE 'ALTER TABLE dynamic_probe OWNER TO @extowner@';
	END
	$body$;
}, 'ci-runner', q{
	SELECT pg_get_userbyid(relowner) = current_user FROM pg_class
	WHERE oid = 'dynamic_probe'::regclass;
});

install_probe('owner_mixed', q{
	DO $body$
	BEGIN
		EXECUTE 'CREATE TABLE mixed_probe AS SELECT ''@extowner@''::text AS @extowner@';
	END
	$body$ LANGUAGE plpgsql;
}, 'ci-runner', q{
	SELECT U&"ci-runner" = quote_ident(current_user) FROM mixed_probe;
});

install_probe('dep-1beta', 'SELECT 1;', 'Mixed-Owner', 'SELECT true;');
install_probe('owner_dependency', q{
	CREATE TABLE @extschema:dep-1beta@.schema_probe(i int);
	ALTER TABLE @extschema:dep-1beta@.schema_probe OWNER TO @extowner@;
}, 'Mixed-Owner', q{
	SELECT pg_get_userbyid(relowner) = current_user FROM pg_class
	WHERE oid = 'schema_probe'::regclass;
}, 'dep-1beta');

install_probe('owner_alias', q{
	CREATE TABLE alias_probe(@extowner@ int);
	INSERT INTO alias_probe VALUES (42);
	CREATE VIEW owner_view AS SELECT @extowner@ uescape FROM alias_probe;
}, 'ci-runner', 'SELECT uescape = 42 FROM owner_view;');

install_probe('owner_unicode', q{
	CREATE TABLE unicode_probe(i int);
	DO U&'BEGIN \0045XECUTE ''ALTER TABLE unicode_probe OWNER TO @extowner@''; END';
}, 'ci-runner', 'SELECT true;');

install_probe('owner_escape', q{
	CREATE TABLE escape_probe(i int);
	DO U&'BEGIN !0045XECUTE ''ALTER TABLE escape_probe OWNER TO @extowner@''; END'
		UESCAPE '!';
	CREATE TABLE owner_data AS SELECT U&'@extowner@' UESCAPE '@' AS name;
}, 'ci-runner', 'SELECT name = quote_ident(current_user) FROM owner_data;');

install_probe('owner_marker_escape', q{
	CREATE TABLE marker_probe(i int);
	DO U&'BEGIN @0045XECUTE ''ALTER TABLE marker_probe OWNER TO @extowner@''; END'
		UESCAPE '@';
}, 'ci-runner', 'SELECT true;');

# A language without a validator lets us test opaque bodies without PL/Python.
install_probe('owner_opaque', q{
	CREATE LANGUAGE probe_lang HANDLER plpgsql_call_handler;
	CREATE FUNCTION opaque_before() RETURNS text LANGUAGE probe_lang AS $py$
		return "" or '@extowner@'
	$py$;
	CREATE FUNCTION opaque_after() RETURNS text AS $py$
		return "" or '@extowner@'
	$py$ LANGUAGE probe_lang;
}, 'Mixed-Owner', q{
	SELECT count(*) = 2 FROM pg_proc
	WHERE proname IN ('opaque_before', 'opaque_after')
		AND prosrc LIKE '%''"Mixed-Owner"''%';
});

install_probe('owner_concat', q{
	DO LANGUAGE plpgsql $body$
	DECLARE
		suffix text := 'ok */';
	BEGIN
		EXECUTE 'CREATE TABLE part_probe AS SELECT 1 AS @extowner@ /*' || 'ok */';
		EXECUTE 'CREATE TABLE var_probe AS SELECT 2 AS @extowner@ /*' || suffix;
	END
	$body$;
}, 'Mixed-Owner', q{
	SELECT a."Mixed-Owner" + b."Mixed-Owner" = 3
	FROM part_probe a, var_probe b;
});

install_probe('owner_quoted_language', q{
	CREATE TABLE lang_probe(i int);
	DO LANGUAGE 'plisql' $body$
	BEGIN
		EXECUTE 'ALTER TABLE lang_probe OWNER TO @extowner@';
	END
	$body$;
}, 'ci-runner', 'SELECT true;');

install_probe('owner_language_ident', q{
	CREATE TABLE lang_ident(i int);
	DO LANGUAGE U&"pli!0073ql" UESCAPE '!' $body$
	BEGIN
		EXECUTE 'ALTER TABLE lang_ident OWNER TO @extowner@';
	END
	$body$;
}, 'ci-runner', q{
	SELECT pg_get_userbyid(relowner) = current_user FROM pg_class
	WHERE oid = 'lang_ident'::regclass;
});

install_probe('owner_outer_escape', q{
	CREATE TABLE outer_escape(i int);
	DO LANGUAGE U&"plisql" U&'begin execute ''alter table outer_escape owner to @extowner@''; end'
		UESCAPE 'U';
	DO U&'begin execute ''alter table outer_escape owner to @extowner@''; end'
		UESCAPE '&';
	CREATE TABLE escaped_data AS SELECT U&'@extowner@' UESCAPE 'M' AS val;
}, 'Mixed-Owner', q{
	SELECT val = quote_ident(current_user) AND pg_get_userbyid(relowner) = current_user
	FROM escaped_data, pg_class WHERE oid = 'outer_escape'::regclass;
});

install_probe('owner_normal_escape', q{
	CREATE TABLE normal_data AS SELECT U&'@extowner@' UESCAPE '-' AS val;
}, 'ci-runner', 'SELECT val = quote_ident(current_user) FROM normal_data;',
	undef, 'normal');

# A missing case guard can silently transfer ownership to the wrong role.
# Keep both roles present and compare OIDs, even where ALTER TABLE succeeds.
$probe->safe_psql('postgres', 'CREATE ROLE "CI-RUNNER" SUPERUSER;', connstr => 'postgres');
install_probe('owner_commands', q{
	CREATE TABLE owner_a(i int);
	CREATE TABLE owner_b(i int);
	CREATE TABLE owner_c(i int);
	CREATE TABLE owner_d(i int);
	CREATE TABLE owner_e(i int);
	CREATE TABLE owner_f(i int);
	CREATE TABLE owner_g(i int);
	CREATE TABLE owner_h(i int);
	CREATE TABLE owner_j(i int);
	DO LANGUAGE plpgsql $body$
	DECLARE
		tab text := 'owner_e';
		cmd text := 'ALTER TABLE owner_f OWNER TO @extowner@';
	BEGIN
		EXECUTE ('ALTER TABLE owner_a OWNER TO @extowner@');
		EXECUTE ('ALTER TABLE owner_b ' || 'OWNER TO @extowner@');
		EXECUTE 'ALTER TABLE owner_c OWNER TO @extowner@'::text;
		EXECUTE format('ALTER TABLE %I OWNER TO @extowner@', 'owner_d');
		EXECUTE 'ALTER TABLE ' || quote_ident(tab) || ' OWNER TO @extowner@';
		EXECUTE cmd;
		EXECUTE pg_catalog.format('ALTER TABLE %1$I OWNER TO @extowner@', 'owner_g');
		EXECUTE format('ALTER TABLE %s OWNER TO @extowner@', 'owner_h');
		EXECUTE 'ALTER TABLE ' || pg_catalog.quote_ident('owner_j')
			|| ' OWNER TO @extowner@';
		EXECUTE format('CREATE TABLE stored_owner AS SELECT %L::text AS val',
			'@extowner@');
	END
	$body$;
}, 'ci-runner', q{
	SELECT (SELECT val = quote_ident(current_user) FROM stored_owner)
		AND count(*) = 9 AND bool_and(relowner = (SELECT oid FROM pg_roles
		WHERE rolname = current_user))
	FROM pg_class WHERE relname IN
		('owner_a','owner_b','owner_c','owner_d','owner_e','owner_f',
		 'owner_g','owner_h','owner_j');
});

$probe->safe_psql('postgres', 'CREATE ROLE bob SUPERUSER;', connstr => 'postgres');
install_probe('owner_delimiters', q{
	CREATE TABLE owner_plain AS SELECT U&'x' AS "@extowner@";
}, 'bob', q{SELECT "bob" = 'x' FROM owner_plain;}, undef, 'normal');

install_probe('owner_target', q{
	CREATE TABLE owner_schema AS
		SELECT '@extowner@' AS who, U&'@extschema@' UESCAPE '@' AS ns;
}, 'Mixed-Owner', q{
	SELECT who = quote_ident(current_user) AND ns = 'public' FROM owner_schema;
}, undef, 'interchange', 1);

install_probe('owner_repeated', q{
	CREATE TABLE owner_repeat(i int);
	CREATE TABLE owner_fmtcast(i int);
	CREATE TABLE owner_qualified(i int);
	DO LANGUAGE plpgsql $body$
	DECLARE
		cmd text := 'ALTER TABLE owner_repeat OWNER TO @extowner@';
	BEGIN
		EXECUTE cmd;
		EXECUTE cmd;
		EXECUTE cmd::pg_catalog.text;
		EXECUTE pg_catalog.format('ALTER TABLE owner_fmtcast OWNER TO @extowner@'::text);
		EXECUTE 'ALTER TABLE owner_qualified OWNER TO @extowner@'::pg_catalog.text;
	END
	$body$;
}, 'ci-runner', q{
	SELECT count(*) = 3 AND bool_and(pg_get_userbyid(relowner) = current_user)
	FROM pg_class WHERE relname IN ('owner_repeat','owner_fmtcast','owner_qualified');
});

install_probe('owner_shared', q{
	DO LANGUAGE plpgsql $body$
	BEGIN
		EXECUTE pg_catalog.format(
			'CREATE TABLE owner_shared_arg AS SELECT ''%1$s''::text AS %1$s',
			'@extowner@');
	END
	$body$;
}, 'ci-runner', q{
	SELECT U&"ci-runner" = quote_ident(current_user) FROM owner_shared_arg;
});

# The same command text can also be read as data. Its initializer must
# stay untouched if the variable is reassigned or used outside EXECUTE.
install_probe('owner_cmd_data', q{
	DO LANGUAGE plpgsql $body$
	DECLARE
		cmd text := 'SELECT 1 AS @extowner@';
	BEGIN
		CREATE TABLE cmd_data AS SELECT cmd AS val;
		EXECUTE cmd;
		EXECUTE cmd;
	END
	$body$;
}, 'Mixed-Owner', q{
	SELECT val = 'SELECT 1 AS ' || quote_ident(current_user) FROM cmd_data;
});

install_probe('owner_exception', q{
	DO LANGUAGE plpgsql $body$
	BEGIN
		EXECUTE 'SELECT ''@extowner@';
	EXCEPTION WHEN syntax_error THEN
		CREATE TABLE owner_caught(i int);
		EXECUTE 'ALTER TABLE owner_caught OWNER TO @extowner@';
	END
	$body$;
}, 'ci-runner', q{
	SELECT pg_get_userbyid(relowner) = current_user FROM pg_class
	WHERE oid = 'owner_caught'::regclass;
});

# A speculative scan must respect deferred validation just as EXECUTE
# respects a PL exception handler. Verify the stored source, too.
install_probe('owner_deferred', q{
	SET LOCAL check_function_bodies = off;
	CREATE FUNCTION owner_deferred_sql() RETURNS text LANGUAGE sql
		AS $$SELECT '@extowner@$$;
	CREATE FUNCTION owner_deferred_pl() RETURNS text LANGUAGE plpgsql
		AS $$BEGIN RETURN '@extowner@; END$$;
}, 'ci-runner', q{
	SELECT count(*) = 2 AND bool_and(position(quote_ident(current_user) IN prosrc) > 0)
	FROM pg_proc WHERE proname IN ('owner_deferred_sql', 'owner_deferred_pl');
});

# Decoding a string can reproduce a literal scan marker even when it
# doesn't appear in the original source. In an assertion build this is
# the exact first marker and site 0, which refers to data, not an identifier.
install_probe('owner_marker_data', q{
	CREATE TABLE owner_marker_data AS SELECT '@extowner@'::text AS val;
	DO LANGUAGE plpgsql U&'BEGIN EXECUTE ''SELECT 1 AS "\006112345678abcdef010f"''; END';
}, 'ci-runner', q{
	SELECT val = quote_ident(current_user) FROM owner_marker_data;
});

# Joining fragments must not manufacture an edit for the stored literal.
install_probe('owner_marker_join', q{
	CREATE TABLE join_data AS SELECT '@extowner@'::text AS val;
	DO LANGUAGE plpgsql $body$
	BEGIN
		EXECUTE 'SELECT 1 AS "a12345678' || 'abcdef010f"';
		EXECUTE format('SELECT 1 AS "a12345678%s"', 'abcdef010f');
		EXECUTE 'CREATE TABLE join_real AS SELECT 1 AS @extowner@';
	END
	$body$;
}, 'ci-runner', q{
	SELECT val = quote_ident(current_user) AND U&"ci-runner" = 1
	FROM join_data, join_real;
});

# The routine lexer, rather than the first semicolon, delimits each body.
# Both case variants exist. Successful execution alone is insufficient.
install_probe('owner_bare', q{
	CREATE TABLE bare_as(i int);
	CREATE TABLE bare_is(i int);
	CREATE TABLE bare_fn(i int);
	CREATE OR REPLACE PROCEDURE owner_as() AS
	BEGIN
		NULL;
		EXECUTE 'ALTER TABLE bare_as OWNER TO @extowner@';
	END;
	CREATE PROCEDURE owner_is() IS
		cmd text := 'ALTER TABLE bare_is OWNER TO @extowner@';
	BEGIN
		IF true THEN
			BEGIN
				EXECUTE cmd;
			END;
		END IF;
	END;
	CREATE FUNCTION bare_func() RETURN integer IS
	BEGIN
		EXECUTE 'ALTER TABLE bare_fn OWNER TO @extowner@';
		RETURN 1;
	END;
	CALL owner_as();
	CALL owner_is();
	SELECT bare_func();
	CREATE TABLE after_body AS SELECT '@extowner@'::text AS val;
}, 'ci-runner', q{
	SELECT count(*) = 3 AND bool_and(pg_get_userbyid(relowner) = current_user)
		AND (SELECT val = quote_ident(current_user) FROM after_body)
	FROM pg_class WHERE relname IN ('bare_as','bare_is','bare_fn');
});

# Check the actual owner: both case variants exist, so the wrong ALTER
# would also succeed.  Text after each block must remain literal data.
for my $block (
	[ 'begin', 'BEGIN' ],
	[ 'declare', 'DECLARE v integer := 1; BEGIN' ],
	[ 'label', '<<owner_label>> BEGIN' ])
{
	my ($kind, $header) = @$block;
	my $table = "anon_$kind";
	install_probe("owner_anon_$kind", qq{
		CREATE TABLE $table(i int);
		$header
			NULL;
			IF true THEN
				EXECUTE 'ALTER TABLE $table OWNER TO \@extowner\@';
			END IF;
		END;
		CREATE TABLE ${table}_data AS SELECT '\@extowner\@'::text AS val;
	}, 'ci-runner', qq{
		SELECT pg_get_userbyid(relowner) = current_user
			AND (SELECT val = quote_ident(current_user) FROM ${table}_data)
		FROM pg_class WHERE oid = '$table'::regclass;
	});
}

install_probe('owner_percent_escape', q{
	DO U&'BEGIN
		EXECUTE pg_catalog.format(''CREATE TABLE pct AS SELECT 1 AS %%s'', ''@extowner@'');
		EXECUTE format(''CREATE TABLE pct_pos AS SELECT ''''%%%%'''' AS val, 2 AS %%1$20s'', ''@extowner@'');
	END' UESCAPE '%';
}, 'ci-runner', q{
	SELECT pct.U&"ci-runner" = 1 AND pct_pos.U&"ci-runner" = 2 AND val = '%'
	FROM pct, pct_pos;
});

install_probe('owner_numbers', q{
	CREATE TABLE fmt_number(i int);
	DO LANGUAGE plpgsql $body$
	BEGIN
		EXECUTE format('ALTER TABLE fmt_number OWNER TO %s /* %s */',
					   '@extowner@', 1);
		EXECUTE format('CREATE TABLE fmt_digits AS SELECT %2$s AS %1$s',
					   '@extowner@', ((0x1)));
		EXECUTE format('CREATE TABLE fmt_cast AS SELECT %s AS @extowner@',
					   CAST(1 AS integer));
		EXECUTE format('CREATE TABLE fmt_sum AS SELECT %s AS @extowner@', (1 + 0));
		EXECUTE format('CREATE TABLE fmt_signed AS SELECT %s AS @extowner@', -1);
		EXECUTE format('CREATE TABLE fmt_large AS SELECT %s AS @extowner@',
					   2147483648::bigint);
	END
	$body$;
}, 'ci-runner', q{
	SELECT pg_get_userbyid(relowner) = current_user
		AND (SELECT U&"ci-runner" = 1 FROM fmt_digits)
		AND (SELECT U&"ci-runner" = 1 FROM fmt_cast)
		AND (SELECT U&"ci-runner" = 1 FROM fmt_sum)
		AND (SELECT U&"ci-runner" = -1 FROM fmt_signed)
		AND (SELECT U&"ci-runner" = 2147483648 FROM fmt_large)
	FROM pg_class WHERE oid = 'fmt_number'::regclass;
});

# The substitution supplies exactly two hex digits of a surrogate pair.
$probe->safe_psql('postgres', 'CREATE ROLE aa SUPERUSER; CREATE SCHEMA aa;',
	connstr => 'postgres');
install_probe('owner_hex', q{
	CREATE TABLE aa.hex_owner AS
		SELECT U&'\D8@extowner@\DC00' AS a,
			   U&'!D8@extschema@!DC00' UESCAPE '!' AS b;
}, 'aa', q{
	SELECT a = b AND a = U&'\D8aa\DC00' FROM aa.hex_owner;
}, undef, 'normal', 1, 'aa');

$probe->safe_psql('postgres', 'CREATE ROLE a SUPERUSER;',
	connstr => 'postgres');
install_probe('owner_hex_pair', q{
	CREATE TABLE adjacent_digits AS
		SELECT U&'\D8@extowner@@extowner@\DC00' AS val;
}, 'a', q{
	SELECT val = U&'\D8aa\DC00' FROM adjacent_digits;
}, undef, 'normal');

install_probe('owner_hex_dep', q{
	CREATE TABLE hex_dep AS
		SELECT U&'\D8@extschema:owner_hex@\DC00' AS a,
			   '@extowner@'::text AS b;
}, 'ci-runner', q{
	SELECT a = U&'\D8aa\DC00' AND b = quote_ident(current_user) FROM hex_dep;
}, 'owner_hex');

install_probe('owner_equivalent', q{
	CREATE TABLE owner_const(i int);
	CREATE TABLE owner_cast(i int);
	CREATE TABLE owner_width(i int);
	DO LANGUAGE plpgsql $body$
	DECLARE
		cmd CONSTANT pg_catalog.text := 'ALTER TABLE owner_const OWNER TO @extowner@';
	BEGIN
		EXECUTE (cmd);
		EXECUTE CAST(cmd AS text);
		EXECUTE format(CAST(('ALTER TABLE owner_cast OWNER TO %s') AS text),
			('@extowner@')::pg_catalog.text);
		EXECUTE format('ALTER TABLE %2$*1$I OWNER TO @extowner@', 20, 'owner_width');
		EXECUTE format('CREATE TABLE owner_padding AS SELECT %1$L::text AS %1$*2$s',
			'@extowner@', 30);
	END
	$body$;
}, 'ci-runner', q{
	SELECT count(*) = 3 AND bool_and(pg_get_userbyid(relowner) = current_user)
		AND (SELECT U&"ci-runner" = quote_ident(current_user) FROM owner_padding)
	FROM pg_class WHERE relname IN ('owner_const','owner_cast','owner_width');
});

# Library upgrades replay existing catalog names, including grants to
# roles that differ only by case. Check the OIDs and caller's setting.
my $acl_result = $probe->safe_psql(
	'postgres', q{
		BEGIN;
		SET LOCAL client_min_messages = warning;
		DROP EXTENSION ivorysql_ora CASCADE;
		SET LOCAL ivorysql.identifier_case_switch = interchange;
		CREATE EXTENSION ivorysql_ora VERSION '1.1';
		SET LOCAL ivorysql.identifier_case_switch = normal;
		CREATE ROLE "acl-reader";
		CREATE ROLE "ACL-READER";
		ALTER FUNCTION sys.regexp_instr(text, text, integer) OWNER TO "ci-runner";
		REVOKE EXECUTE ON FUNCTION sys.regexp_instr(text, text, integer) FROM PUBLIC;
		GRANT EXECUTE ON FUNCTION sys.regexp_instr(text, text, integer) TO "acl-reader" WITH GRANT OPTION;
		SET LOCAL ivorysql.identifier_case_switch = interchange;
		SET LOCAL ivorysql.enable_case_switch = on;
		ALTER EXTENSION ivorysql_ora UPDATE TO '1.2';
		SELECT p.prosrc = 'ora_regexp_instr_number'
		    AND p.prorettype = 'sys.number'::regtype
		    AND pg_get_userbyid(proowner) = 'ci-runner'
		    AND has_function_privilege(
		        (SELECT oid FROM pg_roles WHERE rolname = 'acl-reader'),
		        p.oid, 'EXECUTE WITH GRANT OPTION')
		    AND NOT has_function_privilege(
		        (SELECT oid FROM pg_roles WHERE rolname = 'ACL-READER'),
		        p.oid, 'EXECUTE')
		    AND current_setting('ivorysql.enable_case_switch')::boolean
		    FROM pg_proc p WHERE p.oid='sys.regexp_instr(text,text,integer)'::pg_catalog.regprocedure;
		ROLLBACK;
	},
	connstr => 'postgres',
	extra_params => [ '-p', $port ]);
$acl_result =~ s/\r\z// if $windows_os;
is($acl_result, 't', 'upgrade preserves owner, grants and case setting');

$probe->stop;

done_testing();
