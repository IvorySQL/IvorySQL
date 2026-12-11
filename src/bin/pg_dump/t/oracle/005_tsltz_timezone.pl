# Copyright (c) 2026, IvorySQL Global Development Team

# TIMESTAMP WITH LOCAL TIME ZONE values are printed without a UTC offset, as
# wall-clock time in the session time zone.  pg_dump runs in UTC and records
# that in a TIMEZONE archive entry, so a restore reads the values back as the
# same instants whatever the dump and restore time zones are, including
# values in a daylight-saving overlap.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $tempdir = PostgreSQL::Test::Utils::tempdir;
my $node = PostgreSQL::Test::Cluster->new('tsltz_dump');
$node->init;
$node->start;

foreach my $db (qw(ltz_src ltz_plain ltz_custom ltz_ny ltz_old))
{
	$node->safe_psql('postgres', "CREATE DATABASE $db",
		connect_to_oraport => 1);
}

# 2024-11-03 05:30 UTC is 01:30 EDT, an hour that occurs twice in
# America/New_York.
$node->safe_psql('ltz_src', q{
	SET TimeZone = 'UTC';
	CREATE TABLE ltz (id integer, l TIMESTAMP WITH LOCAL TIME ZONE);
	INSERT INTO ltz VALUES (1, TIMESTAMP '2024-01-02 04:00:00');
	INSERT INTO ltz VALUES (2, TIMESTAMP '2024-11-03 05:30:00');
	INSERT INTO ltz VALUES (3, NULL);
}, connect_to_oraport => 1);

my $epochs = q{
	SELECT id, extract(epoch from l::timestamptz) FROM ltz ORDER BY id
};
my $expected = $node->safe_psql('ltz_src', $epochs, connect_to_oraport => 1);
is($expected, "1|1704168000.000000\n2|1730611800.000000\n3|",
	'source instants');

sub check_instants
{
	my ($db, $label) = @_;
	is($node->safe_psql($db, $epochs, connect_to_oraport => 1),
		$expected, "$label: same instants after restore");
}

# Plain dump taken in Asia/Shanghai, restored in UTC.
my $plain = "$tempdir/ltz.sql";
{
	local $ENV{PGTZ} = 'Asia/Shanghai';
	$node->command_ok(['pg_dump', '-f', $plain, '-d', 'ltz_src'],
		'plain dump in Asia/Shanghai');
}
like(slurp_file($plain), qr/^SET timezone = 'UTC';$/m,
	'plain dump sets the dump time zone');
{
	local $ENV{PGTZ} = 'UTC';
	$node->command_ok(
		['psql', '-X', '-v', 'ON_ERROR_STOP=1', '-p', $node->oraport,
		 '-d', 'ltz_plain', '-f', $plain],
		'plain restore in UTC');
}
check_instants('ltz_plain', 'plain dump Asia/Shanghai -> UTC');

# Custom archive taken in Asia/Shanghai, restored in UTC.
my $custom = "$tempdir/ltz.dump";
{
	local $ENV{PGTZ} = 'Asia/Shanghai';
	$node->command_ok(['pg_dump', '-Fc', '-f', $custom, '-d', 'ltz_src'],
		'custom dump in Asia/Shanghai');
}
{
	local $ENV{PGTZ} = 'UTC';
	$node->command_ok(
		['pg_restore', '--exit-on-error', '-p', $node->oraport,
		 '-d', 'ltz_custom', $custom],
		'custom restore in UTC');
}
check_instants('ltz_custom', 'custom dump Asia/Shanghai -> UTC');

# Same zone on both sides, but the value falls in a DST overlap.
my $ny = "$tempdir/ltz_ny.dump";
{
	local $ENV{PGTZ} = 'America/New_York';
	$node->command_ok(['pg_dump', '-Fc', '-f', $ny, '-d', 'ltz_src'],
		'custom dump in America/New_York');
	$node->command_ok(
		['pg_restore', '--exit-on-error', '-p', $node->oraport,
		 '-d', 'ltz_ny', $ny],
		'custom restore in America/New_York');
}
check_instants('ltz_ny', 'DST overlap America/New_York -> America/New_York');

# An archive without a TIMEZONE entry, as written by an older pg_dump, must
# not get a time zone forced on its restore.
my $olddir = "$tempdir/ltz_old";
$node->command_ok(['pg_dump', '-Fd', '-f', $olddir, '-d', 'ltz_src'],
	'directory dump');
{
	my $toc = "$olddir/toc.dat";
	open(my $fh, '<:raw', $toc) or die "could not open $toc: $!";
	my $content = do { local $/; <$fh> };
	close($fh);
	my $n = ($content =~ s/TIMEZONE/TIMEZONX/g);
	is($n, 2, 'TIMEZONE entry found in toc.dat');
	# same length, so the length-prefixed string stays valid
	$n = ($content =~ s/SET timezone = 'UTC';/--- no timezone entry/g);
	is($n, 1, 'TIMEZONE command found in toc.dat');
	open($fh, '>:raw', $toc) or die "could not write $toc: $!";
	print $fh $content;
	close($fh);
}
$node->command_ok(['pg_restore', '-f', "$tempdir/ltz_old.sql", $olddir],
	'archive without TIMEZONE entry is readable');
unlike(slurp_file("$tempdir/ltz_old.sql"), qr/SET timezone/,
	'restore script of an archive without TIMEZONE leaves the time zone alone');

$node->stop;
done_testing();
