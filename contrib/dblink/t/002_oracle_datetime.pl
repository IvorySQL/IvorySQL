# Exercise datetime type input across Oracle-mode dblink connections.

use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('datetime');
$node->init(extra => ['-m', 'oracle']);
$node->start;

my $port = $node->safe_psql('postgres', 'SHOW ivorysql.port');

sub oracle_connstr
{
	my ($db) = @_;
	return $node->connstr($db) . " port=$port";
}

my $local = oracle_connstr('postgres');
my $remote = oracle_connstr('source_db');

$node->safe_psql('postgres', 'CREATE DATABASE source_db');
$node->safe_psql('postgres', 'CREATE EXTENSION dblink', connstr => $local);

# Use an ambiguous day and month to expose silent misinterpretation, and
# an unambiguous date to catch conversion failures.  Define defaults on the
# database so anonymous connections also get the remote settings at startup.
$node->safe_psql(
	'source_db',
	q{
		ALTER DATABASE source_db SET timezone = 'UTC';
		ALTER DATABASE source_db SET nls_date_format = 'MM/DD/YYYY HH24:MI:SS';
		ALTER DATABASE source_db SET nls_timestamp_format =
			'MM/DD/YYYY HH24:MI:SS.FF6';
		ALTER DATABASE source_db SET nls_timestamp_tz_format =
			'MM/DD/YYYY HH24:MI:SS.FF6 TZH:TZM';
		CREATE TABLE events (
			id int PRIMARY KEY,
			d sys.oradate,
			ts sys.oratimestamp,
			tz sys.oratimestamptz
		);
		INSERT INTO events VALUES
			(1, to_date('2024-02-05 09:37:16', 'YYYY-MM-DD HH24:MI:SS'),
			 timestamp '2024-02-05 09:37:16.123456',
			 timestamp '2024-02-05 09:37:16.123456 +05:30'),
			(2, to_date('2024-02-29 23:59:59', 'YYYY-MM-DD HH24:MI:SS'),
			 timestamp '2024-02-29 23:59:59.000001',
			 timestamp '2024-02-29 23:59:59.000001 -03:30'),
			(3, NULL, NULL, NULL);
	},
	connstr => $remote);

my $settings = q{
	SET timezone = 'UTC';
	SET nls_date_format = 'DD/MM/YYYY HH24:MI:SS';
	SET nls_timestamp_format = 'DD/MM/YYYY HH24:MI:SS.FF6';
	SET nls_timestamp_tz_format = 'DD/MM/YYYY HH24:MI:SS.FF6 TZH:TZM';
};
my $show_settings = q{
	SHOW nls_date_format;
	SHOW nls_timestamp_format;
	SHOW nls_timestamp_tz_format;
};
my $expected_settings = join "\n",
  'DD/MM/YYYY HH24:MI:SS',
  'DD/MM/YYYY HH24:MI:SS.FF6',
  'DD/MM/YYYY HH24:MI:SS.FF6 TZH:TZM';

my $connect = "SELECT dblink_connect('src', \$c\$$remote\$c\$) AS status \\gset\n";
my $types = 'AS r(d sys.oradate, ts sys.oratimestamp, tz sys.oratimestamptz)';
my $project = q{
	SELECT to_char(d, 'YYYY-MM-DD HH24:MI:SS'),
		   to_char(ts, 'YYYY-MM-DD HH24:MI:SS.FF6'),
		   to_char(tz, 'YYYY-MM-DD HH24:MI:SS.FF6 TZH:TZM')
	FROM
};
my $first = 'SELECT d, ts, tz FROM events WHERE id = 1';
my $all = 'SELECT d, ts, tz FROM events ORDER BY id';
my $row1 = join '|',
  '2024-02-05 09:37:16',
  '2024-02-05 09:37:16.123456',
  '2024-02-05 04:07:16.123456 +00:00';
my $row2 = join '|',
  '2024-02-29 23:59:59',
  '2024-02-29 23:59:59.000001',
  '2024-03-01 03:29:59.000001 +00:00';

sub query
{
	my ($sql) = @_;
	return $node->safe_psql('postgres', $settings . $sql, connstr => $local);
}

is(query(qq{
	$project dblink(\$c\$$remote\$c\$, '$first') $types;
	$show_settings
}), "$row1\n$expected_settings",
	'anonymous connection uses startup formats only during tuple input');

is(query(qq{
	$connect
	$project dblink('src', '$all') $types;
	$show_settings
}), "$row1\n$row2\n||\n$expected_settings",
	'streaming conversion preserves time, fractional seconds, offsets and NULLs');

is(query(qq{
	$connect
	SELECT * FROM dblink('src', '$first') AS r(d text, ts text, tz text);
}), join('|',
	'02/05/2024 09:37:16',
	'02/05/2024 09:37:16.123456',
	'02/05/2024 04:07:16.123456 +00:00'),
	'text columns retain the original wire representation');

# The same row can contain both PostgreSQL and Oracle datatypes.  Their
# formats are independent, and both overrides must unwind together.
is(query(qq{
	$connect
	SET DateStyle = 'ISO, DMY';
	SELECT dblink_exec('src', \$sql\$SET DateStyle = 'SQL, MDY'\$sql\$);
	SELECT native_date, to_char(d, 'YYYY-MM-DD HH24:MI:SS')
	FROM dblink('src',
		'SELECT pg_catalog.make_date(2024, 2, 5), d FROM events WHERE id = 1')
		AS r(native_date pg_catalog.date, d sys.oradate);
	SHOW DateStyle;
	$show_settings
}), "SET\n2024-02-05|2024-02-05 09:37:16\nISO, DMY\n$expected_settings",
	'DateStyle and nls_date_format apply independently within a single row');

# Reuse one connection while changing the remote settings, including a
# rollback.  The next query must see the current values from ParameterStatus.
is(query(qq{
	$connect
	SELECT dblink_exec('src', 'BEGIN');
	SELECT dblink_exec('src',
		\$sql\$SET LOCAL nls_date_format = 'YYYYMMDD HH24MISS'\$sql\$);
	SELECT dblink_exec('src',
		\$sql\$SET LOCAL nls_timestamp_format = 'YYYYMMDD HH24MISS.FF6'\$sql\$);
	SELECT dblink_exec('src',
		\$sql\$SET LOCAL nls_timestamp_tz_format =
			'YYYYMMDD HH24MISS.FF6 TZH:TZM'\$sql\$);
	$project dblink('src', '$first') $types;
	SELECT dblink_exec('src', 'ROLLBACK');
	$project dblink('src', '$first') $types;
	$show_settings
}), "BEGIN\nSET\nSET\nSET\n$row1\nROLLBACK\n$row1\n$expected_settings",
	'SET LOCAL and rollback update all formats on a persistent connection');

# A simple query can change the output format between two result sets.
# The first SELECT uses the connection defaults, the second uses the
# caller's formats, and both should denote the same event.
my $switch = q{
	SET nls_date_format = 'DD/MM/YYYY HH24:MI:SS';
	SET nls_timestamp_format = 'DD/MM/YYYY HH24:MI:SS.FF6';
	SET nls_timestamp_tz_format = 'DD/MM/YYYY HH24:MI:SS.FF6 TZH:TZM';
};
is(query(qq{
	$connect
	$project dblink('src', \$q\$$switch $first\$q\$) $types;
	$show_settings
}), "$row1\n$expected_settings",
	'a SET in the same query string takes effect before the first row');

is(query(qq{
	$connect
	$project dblink('src', \$q\$$first; $switch $first\$q\$) $types;
	$show_settings
}), "$row1\n$expected_settings",
	'streamed results refresh remote settings between two SELECTs');

is(query(qq{
	$connect
	SELECT dblink_send_query('src', \$q\$$first; $switch $first\$q\$);
	$project dblink_get_result('src') $types;
	SELECT * FROM dblink_get_result('src') AS r(status text);
	SELECT * FROM dblink_get_result('src') AS r(status text);
	SELECT * FROM dblink_get_result('src') AS r(status text);
	$project dblink_get_result('src') $types;
	SELECT count(*) FROM dblink_get_result('src') $types;
	$show_settings
}), "1\n$row1\nSET\nSET\nSET\n$row1\n0\n$expected_settings",
	'each asynchronous result uses the formats in effect for that statement');

# dblink_fetch and asynchronous results use a separate, buffered path.
is(query(qq{
	$connect
	SELECT dblink_open('src', 'event_cursor', '$all');
	$project dblink_fetch('src', 'event_cursor', 1) $types;
	$show_settings
	$project dblink_fetch('src', 'event_cursor', 2) $types;
	SELECT count(*) FROM dblink_fetch('src', 'event_cursor', 1) $types;
	SELECT dblink_close('src', 'event_cursor');
	$show_settings
}), "OK\n$row1\n$expected_settings\n$row2\n||\n0\nOK\n$expected_settings",
	'cursor fetches restore the caller settings between batches and at EOF');

is(query(qq{
	$connect
	SELECT dblink_send_query('src', '$all');
	$project dblink_get_result('src') $types;
	SELECT count(*) FROM dblink_get_result('src') $types;
	$show_settings
}), "1\n$row1\n$row2\n||\n0\n$expected_settings",
	'asynchronous results and the final empty result restore local formats');

# Keep a second connection in a different format while a result is pending.
# Interleave reads to ensure formats are associated with the right PGconn.
is(query(qq{
	$connect
	SELECT dblink_connect('other', \$c\$$remote\$c\$);
	SELECT dblink_exec('other',
		\$sql\$SET nls_date_format = 'YYYY/DD/MM HH24:MI:SS'\$sql\$);
	SELECT dblink_send_query('src', '$first');
	$project dblink('other', '$first') $types;
	$project dblink_get_result('src') $types;
	SELECT count(*) FROM dblink_get_result('src') $types;
	$project dblink('other', '$first') $types;
	$show_settings
}), "OK\nSET\n1\n$row1\n$row1\n0\n$row1\n$expected_settings",
	'two simultaneously active connections use independent formats');

# The caller may have transaction-local settings of its own.  Check what
# subsequent SQL sees both before and after ending that transaction.
is(query(qq{
	$connect
	BEGIN;
	SET LOCAL nls_date_format = 'YYYY.MM.DD';
	SET LOCAL nls_timestamp_format = 'YYYY.MM.DD HH24:MI:SS';
	SET LOCAL nls_timestamp_tz_format = 'YYYY.MM.DD HH24:MI:SS TZH:TZM';
	$project dblink('src', '$first') $types;
	$show_settings
	COMMIT;
	$show_settings
}), join("\n", $row1,
	'YYYY.MM.DD',
	'YYYY.MM.DD HH24:MI:SS',
	'YYYY.MM.DD HH24:MI:SS TZH:TZM',
	$expected_settings),
	'local transaction settings survive remote conversion and expire at commit');

# Fail after converting the date.  Check the error path inside a savepoint,
# then reuse the connection after rolling back just the failed statement.
my ($ret, $out, $err) = $node->psql(
	'postgres',
	qq{
		$settings
		$connect
		BEGIN;
		SAVEPOINT before_input;
		SELECT * FROM dblink('src',
			\$sql\$SELECT d, 'bad integer' FROM events WHERE id = 1\$sql\$)
			AS r(d sys.oradate, i int);
		ROLLBACK TO before_input;
		$show_settings
		$project dblink('src', '$first') $types;
		COMMIT;
		$show_settings
	},
	connstr => $local,
	on_error_stop => 0);
is($ret, 0, 'psql completes after recovery from the expected error');
like($err, qr/invalid input syntax .*bad integer/,
	'failure occurred in the second column');
is($out, "$expected_settings\n$row1\n$expected_settings",
	'failed conversion unwinds the GUC level and permits another query');

$node->stop;
done_testing();
