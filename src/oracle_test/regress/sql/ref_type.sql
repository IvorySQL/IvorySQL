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

-- Catalog spellings must survive a second parse under interchange.
SET ivorysql.identifier_case_switch = interchange;
SET ivorysql.enable_case_switch = on;
CREATE TABLE "ref_items" OF ref_reg_person;
CREATE SCHEMA "ref_zone";
CREATE TABLE "ref_zone"."MixedItems" OF ref_reg_person;
INSERT INTO "ref_items" (name) VALUES ('table');
INSERT INTO "ref_zone"."MixedItems" (name) VALUES ('schema');
SELECT (DEREF(REF(p))).name AS item FROM "ref_items" p;
SELECT (DEREF(REF(p))).name AS item FROM "ref_zone"."MixedItems" p;
SET quote_all_identifiers = on;
SELECT (DEREF(REF(p))).name = p.name AS ok FROM "ref_items" p;
RESET quote_all_identifiers;
SET ivorysql.compatible_mode = pg;
SELECT (sys.ora_deref_internal(h.person, NULL::ref_reg_person)).name AS item
  FROM ref_reg_holder h;
SET ivorysql.compatible_mode = oracle;
DROP TABLE "ref_zone"."MixedItems";
DROP SCHEMA "ref_zone";
DROP TABLE "ref_items";
RESET ivorysql.enable_case_switch;
RESET ivorysql.identifier_case_switch;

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
