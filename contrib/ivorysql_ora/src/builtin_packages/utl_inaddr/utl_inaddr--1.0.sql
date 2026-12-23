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
 * UTL_INADDR Package
 *
 * Oracle-compatible Internet addressing utilities (GET_HOST_ADDRESS and
 * GET_HOST_NAME).
 *
 * contrib/ivorysql_ora/src/builtin_packages/utl_inaddr/utl_inaddr--1.0.sql
 *
 *-------------------------------------------------------------------------
 */

/*
 * Register the C implementations in the sys schema.
 * NOT STRICT: NULL means resolve the local host, matching Oracle semantics.
 */
CREATE FUNCTION sys.ivorysql_utl_inaddr_get_host_address(host text)
RETURNS text
AS 'MODULE_PATHNAME', 'ivorysql_utl_inaddr_get_host_address'
LANGUAGE C VOLATILE;

CREATE FUNCTION sys.ivorysql_utl_inaddr_get_host_name(ip text)
RETURNS text
AS 'MODULE_PATHNAME', 'ivorysql_utl_inaddr_get_host_name'
LANGUAGE C VOLATILE;

CREATE OR REPLACE PACKAGE utl_inaddr AS

    /*
     * GET_HOST_ADDRESS
     * Returns the IP address of the specified host, or of the local host when
     * host is omitted or NULL.
     */
    FUNCTION get_host_address(host IN VARCHAR2 DEFAULT NULL) RETURN VARCHAR2;

    /*
     * GET_HOST_NAME
     * Returns the name of the host for the specified IP address, or of the
     * local host when ip is omitted or NULL.
     */
    FUNCTION get_host_name(ip IN VARCHAR2 DEFAULT NULL) RETURN VARCHAR2;

END utl_inaddr;

CREATE OR REPLACE PACKAGE BODY utl_inaddr AS

    FUNCTION get_host_address(host IN VARCHAR2 DEFAULT NULL) RETURN VARCHAR2 IS
    BEGIN
        RETURN sys.ivorysql_utl_inaddr_get_host_address(host);
    END;

    FUNCTION get_host_name(ip IN VARCHAR2 DEFAULT NULL) RETURN VARCHAR2 IS
    BEGIN
        RETURN sys.ivorysql_utl_inaddr_get_host_name(ip);
    END;

END utl_inaddr;

GRANT EXECUTE ON PACKAGE utl_inaddr TO PUBLIC;
