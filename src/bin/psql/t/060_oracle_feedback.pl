# Copyright (c) 2026, IvorySQL Global Development Team

# Exercise SET FEEDBACK where the SQL regression driver cannot readily
# check the output stream, exit status or connection mode.
use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('feedback');
$node->init(extra => [ '-m', 'oracle' ]);
$node->start;

my $port = $node->safe_psql('postgres', 'SHOW ivorysql.port');
my $oracle = $node->connstr('postgres') . " port=$port";

# Cluster::psql starts in quiet, unaligned, tuples-only mode.  Keep the
# unaligned format so that an exact match detects missing or extra footers.
sub run_script
{
	my ($sql, %opts) = @_;

	return $node->psql(
		'postgres',
		"\\pset tuples_only off\n$sql",
		connstr => $oracle,
		%opts);
}

sub check_script
{
	local $Test::Builder::Level = $Test::Builder::Level + 1;
	my ($description, $sql, $expected) = @_;
	my ($ret, $out, $err) = run_script($sql);

	is($ret, 0, "$description exits successfully");
	is($err, '', "$description has no diagnostics");
	is($out, $expected, $description);
}

# FETCH_COUNT sends the rows in chunks and an empty final PGresult.
# Check a partial last chunk as well as an exact multiple.
check_script(
	'threshold counts all fetched rows',
	<<'SQL',
\set FETCH_COUNT 2
SET FEEDBACK 4
SELECT generate_series(1, 3) AS n;
SELECT generate_series(1, 4) AS n;
SELECT generate_series(1, 5) AS n;
\echo total :ROW_COUNT
SQL
	"n\n1\n2\n3\nn\n1\n2\n3\n4\n(4 rows)\nn\n1\n2\n3\n4\n5\n(5 rows)\ntotal 5");

check_script(
	'ONLY emits one count per result, including empty results',
	<<'SQL',
\set FETCH_COUNT 1
SET FEEDBACK ONLY
SELECT generate_series(1, 5) AS n;
\echo total :ROW_COUNT
SELECT 99 AS n WHERE false;
\echo total :ROW_COUNT
SELECT 20 AS n;
SET FEEDBACK OFF
SELECT generate_series(1, 2) AS n;
\unset FETCH_COUNT
SET FEEDBACK ON
SELECT 21 AS n;
SQL
	"(5 rows)\ntotal 5\n(0 rows)\ntotal 0\n(1 row)\nn\n1\n2\nn\n21\n(1 row)");

# A division error follows two successful chunks.  No partial count should
# escape and the next query must start from zero.
my ($ret, $out, $err) = run_script(
	<<'SQL', on_error_stop => 0);
\set FETCH_COUNT 1
SET FEEDBACK ONLY
SELECT 15 / (3 - i) AS n FROM generate_series(1, 4) g(i);
\echo failed :ERROR :SQLSTATE :ROW_COUNT
SELECT 9 AS n;
SQL
is($ret, 0, 'continue after a failed fetch');
like($err, qr/division by zero/, 'server error is visible in ONLY mode');
is($out, "failed true 22012 0\n(1 row)",
	'failed fetch reports no count and preserves the error variables');

# Quiet mode is independent of feedback.  Turn it off to see command
# completions and check that OFF leaves returned rows and variables intact.
check_script(
	'OFF suppresses confirmations without discarding RETURNING rows',
	<<'SQL',
\set QUIET off
SET FEEDBACK OFF
CREATE TEMP TABLE fb (id int);
INSERT INTO fb VALUES (1), (2);
\echo insert :ROW_COUNT :SQLSTATE :ERROR
UPDATE fb SET id = id + 1 WHERE id = 2 RETURNING id;
\echo update :ROW_COUNT
DELETE FROM fb;
\echo delete :ROW_COUNT
SET FEEDBACK ON
INSERT INTO fb VALUES (4);
SELECT id FROM fb;
DROP TABLE fb;
SQL
	"insert 2 00000 false\nid\n3\nupdate 1\ndelete 2\nINSERT 0 1\nid\n4\n(1 row)\nDROP TABLE");

check_script(
	'turning feedback back on respects quiet mode',
	<<'SQL',
SET FEEDBACK OFF
CREATE TEMP TABLE fb (id int);
SET FEEDBACK ON
INSERT INTO fb VALUES (1);
SELECT count(*) AS total FROM fb;
DROP TABLE fb;
SQL
	"total\n1\n(1 row)");

check_script(
	'bind assignment still executes when its completion message is hidden',
	<<'SQL',
\set QUIET off
VARIABLE x NUMBER
SET FEEDBACK OFF
EXEC :x := 41
SELECT :x AS n FROM dual;
SET FEEDBACK ON
EXEC :x := 42
SELECT :x AS n FROM dual;
SQL
	"n\n41\n\nPL/iSQL procedure successfully completed.\n\nn\n42\n(1 row)");

check_script(
	'ONLY leaves non-display result consumers in control',
	<<'SQL',
SET FEEDBACK ONLY
SELECT 23 AS answer \gset
\echo saved :answer
SELECT 'SELECT 42 AS n' \gexec
COPY (SELECT 73 AS n) TO STDOUT;
SET FEEDBACK OFF
COPY (SELECT 74 AS n) TO STDOUT;
SQL
	"saved 23\n(1 row)\n73\n74");

# A one-shot output redirection must not steal the next result.  Use
# different counts to catch output written to the wrong stream.
my $single = $node->basedir . '/single.out';
my $stream = $node->basedir . '/stream.out';
check_script(
	'ONLY follows both query and session redirection',
	qq{SET FEEDBACK ONLY
SELECT 101 AS n \\g '$single'
\\o '$stream'
\\set FETCH_COUNT 1
SELECT generate_series(1, 3) AS n;
\\o
SELECT generate_series(1, 2) AS n;
},
	'(2 rows)');
is(slurp_file($single), "(1 row)\n", 'one-shot file contains only its count');
is(slurp_file($stream), "(3 rows)\n", 'redirected chunks produce one count');

# A script included by \i gets its own MainLoop and scanner but shares the
# client's display settings.  Neither entering nor leaving it resets them.
my $include = $node->basedir . '/feedback.sql';
append_to_file(
	$include,
	<<'SQL');
SELECT 43 AS n;
SET FEEDBACK 2
SELECT generate_series(1, 2) AS n;
SQL
check_script(
	'feedback is shared with included scripts',
	qq{SET FEEDBACK ONLY
\\i '$include'
SHOW FEEDBACK
SELECT 44 AS n;
},
	"(1 row)\nn\n1\n2\n(2 rows)\nfeedback ON for 2 or more rows\nn\n44");

# OFF hides command tags on the terminal but the session log still
# records them.  In ONLY mode the result is a count on both streams.
my $logfile = $node->basedir . '/feedback.log';
($ret, $out, $err) = run_script(
	<<'SQL', extra_params => [ '--log-file', $logfile ]);
\set QUIET off
SET FEEDBACK OFF
CREATE TEMP TABLE fb (id int);
INSERT INTO fb VALUES (1), (2);
SELECT 100 + 23 AS n;
SET FEEDBACK ONLY
SELECT 500 + id AS n FROM fb;
SQL
is($ret, 0, 'script succeeds with logging enabled');
is($err, '', 'logging produces no diagnostics');
is($out, "n\n123\n(2 rows)", 'logging leaves terminal feedback unchanged');
my $log = slurp_file($logfile);
like($log, qr/^INSERT 0 2$/m, 'the log retains the command tag');
like($log, qr/^\s*123$/m, 'the log retains rows in OFF mode');
unlike($log, qr/^\s*50[12]$/m, 'ONLY does not log individual rows');
like($log, qr/^\(2 rows\)$/m, 'the log includes the total in ONLY mode');

# An invalid command should stop a script locally.  No subsequent command
# may run, and the error must not be a server-side syntax error.
for my $bad ('SET FEEDBACK ONLY extra', 'SET FEED 2147483648', 'SHOW FEED ON')
{
	($ret, $out, $err) = run_script("SET FEEDBACK OFF\n$bad\n\\echo continued\n");
	is($ret, 3, "$bad honors ON_ERROR_STOP");
	is($out, '', "$bad stops before the next line");
	like($err, qr/Usage: (?:SET|SHOW) FEEDBACK/, "$bad gives usage");
	unlike($err, qr/ERROR:/, "$bad stays local");
}

check_script(
	'inactive settings are ignored even with ON_ERROR_STOP',
	<<'SQL',
SET FEEDBACK ON
\if false
SET FEEDBACK OFF
SET FEED -1
SHOW FEED
\endif
SELECT 33 AS n;
SQL
	"n\n33\n(1 row)");

# The psql parser can outlive a temporary change in server mode.  Follow
# ParameterStatus for output, and resume feedback after the rollback.
check_script(
	'SET LOCAL restores the previous feedback policy on rollback',
	<<'SQL',
SET FEEDBACK ONLY
BEGIN;
SET LOCAL ivorysql.compatible_mode = pg;
SELECT 81 AS n;
ROLLBACK;
SELECT 82 AS n;
SQL
	"n\n81\n(1 row)\n(1 row)");

($ret, $out, $err) = $node->psql(
	'postgres',
	<<'SQL', on_error_stop => 0);
SET feedback = 'off';
\echo :ERROR :SQLSTATE
SELECT 91;
SQL
is($ret, 0, 'PostgreSQL port continues after the server error');
like($err, qr/unrecognized configuration parameter "feedback"/,
	'PostgreSQL passes SET to the server');
is($out, "true 42704\n91", 'PostgreSQL reports the native SQLSTATE');

# The PG listener starts with the PostgreSQL scanner.  A server-side mode
# change must admit client settings without taking over pending SQL.
($ret, $out, $err) = $node->psql(
	'postgres',
	<<'SQL');
SET ivorysql.compatible_mode = oracle;
SET FEEDBACK ONLY
SHOW FEED
SELECT generate_series(1, 3) AS n;
SET feedback.test = 'server';
SET FEED OFF
SHOW feedback.test;
CREATE TEMP TABLE fb (feedback int);
INSERT INTO fb VALUES (1);
UPDATE fb
SET feedback = 2;
SELECT feedback FROM fb;
SQL
is($ret, 0, 'Oracle feedback is available after switching on the PG port');
is($err, '', 'switching to Oracle mode gives no diagnostics');
is($out, "feedback ONLY\n(3 rows)\nserver\n2",
	'feedback is local and qualified settings and UPDATE reach the server');

($ret, $out, $err) = $node->psql(
	'postgres',
	<<'SQL');
BEGIN;
SET LOCAL ivorysql.compatible_mode = oracle;
SET FEED ONLY
SELECT 41;
ROLLBACK;
SELECT 42;
SQL
is($ret, 0, 'SET LOCAL enables feedback on the PG port');
is($err, '', 'the mode transition succeeds without changing parsers by hand');
is($out, "(1 row)\n42", 'rollback restores PostgreSQL output on the PG port');

# Even on the Oracle port the client must not intercept commands while
# compatibility mode is temporarily set to pg.
($ret, $out, $err) = run_script(
	<<'SQL', on_error_stop => 0);
SET FEEDBACK ONLY
SET ivorysql.compatible_mode = pg;
SET feedback = 'off';
\echo :ERROR :SQLSTATE
SET ivorysql.compatible_mode = oracle;
SHOW FEEDBACK
SELECT 92 AS n;
SQL
is($ret, 0, 'the script can switch back to Oracle mode');
like($err, qr/unrecognized configuration parameter "feedback"/,
	'SET in PostgreSQL mode reaches the server on either port');
is($out, "true 42704\nfeedback ONLY\n(1 row)",
	'server SET does not overwrite the client setting');

$node->stop;
done_testing();
