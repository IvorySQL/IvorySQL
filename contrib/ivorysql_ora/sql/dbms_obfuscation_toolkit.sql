--
-- Tests for Oracle-compatible DBMS_OBFUSCATION_TOOLKIT package
--

-- 1. Package mode constants
DECLARE
    v_def INTEGER := dbms_obfuscation_toolkit.DefaultMode;
    v_2k  INTEGER := dbms_obfuscation_toolkit.TwoKeyMode;
    v_3k  INTEGER := dbms_obfuscation_toolkit.ThreeKeyMode;
BEGIN
    RAISE NOTICE 'modes: default=%, two_key=%, three_key=%', v_def, v_2k, v_3k;
END;
/

-- 2. DESEncrypt / DESDecrypt (RAW function overloads + Oracle legacy IV vector)
SELECT rawtohex(
    dbms_obfuscation_toolkit.desencrypt(
        input => hextoraw('0123456789ABCDEFFEDCBA9876543210'),
        key   => hextoraw('133457799BBCDFF1')
    )
) AS des_enc_hex FROM dual;

SELECT rawtohex(
    dbms_obfuscation_toolkit.desdecrypt(
        input => hextoraw('948A43F98A834F7EC80A7E53E532EA65'),
        key   => hextoraw('133457799BBCDFF1')
    )
) AS des_dec_hex FROM dual;

-- Extra key bytes beyond 8 bytes are ignored by DES
SELECT rawtohex(
    dbms_obfuscation_toolkit.desencrypt(
        hextoraw('0123456789ABCDEFFEDCBA9876543210'),
        hextoraw('133457799BBCDFF1AABBCCDDEEFF0011')
    )
) AS des_long_key_hex FROM dual;

-- 3. DESEncrypt / DESDecrypt (VARCHAR2 function + procedure overloads)
SELECT dbms_obfuscation_toolkit.desdecrypt(
    input_string => dbms_obfuscation_toolkit.desencrypt(
        input_string => 'IvorySQLTestData',
        key_string   => 'Key8Byte'
    ),
    key_string => 'Key8Byte'
) AS des_varchar2_rt FROM dual;

DECLARE
    v_raw_in   RAW(32) := hextoraw('0123456789ABCDEFFEDCBA9876543210');
    v_raw_key  RAW(16) := hextoraw('133457799BBCDFF1');
    v_raw_enc  RAW(32);
    v_raw_dec  RAW(32);
    v_str_in   VARCHAR2(64) := 'OracleCompatDES!89ABCDEF';
    v_str_key  VARCHAR2(16) := 'MyDesKey';
    v_str_enc  VARCHAR2(64);
    v_str_dec  VARCHAR2(64);
BEGIN
    dbms_obfuscation_toolkit.desencrypt(
        input          => v_raw_in,
        key            => v_raw_key,
        encrypted_data => v_raw_enc
    );
    dbms_obfuscation_toolkit.desdecrypt(
        input          => v_raw_enc,
        key            => v_raw_key,
        decrypted_data => v_raw_dec
    );
    RAISE NOTICE 'des raw proc: enc=%, match=%',
        rawtohex(v_raw_enc), (v_raw_dec = v_raw_in);

    dbms_obfuscation_toolkit.desencrypt(
        input_string     => v_str_in,
        key_string       => v_str_key,
        encrypted_string => v_str_enc
    );
    dbms_obfuscation_toolkit.desdecrypt(
        input_string     => v_str_enc,
        key_string       => v_str_key,
        decrypted_string => v_str_dec
    );
    RAISE NOTICE 'des str proc: enc_bytes=%, dec=%',
        octet_length(v_str_enc), v_str_dec;
END;
/

-- 4. DES3Encrypt / DES3Decrypt (TwoKeyMode & ThreeKeyMode, NIST SP 800-67 & custom IV)
SELECT rawtohex(
    dbms_obfuscation_toolkit.des3encrypt(
        input => hextoraw('0123456789ABCDEF'),
        key   => hextoraw('0123456789ABCDEF23456789ABCDEF01'),
        which => 0,
        iv    => hextoraw('0000000000000000')
    )
) AS des3_2k_zero_iv FROM dual;

SELECT rawtohex(
    dbms_obfuscation_toolkit.des3encrypt(
        input => hextoraw('5468652071756663'),
        key   => hextoraw('0123456789ABCDEF23456789ABCDEF01456789ABCDEF0123'),
        which => 1,
        iv    => hextoraw('0000000000000000')
    )
) AS des3_3k_nist FROM dual;

SELECT rawtohex(
    dbms_obfuscation_toolkit.des3encrypt(
        input => hextoraw('0123456789ABCDEFFEDCBA9876543210'),
        key   => hextoraw('0123456789ABCDEF23456789ABCDEF01456789ABCDEF0123'),
        which => 1,
        iv    => hextoraw('1234567890ABCDEF')
    )
) AS des3_3k_custom_iv FROM dual;

SELECT rawtohex(
    dbms_obfuscation_toolkit.des3decrypt(
        input => hextoraw('92B5EA146F930370A42553C06769294F'),
        key   => hextoraw('0123456789ABCDEF23456789ABCDEF01456789ABCDEF0123'),
        which => 1,
        iv    => hextoraw('1234567890ABCDEF')
    )
) AS des3_3k_dec FROM dual;

-- Default TwoKeyMode and default legacy IV round-trip (omitted which and iv)
SELECT rawtohex(
    dbms_obfuscation_toolkit.des3decrypt(
        dbms_obfuscation_toolkit.des3encrypt(
            hextoraw('CAFEBABEDEADBEEF0123456789ABCDEF'),
            hextoraw('0123456789ABCDEF23456789ABCDEF01')
        ),
        hextoraw('0123456789ABCDEF23456789ABCDEF01')
    )
) AS des3_default_rt FROM dual;

-- VARCHAR2 DES3Encrypt / DES3Decrypt function & procedure overloads
SELECT dbms_obfuscation_toolkit.des3decrypt(
    input_string => dbms_obfuscation_toolkit.des3encrypt(
        input_string => 'TripleDES-24BytePayload!',
        key_string   => '0123456789ABCDEFabcdef01',
        which        => 1,
        iv_string    => 'InitVec8'
    ),
    key_string => '0123456789ABCDEFabcdef01',
    which      => 1,
    iv_string  => 'InitVec8'
) AS des3_varchar2_rt FROM dual;

DECLARE
    v_in   VARCHAR2(64) := '16BytePlaintext!';
    v_key  VARCHAR2(32) := 'SixteenByteKey!!';
    v_enc  VARCHAR2(64);
    v_dec  VARCHAR2(64);
    v_rin  RAW(32) := hextoraw('112233445566778899AABBCCDDEEFF00');
    v_rkey RAW(32) := hextoraw('0123456789ABCDEF23456789ABCDEF01456789ABCDEF0123');
    v_riv  RAW(16) := hextoraw('FEDCBA9876543210');
    v_renc RAW(32);
    v_rdec RAW(32);
BEGIN
    dbms_obfuscation_toolkit.des3encrypt(
        input_string     => v_in,
        key_string       => v_key,
        encrypted_string => v_enc
    );
    dbms_obfuscation_toolkit.des3decrypt(
        input_string     => v_enc,
        key_string       => v_key,
        decrypted_string => v_dec
    );
    RAISE NOTICE 'des3 str proc: bytes=%, dec=%', octet_length(v_enc), v_dec;

    dbms_obfuscation_toolkit.des3encrypt(
        input          => v_rin,
        key            => v_rkey,
        encrypted_data => v_renc,
        which          => dbms_obfuscation_toolkit.ThreeKeyMode,
        iv             => v_riv
    );
    dbms_obfuscation_toolkit.des3decrypt(
        input          => v_renc,
        key            => v_rkey,
        decrypted_data => v_rdec,
        which          => dbms_obfuscation_toolkit.ThreeKeyMode,
        iv             => v_riv
    );
    RAISE NOTICE 'des3 raw proc: match=%', (v_rdec = v_rin);
END;
/

-- 5. DESGetKey & DES3GetKey (RAW and VARCHAR2 function & procedure overloads)
DECLARE
    v_seed_raw RAW(100) := utl_raw.cast_to_raw(rpad('SeedEntropyMaterial-', 80, 'X'));
    v_seed_str VARCHAR2(100) := rpad('StringSeedMaterial-', 80, 'Y');
    v_dk_raw   RAW(16);
    v_dk_raw_p RAW(16);
    v_dk_str   VARCHAR2(32);
    v_dk_str_f VARCHAR2(32);
    v_3k2_raw  RAW(32);
    v_3k3_raw  RAW(32);
    v_3k2_str  VARCHAR2(32);
    v_3k3_str  VARCHAR2(32);
    v_pt_raw   RAW(16) := hextoraw('0123456789ABCDEF');
    v_pt_str   VARCHAR2(16) := 'KeyGenRT';

    FUNCTION has_odd_parity(p_key BYTEA) RETURN BOOLEAN IS
        v_len  INTEGER := octet_length(p_key);
        v_pos  INTEGER;
        v_byte INTEGER;
        v_ones INTEGER;
    BEGIN
        IF v_len IS NULL OR v_len <= 0 THEN
            RETURN FALSE;
        END IF;
        FOR v_pos IN 0 .. v_len - 1 LOOP
            v_byte := get_byte(p_key, v_pos);
            v_ones := ((v_byte >> 7) & 1) + ((v_byte >> 6) & 1) +
                      ((v_byte >> 5) & 1) + ((v_byte >> 4) & 1) +
                      ((v_byte >> 3) & 1) + ((v_byte >> 2) & 1) +
                      ((v_byte >> 1) & 1) + (v_byte & 1);
            IF (v_ones % 2) <> 1 THEN
                RETURN FALSE;
            END IF;
        END LOOP;
        RETURN TRUE;
    END;
BEGIN
    v_dk_raw := dbms_obfuscation_toolkit.desgetkey(seed => v_seed_raw);
    dbms_obfuscation_toolkit.desgetkey(seed => v_seed_raw, key => v_dk_raw_p);
    dbms_obfuscation_toolkit.desgetkey(seed_string => v_seed_str, key => v_dk_str);
    v_dk_str_f := dbms_obfuscation_toolkit.desgetkey(seed_string => v_seed_str);

    v_3k2_raw := dbms_obfuscation_toolkit.des3getkey(seed => v_seed_raw);
    dbms_obfuscation_toolkit.des3getkey(
        which => dbms_obfuscation_toolkit.ThreeKeyMode,
        seed  => v_seed_raw,
        key   => v_3k3_raw
    );

    v_3k2_str := dbms_obfuscation_toolkit.des3getkey(seed_string => v_seed_str);
    dbms_obfuscation_toolkit.des3getkey(
        which       => dbms_obfuscation_toolkit.ThreeKeyMode,
        seed_string => v_seed_str,
        key         => v_3k3_str
    );

    RAISE NOTICE 'key lengths: des_raw=%, des_raw_proc=%, des_str=%, des_str_fn=%, 3des2_raw=%, 3des3_raw=%, 3des2_str=%, 3des3_str=%',
        octet_length(v_dk_raw), octet_length(v_dk_raw_p),
        octet_length(v_dk_str), octet_length(v_dk_str_f),
        octet_length(v_3k2_raw), octet_length(v_3k3_raw),
        octet_length(v_3k2_str), octet_length(v_3k3_str);

    RAISE NOTICE 'generated key odd parity: des_raw=%, des_raw_proc=%, des_str=%, des_str_fn=%, 3des2_raw=%, 3des3_raw=%, 3des2_str=%, 3des3_str=%',
        has_odd_parity(v_dk_raw::bytea),
        has_odd_parity(v_dk_raw_p::bytea),
        has_odd_parity(sys.oravarcharcharsend(v_dk_str)),
        has_odd_parity(sys.oravarcharcharsend(v_dk_str_f)),
        has_odd_parity(v_3k2_raw::bytea),
        has_odd_parity(v_3k3_raw::bytea),
        has_odd_parity(sys.oravarcharcharsend(v_3k2_str)),
        has_odd_parity(sys.oravarcharcharsend(v_3k3_str));

    RAISE NOTICE 'generated key roundtrips: des=%, des_raw_proc=%, des_str_fn=%, des3_3k=%, str_3k=%',
        (dbms_obfuscation_toolkit.desdecrypt(
            dbms_obfuscation_toolkit.desencrypt(v_pt_raw, v_dk_raw), v_dk_raw) = v_pt_raw),
        (dbms_obfuscation_toolkit.desdecrypt(
            dbms_obfuscation_toolkit.desencrypt(v_pt_raw, v_dk_raw_p), v_dk_raw_p) = v_pt_raw),
        (dbms_obfuscation_toolkit.desdecrypt(
            dbms_obfuscation_toolkit.desencrypt(v_pt_str, v_dk_str_f), v_dk_str_f) = v_pt_str),
        (dbms_obfuscation_toolkit.des3decrypt(
            dbms_obfuscation_toolkit.des3encrypt(v_pt_raw, v_3k3_raw, 1), v_3k3_raw, 1) = v_pt_raw),
        (dbms_obfuscation_toolkit.des3decrypt(
            dbms_obfuscation_toolkit.des3encrypt(v_pt_str, v_3k3_str, 1), v_3k3_str, 1) = v_pt_str);
END;
/

-- 6. MD5 (RFC 1321 test vectors, RAW & VARCHAR2 function & procedure overloads)
SELECT rawtohex(dbms_obfuscation_toolkit.md5(utl_raw.cast_to_raw('a'))) AS md5_a,
       rawtohex(dbms_obfuscation_toolkit.md5(utl_raw.cast_to_raw('abc'))) AS md5_abc,
       rawtohex(dbms_obfuscation_toolkit.md5(utl_raw.cast_to_raw('message digest'))) AS md5_msg,
       rawtohex(dbms_obfuscation_toolkit.md5(utl_raw.cast_to_raw('abcdefghijklmnopqrstuvwxyz'))) AS md5_az
FROM dual;

DECLARE
    v_chk_raw RAW(16);
    v_chk_str VARCHAR2(32);
    v_fn_str  VARCHAR2(32);
BEGIN
    dbms_obfuscation_toolkit.md5(
        input    => utl_raw.cast_to_raw('abc'),
        checksum => v_chk_raw
    );
    dbms_obfuscation_toolkit.md5(
        input_string    => 'abc',
        checksum_string => v_chk_str
    );
    v_fn_str := dbms_obfuscation_toolkit.md5(input_string => 'abc');
    RAISE NOTICE 'md5 proc: raw=%, str_len=%, str_eq=%',
        rawtohex(v_chk_raw), octet_length(v_chk_str), (v_chk_str = v_fn_str);
END;
/

-- 7. PUBLIC EXECUTE privilege check for non-superuser role
CREATE ROLE regress_obf_user;
SET SESSION AUTHORIZATION regress_obf_user;
SELECT rawtohex(dbms_obfuscation_toolkit.md5(hextoraw('616263'))) AS non_super_md5 FROM dual;
RESET SESSION AUTHORIZATION;
DROP ROLE regress_obf_user;

-- 8. Direct PG-callable sys.* helper smoke check
SELECT encode(sys.ora_dbms_obf_md5_raw(decode('616263', 'hex')), 'hex') AS pg_sys_md5 FROM dual;

-- 9. Error handling: NULL / empty input, NULL / short key, non-8-byte block, bad mode, short IV, short seed
SELECT dbms_obfuscation_toolkit.desencrypt(NULL, hextoraw('133457799BBCDFF1')) FROM dual;
SELECT dbms_obfuscation_toolkit.desencrypt(input_string => '', key_string => '12345678') FROM dual;
SELECT dbms_obfuscation_toolkit.desencrypt(hextoraw('0123456789ABCDEF'), NULL) FROM dual;
SELECT dbms_obfuscation_toolkit.desencrypt(input_string => 'SevenBy', key_string => '12345678') FROM dual;
SELECT dbms_obfuscation_toolkit.desencrypt(input_string => '12345678', key_string => 'Short7!') FROM dual;
SELECT dbms_obfuscation_toolkit.des3encrypt(
    hextoraw('0123456789ABCDEF'),
    hextoraw('0123456789ABCDEF23456789ABCD'),
    0
) FROM dual;
SELECT dbms_obfuscation_toolkit.des3encrypt(
    hextoraw('0123456789ABCDEF'),
    hextoraw('0123456789ABCDEF23456789ABCDEF01456789ABCDEF01'),
    1
) FROM dual;
SELECT dbms_obfuscation_toolkit.des3encrypt(
    hextoraw('0123456789ABCDEF'),
    hextoraw('0123456789ABCDEF23456789ABCDEF01'),
    2
) FROM dual;
SELECT dbms_obfuscation_toolkit.des3encrypt(
    hextoraw('0123456789ABCDEF'),
    hextoraw('0123456789ABCDEF23456789ABCDEF01'),
    0,
    hextoraw('01020304050607')
) FROM dual;
SELECT dbms_obfuscation_toolkit.desgetkey(seed_string => rpad('x', 79, 'x')) FROM dual;
SELECT dbms_obfuscation_toolkit.des3getkey(which => 9, seed_string => rpad('x', 80, 'x')) FROM dual;
SELECT dbms_obfuscation_toolkit.md5(input => NULL) FROM dual;
SELECT dbms_obfuscation_toolkit.md5(input => ''::bytea) FROM dual;
