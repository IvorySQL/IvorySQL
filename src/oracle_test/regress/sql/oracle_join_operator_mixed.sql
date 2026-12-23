--
-- Oracle (+) outer join: a marked operand that also names a column of the
-- preserved table, compared with an operand that names no column
--
-- "b.z(+) - a.x = 0" outer-joins b to a just like "b.z(+) = a.x" does.  It
-- used to be taken as a one-table filter on b and, with no other (+)
-- predicate for b, left in WHERE: the outer join silently became an inner
-- join and the rows of a without a match disappeared.
--
CREATE TABLE ojm_a (id INT, x INT, d DATE);
CREATE TABLE ojm_b (id INT, z INT, d DATE);
CREATE TABLE ojm_c (id INT, y INT);
INSERT INTO ojm_a VALUES (1, 10, DATE '2024-01-01');
INSERT INTO ojm_a VALUES (2, 20, DATE '2024-01-10');
INSERT INTO ojm_a VALUES (3, 30, DATE '2024-02-01');
INSERT INTO ojm_b VALUES (1, 10, DATE '2024-01-05');
INSERT INTO ojm_b VALUES (2, 99, DATE '2024-03-01');
INSERT INTO ojm_c VALUES (1, 10);
INSERT INTO ojm_c VALUES (9, 99);

-- marked column first, preserved column second (3 rows, b only for a.id 1)
SELECT a.id, b.id AS bid FROM ojm_a a, ojm_b b
WHERE b.z(+) - a.x = 0 ORDER BY 1;
-- same, written with ANSI syntax
SELECT a.id, b.id AS bid FROM ojm_a a LEFT JOIN ojm_b b ON b.z - a.x = 0
ORDER BY 1;

-- preserved column first, constant on the left
SELECT a.id, b.id AS bid FROM ojm_a a, ojm_b b
WHERE 0 = a.x - b.z(+) ORDER BY 1;

-- marked column inside a function
SELECT a.id, b.id AS bid FROM ojm_a a, ojm_b b
WHERE nvl(b.z(+), 0) - a.x = 0 ORDER BY 1;

-- date band join through BETWEEN (expanded into two conditions)
SELECT a.id, b.id AS bid FROM ojm_a a, ojm_b b
WHERE b.d(+) - a.d BETWEEN 0 AND 10 ORDER BY 1;

-- right outer join direction: a is the nullable side
SELECT b.id, a.id AS aid FROM ojm_a a, ojm_b b
WHERE a.x(+) - b.z = 0 ORDER BY 1;

-- mixed with an ordinary pair predicate for the same two tables
SELECT a.id, b.id AS bid FROM ojm_a a, ojm_b b
WHERE a.id = b.id(+) AND b.z(+) - a.x = 0 ORDER BY 1;

-- b already outer-joined to c: b becomes the null-generated table for both
SELECT a.id, c.id AS cid, b.id AS bid FROM ojm_a a, ojm_b b, ojm_c c
WHERE c.y = b.z(+) AND b.z(+) - a.x = 0 ORDER BY 1, 2;
SELECT a.id, c.id AS cid, b.id AS bid
FROM ojm_a a CROSS JOIN ojm_c c LEFT JOIN ojm_b b ON c.y = b.z AND b.z - a.x = 0
ORDER BY 1, 2;

-- a column of the same table beside the marked one is still a one-table
-- filter folded into the existing join
SELECT a.id, b.id AS bid FROM ojm_a a, ojm_b b
WHERE a.id = b.id(+) AND b.z(+) - b.id = 9 ORDER BY 1;

-- the predicate stays visible in the view definition as a join condition
CREATE VIEW ojm_v AS SELECT a.id, b.id AS bid FROM ojm_a a, ojm_b b
WHERE b.z(+) - a.x = 0;
SELECT * FROM ojm_v ORDER BY 1;

DROP VIEW ojm_v;
DROP TABLE ojm_a;
DROP TABLE ojm_b;
DROP TABLE ojm_c;
