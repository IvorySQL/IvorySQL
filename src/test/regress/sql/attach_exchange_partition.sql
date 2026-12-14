--
-- Test ivorysql.attach_exchange_partition
--
-- When enabled, ALTER TABLE ... ATTACH PARTITION skips the validation of the
-- rows in the relation being attached, like Oracle's EXCHANGE PARTITION ...
-- WITHOUT VALIDATION.  The parameter is off by default and session-local.
--
SHOW ivorysql.attach_exchange_partition;

-- With the default setting, a relation containing rows outside of its new
-- partition bound cannot be attached.
CREATE TABLE axp_parted (a int) PARTITION BY RANGE (a);
CREATE TABLE axp_bad (a int);
INSERT INTO axp_bad VALUES (1), (15);
ALTER TABLE axp_parted ATTACH PARTITION axp_bad FOR VALUES FROM (1) TO (10);
DROP TABLE axp_parted, axp_bad;

-- With the parameter on, the same relation is attached without scanning its
-- data.  The out-of-bound row is still returned when scanning the partition,
-- which shows that the data was not verified.
SET ivorysql.attach_exchange_partition = on;
SHOW ivorysql.attach_exchange_partition;
CREATE TABLE axp_parted (a int) PARTITION BY RANGE (a);
CREATE TABLE axp_bad (a int);
INSERT INTO axp_bad VALUES (1), (15);
ALTER TABLE axp_parted ATTACH PARTITION axp_bad FOR VALUES FROM (1) TO (10);
SELECT tableoid::regclass AS partition_name, a FROM axp_parted ORDER BY a;

-- Even with the parameter on, the partition constraint of an existing
-- default partition is still validated when it shrinks: the row that would
-- fall into the newly attached range makes the attach fail.
CREATE TABLE axp_def_parted (a int) PARTITION BY RANGE (a);
CREATE TABLE axp_def (a int);
INSERT INTO axp_def VALUES (5);
ALTER TABLE axp_def_parted ATTACH PARTITION axp_def DEFAULT;
CREATE TABLE axp_new (a int);
INSERT INTO axp_new VALUES (1);
ALTER TABLE axp_def_parted ATTACH PARTITION axp_new FOR VALUES FROM (1) TO (10);

-- Attaching a table *as* the default partition is also always validated:
-- its rows must not fall into any existing partition.
CREATE TABLE axp_def_parted2 (a int) PARTITION BY RANGE (a);
CREATE TABLE axp_def_p1 PARTITION OF axp_def_parted2 FOR VALUES FROM (0) TO (10);
CREATE TABLE axp_newdef (a int);
INSERT INTO axp_newdef VALUES (5);
ALTER TABLE axp_def_parted2 ATTACH PARTITION axp_newdef DEFAULT;

-- The parameter can be turned off again in the same session, and RESET
-- restores the default.
SET ivorysql.attach_exchange_partition = off;
SHOW ivorysql.attach_exchange_partition;
CREATE TABLE axp_parted2 (a int) PARTITION BY RANGE (a);
CREATE TABLE axp_bad2 (a int);
INSERT INTO axp_bad2 VALUES (15);
ALTER TABLE axp_parted2 ATTACH PARTITION axp_bad2 FOR VALUES FROM (1) TO (10);
RESET ivorysql.attach_exchange_partition;
SHOW ivorysql.attach_exchange_partition;

DROP TABLE axp_parted, axp_def_parted, axp_parted2, axp_new, axp_bad2, axp_def_parted2, axp_newdef;
