#!/usr/bin/perl
# Regression test for generate_editorconfig.py.  Run directly:
#   perl src/tools/t/001_generate_editorconfig.pl
use strict;
use warnings FATAL => 'all';

use Cwd qw(abs_path getcwd);
use File::Basename qw(dirname);
use File::Copy qw(copy);
use File::Path qw(make_path);
use File::Spec;
use File::Temp qw(tempdir);
use Test::More;

my $script = abs_path(
	File::Spec->catfile(dirname(__FILE__), '..', 'generate_editorconfig.py'));
ok(-f $script, 'found generate_editorconfig.py');

my $dir = tempdir(CLEANUP => 1);
make_path(File::Spec->catdir($dir, 'src', 'tools'));
copy($script,
	File::Spec->catfile($dir, 'src', 'tools', 'generate_editorconfig.py'))
  or die $!;

# .gitattributes lines may carry several attributes, with the
# whitespace attribute in any position (or absent entirely).
my $gitattributes = <<'EOF';
# a comment
   # an indented comment

*.py text whitespace=space-before-tab,trailing-space,tab-in-indent
*.md whitespace=trailing-space text eol=lf
*.data -whitespace binary
README conflict-marker-size=48
*.png binary
*.pl whitespace=space-before-tab,trailing-space,tabwidth=4
*.rb whitespace=tab-in-indent -whitespace
*.go -whitespace whitespace=trailing-space,tab-in-indent
"docs/my file.md" text whitespace=tab-in-indent
"docs/quo\"ted file.md" whitespace=trailing-space
orphan-pattern
EOF
open(my $fh, '>', File::Spec->catfile($dir, '.gitattributes')) or die $!;
print {$fh} $gitattributes;
close($fh) or die $!;

my $cwd = getcwd();
chdir($dir) or die $!;
my $rc = system('python3', 'src/tools/generate_editorconfig.py');
chdir($cwd) or die $!;
is($rc, 0, 'generator exits successfully on multi-attribute lines');

open(my $in, '<', File::Spec->catfile($dir, '.editorconfig')) or die $!;
local $/;
my $editorconfig = <$in>;
close($in) or die $!;

like($editorconfig, qr/^\[\*\.py\]\ntrim_trailing_whitespace = true\ninsert_final_newline = true\nindent_style = space\ntab_width = unset\nindent_size = 4$/m,
	'whitespace attribute found when it is not first');
like($editorconfig, qr/^\[\*\.md\]$/m,
	'whitespace attribute found when other attributes follow it');
like($editorconfig, qr/^\[\*\.data\]\nindent_style = unset$/m,
	'-whitespace honoured alongside other attributes');
unlike($editorconfig, qr/^\[README\]$/m,
	'line without a whitespace attribute skipped');
unlike($editorconfig, qr/^\[\*\.png\]$/m,
	'binary-only line skipped');
like($editorconfig, qr/^\[\*\.pl\]\ntrim_trailing_whitespace = true\ninsert_final_newline = true\nindent_style = tab\ntab_width = 4$/m,
	'classic single-attribute line unchanged');
unlike($editorconfig, qr/orphan-pattern/,
	'pattern-only line skipped without crashing');
like($editorconfig, qr/^\[\*\.rb\]\nindent_style = unset\nindent_size = unset\ntrim_trailing_whitespace = unset\ninsert_final_newline = unset$/m,
	'final -whitespace assignment wins over earlier whitespace=');
like($editorconfig, qr/^\[\*\.go\]\ntrim_trailing_whitespace = true\ninsert_final_newline = true\nindent_style = space\ntab_width = unset$/m,
	'final whitespace= assignment wins over earlier -whitespace');
like($editorconfig, qr/^\[docs\/my file\.md\]\ntrim_trailing_whitespace = true\ninsert_final_newline = true\nindent_style = space\ntab_width = unset$/m,
	'C-style quoted pattern with a space kept whole');
like($editorconfig, qr/^\[docs\/quo"ted file\.md\]$/m,
	'escaped quote in C-style quoted pattern unquoted');

done_testing();
