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
 * dbms_obfuscation_toolkit--1.0.sql
 *
 * Oracle-compatible DBMS_OBFUSCATION_TOOLKIT package.
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_obfuscation_toolkit/dbms_obfuscation_toolkit--1.0.sql
 *
 *-------------------------------------------------------------------------
 */

-- Register C helper functions in the sys schema.
-- NULL validation is performed inside C so Oracle-compatible errors are raised.
CREATE FUNCTION sys.ora_dbms_obf_des_encrypt_raw(input bytea, key bytea)
RETURNS bytea
AS 'MODULE_PATHNAME', 'ora_dbms_obf_des_encrypt_raw'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_dbms_obf_des_encrypt_text(input_string VARCHAR2, key_string VARCHAR2)
RETURNS VARCHAR2
AS 'MODULE_PATHNAME', 'ora_dbms_obf_des_encrypt_text'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_dbms_obf_des_decrypt_raw(input bytea, key bytea)
RETURNS bytea
AS 'MODULE_PATHNAME', 'ora_dbms_obf_des_decrypt_raw'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_dbms_obf_des_decrypt_text(input_string VARCHAR2, key_string VARCHAR2)
RETURNS VARCHAR2
AS 'MODULE_PATHNAME', 'ora_dbms_obf_des_decrypt_text'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_dbms_obf_des3_encrypt_raw(input bytea, key bytea, which integer, iv bytea)
RETURNS bytea
AS 'MODULE_PATHNAME', 'ora_dbms_obf_des3_encrypt_raw'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_dbms_obf_des3_encrypt_text(input_string VARCHAR2, key_string VARCHAR2, which integer, iv_string VARCHAR2)
RETURNS VARCHAR2
AS 'MODULE_PATHNAME', 'ora_dbms_obf_des3_encrypt_text'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_dbms_obf_des3_decrypt_raw(input bytea, key bytea, which integer, iv bytea)
RETURNS bytea
AS 'MODULE_PATHNAME', 'ora_dbms_obf_des3_decrypt_raw'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_dbms_obf_des3_decrypt_text(input_string VARCHAR2, key_string VARCHAR2, which integer, iv_string VARCHAR2)
RETURNS VARCHAR2
AS 'MODULE_PATHNAME', 'ora_dbms_obf_des3_decrypt_text'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_dbms_obf_des_getkey_raw(seed bytea)
RETURNS bytea
AS 'MODULE_PATHNAME', 'ora_dbms_obf_des_getkey_raw'
LANGUAGE C VOLATILE PARALLEL SAFE;

CREATE FUNCTION sys.ora_dbms_obf_des_getkey_text(seed_string VARCHAR2)
RETURNS VARCHAR2
AS 'MODULE_PATHNAME', 'ora_dbms_obf_des_getkey_text'
LANGUAGE C VOLATILE PARALLEL SAFE;

CREATE FUNCTION sys.ora_dbms_obf_des3_getkey_raw(which integer, seed bytea)
RETURNS bytea
AS 'MODULE_PATHNAME', 'ora_dbms_obf_des3_getkey_raw'
LANGUAGE C VOLATILE PARALLEL SAFE;

CREATE FUNCTION sys.ora_dbms_obf_des3_getkey_text(which integer, seed_string VARCHAR2)
RETURNS VARCHAR2
AS 'MODULE_PATHNAME', 'ora_dbms_obf_des3_getkey_text'
LANGUAGE C VOLATILE PARALLEL SAFE;

CREATE FUNCTION sys.ora_dbms_obf_md5_raw(input bytea)
RETURNS bytea
AS 'MODULE_PATHNAME', 'ora_dbms_obf_md5_raw'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

CREATE FUNCTION sys.ora_dbms_obf_md5_text(input_string VARCHAR2)
RETURNS VARCHAR2
AS 'MODULE_PATHNAME', 'ora_dbms_obf_md5_text'
LANGUAGE C IMMUTABLE PARALLEL SAFE;

-- DBMS_OBFUSCATION_TOOLKIT Package Specification
-- Compatibility note: DESEncrypt/DES3Encrypt do not reject repeated
-- encryption passes (Oracle ORA-28233 is not emulated because unpadded CBC
-- ciphertext cannot be distinguished from arbitrary block-aligned plaintext).
CREATE OR REPLACE PACKAGE dbms_obfuscation_toolkit AUTHID CURRENT_USER IS

    DefaultMode  CONSTANT INTEGER := 0;
    TwoKeyMode   CONSTANT INTEGER := 0;
    ThreeKeyMode CONSTANT INTEGER := 1;

    -- DESEncrypt
    PROCEDURE DESEncrypt(input IN RAW,
                         key IN RAW,
                         encrypted_data OUT RAW);

    PROCEDURE DESEncrypt(input_string IN VARCHAR2,
                         key_string IN VARCHAR2,
                         encrypted_string OUT VARCHAR2);

    FUNCTION DESEncrypt(input IN RAW,
                        key IN RAW) RETURN RAW;

    FUNCTION DESEncrypt(input_string IN VARCHAR2,
                        key_string IN VARCHAR2) RETURN VARCHAR2;

    -- DESDecrypt
    PROCEDURE DESDecrypt(input IN RAW,
                         key IN RAW,
                         decrypted_data OUT RAW);

    PROCEDURE DESDecrypt(input_string IN VARCHAR2,
                         key_string IN VARCHAR2,
                         decrypted_string OUT VARCHAR2);

    FUNCTION DESDecrypt(input IN RAW,
                        key IN RAW) RETURN RAW;

    FUNCTION DESDecrypt(input_string IN VARCHAR2,
                        key_string IN VARCHAR2) RETURN VARCHAR2;

    -- DES3Encrypt
    PROCEDURE DES3Encrypt(input IN RAW,
                          key IN RAW,
                          encrypted_data OUT RAW,
                          which IN INTEGER DEFAULT 0,
                          iv IN RAW DEFAULT NULL);

    PROCEDURE DES3Encrypt(input_string IN VARCHAR2,
                          key_string IN VARCHAR2,
                          encrypted_string OUT VARCHAR2,
                          which IN INTEGER DEFAULT 0,
                          iv_string IN VARCHAR2 DEFAULT NULL);

    FUNCTION DES3Encrypt(input IN RAW,
                         key IN RAW,
                         which IN INTEGER DEFAULT 0,
                         iv IN RAW DEFAULT NULL) RETURN RAW;

    FUNCTION DES3Encrypt(input_string IN VARCHAR2,
                         key_string IN VARCHAR2,
                         which IN INTEGER DEFAULT 0,
                         iv_string IN VARCHAR2 DEFAULT NULL) RETURN VARCHAR2;

    -- DES3Decrypt
    PROCEDURE DES3Decrypt(input IN RAW,
                          key IN RAW,
                          decrypted_data OUT RAW,
                          which IN INTEGER DEFAULT 0,
                          iv IN RAW DEFAULT NULL);

    PROCEDURE DES3Decrypt(input_string IN VARCHAR2,
                          key_string IN VARCHAR2,
                          decrypted_string OUT VARCHAR2,
                          which IN INTEGER DEFAULT 0,
                          iv_string IN VARCHAR2 DEFAULT NULL);

    FUNCTION DES3Decrypt(input IN RAW,
                         key IN RAW,
                         which IN INTEGER DEFAULT 0,
                         iv IN RAW DEFAULT NULL) RETURN RAW;

    FUNCTION DES3Decrypt(input_string IN VARCHAR2,
                         key_string IN VARCHAR2,
                         which IN INTEGER DEFAULT 0,
                         iv_string IN VARCHAR2 DEFAULT NULL) RETURN VARCHAR2;

    -- DESGetKey
    PROCEDURE DESGetKey(seed IN RAW,
                        key OUT RAW);

    PROCEDURE DESGetKey(seed_string IN VARCHAR2,
                        key OUT VARCHAR2);

    FUNCTION DESGetKey(seed IN RAW) RETURN RAW;

    FUNCTION DESGetKey(seed_string IN VARCHAR2) RETURN VARCHAR2;

    -- DES3GetKey
    PROCEDURE DES3GetKey(which IN INTEGER DEFAULT 0,
                         seed IN RAW,
                         key OUT RAW);

    PROCEDURE DES3GetKey(which IN INTEGER DEFAULT 0,
                         seed_string IN VARCHAR2,
                         key OUT VARCHAR2);

    FUNCTION DES3GetKey(which IN INTEGER DEFAULT 0,
                        seed IN RAW) RETURN RAW;

    FUNCTION DES3GetKey(which IN INTEGER DEFAULT 0,
                        seed_string IN VARCHAR2) RETURN VARCHAR2;

    -- MD5
    PROCEDURE MD5(input IN RAW,
                  checksum OUT RAW);

    PROCEDURE MD5(input_string IN VARCHAR2,
                  checksum_string OUT VARCHAR2);

    FUNCTION MD5(input IN RAW) RETURN RAW;

    FUNCTION MD5(input_string IN VARCHAR2) RETURN VARCHAR2;

END dbms_obfuscation_toolkit;

CREATE OR REPLACE PACKAGE BODY dbms_obfuscation_toolkit IS

    PROCEDURE DESEncrypt(input IN RAW,
                         key IN RAW,
                         encrypted_data OUT RAW) IS
    BEGIN
        encrypted_data := sys.ora_dbms_obf_des_encrypt_raw(input, key);
    END;

    PROCEDURE DESEncrypt(input_string IN VARCHAR2,
                         key_string IN VARCHAR2,
                         encrypted_string OUT VARCHAR2) IS
    BEGIN
        encrypted_string := sys.ora_dbms_obf_des_encrypt_text(input_string, key_string);
    END;

    FUNCTION DESEncrypt(input IN RAW,
                        key IN RAW) RETURN RAW IS
    BEGIN
        RETURN sys.ora_dbms_obf_des_encrypt_raw(input, key);
    END;

    FUNCTION DESEncrypt(input_string IN VARCHAR2,
                        key_string IN VARCHAR2) RETURN VARCHAR2 IS
    BEGIN
        RETURN sys.ora_dbms_obf_des_encrypt_text(input_string, key_string);
    END;

    PROCEDURE DESDecrypt(input IN RAW,
                         key IN RAW,
                         decrypted_data OUT RAW) IS
    BEGIN
        decrypted_data := sys.ora_dbms_obf_des_decrypt_raw(input, key);
    END;

    PROCEDURE DESDecrypt(input_string IN VARCHAR2,
                         key_string IN VARCHAR2,
                         decrypted_string OUT VARCHAR2) IS
    BEGIN
        decrypted_string := sys.ora_dbms_obf_des_decrypt_text(input_string, key_string);
    END;

    FUNCTION DESDecrypt(input IN RAW,
                        key IN RAW) RETURN RAW IS
    BEGIN
        RETURN sys.ora_dbms_obf_des_decrypt_raw(input, key);
    END;

    FUNCTION DESDecrypt(input_string IN VARCHAR2,
                        key_string IN VARCHAR2) RETURN VARCHAR2 IS
    BEGIN
        RETURN sys.ora_dbms_obf_des_decrypt_text(input_string, key_string);
    END;

    PROCEDURE DES3Encrypt(input IN RAW,
                          key IN RAW,
                          encrypted_data OUT RAW,
                          which IN INTEGER DEFAULT 0,
                          iv IN RAW DEFAULT NULL) IS
    BEGIN
        encrypted_data := sys.ora_dbms_obf_des3_encrypt_raw(input, key, which, iv);
    END;

    PROCEDURE DES3Encrypt(input_string IN VARCHAR2,
                          key_string IN VARCHAR2,
                          encrypted_string OUT VARCHAR2,
                          which IN INTEGER DEFAULT 0,
                          iv_string IN VARCHAR2 DEFAULT NULL) IS
    BEGIN
        encrypted_string := sys.ora_dbms_obf_des3_encrypt_text(input_string, key_string, which, iv_string);
    END;

    FUNCTION DES3Encrypt(input IN RAW,
                         key IN RAW,
                         which IN INTEGER DEFAULT 0,
                         iv IN RAW DEFAULT NULL) RETURN RAW IS
    BEGIN
        RETURN sys.ora_dbms_obf_des3_encrypt_raw(input, key, which, iv);
    END;

    FUNCTION DES3Encrypt(input_string IN VARCHAR2,
                         key_string IN VARCHAR2,
                         which IN INTEGER DEFAULT 0,
                         iv_string IN VARCHAR2 DEFAULT NULL) RETURN VARCHAR2 IS
    BEGIN
        RETURN sys.ora_dbms_obf_des3_encrypt_text(input_string, key_string, which, iv_string);
    END;

    PROCEDURE DES3Decrypt(input IN RAW,
                          key IN RAW,
                          decrypted_data OUT RAW,
                          which IN INTEGER DEFAULT 0,
                          iv IN RAW DEFAULT NULL) IS
    BEGIN
        decrypted_data := sys.ora_dbms_obf_des3_decrypt_raw(input, key, which, iv);
    END;

    PROCEDURE DES3Decrypt(input_string IN VARCHAR2,
                          key_string IN VARCHAR2,
                          decrypted_string OUT VARCHAR2,
                          which IN INTEGER DEFAULT 0,
                          iv_string IN VARCHAR2 DEFAULT NULL) IS
    BEGIN
        decrypted_string := sys.ora_dbms_obf_des3_decrypt_text(input_string, key_string, which, iv_string);
    END;

    FUNCTION DES3Decrypt(input IN RAW,
                         key IN RAW,
                         which IN INTEGER DEFAULT 0,
                         iv IN RAW DEFAULT NULL) RETURN RAW IS
    BEGIN
        RETURN sys.ora_dbms_obf_des3_decrypt_raw(input, key, which, iv);
    END;

    FUNCTION DES3Decrypt(input_string IN VARCHAR2,
                         key_string IN VARCHAR2,
                         which IN INTEGER DEFAULT 0,
                         iv_string IN VARCHAR2 DEFAULT NULL) RETURN VARCHAR2 IS
    BEGIN
        RETURN sys.ora_dbms_obf_des3_decrypt_text(input_string, key_string, which, iv_string);
    END;

    PROCEDURE DESGetKey(seed IN RAW,
                        key OUT RAW) IS
    BEGIN
        key := sys.ora_dbms_obf_des_getkey_raw(seed);
    END;

    PROCEDURE DESGetKey(seed_string IN VARCHAR2,
                        key OUT VARCHAR2) IS
    BEGIN
        key := sys.ora_dbms_obf_des_getkey_text(seed_string);
    END;

    FUNCTION DESGetKey(seed IN RAW) RETURN RAW IS
    BEGIN
        RETURN sys.ora_dbms_obf_des_getkey_raw(seed);
    END;

    FUNCTION DESGetKey(seed_string IN VARCHAR2) RETURN VARCHAR2 IS
    BEGIN
        RETURN sys.ora_dbms_obf_des_getkey_text(seed_string);
    END;

    PROCEDURE DES3GetKey(which IN INTEGER DEFAULT 0,
                         seed IN RAW,
                         key OUT RAW) IS
    BEGIN
        key := sys.ora_dbms_obf_des3_getkey_raw(which, seed);
    END;

    PROCEDURE DES3GetKey(which IN INTEGER DEFAULT 0,
                         seed_string IN VARCHAR2,
                         key OUT VARCHAR2) IS
    BEGIN
        key := sys.ora_dbms_obf_des3_getkey_text(which, seed_string);
    END;

    FUNCTION DES3GetKey(which IN INTEGER DEFAULT 0,
                        seed IN RAW) RETURN RAW IS
    BEGIN
        RETURN sys.ora_dbms_obf_des3_getkey_raw(which, seed);
    END;

    FUNCTION DES3GetKey(which IN INTEGER DEFAULT 0,
                        seed_string IN VARCHAR2) RETURN VARCHAR2 IS
    BEGIN
        RETURN sys.ora_dbms_obf_des3_getkey_text(which, seed_string);
    END;

    PROCEDURE MD5(input IN RAW,
                  checksum OUT RAW) IS
    BEGIN
        checksum := sys.ora_dbms_obf_md5_raw(input);
    END;

    PROCEDURE MD5(input_string IN VARCHAR2,
                  checksum_string OUT VARCHAR2) IS
    BEGIN
        checksum_string := sys.ora_dbms_obf_md5_text(input_string);
    END;

    FUNCTION MD5(input IN RAW) RETURN RAW IS
    BEGIN
        RETURN sys.ora_dbms_obf_md5_raw(input);
    END;

    FUNCTION MD5(input_string IN VARCHAR2) RETURN VARCHAR2 IS
    BEGIN
        RETURN sys.ora_dbms_obf_md5_text(input_string);
    END;

END dbms_obfuscation_toolkit;

GRANT EXECUTE ON PACKAGE dbms_obfuscation_toolkit TO PUBLIC;
