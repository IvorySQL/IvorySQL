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

-- FROM is optional, including with aliases, WITH, USING and RETURNING.
INSERT INTO delete_test (a) VALUES (20), (30);
DELETE delete_test WHERE a = 20 RETURNING a;

WITH delete_values AS (SELECT 30 AS a)
DELETE delete_test AS dt USING delete_values AS dv
WHERE dt.a = dv.a RETURNING dt.a;

SELECT id, a, char_length(b) FROM delete_test ORDER BY id;

-- A bare alias and an unconditional DELETE also work without FROM.
DELETE delete_test dt;
SELECT count(*) FROM delete_test;

DROP TABLE delete_test;

-- Exercise the separate FOR PORTION OF production without FROM.
CREATE TABLE delete_portion_test (id int, valid_at int4range);
INSERT INTO delete_portion_test VALUES (1, '[1,10)'), (2, '[1,10)');

WITH delete_ids AS (SELECT 1 AS id)
DELETE delete_portion_test
    FOR PORTION OF valid_at FROM 3 TO 7 AS dt
    USING delete_ids AS di
    WHERE dt.id = di.id RETURNING dt.id, dt.valid_at;

SELECT * FROM delete_portion_test ORDER BY id, valid_at;

-- Also accept a range expression and an alias without AS.
DELETE delete_portion_test
    FOR PORTION OF valid_at (int4range(1, 3)) dt
    WHERE dt.id = 1 RETURNING dt.id, dt.valid_at;

SELECT * FROM delete_portion_test ORDER BY id, valid_at;

DROP TABLE delete_portion_test;
