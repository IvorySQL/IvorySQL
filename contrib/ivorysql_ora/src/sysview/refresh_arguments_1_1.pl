# Generate a repeatable repair for stock 1.1 databases, including those
# updated from 1.0. Review local customizations first. This replaces the
# view body without comparing it to the original definition.
# Run as the extension owner, once per affected database, in a fresh session:
#   perl refresh_arguments_1_1.pl > refresh.sql
#   psql -X -d DBNAME -f refresh.sql
# Do not replay the whole install script or change the extension version.

use strict;
use warnings FATAL => 'all';
use FindBin;

# Use the install definition verbatim.  Do not copy the view into a third
# file or edit the output of pg_get_viewdef(), which varies by configuration.
open my $fh, '<', "$FindBin::Bin/sysview--1.0.sql" or die $!;
my $sql = do { local $/; <$fh> };
close $fh or die $!;
my @views = $sql =~ /^(CREATE OR REPLACE VIEW SYS\._ORA_ARGUMENTS AS\n[^;]+;)/mg;
die "Expected one complete SYS._ORA_ARGUMENTS definition\n"
  unless @views == 1 && $views[0] =~ /\bA\.DATA_TYPE;\z/;

print <<'SQL';
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL ivorysql.compatible_mode TO pg;
SET LOCAL search_path TO pg_catalog, sys, pg_temp;

-- Preserve the original VARCHAR2 semantics even if the session default changed.
DO $repair$
DECLARE
    semantics text;
BEGIN
    SELECT CASE t.typname
             WHEN 'oravarcharbyte' THEN 'byte'
             WHEN 'oravarcharchar' THEN 'char'
           END
      INTO semantics
      FROM pg_extension e
      JOIN pg_depend d ON d.refclassid = 'pg_extension'::regclass
                      AND d.refobjid = e.oid AND d.deptype = 'e'
      JOIN pg_class c ON d.classid = 'pg_class'::regclass AND d.objid = c.oid
      JOIN pg_attribute a ON a.attrelid = c.oid AND a.attname = 'argument_name'
      JOIN pg_type t ON t.oid = a.atttypid
     WHERE e.extname = 'ivorysql_ora' AND e.extversion = '1.1'
       AND c.oid = 'sys._ora_arguments'::regclass AND c.relkind = 'v'
       AND c.reloptions IS NULL;

    IF semantics IS NULL THEN
        RAISE EXCEPTION 'Expected an unmodified ivorysql_ora 1.1 argument view';
    END IF;
    PERFORM set_config('nls_length_semantics', semantics, true);
END
$repair$ LANGUAGE plpgsql;

SET LOCAL ivorysql.compatible_mode TO oracle;
SET LOCAL search_path TO pg_catalog, sys, pg_temp;
SQL
print "$views[0]\nCOMMIT;\n";
