# Copyright (c) 2026, IvorySQL Global Development Team
#
# Verify PRAGMA AUTONOMOUS_TRANSACTION local host resolution across
# listen_addresses fallbacks, PGHOST preservation, and relative / abstract
# unix_socket_directories configurations.

use strict;
use warnings FATAL => 'all';

use IPC::Run ();
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Socket qw(AF_INET AF_INET6 SOCK_STREAM IPPROTO_IPV6 IPV6_V6ONLY
  inet_aton inet_pton pack_sockaddr_in pack_sockaddr_in6);
use Test::More;

my @running_pgdatas;

END
{
	my $exit_code = $?;
	for my $pgdata (reverse @running_pgdatas)
	{
		system('pg_ctl', '--pgdata', $pgdata, '--mode', 'immediate', 'stop')
		  if -f "$pgdata/postmaster.pid";
	}
	$? = $exit_code;
}

sub start_pgdata
{
	my ($pgdata, $logfile, %env_mods) = @_;

	local %ENV = %ENV;
	delete $ENV{PGAPPNAME};
	while (my ($k, $v) = each %env_mods)
	{
		if (defined $v)
		{
			$ENV{$k} = $v;
		}
		else
		{
			delete $ENV{$k};
		}
	}

	# Register before launching pg_ctl so a startup timeout cannot orphan a
	# running postmaster.
	if (!grep { $_ eq $pgdata } @running_pgdatas)
	{
		push @running_pgdatas, $pgdata;
	}

	my $ret = PostgreSQL::Test::Utils::system_log(
		'pg_ctl', '--wait',
		'--pgdata' => $pgdata,
		'--log' => $logfile,
		'start');
	BAIL_OUT("pg_ctl start failed for $pgdata; see $logfile") if $ret != 0;
	return;
}

sub stop_pgdata
{
	my ($pgdata) = @_;

	my $ret = PostgreSQL::Test::Utils::system_log(
		'pg_ctl', '--wait',
		'--pgdata' => $pgdata,
		'--mode' => 'fast',
		'stop');
	BAIL_OUT("pg_ctl stop failed for $pgdata") if $ret != 0;
	@running_pgdatas = grep { $_ ne $pgdata } @running_pgdatas;
	return;
}

sub run_psql
{
	my ($host, $port, $sql, %env_mods) = @_;

	local %ENV = %ENV;
	delete $ENV{PGHOST};
	delete $ENV{PGPORT};
	while (my ($k, $v) = each %env_mods)
	{
		if (defined $v)
		{
			$ENV{$k} = $v;
		}
		else
		{
			delete $ENV{$k};
		}
	}

	my ($stdout, $stderr) = ('', '');
	my @cmd = (
		'psql', '-X', '-A', '-t', '-q',
		'-v', 'ON_ERROR_STOP=1',
		'-h', $host,
		'-p', $port,
		'-d', 'postgres');

	delete $ENV{PGHOSTADDR} unless exists $env_mods{PGHOSTADDR};
	my $ok = IPC::Run::run(\@cmd, '<', \$sql, '>', \$stdout, '2>', \$stderr);
	chomp $stdout;
	return ($ok ? 0 : ($? >> 8 || 1), $stdout, $stderr);
}

sub init_autonomous_objects
{
	my ($host, $port, %env_mods) = @_;

	my $setup_sql = q{
SET ivorysql.compatible_mode = oracle;
CREATE EXTENSION IF NOT EXISTS dblink;
CREATE TABLE IF NOT EXISTS auto_host_test (
	id INT,
	tag TEXT
);
CREATE OR REPLACE PROCEDURE auto_log_row(p_id INT, p_tag TEXT) AS $$
PRAGMA AUTONOMOUS_TRANSACTION;
BEGIN
	INSERT INTO auto_host_test VALUES (p_id, p_tag);
END;
$$ LANGUAGE plisql;
};

	my ($rc, $out, $err) = run_psql($host, $port, $setup_sql, %env_mods);
	is($rc, 0, "setup autonomous objects succeeded (err: $err)");
	return;
}

sub assert_autonomous_persists
{
	my ($host, $port, $id, $tag, $label, %env_mods) = @_;

	my $sql = qq{
SET ivorysql.compatible_mode = oracle;
BEGIN;
INSERT INTO auto_host_test VALUES ($id + 1000, 'rolled_back');
CALL auto_log_row($id, '$tag');
ROLLBACK;
SELECT id || ':' || tag FROM auto_host_test
WHERE id IN ($id, $id + 1000)
ORDER BY id;
};

	my ($rc, $out, $err) = run_psql($host, $port, $sql, %env_mods);
	is($rc, 0, "$label: autonomous transaction succeeded (err: $err)");
	is($out, "$id:$tag",
		"$label: autonomous write persisted across outer ROLLBACK");
	return;
}

# ---------------------------------------------------------------------------
# Test 1: Fallback to a working listener when the first address in
# listen_addresses ('::1, 127.0.0.1') is unavailable.
# ---------------------------------------------------------------------------
{
	my $node = PostgreSQL::Test::Cluster->new('fallback_loopback');
	$node->init;

	my $port = $node->port;
	$node->append_conf(
		'postgresql.conf', qq(
listen_addresses = '::1, 127.0.0.1'
ivorysql.listen_addresses = ''
unix_socket_directories = ''
));

	# Occupy [::1]:$port with an unlistening TCP socket (V6Only) when IPv6 is
	# available so postmaster cannot bind ::1 and any connection attempt to
	# ::1:$port immediately fails with ECONNREFUSED, exercising fallback to
	# 127.0.0.1.  If IPv6 is unavailable on this host, ::1 fails natively.
	my $v6_blocker;
	if (socket($v6_blocker, AF_INET6, SOCK_STREAM, 0))
	{
		setsockopt($v6_blocker, IPPROTO_IPV6, IPV6_V6ONLY, pack('i', 1));
		my $packed_v6 = inet_pton(AF_INET6, '::1');
		if (!defined $packed_v6
			|| !bind($v6_blocker, pack_sockaddr_in6($port, $packed_v6)))
		{
			close $v6_blocker;
			undef $v6_blocker;
		}
	}

	start_pgdata($node->data_dir, $node->logfile, PGHOST => undef);

	my $log = slurp_file($node->logfile);
	like(
		$log,
		qr/could not create listen socket for "::1"/,
		'fallback test: postmaster failed to bind ::1 and fell back to 127.0.0.1'
	);

	init_autonomous_objects('127.0.0.1', $port);
	assert_autonomous_persists('127.0.0.1', $port, 10, 'ipv4_fallback',
		'listen_addresses fallback ::1 -> 127.0.0.1');

	stop_pgdata($node->data_dir);
	close $v6_blocker if defined $v6_blocker;
}

# ---------------------------------------------------------------------------
# Test 1b: Fallback from unavailable loopback '::1' to a specific non-default
# listen address ('127.0.0.2') when 127.0.0.2 is locally bindable.
# ---------------------------------------------------------------------------
{
	my $probe_v4;
	my $can_bind_127_0_0_2 =
	     socket($probe_v4, AF_INET, SOCK_STREAM, 0)
	  && bind($probe_v4, pack_sockaddr_in(0, inet_aton('127.0.0.2')));
	close $probe_v4 if defined $probe_v4;

	if ($can_bind_127_0_0_2)
	{
		my $node = PostgreSQL::Test::Cluster->new('fallback_specific');
		$node->init;

		my $port = $node->port;
		$node->append_conf(
			'postgresql.conf', qq(
listen_addresses = '::1, 127.0.0.2'
ivorysql.listen_addresses = ''
unix_socket_directories = ''
));

		my $v6_blocker;
		if (socket($v6_blocker, AF_INET6, SOCK_STREAM, 0))
		{
			setsockopt($v6_blocker, IPPROTO_IPV6, IPV6_V6ONLY, pack('i', 1));
			my $packed_v6 = inet_pton(AF_INET6, '::1');
			if (!defined $packed_v6
				|| !bind($v6_blocker, pack_sockaddr_in6($port, $packed_v6)))
			{
				close $v6_blocker;
				undef $v6_blocker;
			}
		}

		start_pgdata($node->data_dir, $node->logfile, PGHOST => undef);

		my $log = slurp_file($node->logfile);
		like(
			$log,
			qr/could not create listen socket for "::1"/,
			'specific fallback test: postmaster failed to bind ::1 and fell back to 127.0.0.2'
		);

		init_autonomous_objects('127.0.0.2', $port);
		assert_autonomous_persists('127.0.0.2', $port, 11,
			'specific_fallback', 'listen_addresses fallback ::1 -> 127.0.0.2');

		stop_pgdata($node->data_dir);
		close $v6_blocker if defined $v6_blocker;
	}
}

# ---------------------------------------------------------------------------
# Test 2: Preserve PGHOST when listen_addresses = '*' and
# unix_socket_directories = '', while still using localhost when PGHOST is
# unset.
# ---------------------------------------------------------------------------
{
	my $node = PostgreSQL::Test::Cluster->new('pghost_wildcard');
	$node->init;

	my $port = $node->port;
	$node->append_conf(
		'postgresql.conf', qq(
listen_addresses = '*'
ivorysql.listen_addresses = ''
unix_socket_directories = ''
));

	# First verify wildcard + no socket works when PGHOST is unset.
	start_pgdata($node->data_dir, $node->logfile, PGHOST => undef);
	init_autonomous_objects('127.0.0.1', $port);
	assert_autonomous_persists('127.0.0.1', $port, 20, 'wildcard_no_pghost',
		'wildcard listen with PGHOST unset');

	# Configure password authentication and a .pgpass entry that matches ONLY
	# 127.0.0.1 (not localhost).  If autonomous connections wrongly overrode
	# PGHOST='127.0.0.1' with 'localhost', credential lookup would fail.
	my ($rc_u, $dbuser, $err_u) =
	  run_psql('127.0.0.1', $port, 'SELECT current_user;');
	is($rc_u, 0, "fetched bootstrap user (err: $err_u)");
	$dbuser =~ s/\s+$//;

	my $pass = 'auto_pghost_secret';
	my ($rc_p, undef, $err_p) = run_psql(
		'127.0.0.1',
		$port,
		qq{ALTER ROLE "$dbuser" WITH PASSWORD '$pass';});
	is($rc_p, 0, "set password on bootstrap role (err: $err_p)");

	stop_pgdata($node->data_dir);

	my $pgpassfile = $node->basedir . '/pgpass_pghost';
	unlink($pgpassfile);
	append_to_file($pgpassfile, "127.0.0.1:$port:*:$dbuser:$pass\n");
	chmod(0600, $pgpassfile) or die "chmod $pgpassfile failed: $!";

	unlink($node->data_dir . '/pg_hba.conf');
	$node->append_conf(
		'pg_hba.conf', qq(
host all all 127.0.0.1/32 scram-sha-256
host all all ::1/128 scram-sha-256
));

	start_pgdata(
		$node->data_dir, $node->logfile,
		PGHOST => '127.0.0.1',
		PGPASSFILE => $pgpassfile,
		PGPASSWORD => undef);

	# Sanity check: localhost cannot authenticate with this PGPASSFILE.
	my ($rc_local, undef, $err_local) = run_psql(
		'localhost',
		$port,
		'SELECT 1;',
		PGPASSFILE => $pgpassfile,
		PGPASSWORD => undef);
	isnt($rc_local, 0,
		'sanity check: localhost fails auth without matching pgpass entry');

	assert_autonomous_persists(
		'127.0.0.1', $port, 21, 'pghost_preserved',
		'wildcard listen preserves PGHOST for pgpass lookup',
		PGPASSFILE => $pgpassfile,
		PGPASSWORD => undef);

	stop_pgdata($node->data_dir);
}

# ---------------------------------------------------------------------------
# Test 3: Relative unix_socket_directories ('.', 'relsock', multi-dir
# fallback) and '@' abstract Unix socket names with listen_addresses = '' and
# PGHOST unset.
# ---------------------------------------------------------------------------
if ($use_unix_sockets)
{
	# Use a short directory under /tmp so DataDir-based socket paths stay well
	# below UNIXSOCK_PATH_BUFLEN regardless of build tree depth.
	my $short_dir = PostgreSQL::Test::Utils::tempdir_short();
	my $pgdata    = "$short_dir/d";
	my $logfile   = "$short_dir/server.log";
	my $port      = PostgreSQL::Test::Cluster::get_free_port();
	my $oraport   = PostgreSQL::Test::Cluster::get_free_port();

	PostgreSQL::Test::Utils::system_or_bail(
		'initdb', '--auth', 'trust', '--no-sync',
		'-m', 'oracle', '-C', 'normal',
		'--no-instructions', '--lc-messages=C',
		$pgdata);

	# Case 3a: unix_socket_directories = '.'
	append_to_file(
		"$pgdata/postgresql.conf", qq(
port = $port
ivorysql.port = $oraport
listen_addresses = ''
ivorysql.listen_addresses = ''
unix_socket_directories = '.'
));

	start_pgdata($pgdata, $logfile, PGHOST => undef);
	init_autonomous_objects($pgdata, $port);
	assert_autonomous_persists($pgdata, $port, 30, 'rel_dot',
		"relative unix_socket_directories='.'");
	stop_pgdata($pgdata);

	# Case 3b: relative subdirectory 'relsock'
	mkdir("$pgdata/relsock") or die "mkdir $pgdata/relsock failed: $!";
	append_to_file("$pgdata/postgresql.conf",
		"unix_socket_directories = 'relsock'\n");

	start_pgdata($pgdata, $logfile, PGHOST => undef);
	assert_autonomous_persists("$pgdata/relsock", $port, 31, 'rel_subdir',
		"relative unix_socket_directories='relsock'");
	stop_pgdata($pgdata);

	# Case 3c: multiple relative socket directories ('relsock, .')
	append_to_file("$pgdata/postgresql.conf",
		"unix_socket_directories = 'relsock, .'\n");

	start_pgdata($pgdata, $logfile, PGHOST => undef);
	assert_autonomous_persists($pgdata, $port, 32, 'rel_multi',
		"multiple relative unix_socket_directories='relsock, .'");
	stop_pgdata($pgdata);

	# Case 3d: '@' abstract socket name preserved unchanged (Linux only)
	if ($^O eq 'linux')
	{
		my $abstract_sock = "\@plisql_auto_$$";
		append_to_file("$pgdata/postgresql.conf",
			"unix_socket_directories = '$abstract_sock'\n");

		start_pgdata($pgdata, $logfile, PGHOST => undef);
		assert_autonomous_persists($abstract_sock, $port, 33, 'abstract_sock',
			"abstract unix_socket_directories='$abstract_sock'");
		stop_pgdata($pgdata);
	}
}

# ---------------------------------------------------------------------------
# Test 4: Loopback listener keeps 'localhost' as the .pgpass host lookup name
# and overrides an inherited PGHOSTADDR in the server environment.
# ---------------------------------------------------------------------------
{
	my $node = PostgreSQL::Test::Cluster->new('loopback_pgpass');
	$node->init;

	my $port = $node->port;
	$node->append_conf(
		'postgresql.conf', qq(
listen_addresses = '127.0.0.1'
ivorysql.listen_addresses = ''
unix_socket_directories = ''
));

	start_pgdata($node->data_dir, $node->logfile, PGHOST => undef);
	init_autonomous_objects('127.0.0.1', $port);

	my ($rc_u, $dbuser, $err_u) =
	  run_psql('127.0.0.1', $port, 'SELECT current_user;');
	is($rc_u, 0, "loopback pgpass: fetched bootstrap user (err: $err_u)");
	$dbuser =~ s/\s+$//;

	my $pass = 'loopback_localhost_secret';
	my ($rc_p, undef, $err_p) = run_psql(
		'127.0.0.1',
		$port,
		qq{ALTER ROLE "$dbuser" WITH PASSWORD '$pass';});
	is($rc_p, 0, "loopback pgpass: set password (err: $err_p)");

	stop_pgdata($node->data_dir);

	my $pgpassfile = $node->basedir . '/pgpass_localhost';
	unlink($pgpassfile);
	append_to_file($pgpassfile, "localhost:$port:*:$dbuser:$pass\n");
	chmod(0600, $pgpassfile) or die "chmod $pgpassfile failed: $!";

	unlink($node->data_dir . '/pg_hba.conf');
	$node->append_conf(
		'pg_hba.conf', qq(
host all all 127.0.0.1/32 scram-sha-256
host all all ::1/128 scram-sha-256
));

	# Start with PGHOST unset and a bogus inherited PGHOSTADDR so we verify
	# both (a) 'localhost' is used for .pgpass lookup and (b) inherited
	# PGHOSTADDR cannot hijack or mismatch the connection.
	start_pgdata(
		$node->data_dir, $node->logfile,
		PGHOST => undef,
		PGHOSTADDR => '192.0.2.99',
		PGPASSFILE => $pgpassfile,
		PGPASSWORD => undef);

	# Sanity check: connecting with host=127.0.0.1 alone does NOT match the
	# localhost-only .pgpass entry.
	my ($rc_ip, undef, undef) = run_psql(
		'127.0.0.1',
		$port,
		'SELECT 1;',
		PGPASSFILE => $pgpassfile,
		PGPASSWORD => undef);
	isnt($rc_ip, 0,
		'sanity check: bare 127.0.0.1 fails auth without localhost pgpass lookup'
	);

	assert_autonomous_persists(
		'localhost', $port, 40, 'loopback_localhost_pgpass',
		'listen_addresses=127.0.0.1 keeps localhost for .pgpass and clears PGHOSTADDR',
		PGHOSTADDR => '127.0.0.1',
		PGPASSFILE => $pgpassfile,
		PGPASSWORD => undef);

	stop_pgdata($node->data_dir);
}

# ---------------------------------------------------------------------------
# Test 5: Inherited PGHOSTADDR does not break multi-host loopback endpoints
# ('::1, 127.0.0.1') or wildcard/socket endpoints when PGHOST is unset.
# ---------------------------------------------------------------------------
{
	my $node = PostgreSQL::Test::Cluster->new('inherited_pghostaddr');
	$node->init;

	my $port = $node->port;
	$node->append_conf(
		'postgresql.conf', qq(
listen_addresses = '::1, 127.0.0.1'
ivorysql.listen_addresses = ''
unix_socket_directories = ''
));

	start_pgdata(
		$node->data_dir, $node->logfile,
		PGHOST => undef,
		PGHOSTADDR => '192.0.2.99');

	init_autonomous_objects('127.0.0.1', $port);
	assert_autonomous_persists('127.0.0.1', $port, 50, 'cleared_pghostaddr',
		'multi-host loopback ignores inherited PGHOSTADDR');

	stop_pgdata($node->data_dir);
}

# ---------------------------------------------------------------------------
# Test 6: Exclude addresses that this instance did not bind.
# (a) Unbindable non-local address '192.0.2.20, 127.0.0.1' is never tried.
# (b) When another PostgreSQL instance occupies '127.0.0.2' on the same port
#     and this instance configures '127.0.0.2, 127.0.0.1', autonomous writes
#     commit ONLY in this instance and never leak to the other instance.
# ---------------------------------------------------------------------------
{
	my $node = PostgreSQL::Test::Cluster->new('exclude_unbound');
	$node->init;

	my $port = $node->port;
	$node->append_conf(
		'postgresql.conf', qq(
listen_addresses = '192.0.2.20, 127.0.0.1'
ivorysql.listen_addresses = ''
unix_socket_directories = ''
));

	start_pgdata($node->data_dir, $node->logfile, PGHOST => undef);

	my $log = slurp_file($node->logfile);
	like(
		$log,
		qr/could not create listen socket for "192\.0\.2\.20"/,
		'unbound non-local test: postmaster failed to bind 192.0.2.20');

	init_autonomous_objects('127.0.0.1', $port);
	assert_autonomous_persists('127.0.0.1', $port, 60, 'exclude_nonlocal',
		'unbound non-local address excluded in favor of confirmed listener');

	stop_pgdata($node->data_dir);
}

{
	my $probe_v4;
	my $can_bind_127_0_0_2 =
	     socket($probe_v4, AF_INET, SOCK_STREAM, 0)
	  && bind($probe_v4, pack_sockaddr_in(0, inet_aton('127.0.0.2')));
	close $probe_v4 if defined $probe_v4;

	if ($can_bind_127_0_0_2)
	{
		my $shared_port = PostgreSQL::Test::Cluster::get_free_port();

		# Instance A occupies 127.0.0.2:$shared_port.
		my $other = PostgreSQL::Test::Cluster->new('other_inst',
			port => $shared_port);
		$other->init;
		$other->append_conf(
			'postgresql.conf', qq(
listen_addresses = '127.0.0.2'
ivorysql.listen_addresses = ''
unix_socket_directories = ''
));
		start_pgdata($other->data_dir, $other->logfile, PGHOST => undef);
		init_autonomous_objects('127.0.0.2', $shared_port);

		# Instance B configures '127.0.0.2, 127.0.0.1' on the same port:
		# 127.0.0.2 fails to bind (occupied by Instance A), 127.0.0.1 succeeds.
		my $target = PostgreSQL::Test::Cluster->new('target_inst',
			port => $shared_port);
		$target->init;
		$target->append_conf(
			'postgresql.conf', qq(
listen_addresses = '127.0.0.2, 127.0.0.1'
ivorysql.listen_addresses = ''
unix_socket_directories = ''
));
		start_pgdata($target->data_dir, $target->logfile, PGHOST => undef);

		my $log = slurp_file($target->logfile);
		like(
			$log,
			qr/could not create listen socket for "127\.0\.0\.2"/,
			'cross-instance isolation: target failed to bind 127.0.0.2');

		init_autonomous_objects('127.0.0.1', $shared_port);
		assert_autonomous_persists('127.0.0.1', $shared_port, 61,
			'target_only',
			'cross-instance isolation: autonomous write commits in target');

		my ($rc_o, $out_o, $err_o) = run_psql('127.0.0.2', $shared_port,
			'SELECT count(*) FROM auto_host_test WHERE id = 61;');
		is($rc_o, 0, "queried other instance cleanly (err: $err_o)");
		is($out_o, '0',
			'cross-instance isolation: unbound address did not route write to other instance'
		);

		stop_pgdata($target->data_dir);
		stop_pgdata($other->data_dir);
	}
}

done_testing();
