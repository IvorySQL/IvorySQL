# Copyright (c) 2026, IvorySQL Global Development Team

# The Oracle-compatible DATE and TIMESTAMP types are printed according to
# nls_date_format, nls_timestamp_format and nls_timestamp_tz_format, not
# DateStyle.  The default nls_date_format has no time of day and formats such
# as DD-MON-RR drop the century, so pg_dump must use lossless formats both
# when reading values and when writing the restore script.

use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('nls_datetime');
$node->init;
$node->start;
my $tempdir = PostgreSQL::Test::Utils::tempdir;

my $setup = q{
CREATE TABLE dt (id int, d date, t timestamp, tz timestamp with time zone,
                 lt timestamp with local time zone);
INSERT INTO dt VALUES
  (1, to_date('2049-06-01 10:11:12', 'YYYY-MM-DD HH24:MI:SS'),
      to_timestamp('2049-06-01 10:11:12.345678', 'YYYY-MM-DD HH24:MI:SS.FF6'),
      to_timestamp_tz('2024-06-01 10:00:00.987654 +05:30', 'YYYY-MM-DD HH24:MI:SS.FF6 TZH:TZM'),
      to_timestamp('2024-06-01 10:00:00.5', 'YYYY-MM-DD HH24:MI:SS.FF')),
  (2, to_date('2075-12-31 23:59:59', 'YYYY-MM-DD HH24:MI:SS'), NULL, NULL, NULL),
  (3, to_date('1920-03-04 00:00:01', 'YYYY-MM-DD HH24:MI:SS'), NULL, NULL, NULL),
  (4, to_date('-4712-01-01 12:00:00', 'SYYYY-MM-DD HH24:MI:SS'), NULL, NULL, NULL);
CREATE TABLE dflt (id int,
  d date DEFAULT to_date('2060-07-08 09:10:11', 'YYYY-MM-DD HH24:MI:SS'),
  CHECK (d > to_date('1910-01-01 06:00:00', 'YYYY-MM-DD HH24:MI:SS')));
CREATE VIEW dview AS
  SELECT id FROM dt WHERE d < to_date('2049-06-01 12:00:00', 'YYYY-MM-DD HH24:MI:SS');
CREATE TABLE part (d date, v int) PARTITION BY RANGE (d);
CREATE TABLE part_lo PARTITION OF part FOR VALUES FROM (MINVALUE)
  TO (to_date('2024-01-01 12:00:00', 'YYYY-MM-DD HH24:MI:SS'));
CREATE TABLE part_hi PARTITION OF part FOR VALUES
  FROM (to_date('2024-01-01 12:00:00', 'YYYY-MM-DD HH24:MI:SS')) TO (MAXVALUE);
INSERT INTO part VALUES
  (to_date('2024-01-01 08:00:00', 'YYYY-MM-DD HH24:MI:SS'), 1),
  (to_date('2024-01-01 13:00:00', 'YYYY-MM-DD HH24:MI:SS'), 2);
};

# Everything is compared through explicit formats, independent of the
# session's NLS settings.
my $check = q{
SELECT id, to_char(d, 'SYYYY-MM-DD HH24:MI:SS'),
       to_char(t, 'YYYY-MM-DD HH24:MI:SS.FF6'),
       to_char(tz AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI:SS.FF6'),
       to_char(lt, 'YYYY-MM-DD HH24:MI:SS.FF6')
  FROM dt ORDER BY id;
INSERT INTO dflt(id) VALUES (1);
SELECT to_char(d, 'YYYY-MM-DD HH24:MI:SS') FROM dflt;
SELECT array_agg(id ORDER BY id) FROM dview;
SELECT tableoid::regclass, v FROM part ORDER BY v;
INSERT INTO part VALUES (to_date('2024-01-01 11:59:59', 'YYYY-MM-DD HH24:MI:SS'), 3);
SELECT tableoid::regclass FROM part WHERE v = 3;
};

my %nls = (default => undef, rr => 'DD-MON-RR');

for my $src (sort keys %nls)
{
	my $srcdb = "src_$src";
	$node->safe_psql('postgres', "CREATE DATABASE $srcdb");
	$node->safe_psql('postgres',
		"ALTER DATABASE $srcdb SET nls_date_format = '$nls{$src}'")
	  if defined $nls{$src};
	$node->safe_psql($srcdb, $setup, connect_to_oraport => 1);
	my $expected =
	  $node->safe_psql($srcdb, "BEGIN; $check ROLLBACK;", connect_to_oraport => 1);

	for my $port ($node->port, $node->oraport)
	{
		for my $format ('plain', 'custom')
		{
			my $dump = "$tempdir/${src}_${port}_$format";
			$node->command_ok(
				[
					'pg_dump', "--port=$port", "--dbname=$srcdb",
					"--format=$format", "--file=$dump", '--no-sync'
				],
				"$format dump of $src database through port $port");

			for my $dst (sort keys %nls)
			{
				my $dstdb = "dst_${src}_${port}_${format}_$dst";
				my $label = "$format dump from $src through port $port restored into $dst";
				my $target = $port;
				$node->safe_psql('postgres', "CREATE DATABASE $dstdb");
				$node->safe_psql('postgres',
					"ALTER DATABASE $dstdb SET nls_date_format = '$nls{$dst}'")
				  if defined $nls{$dst};

				if ($format eq 'plain')
				{
					$node->command_ok(
						[
							'psql', '-X', "--port=$target",
							"--dbname=$dstdb", '--set=ON_ERROR_STOP=1',
							'--single-transaction', "--file=$dump"
						],
						$label);
				}
				else
				{
					$node->command_ok(
						[
							'pg_restore', "--port=$target",
							"--dbname=$dstdb", '--exit-on-error',
							'--single-transaction', $dump
						],
						$label);
				}

				is( $node->safe_psql(
						$dstdb, "BEGIN; $check ROLLBACK;",
						connect_to_oraport => 1),
					$expected, "$label keeps datetime values, defaults, "
					  . 'constraints, views and partition bounds');
			}
		}
	}
}

$node->stop;
done_testing();
