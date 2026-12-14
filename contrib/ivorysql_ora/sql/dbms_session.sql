--
-- dbms_session.sql
--
-- tests for DBMS_SESSION application context subset:
--   SET_CONTEXT / CLEAR_CONTEXT / CLEAR_ALL_CONTEXT / LIST_CONTEXT
-- and integration with SYS_CONTEXT (incl. row-level security).
--

--
-- SET_CONTEXT + SYS_CONTEXT read-back
--
call dbms_session.set_context('app_ctx', 'user_id', '42');
call dbms_session.set_context('app_ctx', 'role', 'manager');
select sys_context('app_ctx', 'user_id') as user_id,
       sys_context('app_ctx', 'role')    as role;

-- overwrite an existing attribute
call dbms_session.set_context('app_ctx', 'user_id', '99');
select sys_context('app_ctx', 'user_id') as user_id;

-- unknown attribute / namespace returns NULL
select sys_context('app_ctx', 'missing') is null as missing_is_null;
select sys_context('no_such_ns', 'x') is null as ns_is_null;

--
-- Case-insensitivity: Oracle folds namespace/attribute to upper case, so a
-- value set with one case is readable in any case, an overwrite in a different
-- case hits the same entry, and CLEAR matches regardless of case.
--
call dbms_session.set_context('app_ctx', 'mixedAttr', 'mval');
select sys_context('APP_CTX', 'MIXEDATTR') as upper_read,
       sys_context('app_ctx', 'mixedattr') as lower_read,
       sys_context('App_Ctx', 'MixedAttr') as mixed_read;
-- overwrite through a different case reaches the same entry
call dbms_session.set_context('APP_CTX', 'MIXEDATTR', 'mval2');
select sys_context('app_ctx', 'mixedattr') as overwritten;
-- clear single attribute using a different case
call dbms_session.clear_context('app_ctx', 'MIXEDATTR');
select sys_context('app_ctx', 'mixedattr') is null as attr_cleared;
-- clear whole namespace using a different case
call dbms_session.set_context('Ns2', 'a', '1');
call dbms_session.clear_context('NS2');
select sys_context('ns2', 'a') is null as ns2_cleared;

-- read path: an over-long name (>= 256 bytes) cannot match any stored key,
-- so SYS_CONTEXT returns NULL instead of raising an error (usable in predicates)
select sys_context(repeat('x', 300), 'attr') is null as overlong_ns_is_null;
select sys_context('app_ctx', repeat('y', 300)) is null as overlong_attr_is_null;

--
-- LIST_CONTEXT (order by for stable output).
-- Note: stored names are folded to upper case, matching Oracle.
--
call dbms_session.set_context('other_ns', 'k1', 'v1');
select * from sys.dbms_session_list_context() order by namespace, attribute;

--
-- CLEAR_CONTEXT: single attribute
--
call dbms_session.clear_context('app_ctx', 'role');
select sys_context('app_ctx', 'role') is null as role_cleared;
select sys_context('app_ctx', 'user_id') as user_id_still_there;

--
-- CLEAR_CONTEXT: whole namespace (attribute omitted)
--
call dbms_session.clear_context('app_ctx');
select sys_context('app_ctx', 'user_id') is null as app_ctx_cleared;
-- other_ns is untouched
select sys_context('other_ns', 'k1') as other_ns_value;

--
-- CLEAR_ALL_CONTEXT
--
call dbms_session.clear_all_context('other_ns');
select sys_context('other_ns', 'k1') is null as other_ns_cleared;
select count(*) as remaining from sys.dbms_session_list_context();

--
-- Row-level security driven by application context.
-- Queries run as a non-superuser role so RLS is actually enforced
-- (superusers and table owners bypass RLS).  SET ROLE keeps the same
-- backend session, so the context set above remains visible.
--
create table docs (id int, owner text, body text);
insert into docs values (1, 'alice', 'a-doc'), (2, 'bob', 'b-doc');
alter table docs enable row level security;
create policy p_owner on docs using (owner = sys_context('app', 'usr'));
create role dbms_sess_rls nosuperuser;
grant select on docs to dbms_sess_rls;

call dbms_session.set_context('app', 'usr', 'alice');
set role dbms_sess_rls;
select * from docs order by id;          -- only alice's row
reset role;

call dbms_session.set_context('app', 'usr', 'bob');
set role dbms_sess_rls;
select * from docs order by id;          -- only bob's row
reset role;

call dbms_session.clear_context('app');
set role dbms_sess_rls;
select * from docs order by id;          -- predicate NULL -> no rows
reset role;

--
-- DISCARD ALL clears session context (connection-pool safety)
--
call dbms_session.set_context('app', 'usr', 'carol');
select sys_context('app', 'usr') as before_discard;
discard all;
select sys_context('app', 'usr') is null as after_discard;

drop table docs;
drop role dbms_sess_rls;

--
-- RESET_PACKAGE: resets all PL/iSQL package state in the session
--
-- Smoke test: call with no user-defined package state initialized
call dbms_session.reset_package();

-- Create a package with mutable state to verify the reset
CREATE OR REPLACE PACKAGE rp_pkg IS
    g_n NUMBER := 0;
    FUNCTION get_n RETURN NUMBER;
    FUNCTION set_n(n NUMBER) RETURN NUMBER;
END rp_pkg;
/

CREATE OR REPLACE PACKAGE BODY rp_pkg IS
    FUNCTION get_n RETURN NUMBER AS
    BEGIN
        RETURN g_n;
    END;
    FUNCTION set_n(n NUMBER) RETURN NUMBER AS
    BEGIN
        g_n := n;
        RETURN n;
    END;
END rp_pkg;
/

-- Mutate package state
SELECT rp_pkg.set_n(42);
SELECT rp_pkg.get_n;

-- RESET_PACKAGE marks every package uninitialized; next access re-runs package init
call dbms_session.reset_package();
SELECT rp_pkg.get_n;

-- reset_package must not touch application-context values (non-package session state)
call dbms_session.set_context('rp_ns', 'key', 'preserved');
call dbms_session.reset_package();
select sys_context('rp_ns', 'key') as ctx_after_reset;

DROP PACKAGE rp_pkg;

-- Constant-only packages re-evaluate dynamic defaults lazily after RESET_PACKAGE.
CREATE SEQUENCE rp_const_seq NOCACHE;
CREATE PACKAGE rp_const_only IS
    n CONSTANT NUMBER := rp_const_seq.nextval;
END rp_const_only;
/
CALL dbms_session.reset_package();
SELECT NOT is_called AS uninitialized_not_evaluated FROM rp_const_seq;
DO $$ BEGIN RAISE INFO 'constant first: %, repeated: %', rp_const_only.n, rp_const_only.n; END; $$ LANGUAGE plisql;
CALL dbms_session.reset_package();
CALL dbms_session.reset_package();
SELECT last_value = 1 AS repeated_resets_are_lazy FROM rp_const_seq;
DO $$ BEGIN RAISE INFO 'constant after resets: %', rp_const_only.n; END; $$ LANGUAGE plisql;
CALL dbms_session.reset_package();
SELECT last_value = 2 AS reset_waits_for_next_read FROM rp_const_seq;
DO $$ BEGIN RAISE INFO 'constant after next reset: %', rp_const_only.n; END; $$ LANGUAGE plisql;
DROP PACKAGE rp_const_only;
DROP SEQUENCE rp_const_seq;

-- By-reference constant values are replaced safely on each lazy initialization.
CREATE SEQUENCE rp_const_text_seq NOCACHE;
CREATE PACKAGE rp_const_text IS
    value CONSTANT VARCHAR2(16000) := lpad(to_char(rp_const_text_seq.nextval), 12000, 'x');
END rp_const_text;
/
DO $$ BEGIN RAISE INFO 'text constant: length %, suffix %', length(rp_const_text.value), substr(rp_const_text.value, -1); END; $$ LANGUAGE plisql;
CALL dbms_session.reset_package();
DO $$ BEGIN RAISE INFO 'text constant: length %, suffix %', length(rp_const_text.value), substr(rp_const_text.value, -1); END; $$ LANGUAGE plisql;
CALL dbms_session.reset_package();
DO $$ BEGIN RAISE INFO 'text constant: length %, suffix %', length(rp_const_text.value), substr(rp_const_text.value, -1); END; $$ LANGUAGE plisql;
DROP PACKAGE rp_const_text;
DROP SEQUENCE rp_const_text_seq;

-- Literal constants, package types, and stateless replacement retain their behavior.
CREATE PACKAGE rp_reset_literals IS
    n CONSTANT NUMBER := 42;
    s CONSTANT VARCHAR2(10) := 'literal';
    TYPE rec_t IS RECORD(n NUMBER);
END rp_reset_literals;
/
DO $$
DECLARE r rp_reset_literals.rec_t;
BEGIN
    r.n := rp_reset_literals.n;
    RAISE INFO 'literal record: %, text: %', r.n, rp_reset_literals.s;
END;
$$ LANGUAGE plisql;
CALL dbms_session.reset_package();
DO $$
DECLARE r rp_reset_literals.rec_t;
BEGIN
    r.n := rp_reset_literals.n;
    RAISE INFO 'literal record: %, text: %', r.n, rp_reset_literals.s;
END;
$$ LANGUAGE plisql;
CREATE OR REPLACE PACKAGE rp_reset_literals IS
    n CONSTANT NUMBER := 43;
    s CONSTANT VARCHAR2(10) := 'replaced';
    TYPE rec_t IS RECORD(n NUMBER);
END rp_reset_literals;
/
DO $$
DECLARE r rp_reset_literals.rec_t;
BEGIN
    r.n := rp_reset_literals.n;
    RAISE INFO 'replaced record: %, text: %', r.n, rp_reset_literals.s;
    BEGIN
        EXECUTE 'DO $assign$ BEGIN rp_reset_literals.n := 99; END; $assign$ LANGUAGE plisql';
        RAISE EXCEPTION 'constant assignment unexpectedly succeeded';
    EXCEPTION WHEN error_in_assignment THEN
        RAISE INFO 'constant assignment rejected';
    END;
    RAISE INFO 'constant unchanged: %', rp_reset_literals.n;
END;
$$ LANGUAGE plisql;
DROP PACKAGE rp_reset_literals;

CREATE PACKAGE rp_reset_types IS
    TYPE rec_t IS RECORD(n NUMBER);
END rp_reset_types;
/
DO $$ DECLARE r rp_reset_types.rec_t; BEGIN r.n := 7; RAISE INFO 'type-only record: %', r.n; END; $$ LANGUAGE plisql;
CALL dbms_session.reset_package();
DO $$ DECLARE r rp_reset_types.rec_t; BEGIN r.n := 8; RAISE INFO 'type-only record: %', r.n; END; $$ LANGUAGE plisql;
DROP PACKAGE rp_reset_types;

-- A constant in a package with mutable state keeps the existing reset path.
CREATE SEQUENCE rp_state_const_seq NOCACHE;
CREATE PACKAGE rp_state_const IS
    n CONSTANT NUMBER := rp_state_const_seq.nextval;
    mutable_n NUMBER := 9;
END rp_state_const;
/
DO $$ BEGIN rp_state_const.mutable_n := 99; RAISE INFO 'stateful constant: %, mutable: %', rp_state_const.n, rp_state_const.mutable_n; END; $$ LANGUAGE plisql;
CALL dbms_session.reset_package();
DO $$ BEGIN RAISE INFO 'stateful reset: %, mutable: %', rp_state_const.n, rp_state_const.mutable_n; END; $$ LANGUAGE plisql;
DROP PACKAGE rp_state_const;
DROP SEQUENCE rp_state_const_seq;

-- A failed lazy initialization must be retried without a second reset.
CREATE SEQUENCE rp_retry_seq NOCACHE;
CREATE PACKAGE rp_retry IS
    attempt CONSTANT NUMBER := rp_retry_seq.nextval;
    value CONSTANT NUMBER := 10 / (attempt - 2);
END rp_retry;
/
DO $$ BEGIN RAISE INFO 'initial value: %', rp_retry.value; END; $$ LANGUAGE plisql;
CALL dbms_session.reset_package();
DO $$
BEGIN
    RAISE EXCEPTION 'unexpected initialization result: %', rp_retry.value;
EXCEPTION WHEN division_by_zero THEN
    RAISE INFO 'initialization failed on second attempt';
END;
$$ LANGUAGE plisql;
DO $$
BEGIN
    RAISE INFO 'retry: %, value: %', rp_retry.attempt, rp_retry.value;
END;
$$ LANGUAGE plisql;
DROP PACKAGE rp_retry;
DROP SEQUENCE rp_retry_seq;
