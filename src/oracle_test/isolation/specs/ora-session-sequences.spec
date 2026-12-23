# A SESSION sequence tracks its next value separately for each backend.
# Advancing a GLOBAL sequence in the same sessions provides the control.
setup
{
  CREATE SEQUENCE per_session START WITH 10 INCREMENT BY 3 SESSION NOCACHE;
  CREATE SEQUENCE shared_counter START WITH 10 INCREMENT BY 3 GLOBAL NOCACHE;
}
teardown
{
  DROP SEQUENCE per_session, shared_counter;
}

session s1
step a1 { SELECT per_session.nextval, shared_counter.nextval FROM dual; }
step a2 { SELECT per_session.currval, shared_counter.currval FROM dual; }
step a3 { SELECT per_session.nextval, shared_counter.nextval FROM dual; }

session s2
step b1 { SELECT per_session.nextval, shared_counter.nextval FROM dual; }
step b2 { SELECT per_session.nextval, shared_counter.nextval FROM dual; }

permutation a1 b1 b2 a2 a3
