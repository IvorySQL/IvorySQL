# Exercise pg_regress schedule parsing without starting a server.

use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Utils;
use Test::More;

my $dir = PostgreSQL::Test::Utils::tempdir;
my @driver = ($ENV{PG_REGRESS}, '--use-existing', "--outputdir=$dir");
my $padding = ' ' x 2048;

# A long comment must not turn into a new command, even at EOF.
append_to_file("$dir/comment", "#${padding}ignored");
command_ok([ @driver, "--schedule=$dir/comment" ],
	'skip a long final comment without a newline');

# Count physical lines, even when the preceding comment spans several reads.
append_to_file("$dir/invalid", "#$padding\ninvalid\n");
command_fails_like(
	[ @driver, "--schedule=$dir/invalid" ],
	qr/line 2: invalid/,
	'report the physical line number after a long comment');

# Reject the group before starting any tests. Both names occur past byte 1024.
append_to_file("$dir/group", "test: ${padding}one two\n");
command_fails_like(
	[ @driver, '--max-concurrent-tests=1', "--schedule=$dir/group" ],
	qr/too many parallel tests \(more than 1\)/,
	'enforce the concurrency limit on a complete schedule line');

done_testing();
