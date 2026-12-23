#!/usr/bin/perl
# Regression test for ivy_copyright.pl.  Run directly:
#   perl src/tools/t/001_ivy_copyright.pl
use strict;
use warnings FATAL => 'all';

use Cwd qw(abs_path getcwd);
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Spec;
use File::Temp qw(tempdir);
use Test::More;

my $script = abs_path(
	File::Spec->catfile(dirname(__FILE__), '..', 'ivy_copyright.pl'));
ok(-f $script, 'found ivy_copyright.pl');

my $year = 1900 + (localtime(time))[5];
my $past = $year - 1;
my $old  = $year - 6;
my $dir  = tempdir(CLEANUP => 1);

my %files = (
	'apache.h' =>
	  "Copyright $past IvorySQL Global Development Team\n",
	'apache_range.h' =>
	  "Copyright $old-$past IvorySQL Global Development Team\n",
	'classic.h' =>
	  "Copyright (c) $past, IvorySQL Global Development Team\n",
	'classic_range.h' =>
	  "Copyright (c) $old-$past, IvorySQL Global Development Team\n",
	'current.h' =>
	  "Copyright $year IvorySQL Global Development Team\n"
	  . "Copyright (c) $year, IvorySQL Global Development Team\n",
	'current_range.h' =>
	  "Copyright $old-$year IvorySQL Global Development Team\n"
	  . "Copyright (c) $old-$year, IvorySQL Global Development Team\n",
	'third_party.h' =>
	  "Copyright $past PostgreSQL Global Development Group\n"
	  . "Copyright (c) $past, Someone Else\n",
	'embedded.c' =>
	  "const char *s = \"Copyright $past IvorySQL Global Development Team\";\n",
	'future.h' =>
	  "Copyright " . ($year + 1) . " IvorySQL Global Development Team\n",
	'current_equal_range.h' =>
	  "Copyright $year-$year IvorySQL Global Development Team\n"
	  . "Copyright (c) $year-$year, IvorySQL Global Development Team\n",
	'future_equal_range.h' =>
	  "Copyright "
	  . ($year + 1) . "-" . ($year + 1)
	  . " IvorySQL Global Development Team\n"
	  . "Copyright (c) "
	  . ($year + 1) . "-" . ($year + 1)
	  . ", IvorySQL Global Development Team\n",
	'mixed.h' =>
	  "Copyright (c) $past IvorySQL Global Development Team\n"
	  . "Copyright $past, IvorySQL Global Development Team\n"
	  . "Copyright $past-$past IvorySQL Global Development Team\n"
	  . "Copyright $past-"
	  . ($year + 1)
	  . " IvorySQL Global Development Team\n",
	'double.c' =>
	  "Copyright $past IvorySQL Global Development Team; "
	  . "Copyright (c) $old, IvorySQL Global Development Team\n",
	'skip.key' =>
	  "Copyright $past IvorySQL Global Development Team\n",
);

foreach my $name (keys %files)
{
	open(my $fh, '>', File::Spec->catfile($dir, $name)) or die $!;
	print {$fh} $files{$name};
	close($fh) or die $!;
}
make_path(File::Spec->catdir($dir, '.git'));
open(my $git_fh, '>', File::Spec->catfile($dir, '.git', 'config'))
  or die $!;
print {$git_fh} "Copyright $past IvorySQL Global Development Team\n";
close($git_fh) or die $!;

sub run_updater
{
	my $cwd = getcwd();
	chdir($dir) or die $!;
	my $rc = system($^X, $script);
	chdir($cwd) or die $!;
	return $rc;
}

sub slurp
{
	my ($name) = @_;
	open(my $fh, '<', File::Spec->catfile($dir, $name)) or die $!;
	local $/;
	my $content = <$fh>;
	close($fh) or die $!;
	return $content;
}

my $old_mtime = time() - 86400;
utime($old_mtime, $old_mtime, File::Spec->catfile($dir, 'current.h'))
  or die $!;

is(run_updater(), 0, 'updater exits successfully');
is((stat(File::Spec->catfile($dir, 'current.h')))[9],
	$old_mtime, 'already-current file not rewritten');
is(slurp('apache.h'),
	"Copyright $past-$year IvorySQL Global Development Team\n",
	'Apache-style single year updated');
is(slurp('apache_range.h'),
	"Copyright $old-$year IvorySQL Global Development Team\n",
	'Apache-style year range updated');
is(slurp('classic.h'),
	"Copyright (c) $past-$year, IvorySQL Global Development Team\n",
	'classic single year updated');
is(slurp('classic_range.h'),
	"Copyright (c) $old-$year, IvorySQL Global Development Team\n",
	'classic year range updated');
is(slurp('current.h'), $files{'current.h'},
	'current-year notices unchanged');
is(slurp('current_range.h'), $files{'current_range.h'},
	'ranges ending in current year unchanged');
is(slurp('third_party.h'), $files{'third_party.h'},
	'third-party notices unchanged');
is(slurp('embedded.c'),
	"const char *s = \"Copyright $past-$year IvorySQL Global Development Team\";\n",
	'embedded Apache-style notice updated');
is(slurp('future.h'), $files{'future.h'},
	'future-year notice unchanged');
is(slurp('current_equal_range.h'), $files{'current_equal_range.h'},
	'explicit current-year equal-endpoint range preserved verbatim');
is(slurp('future_equal_range.h'), $files{'future_equal_range.h'},
	'explicit future-year equal-endpoint range preserved verbatim');
is(slurp('mixed.h'),
	"Copyright (c) $past-$year IvorySQL Global Development Team\n"
	  . "Copyright $past-$year, IvorySQL Global Development Team\n"
	  . "Copyright $past-$year IvorySQL Global Development Team\n"
	  . "Copyright $past-"
	  . ($year + 1)
	  . " IvorySQL Global Development Team\n",
	'mixed styles preserved, future range unchanged');
is(slurp('double.c'),
	"Copyright $past-$year IvorySQL Global Development Team; "
	  . "Copyright (c) $old-$year, IvorySQL Global Development Team\n",
	'two notices on one line both updated');
is(slurp('skip.key'), $files{'skip.key'}, '.key files skipped');
is(slurp(File::Spec->catfile('.git', 'config')),
	"Copyright $past IvorySQL Global Development Team\n",
	'.git contents skipped');

my %after_first = map { $_ => slurp($_) } keys %files;
is(run_updater(), 0, 'second updater run exits successfully');
foreach my $name (sort keys %files)
{
	is(slurp($name), $after_first{$name}, "$name idempotent");
}

done_testing();
