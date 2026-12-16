CREATE TABLE delete_test (
    id SERIAL PRIMARY KEY,
    a INT,
    b text
);

INSERT INTO delete_test (a) VALUES (10);
INSERT INTO delete_test (a, b) VALUES (50, repeat('x', 10000));
INSERT INTO delete_test (a) VALUES (100);

-- allow an alias to be specified for DELETE's target table
DELETE FROM delete_test AS dt WHERE dt.a > 75;

-- if an alias is specified, don't allow the original table name
-- to be referenced
DELETE FROM delete_test dt WHERE delete_test.a > 25;

SELECT id, a, char_length(b) FROM delete_test;

-- delete a row with a TOASTed value
DELETE FROM delete_test WHERE a > 25;

SELECT id, a, char_length(b) FROM delete_test;

DROP TABLE delete_test;

-- Oracle: the FROM keyword of DELETE is optional
CREATE TABLE delete_nofrom (a int, b varchar2(10));
INSERT INTO delete_nofrom VALUES (1, 'one'), (2, 'two'), (3, 'three'), (4, 'four');
DELETE delete_nofrom WHERE a = 1;
DELETE delete_nofrom t WHERE t.a = 2;
DELETE delete_nofrom WHERE a = 3 RETURNING b;
SELECT * FROM delete_nofrom;
DELETE delete_nofrom;
SELECT count(*) FROM delete_nofrom;
DROP TABLE delete_nofrom;

-- FROM can be omitted with FOR PORTION OF too
CREATE TABLE delete_portion (id int, valid_at int4range, v varchar2(10));
INSERT INTO delete_portion VALUES (1, '[1,10)', 'a'), (2, '[1,10)', 'b');
DELETE delete_portion FOR PORTION OF valid_at FROM 3 TO 6 WHERE id = 1;
DELETE delete_portion FOR PORTION OF valid_at (int4range(8, 20)) dp WHERE dp.id = 2;
SELECT * FROM delete_portion ORDER BY id, valid_at;
DROP TABLE delete_portion;
