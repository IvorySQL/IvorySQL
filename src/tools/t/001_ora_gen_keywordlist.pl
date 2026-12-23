# Check that C comments do not change the indexes of live keywords.
# Run with: prove src/tools/t/001_ora_gen_keywordlist.pl

use strict;
use warnings FATAL => 'all';

use File::Temp qw(tempdir);
use FindBin;
use Test::More;

my $dir = tempdir(CLEANUP => 1);
my $generator = "$FindBin::RealBin/../ora_gen_keywordlist.pl";

sub generate_header
{
	my ($source) = @_;
	my $input = "$dir/kwlist.h";

	open(my $in, '>:raw', $input) or die "$input: $!";
	print $in $source;
	close($in) or die "$input: $!";

	system($^X, $generator, "--output=$dir", $input) == 0
	  or BAIL_OUT("keyword generator failed: $?");

	open(my $out, '<', "$dir/kwlist_d.h") or die "kwlist_d.h: $!";
	local $/;
	return scalar <$out>;
}

my $alpha = 'PG_KEYWORD("alpha", ALPHA, UNRESERVED_KEYWORD, BARE_LABEL)';
my $beta = 'PG_KEYWORD("beta", BETA, UNRESERVED_KEYWORD, BARE_LABEL)';
my $expected = generate_header("$alpha\n$beta\n");

like($expected, qr/"alpha\\0"\s*"beta"/, 'both keywords in order');

my @continued =
  ('// note \\', '/* ignored opener', $alpha, '// */', $beta, '');
is(generate_header(join("\n", @continued)), $expected,
	'a continued line comment hides the next physical line');
is(generate_header(join("\r\n", @continued)), $expected,
	'line splicing also works with CRLF');

is(generate_header(<<END_INPUT), $expected, 'comment markers inside strings');
#define COMMENT_OPEN "/*"
$alpha
#define COMMENT_CLOSE "*/"
$beta
END_INPUT

is(generate_header(<<END_INPUT), $expected, 'escaped quote inside a string');
#define QUOTED "\\"/*"
$alpha
// */
$beta
END_INPUT

is(generate_header(<<END_INPUT), $expected, 'character before a real comment');
#define DOUBLE_QUOTE '"' /* "
PG_KEYWORD("absent", ABSENT, UNRESERVED_KEYWORD, BARE_LABEL)
*/
$alpha
$beta
END_INPUT

my $gamma = 'PG_KEYWORD("gamma", GAMMA, UNRESERVED_KEYWORD, BARE_LABEL)';
is(generate_header("$alpha /* note\n*/ $beta\n$gamma\n"),
	generate_header("$alpha\n$beta\n$gamma\n"),
	'a block comment between entries preserves the next keyword index');

is(generate_header(<<END_INPUT), $expected, 'block comment inside a call');
PG_KEYWORD /* first
*/ ( /* second
*/ "alpha", ALPHA, UNRESERVED_KEYWORD, BARE_LABEL)
$beta
END_INPUT

done_testing();
