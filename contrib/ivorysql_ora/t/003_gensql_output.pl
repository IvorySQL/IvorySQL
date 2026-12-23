# Copyright 2026 IvorySQL Global Development Team
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# An output error must not leave a truncated SQL script for Make to install.

use strict;
use warnings FATAL => 'all';

use Cwd qw(getcwd);
use File::Spec;
use File::Temp qw(tempdir);
use FindBin;
use Test::More;

my $script = File::Spec->catfile($FindBin::RealBin, '..', 'gensql.pl');
my $cwd = getcwd();
my $dir = tempdir(CLEANUP => 1);
chdir($dir) or die "chdir $dir: $!";

my @generate = ($^X, $script, 'gcc_build', '1.0');
my $target = 'ivorysql_ora--1.0.sql';

is(system(@generate), 0, 'generate the install script');

# File::Temp opens binary files by default, even on native Windows.
open(my $input, '<:raw', $target) or die "open $target: $!";
my $header = <$input>;
close($input) or die "close $target: $!";
my $eol = $^O eq 'MSWin32' ? "\r\n" : "\n";
like($header, qr/[^\r\n]\Q$eol\E\z/, 'preserve native text line endings');

SKIP:
{
	skip 'requires a shell with a file size limit and SIGXFSZ', 5
	  if $^O ne 'linux' || system('sh', '-c', q{trap '' XFSZ && ulimit -f 1});

	# Ignore SIGXFSZ so that write or close returns an error to Perl.
	my $limited = q{trap '' XFSZ && ulimit -f 1 && exec "$@"};
	my $size = -s $target;
	cmp_ok($size, '>', 1024, 'output exceeds the limit');
	isnt(system('sh', '-c', $limited, 'sh', @generate), 0,
		'write failure stops generation');
	is(-s $target, $size, 'existing install script survives');

	unlink($target) or die "unlink $target: $!";
	isnt(system('sh', '-c', $limited, 'sh', @generate), 0,
		'output failure also fails a fresh build');
	ok(!-e $target, 'no partial install script was published');
}

chdir($cwd) or die "chdir $cwd: $!";
done_testing();
