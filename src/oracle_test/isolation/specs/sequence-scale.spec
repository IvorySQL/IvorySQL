# LASTVAL remembers the actual scaled key returned to each session, even
# when another session advances the sequence or invalidates its cache.
setup
{
  CREATE SEQUENCE scaled_key MAXVALUE 99999999 CACHE 2 SCALE EXTEND;
  CREATE SEQUENCE session_key START WITH 41 SESSION;
  CREATE SEQUENCE narrow_key START WITH 10 MAXVALUE 9999999 CACHE 3 SCALE;
  CREATE TABLE generated_keys (owner_id int PRIMARY KEY, id bigint UNIQUE DEFAULT nextval('scaled_key'));
  INSERT INTO generated_keys VALUES (0, 1);
  CREATE TABLE child_keys (parent_id bigint REFERENCES generated_keys(id));
}

teardown
{
  DROP TABLE child_keys;
  DROP TABLE generated_keys;
  DROP SEQUENCE scaled_key;
  DROP SEQUENCE session_key;
  DROP SEQUENCE narrow_key;
}

session s1
step s1insert { INSERT INTO generated_keys (owner_id) VALUES (1); }
step s1check  { SELECT id = pg_catalog.lastval() AS matches FROM generated_keys WHERE owner_id = 1; }
step s1next   { INSERT INTO generated_keys (owner_id) VALUES (3); }
step s1check2 { SELECT id = pg_catalog.lastval() AS matches FROM generated_keys WHERE owner_id = 3; }
step s1link   { INSERT INTO child_keys VALUES (currval('scaled_key')); }
step s1owner  { SELECT owner_id FROM generated_keys JOIN child_keys ON id = parent_id; }
step s1cached { SELECT id = currval('scaled_key') AS matches FROM generated_keys WHERE owner_id = 3; }
step s1local  { SELECT nextval('session_key'); }
step s1narrow { SELECT nextval('narrow_key'); }
step s1read   { SELECT currval('narrow_key'); }
step s1last   { SELECT pg_catalog.lastval(); }

session s2
step s2insert  { INSERT INTO generated_keys (owner_id) VALUES (2); }
step s2check   { SELECT id = pg_catalog.lastval() AS matches FROM generated_keys WHERE owner_id = 2; }
step s2noscale { ALTER SEQUENCE narrow_key NOSCALE; }
step s2pending { SELECT setval('scaled_key', 11, false); }
step s2restart { ALTER SEQUENCE scaled_key RESTART START WITH 100; }

permutation s1insert s2insert s1check s1next s2check s1check2
permutation s1insert s2insert s2restart s1check s1next s2check s1check2

# Switching to a SESSION sequence must leave the other session's scaled key intact.
permutation s1insert s2insert s1local s2check s1last

# An uncalled value in shared storage must not strip the other session's
# prefix. The raw counter would satisfy the FK but reference owner 0.
permutation s1insert s2pending s1link s1owner s1next s1cached

# A failed first call can reserve a block. A change of mode in another
# session leaves the cached counters usable without publishing a value.
permutation s1narrow s2noscale s1read s1narrow s1read
