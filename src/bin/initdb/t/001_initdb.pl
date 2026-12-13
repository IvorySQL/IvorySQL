
# Copyright (c) 2021-2026, PostgreSQL Global Development Group

# To test successful data directory creation with an additional feature, first
# try to elaborate the "successful creation" test instead of adding a test.
# Successful initdb consumes much time and I/O.

use strict;
use warnings FATAL => 'all';
use Fcntl ':mode';
use File::Copy qw(copy);
use File::Find qw(find);
use File::Path qw(make_path);
use File::Spec;
use File::Spec::Win32;
use File::stat qw{lstat};
use FindBin;
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $tempdir = PostgreSQL::Test::Utils::tempdir;
my $xlogdir = "$tempdir/pgxlog";
my $datadir = "$tempdir/data";
my $supports_syncfs = check_pg_config("#define HAVE_SYNCFS 1");

program_help_ok('initdb');
program_version_ok('initdb');
program_options_handling_ok('initdb');

command_fails([ 'initdb', '--sync-only', "$tempdir/nonexistent" ],
	'sync missing data directory');

mkdir $xlogdir;
mkdir "$xlogdir/lost+found";
command_fails([ 'initdb', '--waldir' => $xlogdir, $datadir ],
	'existing nonempty xlog directory');
rmdir "$xlogdir/lost+found";
command_fails(
	[ 'initdb', '--waldir' => 'pgxlog', $datadir ],
	'relative xlog directory not allowed');

command_fails([ 'initdb', '--username' => 'pg_test', $datadir ],
	'role names cannot begin with "pg_"');

mkdir $datadir;

# make sure we run one successful test without a TZ setting so we test
# initdb's time zone setting code
{

	# delete local only works from perl 5.12, so use the older way to do this
	local (%ENV) = %ENV;
	delete $ENV{TZ};

	# while we are here, also exercise --text-search-config and --set options
	command_ok(
		[
			'initdb', '--no-sync',
			'--text-search-config' => 'german',
			'--set' => 'default_text_search_config=german',
			'--waldir' => $xlogdir,
			$datadir
		],
		'successful creation');

	# Permissions on PGDATA should be default
  SKIP:
	{
		skip "unix-style permissions not supported on Windows", 1
		  if ($windows_os);

		ok(check_mode_recursive($datadir, 0700, 0600),
			"check PGDATA permissions");
	}
}

# Control file should tell that data checksums are enabled by default.
command_like(
	[ 'pg_controldata', $datadir ],
	qr/Data page checksum version:.*1/,
	'checksums are enabled in control file');

command_ok([ 'initdb', '--sync-only', $datadir ], 'sync only');
command_ok([ 'initdb', '--sync-only', '--no-sync-data-files', $datadir ],
	'--no-sync-data-files');
command_fails([ 'initdb', $datadir ], 'existing data directory');

# Test incomplete uuid-ossp installations without modifying files shared
# with other tests. Preserve the layout so the copied binaries relocate.
{
	my $node = PostgreSQL::Test::Cluster->new('missing_uuid_ossp');
	my ($bindir, $sharedir, $pkglibdir, $includedir) =
	  $node->config_data(qw(--bindir --sharedir --pkglibdir --includedir));
	# pg_config can return native drive letters even when Perl runs on MSYS.
	my $path_spec = $windows_os ? 'File::Spec::Win32' : 'File::Spec';
	my ($test_bin, $test_share, $test_lib) = map {
		my (undef, $dir) = $path_spec->splitpath($_, 1);
		File::Spec->catdir("$tempdir/uuid_install", $dir);
	} ($bindir, $sharedir, $pkglibdir);
	my $test_ext = "$test_share/extension";
	make_path($test_bin, $test_ext, $test_lib);
	my $exe = -f "$bindir/initdb.exe" ? '.exe' : '';
	for my $program ("initdb$exe", "postgres$exe")
	{
		copy("$bindir/$program", "$test_bin/$program")
		  or die "copy $program: $!";
		chmod(0755, "$test_bin/$program") or die "chmod $program: $!"
		  unless $windows_os;
	}
	find(
		{
			no_chdir => 1,
			wanted => sub {
				my $source = $File::Find::name;
				my $relative = File::Spec->abs2rel($source, $sharedir);
				my $destination = File::Spec->catfile($test_share, $relative);

				if (-d $source)
				{
					$File::Find::prune = 1 if $relative eq 'extension';
					make_path($destination);
				}
				elsif (-f $source)
				{
					copy($source, $destination) or die "copy $relative: $!";
				}
			},
		},
		$sharedir);

	my $test_initdb = "$test_bin/initdb$exe";
	my $test_data = "$tempdir/uuid_data";
	my $test_wal = "$tempdir/uuid_wal";
	my @init = ($test_initdb, '--no-clean', '-D', $test_data, '-X', $test_wal);
	my $control = 'uuid-ossp.control';
	my $script = 'uuid-ossp--1.1.sql';
	my $source_ext = "$FindBin::Bin/../../../../contrib/uuid-ossp";
	my $required = qr/Oracle-compatible mode requires the "uuid-ossp" extension/;
	my $hint = qr/Install the "uuid-ossp" extension, or use -m pg/;

	command_fails_like(\@init, qr/$required.*\Q$control\E.*$hint/s,
		'default mode reports missing uuid-ossp control file');
	command_fails_like([ @init, '-L', $sharedir ],
		qr/$required.*uuid_install.*\Q$control\E.*$hint/s,
		'-L does not redirect the extension preflight');
	ok(!-e $test_data && !-e $test_wal,
		'missing control file leaves no directories');

	# A custom configuration can provide its own extension search path.
	# Use the existing cluster to check that we reach directory validation.
	for my $setting ("extension_control_path=$sharedir",
		"config_file=$test_share/postgresql.conf.sample")
	{
		command_fails_like([ $test_initdb, '--set', $setting, $datadir ],
			qr/exists but is not empty/,
			"extension preflight defers to --set $setting");
	}

	mkdir "$test_ext/$control" or die "mkdir $control: $!";
	command_fails_like(\@init, qr/$required.*\Q$control\E" is not a regular file/s,
		'a directory cannot substitute for the control file');
	rmdir "$test_ext/$control" or die "rmdir $control: $!";
	copy("$source_ext/$control", "$test_ext/$control")
	  or die "copy $control: $!";

	# A regular file can pass stat even when bootstrap cannot open it.
	SKIP:
	{
		skip 'Unix file permissions required', 2 if $windows_os;
		my $path = "$test_ext/$control";
		chmod(0000, $path) or die "chmod $control: $!";
		if (-r $path)
		{
			chmod(0600, $path) or die "chmod $control: $!";
			skip 'cannot deny read access', 2;
		}
		command_fails_like(\@init, qr/$required.*Could not access file ".*\Q$control\E"/s,
			'unreadable control file fails before script lookup');
		ok(!-e $test_data && !-e $test_wal,
			'unreadable control file leaves no directories');
		chmod(0600, $path) or die "chmod $control: $!";
	}

	command_fails_like([ @init, '-m', 'oracle' ], qr/$required.*\Q$script\E.*$hint/s,
		'explicit Oracle mode reports missing uuid-ossp installation script');
	ok(!-e $test_data && !-e $test_wal, 'missing script leaves no directories');
	copy("$source_ext/$script", "$test_ext/$script")
	  or die "copy $script: $!";

	my ($dlsuffix) = slurp_file("$includedir/pg_config.h") =~
	  /^#define DLSUFFIX "([^"]+)"/m;
	die "DLSUFFIX not found in pg_config.h" unless defined $dlsuffix;
	my $library = "uuid-ossp$dlsuffix";

	command_fails_like(\@init, qr/$required.*\Q$library\E".*$hint/s,
		'Oracle mode reports missing uuid-ossp shared library');
	ok(!-e $test_data && !-e $test_wal, 'missing library leaves no directories');

	# Use an existing cluster to tell that PG mode reaches the data directory
	# check without doing another bootstrap in this partial installation.
	command_fails_like([ $test_initdb, '-m', 'pg', $datadir ],
		qr/exists but is not empty/,
		'PostgreSQL mode does not require uuid-ossp');

	# The files stand in for libraries; directory validation stops initdb
	# before either could be loaded.
	copy("$test_ext/$script", "$test_lib/lib$library")
	  or die "copy lib$library: $!";
	command_fails_like([ $test_initdb, $datadir ],
		qr{$required.*\Q/$library\E"}s,
		'a prefixed library does not satisfy the preflight');

	copy("$test_ext/$script", "$test_lib/uuid-ossp")
	  or die "copy suffixless library: $!";
	command_fails_like([ $test_initdb, $datadir ], qr/exists but is not empty/,
		'a suffixless library satisfies the preflight');
}

if ($supports_syncfs)
{
	command_ok(
		[ 'initdb', '--sync-only', $datadir, '--sync-method' => 'syncfs' ],
		'sync method syncfs');
}
else
{
	command_fails(
		[ 'initdb', '--sync-only', $datadir, '--sync-method' => 'syncfs' ],
		'sync method syncfs');
}

# Check group access on PGDATA
SKIP:
{
	skip "unix-style permissions not supported on Windows", 2
	  if ($windows_os || $Config::Config{osname} eq 'cygwin');

	# Init a new db with group access
	my $datadir_group = "$tempdir/data_group";

	command_ok([ 'initdb', '--allow-group-access', $datadir_group ],
		'successful creation with group access');

	ok(check_mode_recursive($datadir_group, 0750, 0640),
		'check PGDATA permissions');
}

# Locale provider tests

if ($ENV{with_icu} eq 'yes')
{
	command_fails_like(
		[
			'initdb', '--no-sync',
			'--locale-provider' => 'icu',
			"$tempdir/data2"
		],
		qr/initdb: error: locale must be specified if provider is icu/,
		'locale provider ICU requires --icu-locale');

	command_ok(
		[
			'initdb', '--no-sync',
			'--locale-provider' => 'icu',
			'--icu-locale' => 'en',
			"$tempdir/data3"
		],
		'option --icu-locale');

	command_like(
		[
			'initdb', '--no-sync',
			'--auth' => 'trust',
			'--locale-provider' => 'icu',
			'--locale' => 'und',
			'--lc-collate' => 'C',
			'--lc-ctype' => 'C',
			'--lc-messages' => 'C',
			'--lc-numeric' => 'C',
			'--lc-monetary' => 'C',
			'--lc-time' => 'C',
			"$tempdir/data4"
		],
		qr/^\s+default collation:\s+und\n/ms,
		'options --locale-provider=icu --locale=und --lc-*=C');

	command_fails_like(
		[
			'initdb', '--no-sync',
			'--locale-provider' => 'icu',
			'--icu-locale' => '@colNumeric=lower',
			"$tempdir/dataX"
		],
		qr/could not open collator for locale/,
		'fails for invalid ICU locale');

	command_fails_like(
		[
			'initdb', '--no-sync',
			'--locale-provider' => 'icu',
			'--encoding' => 'SQL_ASCII',
			'--icu-locale' => 'en',
			"$tempdir/dataX"
		],
		qr/error: encoding mismatch/,
		'fails for encoding not supported by ICU');

	command_fails_like(
		[
			'initdb', '--no-sync',
			'--locale-provider' => 'icu',
			'--icu-locale' => 'nonsense-nowhere',
			"$tempdir/dataX"
		],
		qr/error: locale "nonsense-nowhere" has unknown language "nonsense"/,
		'fails for nonsense language');

	command_fails_like(
		[
			'initdb', '--no-sync',
			'--locale-provider' => 'icu',
			'--icu-locale' => '@colNumeric=lower',
			"$tempdir/dataX"
		],
		qr/could not open collator for locale "und-u-kn-lower": U_ILLEGAL_ARGUMENT_ERROR/,
		'fails for invalid collation argument');
}
else
{
	command_fails(
		[
			'initdb', '--no-sync',
			'--locale-provider' => 'icu',
			"$tempdir/data2"
		],
		'locale provider ICU fails since no ICU support');
}

command_fails(
	[
		'initdb', '--no-sync',
		'--locale-provider' => 'builtin',
		"$tempdir/data6"
	],
	'locale provider builtin fails without --locale');

command_ok(
	[
		'initdb', '--no-sync',
		'--locale-provider' => 'builtin',
		'--locale' => 'C',
		"$tempdir/data7"
	],
	'locale provider builtin with --locale');

command_ok(
	[
		'initdb', '--no-sync',
		'--locale-provider' => 'builtin',
		'--encoding' => 'UTF-8',
		'--lc-collate' => 'C',
		'--lc-ctype' => 'C',
		'--builtin-locale' => 'C.UTF-8',
		"$tempdir/data8"
	],
	'locale provider builtin with --encoding=UTF-8 --builtin-locale=C.UTF-8');

command_fails(
	[
		'initdb', '--no-sync',
		'--locale-provider' => 'builtin',
		'--encoding' => 'SQL_ASCII',
		'--lc-collate' => 'C',
		'--lc-ctype' => 'C',
		'--builtin-locale' => 'C.UTF-8',
		"$tempdir/data9"
	],
	'locale provider builtin with --builtin-locale=C.UTF-8 fails for SQL_ASCII'
);

command_ok(
	[
		'initdb', '--no-sync',
		'--locale-provider' => 'builtin',
		'--lc-ctype' => 'C',
		'--locale' => 'C',
		"$tempdir/data10"
	],
	'locale provider builtin with --lc-ctype');

command_fails(
	[
		'initdb', '--no-sync',
		'--locale-provider' => 'builtin',
		'--icu-locale' => 'en',
		"$tempdir/dataX"
	],
	'fails for locale provider builtin with ICU locale');

command_fails(
	[
		'initdb', '--no-sync',
		'--locale-provider' => 'builtin',
		'--icu-rules' => '""',
		"$tempdir/dataX"
	],
	'fails for locale provider builtin with ICU rules');

command_fails(
	[
		'initdb', '--no-sync',
		'--locale-provider' => 'xyz',
		"$tempdir/dataX"
	],
	'fails for invalid locale provider');

command_fails(
	[
		'initdb', '--no-sync',
		'--locale-provider' => 'libc',
		'--icu-locale' => 'en',
		"$tempdir/dataX"
	],
	'fails for invalid option combination');

command_fails(
	[
		'initdb', '--no-sync',
		'--set' => 'foo=bar',
		"$tempdir/dataX"
	],
	'fails for invalid --set option');

# Make sure multiple invocations of --set parameters are added case
# insensitive.
command_ok(
	[
		'initdb', '--no-sync',
		'--set' => 'work_mem=128',
		'--set' => 'Work_Mem=256',
		'--set' => 'WORK_MEM=512',
		"$tempdir/dataY"
	],
	'multiple --set options with different case');

my $conf = slurp_file("$tempdir/dataY/postgresql.conf");
unlike($conf, qr/^WORK_MEM = /m, "WORK_MEM should not be configured");
unlike($conf, qr/^Work_Mem = /m, "Work_Mem should not be configured");
like($conf, qr/^work_mem = 512/m, "work_mem should be in config");

# Test the no-data-checksums flag
my $datadir_nochecksums = "$tempdir/data_no_checksums";

command_ok([ 'initdb', '--no-data-checksums', $datadir_nochecksums ],
	'successful creation without data checksums');

# Control file should tell that data checksums are disabled.
command_like(
	[ 'pg_controldata', $datadir_nochecksums ],
	qr/Data page checksum version:.*0/,
	'checksums are disabled in control file');

# pg_checksums fails with checksums disabled. This is
# not part of the tests included in pg_checksums to save from
# the creation of an extra instance.
command_fails(
	[ 'pg_checksums', '--pgdata' => $datadir_nochecksums ],
	"pg_checksums fails with data checksum disabled");

done_testing();
