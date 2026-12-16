# Exercise psql's SQL and slash-command lexers using raw client bytes.
# No external encoding tables or terminal are needed.
use strict;
use warnings FATAL => 'all';

use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('gb18030');
$node->init(extra => [ '-m', 'oracle', '--encoding=UTF8', '--locale=C' ]);
$node->start;

my $pg = $node->connstr('postgres');
my $port = $node->safe_psql('postgres', 'SHOW ivorysql.port');
my $ora = "$pg port=$port";

# These characters share their first byte.  Comparing just the lexer's
# masked bytes would confuse them with each other.
my $slash = "\x81\x5c";
my $letter = "\x81\x41";
my $tick = "\x81\x60";
my $four = "\x81\x30\x81\x30";

sub check_script
{
	my ($conn, $script, $expected, $description) = @_;
	my ($ret, $out, $err) = $node->psql(
		'postgres',
		"\\encoding GB18030\n$script\n",
		connstr => $conn);

	is($ret, 0, "$description completes");
	is($err, '', "$description has no diagnostics");
	is($out, $expected, $description);
}

for my $mode ('PostgreSQL', 'Oracle')
{
	my $conn = $mode eq 'PostgreSQL' ? $pg : $ora;

	subtest $mode => sub {
		check_script(
			$conn,
			"\\echo before${slash}after $slash $four$letter",
			"before${slash}after $slash $four$letter",
			'trail backslashes inside and at the end of unquoted arguments');

		check_script(
			$conn,
			"\\echo '${slash}n' '$slash' '$slash\\t$letter'",
			"${slash}n $slash $slash\t$letter",
			'quoted arguments distinguish a trail byte from a real escape');

		check_script(
			$conn,
			"\\echo $tick$letter$tick",
			"$tick$letter$tick",
			'embedded backticks remain ordinary argument bytes');

		check_script(
			$conn,
			"\\echo $slash\\echo next\n\\echo $slash \\\\ SELECT 7;",
			"$slash\nnext\n$slash\n7",
			'a real following command or SQL separator is still recognized');

		check_script(
			$conn,
			join("\n",
				"\\set payload '$four$slash$letter'",
				'\\if :{?payload}',
				'\\echo :payload',
				'\\endif',
				q{SELECT :'payload';},
				'\\unset payload',
				'\\echo :{?payload}'),
			"$four$slash$letter\n$four$slash$letter\nFALSE",
			'variable lookup, literal quoting and existence tests preserve bytes');

		# A plain variable expansion pushes another flex buffer.  Check
		# both the new source and the original one after popping it.
		my $key = $slash . 'id';
		check_script(
			$conn,
			join("\n",
				"\\set key $key",
				"SELECT :key FROM (SELECT 42 AS $key) q;",
				qq{SELECT :"key" FROM (SELECT 55 AS "$key") q;},
				"SELECT :key FROM (SELECT 63 AS $key) q \\g"),
			"42\n55\n63",
			'expanded and literal identifiers work across a buffer switch');

		check_script(
			$conn,
			join("\n",
				"CREATE TEMP TABLE $key (v text);",
				"INSERT INTO $key VALUES ('$slash$letter');",
				"SELECT v FROM $key",
				"WHERE v = '$slash$letter';"),
			"$slash$letter",
			'table names and data round-trip across separate input lines');

		check_script(
			$conn,
			join("\n",
				"CREATE TEMP TABLE $key (v text);",
				"\\copy $key FROM STDIN",
				'copied',
				'\\.',
				"SELECT v FROM $key;"),
			'copied',
			'COPY scans the whole command and returns to SQL at end of data');

		check_script(
			$conn,
			join("\n",
				"SELECT '$slash$letter' AS arg \\gset",
				'\\echo :arg',
				q{SELECT :'arg';}),
			"$slash$letter\n$slash$letter",
			'a result stored by gset can be reused in both lexers');

		# Both tags are masked to the same byte sequence.  The semicolon
		# inside the literal must not terminate the SQL command.
		my $outer = '$' . $slash . '$';
		my $inner = '$' . $letter . '$';
		check_script(
			$conn,
			"SELECT ${outer}a $inner; b$outer;\nSELECT 2;",
			"a $inner; b\n2",
			'dollar tags that differ only in a trail byte stay distinct');

		check_script(
			$conn,
			"SELECT '$four$slash'; -- $slash\n\\echo $four$slash",
			"$four$slash\n$four$slash",
			'four-byte characters are not split into two shorter ones');

		# A leading byte followed by a space is invalid.  A truncated
		# four-byte prefix must not consume an unrelated command, either.
		# Keep malformed data client-side.
		check_script(
			$conn,
			"\\echo \x81 next\n\\echo \x810\\echo done\n\\echo \x81",
			"\x81 next\n\x810\ndone\n\x81",
			'incomplete input does not swallow whitespace or commands');

		my $utf8 = "\xe6\xb1\x89";
		check_script(
			$conn,
			join("\n",
				"\\echo $slash",
				'\\encoding UTF8',
				"\\echo $utf8",
				'\\encoding GB18030',
				"\\echo $slash"),
			"$slash\n$utf8\n$slash",
			'changing client encoding reselects the appropriate scanner path');

		check_script(
			$conn,
			"\\encoding GBK\n\\echo $slash\\echo $letter",
			"$slash\n$letter",
			'client-only multibyte encodings still mask continuation bytes');
	};
}

# The SQL*Plus lexer shares the Oracle scanner's flex buffer but constructs
# literal values and folds identifiers separately.
check_script(
	$ora,
	join("\n",
		'variable a varchar2(30)',
		"exec :a := '$slash$four$letter';",
		'print a'),
	"$slash$four$letter",
	'EXEC and PRINT preserve the original literal');

my $mixed = 'Ab' . $letter . 'C';
my $folded = 'ab' . $letter . 'c';
check_script(
	$ora,
	"variable $mixed varchar2(20)\nvariable $folded",
	"variable\t$folded\ndatatype\tVARCHAR2(20)",
	'VARIABLE lowercases ASCII letters only outside multibyte characters');

$node->stop;
done_testing();
