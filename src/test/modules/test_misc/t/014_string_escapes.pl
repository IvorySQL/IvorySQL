# Copyright (c) 2026, PostgreSQL Global Development Group

# Exercise escape strings in database encodings with different character lengths.
use strict;
use warnings FATAL => 'all';
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $node = PostgreSQL::Test::Cluster->new('main');
$node->init;
$node->start;

for my $encoding ('LATIN1', 'GB18030')
{
	$node->safe_psql('postgres',
		"CREATE DATABASE \"$encoding\" TEMPLATE template0 ENCODING '$encoding' LC_COLLATE 'C' LC_CTYPE 'C'"
	);

	# Send bytes unchanged so xembslash sees a raw high-bit byte, rather
	# than the ASCII characters of a hexadecimal escape.
	local $ENV{PGCLIENTENCODING} = $encoding;
	my $character = $encoding eq 'LATIN1' ? "\xE9" : "\x81\x5C";
	my $hex = unpack('H*', $character);

	if ($encoding eq 'GB18030')
	{
		is(
			$node->safe_psql(
				$encoding,
				q{DO $$
DECLARE
	input_text text := convert_from(decode('815c', 'hex'), 'GB18030');
	output_text text;
BEGIN
	EXECUTE 'SELECT ' || quote_literal(input_text) INTO output_text;
	IF output_text IS DISTINCT FROM input_text THEN
		RAISE EXCEPTION 'quote_literal failed to round trip GB18030 text';
	END IF;
END
$$; SELECT 'ok'},
			),
			'ok',
			'quote_literal round trips GB18030 text in a UTF8 regression run');
	}

	is( $node->safe_psql(
			$encoding, "SELECT encode(textsend(E'$character\\n'), 'hex')"),
		$hex . '0a',
		"$encoding character followed by an escaped newline");
	is( $node->safe_psql(
			$encoding, "SELECT encode(textsend(E'$character\\\\'), 'hex')"),
		$hex . '5c',
		"$encoding character followed by an escaped backslash");
	is( $node->safe_psql(
			$encoding, "SELECT encode(textsend(E'$character\\x41'), 'hex')"),
		$hex . '41',
		"$encoding character followed by a hexadecimal escape");
}

$node->stop;
done_testing();
