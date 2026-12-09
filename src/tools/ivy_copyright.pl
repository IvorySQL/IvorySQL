#!/usr/bin/perl
#################################################################
# ivy_copyright.pl -- update copyright notices throughout the source tree, idempotently.
#
# Copyright (c) 2011-2024, PostgreSQL Global Development Group
#
# src/tools/copyright.pl
#
# FYI, Tie adds a trailing newline on the last line if missing.
#################################################################

use strict;
use warnings FATAL => 'all';

use File::Find;
use File::Basename;
use Tie::File;

my $pgdg = 'IvorySQL Global Development Team';

# IvorySQL notices appear both in the classic PostgreSQL form,
# "Copyright (c) YYYY, IvorySQL Global Development Team", and in the
# Apache-style form without "(c)" or the comma.  Capture the prefix and
# separator so an update preserves the style of each notice.
my $notice = qr/(Copyright(?: \(c\))? )(\d{4})(?:-(\d{4}))?(,? )($pgdg)/i;

# year-1900 is what localtime(time) puts in element 5
my $year = 1900 + ${ [ localtime(time) ] }[5];

print "Using current year:  $year\n";

find({ wanted => \&wanted, no_chdir => 1 }, '.');

sub wanted
{

	# prevent corruption of git indexes by ignoring any .git/
	if (basename($_) eq '.git')
	{
		$File::Find::prune = 1;
		return;
	}

	return if !-f $File::Find::name || -l $File::Find::name;

	# skip file names with binary extensions
	# How are these updated?  bjm 2012-01-02
	return if ($_ =~ m/\.(ico|bin|po|key)$/);

	my @lines;
	tie @lines, "Tie::File", $File::Find::name;

	# We process all lines because some files have copyright
	# strings embedded in them, e.g. src/bin/psql/help.c
	foreach my $line (@lines)
	{

		# We only care about lines with a copyright notice.
		next unless $line =~ m/$notice/;

		# Apply the update, relying on Tie::File to write the file.
		# Notices already ending in the current year (or a future
		# year) are left alone, which also keeps the update
		# idempotent and avoids producing "$year-$year".
		my $updated = $line;
		$updated =~ s/($notice)/
			my ($whole, $prefix, $first, $last, $sep, $owner) =
			  ($1, $2, $3, $4, $5, $6);
			$last = $first if !defined $last;

			# Ending in the current or a future year: return the
			# original match verbatim, so an explicit equal-endpoint
			# range ("$year-$year") is preserved, not collapsed.
			$last < $year
			  ? "$prefix$first-$year$sep$owner"
			  : $whole;
		/ge;

		# Avoid rewriting files whose notices are already current.
		$line = $updated if $updated ne $line;
	}
	untie @lines;
	return;
}

print "Manually update:\n";
print "  ./doc/src/sgml/legal.sgml in head and back branches\n";
print "  ./COPYRIGHT in back branches\n";
