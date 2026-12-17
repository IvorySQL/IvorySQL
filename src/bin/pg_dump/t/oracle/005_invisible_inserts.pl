use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('invisible_inserts');
$node->init;
$node->start;
my $port = $node->oraport;
my $tempdir = PostgreSQL::Test::Utils::tempdir;

$node->safe_psql('postgres', 'CREATE DATABASE dump_source');
$node->safe_psql(
	'dump_source',
	q{
		CREATE TABLE hidden_data (
			id integer,
			"audit note" text DEFAULT 'from-default' INVISIBLE,
			amount integer,
			doubled integer GENERATED ALWAYS AS (amount * 2) STORED) WITHOUT ROWID;
		INSERT INTO hidden_data (id, "audit note", amount)
			VALUES (1, 'manual', 7), (2, NULL, 15);
		CREATE TABLE plain_data (id integer) WITHOUT ROWID;
		INSERT INTO plain_data VALUES (42);
	},
	connect_to_oraport => 1);

my $check_rows = q{
	SELECT id, coalesce("audit note", '<NULL>'), amount, doubled
	FROM hidden_data ORDER BY id};

for my $case (
	[ inserts => '--inserts' ],
	[ multi => '--rows-per-insert=2' ],
	[ named => '--column-inserts' ],
	[ 'copy' ])
{
	my ($label, @options) = @$case;
	my $dump = "$tempdir/$label.sql";
	my $target = "restore_$label";
	$node->command_ok(
		[ 'pg_dump', '-p', $port, '-t', 'public.hidden_data', '-t',
		  'public.plain_data', @options, '-f', $dump, 'dump_source' ],
		"$label: dump both tables");
	if ($label eq 'inserts' || $label eq 'multi')
	{
		my $sql = slurp_file($dump);
		like($sql, qr/^INSERT INTO public\.plain_data VALUES\b/m,
			"$label: plain table still uses positional INSERT");
		if ($label eq 'multi')
		{
			like($sql,
				qr/^INSERT INTO public\.hidden_data [^;]+?\),\s*\(/m,
				'multiple hidden-column rows share one INSERT');
		}
	}
	$node->safe_psql('postgres', "CREATE DATABASE $target");
	$node->command_ok(
		[ 'psql', '-X', '-v', 'ON_ERROR_STOP=1', '-p', $port,
		  '-d', $target, '-f', $dump ],
		"$label: restore into an empty database");
	is($node->safe_psql($target, $check_rows, connect_to_oraport => 1),
		"1|manual|7|14\n2|<NULL>|15|30",
		"$label: hidden, visible and generated values survive");
	is($node->safe_psql($target, 'SELECT * FROM hidden_data ORDER BY id',
			connect_to_oraport => 1),
		"1|7|14\n2|15|30", "$label: the restored column remains invisible");
	is($node->safe_psql($target, 'SELECT id FROM plain_data',
			connect_to_oraport => 1),
		'42', "$label: ordinary table also restores");
}

$node->stop;
done_testing();
