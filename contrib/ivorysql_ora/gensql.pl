#!/usr/bin/perl
#----------------------------------------------------------------------
# Copyright 2025 IvorySQL Global Development Team
# 
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
# 
#     http://www.apache.org/licenses/LICENSE-2.0
# 
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# File: gensql.pl
#
# Abstract:
#    Perl script that generates ivorysql_ora--x.x.sql
#    specified by DATA in Makefile usings SQL files specified
#    in ivorysql_ora_merge_sqls.
#
# Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
#
# Identification:
#     contrib/ivorysql_ora/gensql.pl
#
#----------------------------------------------------------------------


use strict;
use warnings FATAL => 'all';
use Carp;

use File::Spec;
use File::Temp;
use FindBin;

my @sql_set;

my $first_arg = $ARGV[0];

sql_merge();

# The subroutine which does sql merge.
#
# usage example : 
#     <src/datatype/datatype> is specified in ivorysql_ora_merge_sqls
#     <ivorysql_ora--1.0.sql> is specified in Makefile
#     <ivorysql_ora--1.0.sql> will be generated
#     using <src/datatype/datatype--1.0.sql>
#
# NOTE : THE VERSION IS SPECIFIED IN MAKEFILE (DATA).
sub sql_merge
{
	# Read information from ivorysql_ora_merge_sqls.
	#     There are SQLs specified which need to be merged.
	if ($first_arg eq 'meson') {
		open(INFO, "<", File::Spec->rel2abs("../contrib/ivorysql_ora/ivorysql_ora_merge_sqls"))
		|| croak "Could not open file ivorysql_ora_merge_sqls: $!";
	}
	else {
		open(INFO, "<", File::Spec->catfile($FindBin::Bin, "ivorysql_ora_merge_sqls"))
                || croak "Could not open file ivorysql_ora_merge_sqls: $!";
	}

	while (<INFO>)
	{
		# Delete the last tailing "\n" of this line.
		chomp($_);
		if ($first_arg eq 'meson') {
			push @sql_set, "../contrib/ivorysql_ora/$_";
		}
		else
		{
			push @sql_set, File::Spec->catfile($FindBin::Bin, $_);
		}
	}
	close INFO;

	shift @ARGV;
	foreach my $v (@ARGV)
	{
		# Meson captures stdout.  For Make, publish only a complete file,
		# keeping the old target intact if a write or the final flush fails.
		my $target = "ivorysql_ora--$v.sql";
		my $fh = \*STDOUT;
		if ($first_arg ne 'meson')
		{
			$fh = File::Temp->new(TEMPLATE => "$target.XXXXXX", DIR => '.');
			# File::Temp defaults to binary mode, unlike a normal text open.
			if ($^O eq 'MSWin32')
			{
				binmode($fh, ':crlf') or croak "Could not set text mode on $target: $!";
			}
		}

		# Write "extension file loading information".
		# Create extension when this version is "x.x".
		if ($v =~ /^\d+\.\d+$/)
		{
			print $fh '\echo Use "CREATE EXTENSION ivorysql_ora"',
			  " to load this file. \\quit\n"
			  or croak "Could not write $target: $!";
		}
		# Update extension when this version is "x.x--x.x".
		elsif ($v =~ /^\d+\.\d+\-\-\d+\.\d+$/)
		{
			my $up2ver = (split("--", $v))[1];
			print $fh '\echo Use "ALTER EXTENSION ivorysql_ora UPDATE',
			  " TO \'$up2ver\'\" to load this file. \\quit\n"
			  or croak "Could not write $target: $!";
		}
		else
		{
			croak "Invalid argument.\n";
		}

		# Write the contents of sql files
		#     (src/subdirectory/filename--<version>.sql)
		#     specified in ivorysql_ora_merge_sqls,
		#     into ivorysql_ora--<version>.sql.
		foreach my $set (@sql_set)
		{
			if (-e "$set--$v.sql")
			{
				# Add a newline.
				print $fh "\n" or croak "Could not write $target: $!";

				# Open a sql file.
				open(INFILE, "<", File::Spec->rel2abs("$set--$v.sql"));
				while (my $line = <INFILE>)
				{
					# Delete the last tailing "\n" of this line.
					chomp($line);
					# Write.
					print $fh "$line\n" or croak "Could not write $target: $!";
				}
				close INFILE;
			}
		}

		if ($first_arg ne 'meson')
		{
			close($fh) or croak "Could not close $target: $!";
			# File::Temp creates private files.  Match a normal output file.
			chmod(0666 & ~umask, $fh->filename)
				or croak "Could not set permissions on $target: $!";
			rename($fh->filename, $target)
				or croak "Could not replace $target: $!";
		}
	}
	if ($first_arg eq 'meson')
	{
		close(STDOUT) or croak "Could not close standard output: $!";
	}
}
