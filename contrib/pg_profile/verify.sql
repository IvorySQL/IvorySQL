-- Run with psql in a fresh test database as the cluster owner.
\set ON_ERROR_STOP on
CREATE SCHEMA profile;
CREATE EXTENSION dblink;
CREATE EXTENSION pg_stat_statements;
CREATE EXTENSION pg_profile SCHEMA profile;

-- take_sample() returns errors as text. Fail psql if either sample failed.
CREATE TEMP TABLE sample_check (result text NOT NULL CHECK (result = 'OK'));
INSERT INTO sample_check SELECT result FROM profile.take_sample('local');
SELECT max(sample) AS first_id FROM profile.show_samples() \gset

CREATE TEMP TABLE profile_workload AS SELECT generate_series(1, 200) AS n;
SELECT sum(n) FROM profile_workload;

INSERT INTO sample_check SELECT result FROM profile.take_sample('local');
SELECT max(sample) AS last_id FROM profile.show_samples() \gset

-- Check the report for the measured interval, without dumping HTML to the log.
CREATE TEMP TABLE report_check (
  first_id integer NOT NULL,
  last_id integer NOT NULL CHECK (last_id > first_id),
  html text NOT NULL CHECK (strpos(lower(html), '<html') > 0 AND
                            strpos(lower(html), '</html>') > 0 AND
                            strpos(html, 'profile_workload') > 0)
);
INSERT INTO report_check
  SELECT :first_id, :last_id, profile.get_report(:first_id, :last_id);
SELECT first_id, last_id, octet_length(html) AS report_bytes FROM report_check;
