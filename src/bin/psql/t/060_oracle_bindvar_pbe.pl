# Copyright (c) 2026, IvorySQL Global Development Team

# Verify Oracle mode psql extended-query (PBE) bind variable handling for
# wide NUMBER values (> 255 digits) on both input and output paths, as well
# as repeated PBE executions in a single session.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('oracle_bindvar_pbe');
$node->init(extra => [ '-m', 'oracle' ]);
$node->start;

my $ora_port = $node->safe_psql('postgres', 'SHOW ivorysql.port');
my $ora_connstr = $node->connstr('postgres') . " port=$ora_port";

my $num300 = '1' . ('0' x 299);
my $num301 = '1' . ('0' x 300);

my $script = <<"SQL";
VAR n NUMBER = $num300
SELECT length(:n::text) || '|' || :n FROM dual;
VAR m NUMBER
EXEC :m := POWER(10::number, 300)
PRINT m
SELECT length(:m::text) || '|' || :m FROM dual;
SQL

my ($ret, $stdout, $stderr) = $node->psql(
	'postgres',
	$script,
	extra_params => [ '--dbname', $ora_connstr, '-t', '-A' ]);

is($ret, 0, 'psql exits cleanly after wide NUMBER bind variable PBE queries');
is($stderr, '', 'no errors on stderr during wide NUMBER PBE queries');
like(
	$stdout,
	qr/\Q300|$num300\E/,
	'300-digit NUMBER input bind variable is not overflowed or truncated');
like(
	$stdout,
	qr/\Q$num301\E/,
	'301-digit NUMBER output bind variable is not truncated');
like(
	$stdout,
	qr/\Q301|$num301\E/,
	'301-digit NUMBER output bind variable round-trips as subsequent PBE input');

# Exercise repeated PBE executions in the same session to verify Ivyconn
# cleanup does not close the underlying psql connection.
my $repeat_sql = "VAR k NUMBER = 0\n";
for my $i (1 .. 10)
{
	$repeat_sql .= "EXEC :k := :k + 1\n";
}
$repeat_sql .= "SELECT :k FROM dual;\n";

($ret, $stdout, $stderr) = $node->psql(
	'postgres',
	$repeat_sql,
	extra_params => [ '--dbname', $ora_connstr, '-t', '-A' ]);

is($ret, 0, 'repeated PBE executions succeed in one session');
is($stderr, '', 'no errors on stderr during repeated PBE executions');
like($stdout, qr/^10$/m, 'repeated PBE executions accumulate bind variable');

# Verify CALL func(:in) INTO :out uses the reordered bind position on
# wide NUMBER output fallback (not the original hostvars position).
my $call_sql = <<"SQL";
CREATE OR REPLACE FUNCTION f_wide_pbe(x NUMBER) RETURN NUMBER AS
BEGIN
    RETURN (rpad('1', 300, '0') || x::text)::number;
END;
/
VAR x NUMBER = 7
VAR r NUMBER
CALL f_wide_pbe(:x) INTO :r;
SELECT length(:r::text) || '|' || :r FROM dual;
DROP FUNCTION f_wide_pbe;
SQL

my $num301_plus7 = '1' . ('0' x 299) . '7';
($ret, $stdout, $stderr) = $node->psql(
	'postgres',
	$call_sql,
	extra_params => [ '--dbname', $ora_connstr, '-t', '-A' ]);

is($ret, 0, 'CALL ... INTO with wide NUMBER return succeeds');
is($stderr, '', 'no errors on stderr during CALL ... INTO wide NUMBER');
like(
	$stdout,
	qr/\Q301|$num301_plus7\E/,
	'CALL ... INTO wide NUMBER fallback uses final reordered bind position');

# Verify failed PBE execution updates psql ERROR / SQLSTATE variables.
my $err_sql = <<'SQL';
VAR e NUMBER = 1
SELECT :e FROM dual;
EXEC :e := 1 / 0
\echo ERR=:ERROR STATE=:SQLSTATE
SQL

($ret, $stdout, $stderr) = $node->psql(
	'postgres',
	$err_sql,
	on_error_stop => 0,
	extra_params => [ '--dbname', $ora_connstr, '-t', '-A' ]);

is($ret, 0, 'psql continues after non-fatal PBE error');
like($stderr, qr/division by zero/, 'PBE error message reported on stderr');
like($stdout, qr/^ERR=true\b/m, 'failed PBE statement updates ERROR and SQLSTATE');

$node->stop;
done_testing();
