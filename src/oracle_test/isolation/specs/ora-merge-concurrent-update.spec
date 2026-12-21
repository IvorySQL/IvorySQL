# Test Oracle MERGE concurrent UPDATE behavior across isolation levels.
# Under REPEATABLE READ and SERIALIZABLE, a concurrent committed UPDATE on a
# matched target row must raise a serialization failure rather than silently
# retrying via EvalPlanQual.

setup
{
  CREATE TABLE tgt (id int PRIMARY KEY, val int);
  INSERT INTO tgt VALUES (1, 10);
}

teardown
{
  DROP TABLE tgt;
}

session s1
step b1 { BEGIN ISOLATION LEVEL READ COMMITTED; }
step u1 { UPDATE tgt SET val = 20 WHERE id = 1; }
step c1 { COMMIT; }
step a1 { ABORT; }

session s2
step b2_rc { BEGIN ISOLATION LEVEL READ COMMITTED; }
step b2_rr { BEGIN ISOLATION LEVEL REPEATABLE READ; }
step b2_ser { BEGIN ISOLATION LEVEL SERIALIZABLE; }
step s2_snap { SELECT * FROM tgt; }
step m2 { MERGE INTO tgt t USING (SELECT 1 AS id, 5 AS delta) s ON (t.id = s.id) WHEN MATCHED THEN UPDATE SET val = t.val + s.delta; }
step c2 { COMMIT; }
step s2_check { SELECT * FROM tgt ORDER BY id; }

# REPEATABLE READ: concurrent update blocks MERGE then commits -> serialization failure
permutation b1 b2_rr s2_snap u1 m2 c1 c2 s2_check

# REPEATABLE READ: concurrent update commits after snapshot before MERGE -> serialization failure
permutation b1 b2_rr s2_snap u1 c1 m2 c2 s2_check

# REPEATABLE READ: concurrent update aborts -> MERGE succeeds
permutation b1 b2_rr s2_snap u1 m2 a1 c2 s2_check

# SERIALIZABLE: concurrent update commits -> serialization failure
permutation b1 b2_ser s2_snap u1 m2 c1 c2 s2_check

# READ COMMITTED: concurrent update commits -> EPQ recheck succeeds (20 + 5 = 25)
permutation b1 b2_rc u1 m2 c1 c2 s2_check
