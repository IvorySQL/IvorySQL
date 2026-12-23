/*-------------------------------------------------------------------------
 * Copyright 2026 IvorySQL Global Development Team
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 *
 * dbms_transaction--1.0.sql
 *
 * Oracle-compatible DBMS_TRANSACTION package.
 *
 * COMMIT/ROLLBACK reuse PL/iSQL's native COMMIT/ROLLBACK statements (only
 * valid when the package procedure is invoked as a top-level CALL, exactly
 * like a bare COMMIT/ROLLBACK would be).  SAVEPOINT/ROLLBACK_SAVEPOINT call
 * into a small C bridge (dbms_transaction.c) that reaches directly into
 * PostgreSQL's DefineSavepoint()/RollbackToSavepoint(), since PL/iSQL has no
 * native savepoint statement.  READ_ONLY/READ_WRITE and the metadata readers
 * are thin wrappers around existing SQL facilities.
 *
 * AUTHID CURRENT_USER: Oracle's own documentation for DBMS_TRANSACTION says
 * "All subprograms in the DBMS_TRANSACTION package run with the privileges
 * of the calling user, rather than the package owner SYS" -- i.e. invoker's
 * rights, not the CREATE PACKAGE default of definer's rights.  EXECUTE is
 * also granted to PUBLIC below, matching Oracle's catalog scripts granting
 * SYS.DBMS_TRANSACTION to PUBLIC at database creation, so that ordinary
 * users can call it without a DBA having to GRANT it per-role first.
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_transaction/dbms_transaction--1.0.sql
 *
 *-------------------------------------------------------------------------
 */

-- Register C functions for the named-savepoint operations
CREATE FUNCTION sys.ora_dbms_transaction_savepoint(name TEXT)
RETURNS VOID
AS 'MODULE_PATHNAME', 'ora_dbms_transaction_savepoint'
LANGUAGE C VOLATILE;

CREATE FUNCTION sys.ora_dbms_transaction_rollback_savepoint(name TEXT)
RETURNS VOID
AS 'MODULE_PATHNAME', 'ora_dbms_transaction_rollback_savepoint'
LANGUAGE C VOLATILE;

CREATE FUNCTION sys.ora_dbms_transaction_force_commit(xid TEXT)
RETURNS VOID
AS 'MODULE_PATHNAME', 'ora_dbms_transaction_force_commit'
LANGUAGE C VOLATILE;

CREATE FUNCTION sys.ora_dbms_transaction_rollback_force(xid TEXT)
RETURNS VOID
AS 'MODULE_PATHNAME', 'ora_dbms_transaction_rollback_force'
LANGUAGE C VOLATILE;

CREATE OR REPLACE PACKAGE dbms_transaction AUTHID CURRENT_USER IS

    PROCEDURE commit;
    PROCEDURE commit_comment(cmnt IN VARCHAR2);
    PROCEDURE force_commit(xid IN VARCHAR2);
    PROCEDURE rollback;
    PROCEDURE rollback_force(xid IN VARCHAR2);
    PROCEDURE savepoint(savept IN VARCHAR2);
    PROCEDURE rollback_savepoint(savept IN VARCHAR2);

    PROCEDURE read_only;
    PROCEDURE read_write;
    PROCEDURE set_isolation_level(level IN VARCHAR2);

END dbms_transaction;

CREATE OR REPLACE PACKAGE BODY dbms_transaction IS

    PROCEDURE commit IS
    BEGIN
        COMMIT;
    END;

    PROCEDURE commit_comment(cmnt IN VARCHAR2) IS
    BEGIN
        COMMIT;
    END;

    PROCEDURE force_commit(xid IN VARCHAR2) IS
    BEGIN
        PERFORM sys.ora_dbms_transaction_force_commit(xid);
    END;

    PROCEDURE rollback IS
    BEGIN
        ROLLBACK;
    END;

    PROCEDURE rollback_force(xid IN VARCHAR2) IS
    BEGIN
        PERFORM sys.ora_dbms_transaction_rollback_force(xid);
    END;

    PROCEDURE savepoint(savept IN VARCHAR2) IS
    BEGIN
        PERFORM sys.ora_dbms_transaction_savepoint(savept);
    END;

    PROCEDURE rollback_savepoint(savept IN VARCHAR2) IS
    BEGIN
        PERFORM sys.ora_dbms_transaction_rollback_savepoint(savept);
    END;

    PROCEDURE read_only IS
    BEGIN
        EXECUTE 'SET TRANSACTION READ ONLY';
    END;

    PROCEDURE read_write IS
    BEGIN
        EXECUTE 'SET TRANSACTION READ WRITE';
    END;

    /*
     * PostgreSQL acquires a transaction snapshot before entering CALL, so
     * SET TRANSACTION ISOLATION LEVEL would be rejected by
     * check_transaction_isolation() whenever the requested level differs from
     * the current one.  Update session transaction characteristics instead so
     * subsequent transactions reliably adopt the requested isolation level.
     */
    PROCEDURE set_isolation_level(level IN VARCHAR2) IS
        normalized TEXT;
    BEGIN
        IF level IS NULL THEN
            RAISE EXCEPTION 'DBMS_TRANSACTION.SET_ISOLATION_LEVEL: isolation level must not be NULL'
                USING ERRCODE = '22023';
        END IF;

        normalized := UPPER(BTRIM(level));
        IF normalized = 'SERIALIZABLE' THEN
            EXECUTE 'SET SESSION CHARACTERISTICS AS TRANSACTION ISOLATION LEVEL SERIALIZABLE';
        ELSIF normalized = 'REPEATABLE READ' THEN
            EXECUTE 'SET SESSION CHARACTERISTICS AS TRANSACTION ISOLATION LEVEL REPEATABLE READ';
        ELSIF normalized = 'READ COMMITTED' THEN
            EXECUTE 'SET SESSION CHARACTERISTICS AS TRANSACTION ISOLATION LEVEL READ COMMITTED';
        ELSE
            RAISE EXCEPTION 'DBMS_TRANSACTION.SET_ISOLATION_LEVEL: unsupported isolation level "%"', level
                USING ERRCODE = '22023';
        END IF;
    END;

END dbms_transaction;

-- Packages default to no PUBLIC privileges at all (unlike plain FUNCTION/
-- PROCEDURE, which grant EXECUTE to PUBLIC by default) -- without this,
-- only the role that ran CREATE EXTENSION could call any subprogram here.
GRANT EXECUTE ON PACKAGE dbms_transaction TO PUBLIC;
