-- Oracle object references, including recursive types and dangling REF values.
CREATE TYPE ref_reg_person AS OBJECT (
    name varchar2(10),
    parent REF ref_reg_person
);
CREATE OR REPLACE TYPE ref_reg_person AS OBJECT (
    name varchar2(10),
    parent REF ref_reg_person
);
CREATE TYPE ref_reg_other AS OBJECT (name varchar2(10));
-- Direct helper calls must reject scalars before reading a composite Datum.
SELECT sys.ora_deref_internal(1, NULL::ref_reg_person);
SELECT sys.ora_deref_internal('scalar'::text, NULL::ref_reg_person);
CREATE DOMAIN ref_reg_scalar AS integer;
SELECT sys.ora_deref_internal(1::ref_reg_scalar, NULL::ref_reg_person);
DROP DOMAIN ref_reg_scalar;
SELECT sys.ora_deref_internal(ROW(1, 2), NULL::ref_reg_person);
SELECT sys.ora_deref_internal(NULL::sys.object_ref,
                              NULL::ref_reg_person) IS NULL AS null_ref;

-- Reject the unsupported partition path, including ALTER TABLE ... OF.
CREATE TABLE ref_reg_partitioned OF ref_reg_person PARTITION BY RANGE (name);
CREATE TABLE ref_reg_partitioned (name varchar2(10), parent REF ref_reg_person)
    PARTITION BY RANGE (name);
ALTER TABLE ref_reg_partitioned OF ref_reg_person;
DROP TABLE ref_reg_partitioned;
CREATE TABLE ref_reg_people OF ref_reg_person;
CREATE TABLE ref_reg_others OF ref_reg_other;
CREATE TABLE ref_reg_holder (person REF ref_reg_person NOT NULL);

INSERT INTO ref_reg_people (name) VALUES ('root'), ('child');
INSERT INTO ref_reg_others (name) VALUES ('other');
UPDATE ref_reg_people p SET parent =
    (SELECT REF(r) FROM ref_reg_people r WHERE r.name = 'root')
    WHERE p.name = 'child';
INSERT INTO ref_reg_holder
    SELECT REF(p) FROM ref_reg_people p WHERE p.name = 'child';

SELECT p.name, (DEREF(p.parent)).name AS parent_name
  FROM ref_reg_people p ORDER BY p.name;
SELECT (DEREF(h.person)).name AS person_name FROM ref_reg_holder h;
SELECT (DEREF(REF(p))).name = p.name AS round_trip
  FROM ref_reg_people p ORDER BY p.name;

-- A REF to a different object type violates the generated domain constraint.
UPDATE ref_reg_people SET parent =
    (SELECT REF(o) FROM ref_reg_others o) WHERE name = 'child';

DELETE FROM ref_reg_people WHERE name = 'root';
SELECT p.name, DEREF(p.parent) IS NULL AS dangling
  FROM ref_reg_people p;
-- Reusing an object's ROWID could make a dangling REF point to another row.
TRUNCATE ref_reg_people RESTART IDENTITY;

DROP TABLE ref_reg_holder;
DROP TABLE ref_reg_people;
DROP TABLE ref_reg_others;
DROP TYPE ref_reg_person;
DROP TYPE ref_reg_other;

-- Short-varlena and toasted composite results from SPI in DEREF:
-- rows with NULLs or dropped attributes (with a non-NULL 3rd attribute)
-- set bit 0x04 in t_bits[0], which HeapTupleHeaderHasExternal() previously
-- misread as HEAP_HASEXTERNAL on a packed 1-byte short varlena.
CREATE TYPE ref_reg_triple AS OBJECT (a integer, b integer, c integer);
CREATE TABLE ref_reg_triples OF ref_reg_triple;
INSERT INTO ref_reg_triples VALUES
    (1, 2, 3),
    (1, NULL, 3),
    (NULL, 2, 3),
    (NULL, NULL, 3),
    (1, 2, NULL);
CREATE TABLE ref_reg_triple_holder (id integer, r REF ref_reg_triple);
INSERT INTO ref_reg_triple_holder
    SELECT ROWNUM, REF(t) FROM ref_reg_triples t;

SELECT id, DEREF(r), DEREF(r) IS NULL AS is_null
  FROM ref_reg_triple_holder ORDER BY id;

ALTER TYPE ref_reg_triple DROP ATTRIBUTE b CASCADE;
SELECT id, DEREF(r), (DEREF(r)).a AS a_val, (DEREF(r)).c AS c_val
  FROM ref_reg_triple_holder ORDER BY id;

-- Externally toasted and compressed object attributes through DEREF
CREATE TYPE ref_reg_blob AS OBJECT (id integer, note varchar2(10), payload text);
CREATE TABLE ref_reg_blobs OF ref_reg_blob;
ALTER TABLE ref_reg_blobs ALTER COLUMN payload SET STORAGE EXTERNAL;
INSERT INTO ref_reg_blobs
    SELECT 1, NULL, string_agg(md5(g::text), '') FROM generate_series(1, 300) g;
ALTER TABLE ref_reg_blobs ALTER COLUMN payload SET STORAGE EXTENDED;
INSERT INTO ref_reg_blobs VALUES (2, NULL, repeat('A', 10000));
SELECT id, pg_column_compression(payload) IS NOT NULL AS is_compressed
  FROM ref_reg_blobs ORDER BY id;
SELECT (DEREF(REF(b))).id,
       (DEREF(REF(b))).note IS NULL AS note_is_null,
       length((DEREF(REF(b))).payload) AS payload_len,
       (DEREF(REF(b))).payload = b.payload AS payload_match
  FROM ref_reg_blobs b ORDER BY 1;

DROP TABLE ref_reg_triple_holder;
DROP TABLE ref_reg_triples;
DROP TYPE ref_reg_triple;
DROP TABLE ref_reg_blobs;
DROP TYPE ref_reg_blob;
