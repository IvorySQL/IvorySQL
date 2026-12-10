
# Copyright (c) 2021-2026, IvorySQL Global Development Group

# Test psql's %o prompt escape.  The escape prints "[ORA]" when the connected
# IvorySQL server reports the session's compatibility mode
# (ivorysql.compatible_mode) as "oracle", and expands to nothing otherwise.
#
# Both paths are exercised here against real IvorySQL clusters started by the
# TAP harness:
#   * a default pg-mode cluster, where %o must expand to nothing;
#   * an Oracle-mode cluster where compatible_mode is switched to oracle
#     in-session, where %o must expand to "[ORA]".

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

# A pty is required for psql to print prompts at all.
eval { require IO::Pty; };
if ($@)
{
	plan skip_all => 'IO::Pty is needed to run this test';
}

# ---------------------------------------------------------------------------
# pg-mode cluster: %o expands to nothing.
# ---------------------------------------------------------------------------
{
my $node = PostgreSQL::Test::Cluster->new('pgmode');
$node->init;
$node->start;

my $h = $node->interactive_psql('postgres');

# Wait for the harness to report command completion. The PTY can put a prompt
# and a query result on the same line, especially without Readline.

# Default prompt ('%o%/%R%x%# '): %o must be recognized and expand to nothing,
# so the prompt still reads "postgres=# " with no literal "%o".
my $out = $h->query_safe('select 1;');
like(
	$out,
	qr/postgres/,
	"default prompt is shown in interactive mode");
unlike(
	$out,
	qr/%o/,
	"default prompt expands %o to nothing in pg mode");

# Isolate %o with recognizable markers.  In pg mode it must expand to nothing,
# so the rendered prompt becomes "BEFORE[]AFTER".
$h->query_safe("\\set PROMPT1 'BEFORE[%o]AFTER'");
$out = $h->query_safe('select 2;');
like(
	$out,
	qr/BEFORE\[\]AFTER/,
	"%o expands to nothing when compatible_mode is pg");

# Confirm the value %o keys off of.
my $mode = $h->query_safe('show ivorysql.compatible_mode;');
like($mode, qr/^(?:BEFORE\[\]AFTER)?pg\r?$/m,
	"compatible_mode is pg in a pg-mode cluster");

# send psql an explicit \q to shut it down, else pty won't close properly
$h->quit or die "psql returned $?";

$node->stop;
}

# ---------------------------------------------------------------------------
# Oracle-mode cluster: %o expands to "[ORA]".
# ---------------------------------------------------------------------------
{
# Cluster.pm initializes clusters with `initdb -m pg`; appending `-m oracle`
# creates an Oracle-mode (database_mode = DB_ORACLE) cluster, the only mode in
# which compatible_mode may be switched to oracle.
local $ENV{PG_TEST_INITDB_EXTRA_OPTS} = '-m oracle';

my $node = PostgreSQL::Test::Cluster->new('oraclemode');
$node->init;
$node->start;

my $h = $node->interactive_psql('postgres');

# Switch the session to oracle compatibility, then isolate %o with markers.
# After the SET, the server reports compatible_mode = oracle, so the rendered
# prompt must become "BEFORE[ORA]AFTER".
$h->query_safe('SET ivorysql.compatible_mode = oracle;');
$h->query_safe("\\set PROMPT1 'BEFORE%oAFTER'");
my $out = $h->query_safe('select 1;');
like(
	$out,
	qr/BEFORE\[ORA\]AFTER/,
	"%o expands to [ORA] when compatible_mode is oracle");

# Confirm the value %o keys off of.
my $mode = $h->query_safe('show ivorysql.compatible_mode;');
like($mode, qr/^(?:BEFORE\[ORA\]AFTER)?oracle\r?$/m,
	"compatible_mode is oracle in an oracle-mode session");

$h->quit or die "psql returned $?";

$node->stop;
}

done_testing();
