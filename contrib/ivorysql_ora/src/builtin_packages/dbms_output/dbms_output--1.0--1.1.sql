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
 * dbms_output--1.0--1.1.sql
 *
 * Replace the TEXT package procedure signatures with Oracle's VARCHAR2
 * signatures so existing installations gain implicit NUMBER and DATE
 * conversion after ALTER EXTENSION ivorysql_ora UPDATE.
 *
 *-------------------------------------------------------------------------
 */

CREATE OR REPLACE PACKAGE dbms_output IS
    PROCEDURE enable(buffer_size INTEGER DEFAULT 20000);
    PROCEDURE disable;
    PROCEDURE put_line(a VARCHAR2);
    PROCEDURE put(a VARCHAR2);
    PROCEDURE new_line;
    PROCEDURE get_line(line OUT TEXT, status OUT INTEGER);
    PROCEDURE get_line(line OUT VARCHAR2, status OUT INTEGER);
    PROCEDURE get_lines(lines OUT TEXT[], numlines IN OUT INTEGER);
    PROCEDURE get_lines(lines OUT VARCHAR2[], numlines IN OUT INTEGER);
END dbms_output;

CREATE OR REPLACE PACKAGE BODY dbms_output IS

    PROCEDURE enable(buffer_size INTEGER DEFAULT 20000) IS
    BEGIN
        PERFORM sys.ora_dbms_output_enable(buffer_size);
    END;

    PROCEDURE disable IS
    BEGIN
        PERFORM sys.ora_dbms_output_disable();
    END;

    PROCEDURE put_line(a VARCHAR2) IS
    BEGIN
        PERFORM sys.ora_dbms_output_put_line(a);
    END;

    PROCEDURE put(a VARCHAR2) IS
    BEGIN
        PERFORM sys.ora_dbms_output_put(a);
    END;

    PROCEDURE new_line IS
    BEGIN
        PERFORM sys.ora_dbms_output_new_line();
    END;

    PROCEDURE get_line(line OUT TEXT, status OUT INTEGER) IS
        result sys.dbms_output_line;
    BEGIN
        SELECT * INTO result FROM sys.ora_dbms_output_get_line();
        line := result.line;
        status := result.status;
    END;

    PROCEDURE get_line(line OUT VARCHAR2, status OUT INTEGER) IS
        result sys.dbms_output_line;
    BEGIN
        SELECT * INTO result FROM sys.ora_dbms_output_get_line();
        line := result.line;
        status := result.status;
    END;

    PROCEDURE get_lines(lines OUT TEXT[], numlines IN OUT INTEGER) IS
        result sys.dbms_output_lines;
    BEGIN
        SELECT * INTO result FROM sys.ora_dbms_output_get_lines(numlines);
        lines := result.lines;
        numlines := result.numlines;
    END;

    PROCEDURE get_lines(lines OUT VARCHAR2[], numlines IN OUT INTEGER) IS
        result sys.dbms_output_lines;
    BEGIN
        SELECT * INTO result FROM sys.ora_dbms_output_get_lines(numlines);
        lines := result.lines;
        numlines := result.numlines;
    END;

END dbms_output;
