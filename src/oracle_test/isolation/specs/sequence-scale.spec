# LASTVAL remembers the actual scaled key returned to each session, even
# when another session advances the sequence or invalidates its cache.
setup
{
  CREATE SEQUENCE scaled_key MAXVALUE 99999999 CACHE 2 SCALE EXTEND;
  CREATE SEQUENCE session_key START WITH 41 SESSION;
  CREATE TABLE generated_keys (owner_id int PRIMARY KEY, id bigint DEFAULT nextval('scaled_key'));
}

teardown
{
  DROP TABLE generated_keys;
  DROP SEQUENCE scaled_key;
  DROP SEQUENCE session_key;
}

session s1
step s1insert { INSERT INTO generated_keys (owner_id) VALUES (1); }
step s1check  { SELECT id = pg_catalog.lastval() AS matches FROM generated_keys WHERE owner_id = 1; }
step s1next   { INSERT INTO generated_keys (owner_id) VALUES (3); }
step s1check2 { SELECT id = pg_catalog.lastval() AS matches FROM generated_keys WHERE owner_id = 3; }
step s1local  { SELECT nextval('session_key'); }
step s1last   { SELECT pg_catalog.lastval(); }

session s2
step s2insert  { INSERT INTO generated_keys (owner_id) VALUES (2); }
step s2check   { SELECT id = pg_catalog.lastval() AS matches FROM generated_keys WHERE owner_id = 2; }
step s2restart { ALTER SEQUENCE scaled_key RESTART START WITH 100; }

permutation s1insert s2insert s1check s1next s2check s1check2
permutation s1insert s2insert s2restart s1check s1next s2check s1check2

# Switching to a SESSION sequence must leave the other session's scaled key intact.
permutation s1insert s2insert s1local s2check s1last
