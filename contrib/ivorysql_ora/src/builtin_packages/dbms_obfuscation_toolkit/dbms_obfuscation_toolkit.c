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
 * dbms_obfuscation_toolkit.c
 *
 * Implementation of Oracle's DBMS_OBFUSCATION_TOOLKIT package.
 *
 * Provides FIPS PUB 46-3 DES and NIST SP 800-67 Triple-DES (2-key EDE2 and
 * 3-key EDE3) CBC encryption/decryption without automatic padding, key
 * generation from caller-supplied seeds (>= 80 bytes), and 128-bit MD5
 * message digests for both RAW and VARCHAR2 payloads.
 *
 * Compatibility note: Oracle's single-pass restriction (ORA-28233 rejecting
 * encryption of previously encrypted data) is intentionally not enforced,
 * because unpadded DES/3DES CBC ciphertext is indistinguishable from
 * arbitrary block-aligned plaintext; calling encrypt repeatedly succeeds and
 * produces a new ciphertext.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_packages/dbms_obfuscation_toolkit/dbms_obfuscation_toolkit.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include "common/cryptohash.h"
#include "fmgr.h"
#include "miscadmin.h"
#include "utils/builtins.h"
#include "varatt.h"

#define OBF_DES_BLOCK_LEN		8
#define OBF_DES_KEY_LEN			8
#define OBF_DES3_2KEY_LEN		16
#define OBF_DES3_3KEY_LEN		24
#define OBF_MIN_SEED_LEN		80
#define OBF_MD5_DIGEST_LEN		16
#define OBF_SHA256_DIGEST_LEN	32

#define OBF_TWO_KEY_MODE		0
#define OBF_THREE_KEY_MODE		1

/*
 * Oracle DBMS_OBFUSCATION_TOOLKIT uses the fixed 8-byte initialization vector
 * 0x0123456789ABCDEF (exposed in DBMS_CRYPTO as LEGACY_DEFAULT_IV) whenever
 * no explicit IV is supplied.
 */
static const uint8 obf_legacy_default_iv[OBF_DES_BLOCK_LEN] = {
	0x01, 0x23, 0x45, 0x67, 0x89, 0xAB, 0xCD, 0xEF
};

/* FIPS PUB 46-3 Initial Permutation (IP) */
static const uint8 des_ip_table[64] = {
	58, 50, 42, 34, 26, 18, 10, 2,
	60, 52, 44, 36, 28, 20, 12, 4,
	62, 54, 46, 38, 30, 22, 14, 6,
	64, 56, 48, 40, 32, 24, 16, 8,
	57, 49, 41, 33, 25, 17, 9, 1,
	59, 51, 43, 35, 27, 19, 11, 3,
	61, 53, 45, 37, 29, 21, 13, 5,
	63, 55, 47, 39, 31, 23, 15, 7
};

/* FIPS PUB 46-3 Final Permutation (IP^-1) */
static const uint8 des_fp_table[64] = {
	40, 8, 48, 16, 56, 24, 64, 32,
	39, 7, 47, 15, 55, 23, 63, 31,
	38, 6, 46, 14, 54, 22, 62, 30,
	37, 5, 45, 13, 53, 21, 61, 29,
	36, 4, 44, 12, 52, 20, 60, 28,
	35, 3, 43, 11, 51, 19, 59, 27,
	34, 2, 42, 10, 50, 18, 58, 26,
	33, 1, 41, 9, 49, 17, 57, 25
};

/* FIPS PUB 46-3 Expansion Permutation (E) */
static const uint8 des_expansion_table[48] = {
	32, 1, 2, 3, 4, 5,
	4, 5, 6, 7, 8, 9,
	8, 9, 10, 11, 12, 13,
	12, 13, 14, 15, 16, 17,
	16, 17, 18, 19, 20, 21,
	20, 21, 22, 23, 24, 25,
	24, 25, 26, 27, 28, 29,
	28, 29, 30, 31, 32, 1
};

/* FIPS PUB 46-3 P-box Permutation (P) */
static const uint8 des_pbox_table[32] = {
	16, 7, 20, 21, 29, 12, 28, 17,
	1, 15, 23, 26, 5, 18, 31, 10,
	2, 8, 24, 14, 32, 27, 3, 9,
	19, 13, 30, 6, 22, 11, 4, 25
};

/* FIPS PUB 46-3 Permuted Choice 1 (PC-1) */
static const uint8 des_pc1_table[56] = {
	57, 49, 41, 33, 25, 17, 9,
	1, 58, 50, 42, 34, 26, 18,
	10, 2, 59, 51, 43, 35, 27,
	19, 11, 3, 60, 52, 44, 36,
	63, 55, 47, 39, 31, 23, 15,
	7, 62, 54, 46, 38, 30, 22,
	14, 6, 61, 53, 45, 37, 29,
	21, 13, 5, 28, 20, 12, 4
};

/* FIPS PUB 46-3 Permuted Choice 2 (PC-2) */
static const uint8 des_pc2_table[48] = {
	14, 17, 11, 24, 1, 5,
	3, 28, 15, 6, 21, 10,
	23, 19, 12, 4, 26, 8,
	16, 7, 27, 20, 13, 2,
	41, 52, 31, 37, 47, 55,
	30, 40, 51, 45, 33, 48,
	44, 49, 39, 56, 34, 53,
	46, 42, 50, 36, 29, 32
};

/* FIPS PUB 46-3 key schedule left-rotation counts */
static const uint8 des_rotations[16] = {
	1, 1, 2, 2, 2, 2, 2, 2,
	1, 2, 2, 2, 2, 2, 2, 1
};

/* FIPS PUB 46-3 S-boxes S1..S8 */
static const uint8 des_sbox[8][4][16] = {
	/* S1 */
	{
		{14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7},
		{0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8},
		{4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0},
		{15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13}
	},
	/* S2 */
	{
		{15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10},
		{3, 13, 4, 7, 15, 2, 8, 14, 12, 0, 1, 10, 6, 9, 11, 5},
		{0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15},
		{13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9}
	},
	/* S3 */
	{
		{10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8},
		{13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1},
		{13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7},
		{1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12}
	},
	/* S4 */
	{
		{7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15},
		{13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9},
		{10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4},
		{3, 15, 0, 6, 10, 1, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14}
	},
	/* S5 */
	{
		{2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9},
		{14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6},
		{4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14},
		{11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3}
	},
	/* S6 */
	{
		{12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11},
		{10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8},
		{9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6},
		{4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13}
	},
	/* S7 */
	{
		{4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1},
		{13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6},
		{1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2},
		{6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12}
	},
	/* S8 */
	{
		{13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7},
		{1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2},
		{7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8},
		{2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11}
	}
};

struct DesKeySchedule
{
	uint64		subkeys[16];
};

PG_FUNCTION_INFO_V1(ora_dbms_obf_des_encrypt_raw);
PG_FUNCTION_INFO_V1(ora_dbms_obf_des_encrypt_text);
PG_FUNCTION_INFO_V1(ora_dbms_obf_des_decrypt_raw);
PG_FUNCTION_INFO_V1(ora_dbms_obf_des_decrypt_text);
PG_FUNCTION_INFO_V1(ora_dbms_obf_des3_encrypt_raw);
PG_FUNCTION_INFO_V1(ora_dbms_obf_des3_encrypt_text);
PG_FUNCTION_INFO_V1(ora_dbms_obf_des3_decrypt_raw);
PG_FUNCTION_INFO_V1(ora_dbms_obf_des3_decrypt_text);
PG_FUNCTION_INFO_V1(ora_dbms_obf_des_getkey_raw);
PG_FUNCTION_INFO_V1(ora_dbms_obf_des_getkey_text);
PG_FUNCTION_INFO_V1(ora_dbms_obf_des3_getkey_raw);
PG_FUNCTION_INFO_V1(ora_dbms_obf_des3_getkey_text);
PG_FUNCTION_INFO_V1(ora_dbms_obf_md5_raw);
PG_FUNCTION_INFO_V1(ora_dbms_obf_md5_text);

static uint64
des_bytes_to_u64(const uint8 *b)
{
	return ((uint64) b[0] << 56) |
		((uint64) b[1] << 48) |
		((uint64) b[2] << 40) |
		((uint64) b[3] << 32) |
		((uint64) b[4] << 24) |
		((uint64) b[5] << 16) |
		((uint64) b[6] << 8) |
		(uint64) b[7];
}

static void
des_u64_to_bytes(uint64 val, uint8 *b)
{
	b[0] = (uint8) (val >> 56);
	b[1] = (uint8) (val >> 48);
	b[2] = (uint8) (val >> 40);
	b[3] = (uint8) (val >> 32);
	b[4] = (uint8) (val >> 24);
	b[5] = (uint8) (val >> 16);
	b[6] = (uint8) (val >> 8);
	b[7] = (uint8) val;
}

static void
des_init_key_schedule(const uint8 *key8, struct DesKeySchedule *ks)
{
	uint64		k64 = des_bytes_to_u64(key8);
	uint64		pc1 = 0;
	uint32		c;
	uint32		d;
	int			i;
	int			round;

	for (i = 0; i < 56; i++)
	{
		pc1 <<= 1;
		pc1 |= (k64 >> (64 - des_pc1_table[i])) & UINT64CONST(1);
	}

	c = (uint32) ((pc1 >> 28) & 0x0FFFFFFFU);
	d = (uint32) (pc1 & 0x0FFFFFFFU);

	for (round = 0; round < 16; round++)
	{
		uint8		shift = des_rotations[round];
		uint64		cd56;
		uint64		subkey = 0;

		c = ((c << shift) | (c >> (28 - shift))) & 0x0FFFFFFFU;
		d = ((d << shift) | (d >> (28 - shift))) & 0x0FFFFFFFU;
		cd56 = ((uint64) c << 28) | (uint64) d;

		for (i = 0; i < 48; i++)
		{
			subkey <<= 1;
			subkey |= (cd56 >> (56 - des_pc2_table[i])) & UINT64CONST(1);
		}
		ks->subkeys[round] = subkey;
	}
}

static uint32
des_feistel(uint32 r, uint64 subkey)
{
	uint64		expanded = 0;
	uint64		xored;
	uint32		s_out = 0;
	uint32		p_out = 0;
	int			i;

	for (i = 0; i < 48; i++)
	{
		expanded <<= 1;
		expanded |= (uint64) ((r >> (32 - des_expansion_table[i])) & 1U);
	}

	xored = expanded ^ subkey;

	for (i = 0; i < 8; i++)
	{
		uint8		six = (uint8) ((xored >> (42 - 6 * i)) & 0x3F);
		uint8		row = (uint8) (((six & 0x20) >> 4) | (six & 0x01));
		uint8		col = (uint8) ((six >> 1) & 0x0F);

		s_out = (s_out << 4) | (uint32) des_sbox[i][row][col];
	}

	for (i = 0; i < 32; i++)
	{
		p_out <<= 1;
		p_out |= (s_out >> (32 - des_pbox_table[i])) & 1U;
	}

	return p_out;
}

static uint64
des_crypt_block(uint64 block, const struct DesKeySchedule *ks, bool encrypt)
{
	uint64		permuted = 0;
	uint64		preout;
	uint64		result = 0;
	uint32		l;
	uint32		r;
	int			i;

	for (i = 0; i < 64; i++)
	{
		permuted <<= 1;
		permuted |= (block >> (64 - des_ip_table[i])) & UINT64CONST(1);
	}

	l = (uint32) (permuted >> 32);
	r = (uint32) (permuted & 0xFFFFFFFFU);

	for (i = 0; i < 16; i++)
	{
		uint64		subkey = encrypt ? ks->subkeys[i] : ks->subkeys[15 - i];
		uint32		next_r = l ^ des_feistel(r, subkey);

		l = r;
		r = next_r;
	}

	preout = ((uint64) r << 32) | (uint64) l;

	for (i = 0; i < 64; i++)
	{
		result <<= 1;
		result |= (preout >> (64 - des_fp_table[i])) & UINT64CONST(1);
	}

	return result;
}

static bytea *
make_bytea_result(const uint8 *data, int len)
{
	bytea	   *res = (bytea *) palloc(VARHDRSZ + len);

	SET_VARSIZE(res, VARHDRSZ + len);
	if (len > 0)
		memcpy(VARDATA(res), data, len);
	return res;
}

static VarChar *
make_varchar_result(const uint8 *data, int len)
{
	VarChar    *res = (VarChar *) palloc(VARHDRSZ + len);

	SET_VARSIZE(res, VARHDRSZ + len);
	if (len > 0)
		memcpy(VARDATA(res), data, len);
	return res;
}

/*
 * Validate and execute single-DES CBC without padding.
 *
 * Unlike Oracle (which raises ORA-28233 on repeated encryption), repeat
 * encryption is not rejected because raw CBC ciphertext cannot be
 * reliably distinguished from valid plaintext.
 */
static void
obf_des_cbc_execute(const uint8 *in_data, int in_len,
					const uint8 *key_data, int key_len,
					bool encrypt, uint8 *out_data)
{
	struct DesKeySchedule ks;
	uint64		prev;
	int			offset;

	if (in_len <= 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("no data passed to obfuscation toolkit")));

	if ((in_len % OBF_DES_BLOCK_LEN) != 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid input size for obfuscation toolkit")));

	if (key_len < OBF_DES_KEY_LEN)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("key length too short")));

	des_init_key_schedule(key_data, &ks);
	prev = des_bytes_to_u64(obf_legacy_default_iv);

	for (offset = 0; offset < in_len; offset += OBF_DES_BLOCK_LEN)
	{
		uint64		blk = des_bytes_to_u64(in_data + offset);
		uint64		out_blk;

		if ((offset & 0x3FFF) == 0)
			CHECK_FOR_INTERRUPTS();

		if (encrypt)
		{
			out_blk = des_crypt_block(blk ^ prev, &ks, true);
			prev = out_blk;
		}
		else
		{
			out_blk = des_crypt_block(blk, &ks, false) ^ prev;
			prev = blk;
		}
		des_u64_to_bytes(out_blk, out_data + offset);
	}
}

/*
 * Validate and execute Triple-DES (EDE2 / EDE3) CBC without padding.
 *
 * Like obf_des_cbc_execute(), repeat encryption is not rejected (no
 * ORA-28233 detection).
 */
static void
obf_des3_cbc_execute(const uint8 *in_data, int in_len,
					 const uint8 *key_data, int key_len,
					 int32 which,
					 const uint8 *iv_data, int iv_len, bool iv_isnull,
					 bool encrypt, uint8 *out_data)
{
	struct DesKeySchedule ks1;
	struct DesKeySchedule ks2;
	struct DesKeySchedule ks3;
	int			min_key_len;
	uint64		prev;
	int			offset;

	if (which != OBF_TWO_KEY_MODE && which != OBF_THREE_KEY_MODE)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid Triple DES mode")));

	if (in_len <= 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("no data passed to obfuscation toolkit")));

	if ((in_len % OBF_DES_BLOCK_LEN) != 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid input size for obfuscation toolkit")));

	min_key_len = (which == OBF_TWO_KEY_MODE) ?
		OBF_DES3_2KEY_LEN : OBF_DES3_3KEY_LEN;
	if (key_len < min_key_len)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("key length too short")));

	if (!iv_isnull && iv_len < OBF_DES_BLOCK_LEN)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("initialization vector length too short")));

	des_init_key_schedule(key_data, &ks1);
	des_init_key_schedule(key_data + OBF_DES_KEY_LEN, &ks2);
	if (which == OBF_TWO_KEY_MODE)
		ks3 = ks1;
	else
		des_init_key_schedule(key_data + (2 * OBF_DES_KEY_LEN), &ks3);

	prev = des_bytes_to_u64(iv_isnull ? obf_legacy_default_iv : iv_data);

	for (offset = 0; offset < in_len; offset += OBF_DES_BLOCK_LEN)
	{
		uint64		blk = des_bytes_to_u64(in_data + offset);
		uint64		out_blk;

		if ((offset & 0x3FFF) == 0)
			CHECK_FOR_INTERRUPTS();

		if (encrypt)
		{
			uint64		x = blk ^ prev;

			x = des_crypt_block(x, &ks1, true);
			x = des_crypt_block(x, &ks2, false);
			out_blk = des_crypt_block(x, &ks3, true);
			prev = out_blk;
		}
		else
		{
			uint64		x = des_crypt_block(blk, &ks3, false);

			x = des_crypt_block(x, &ks2, true);
			out_blk = des_crypt_block(x, &ks1, false) ^ prev;
			prev = blk;
		}
		des_u64_to_bytes(out_blk, out_data + offset);
	}
}

/*
 * Set FIPS PUB 46-3 odd parity in bit 0 of a DES key byte.
 *
 * Because 0x00 has zero 1-bits (even parity), odd-parity adjustment turns
 * 0x00 into 0x01, guaranteeing every generated key byte is non-zero.
 */
static uint8
des_set_odd_parity(uint8 b)
{
	uint8		v = b & 0xFE;
	uint8		ones = 0;
	int			i;

	for (i = 1; i < 8; i++)
		ones ^= (v >> i) & 1U;

	return v | (ones ^ 1U);
}

static void
obf_generate_key(const uint8 *seed_data, int seed_len,
				 int key_len, uint8 *out_key)
{
	pg_cryptohash_ctx *ctx;
	uint8		digest[OBF_SHA256_DIGEST_LEN];
	uint8		rand_buf[OBF_DES3_3KEY_LEN];
	int			i;

	if (seed_len < OBF_MIN_SEED_LEN)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("seed length too short")));

	ctx = pg_cryptohash_create(PG_SHA256);
	if (ctx == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_OUT_OF_MEMORY),
				 errmsg("out of memory")));

	if (pg_cryptohash_init(ctx) < 0 ||
		pg_cryptohash_update(ctx, seed_data, seed_len) < 0 ||
		pg_cryptohash_final(ctx, digest, sizeof(digest)) < 0)
	{
		const char *err = pg_cryptohash_error(ctx);

		pg_cryptohash_free(ctx);
		ereport(ERROR,
				(errcode(ERRCODE_INTERNAL_ERROR),
				 errmsg("could not compute seed digest: %s", err)));
	}
	pg_cryptohash_free(ctx);

	if (!pg_strong_random(rand_buf, key_len))
		ereport(ERROR,
				(errcode(ERRCODE_INTERNAL_ERROR),
				 errmsg("could not generate random key")));

	for (i = 0; i < key_len; i++)
		out_key[i] = des_set_odd_parity(digest[i] ^ rand_buf[i]);
}

static void
obf_compute_md5(const uint8 *in_data, int in_len, uint8 *digest)
{
	pg_cryptohash_ctx *ctx;

	if (in_len <= 0)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("no data passed to obfuscation toolkit")));

	ctx = pg_cryptohash_create(PG_MD5);
	if (ctx == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_OUT_OF_MEMORY),
				 errmsg("out of memory")));

	if (pg_cryptohash_init(ctx) < 0 ||
		pg_cryptohash_update(ctx, in_data, in_len) < 0 ||
		pg_cryptohash_final(ctx, digest, OBF_MD5_DIGEST_LEN) < 0)
	{
		const char *err = pg_cryptohash_error(ctx);

		pg_cryptohash_free(ctx);
		ereport(ERROR,
				(errcode(ERRCODE_INTERNAL_ERROR),
				 errmsg("could not compute MD5 digest: %s", err)));
	}
	pg_cryptohash_free(ctx);
}

Datum
ora_dbms_obf_des_encrypt_raw(PG_FUNCTION_ARGS)
{
	bytea	   *in_arg;
	bytea	   *key_arg;
	int			in_len;
	uint8	   *out_buf;
	bytea	   *res;

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("no data passed to obfuscation toolkit")));
	if (PG_ARGISNULL(1))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("key not provided")));

	in_arg = PG_GETARG_BYTEA_PP(0);
	key_arg = PG_GETARG_BYTEA_PP(1);
	in_len = VARSIZE_ANY_EXHDR(in_arg);

	out_buf = (uint8 *) palloc(Max(in_len, 1));
	obf_des_cbc_execute((const uint8 *) VARDATA_ANY(in_arg), in_len,
						(const uint8 *) VARDATA_ANY(key_arg),
						VARSIZE_ANY_EXHDR(key_arg),
						true, out_buf);

	res = make_bytea_result(out_buf, in_len);
	pfree(out_buf);
	PG_RETURN_BYTEA_P(res);
}

Datum
ora_dbms_obf_des_encrypt_text(PG_FUNCTION_ARGS)
{
	VarChar    *in_arg;
	VarChar    *key_arg;
	int			in_len;
	uint8	   *out_buf;
	VarChar    *res;

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("no data passed to obfuscation toolkit")));
	if (PG_ARGISNULL(1))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("key not provided")));

	in_arg = PG_GETARG_VARCHAR_PP(0);
	key_arg = PG_GETARG_VARCHAR_PP(1);
	in_len = VARSIZE_ANY_EXHDR(in_arg);

	out_buf = (uint8 *) palloc(Max(in_len, 1));
	obf_des_cbc_execute((const uint8 *) VARDATA_ANY(in_arg), in_len,
						(const uint8 *) VARDATA_ANY(key_arg),
						VARSIZE_ANY_EXHDR(key_arg),
						true, out_buf);

	res = make_varchar_result(out_buf, in_len);
	pfree(out_buf);
	PG_RETURN_VARCHAR_P(res);
}

Datum
ora_dbms_obf_des_decrypt_raw(PG_FUNCTION_ARGS)
{
	bytea	   *in_arg;
	bytea	   *key_arg;
	int			in_len;
	uint8	   *out_buf;
	bytea	   *res;

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("no data passed to obfuscation toolkit")));
	if (PG_ARGISNULL(1))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("key not provided")));

	in_arg = PG_GETARG_BYTEA_PP(0);
	key_arg = PG_GETARG_BYTEA_PP(1);
	in_len = VARSIZE_ANY_EXHDR(in_arg);

	out_buf = (uint8 *) palloc(Max(in_len, 1));
	obf_des_cbc_execute((const uint8 *) VARDATA_ANY(in_arg), in_len,
						(const uint8 *) VARDATA_ANY(key_arg),
						VARSIZE_ANY_EXHDR(key_arg),
						false, out_buf);

	res = make_bytea_result(out_buf, in_len);
	pfree(out_buf);
	PG_RETURN_BYTEA_P(res);
}

Datum
ora_dbms_obf_des_decrypt_text(PG_FUNCTION_ARGS)
{
	VarChar    *in_arg;
	VarChar    *key_arg;
	int			in_len;
	uint8	   *out_buf;
	VarChar    *res;

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("no data passed to obfuscation toolkit")));
	if (PG_ARGISNULL(1))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("key not provided")));

	in_arg = PG_GETARG_VARCHAR_PP(0);
	key_arg = PG_GETARG_VARCHAR_PP(1);
	in_len = VARSIZE_ANY_EXHDR(in_arg);

	out_buf = (uint8 *) palloc(Max(in_len, 1));
	obf_des_cbc_execute((const uint8 *) VARDATA_ANY(in_arg), in_len,
						(const uint8 *) VARDATA_ANY(key_arg),
						VARSIZE_ANY_EXHDR(key_arg),
						false, out_buf);

	res = make_varchar_result(out_buf, in_len);
	pfree(out_buf);
	PG_RETURN_VARCHAR_P(res);
}

Datum
ora_dbms_obf_des3_encrypt_raw(PG_FUNCTION_ARGS)
{
	bytea	   *in_arg;
	bytea	   *key_arg;
	int32		which;
	bool		iv_isnull;
	const uint8 *iv_ptr = NULL;
	int			iv_len = 0;
	int			in_len;
	uint8	   *out_buf;
	bytea	   *res;

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("no data passed to obfuscation toolkit")));
	if (PG_ARGISNULL(1))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("key not provided")));
	if (PG_ARGISNULL(2))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid Triple DES mode")));

	in_arg = PG_GETARG_BYTEA_PP(0);
	key_arg = PG_GETARG_BYTEA_PP(1);
	which = PG_GETARG_INT32(2);
	iv_isnull = PG_ARGISNULL(3);
	if (!iv_isnull)
	{
		bytea	   *iv_arg = PG_GETARG_BYTEA_PP(3);

		iv_ptr = (const uint8 *) VARDATA_ANY(iv_arg);
		iv_len = VARSIZE_ANY_EXHDR(iv_arg);
	}

	in_len = VARSIZE_ANY_EXHDR(in_arg);
	out_buf = (uint8 *) palloc(Max(in_len, 1));
	obf_des3_cbc_execute((const uint8 *) VARDATA_ANY(in_arg), in_len,
						 (const uint8 *) VARDATA_ANY(key_arg),
						 VARSIZE_ANY_EXHDR(key_arg),
						 which, iv_ptr, iv_len, iv_isnull,
						 true, out_buf);

	res = make_bytea_result(out_buf, in_len);
	pfree(out_buf);
	PG_RETURN_BYTEA_P(res);
}

Datum
ora_dbms_obf_des3_encrypt_text(PG_FUNCTION_ARGS)
{
	VarChar    *in_arg;
	VarChar    *key_arg;
	int32		which;
	bool		iv_isnull;
	const uint8 *iv_ptr = NULL;
	int			iv_len = 0;
	int			in_len;
	uint8	   *out_buf;
	VarChar    *res;

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("no data passed to obfuscation toolkit")));
	if (PG_ARGISNULL(1))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("key not provided")));
	if (PG_ARGISNULL(2))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid Triple DES mode")));

	in_arg = PG_GETARG_VARCHAR_PP(0);
	key_arg = PG_GETARG_VARCHAR_PP(1);
	which = PG_GETARG_INT32(2);
	iv_isnull = PG_ARGISNULL(3);
	if (!iv_isnull)
	{
		VarChar    *iv_arg = PG_GETARG_VARCHAR_PP(3);

		iv_ptr = (const uint8 *) VARDATA_ANY(iv_arg);
		iv_len = VARSIZE_ANY_EXHDR(iv_arg);
	}

	in_len = VARSIZE_ANY_EXHDR(in_arg);
	out_buf = (uint8 *) palloc(Max(in_len, 1));
	obf_des3_cbc_execute((const uint8 *) VARDATA_ANY(in_arg), in_len,
						 (const uint8 *) VARDATA_ANY(key_arg),
						 VARSIZE_ANY_EXHDR(key_arg),
						 which, iv_ptr, iv_len, iv_isnull,
						 true, out_buf);

	res = make_varchar_result(out_buf, in_len);
	pfree(out_buf);
	PG_RETURN_VARCHAR_P(res);
}

Datum
ora_dbms_obf_des3_decrypt_raw(PG_FUNCTION_ARGS)
{
	bytea	   *in_arg;
	bytea	   *key_arg;
	int32		which;
	bool		iv_isnull;
	const uint8 *iv_ptr = NULL;
	int			iv_len = 0;
	int			in_len;
	uint8	   *out_buf;
	bytea	   *res;

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("no data passed to obfuscation toolkit")));
	if (PG_ARGISNULL(1))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("key not provided")));
	if (PG_ARGISNULL(2))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid Triple DES mode")));

	in_arg = PG_GETARG_BYTEA_PP(0);
	key_arg = PG_GETARG_BYTEA_PP(1);
	which = PG_GETARG_INT32(2);
	iv_isnull = PG_ARGISNULL(3);
	if (!iv_isnull)
	{
		bytea	   *iv_arg = PG_GETARG_BYTEA_PP(3);

		iv_ptr = (const uint8 *) VARDATA_ANY(iv_arg);
		iv_len = VARSIZE_ANY_EXHDR(iv_arg);
	}

	in_len = VARSIZE_ANY_EXHDR(in_arg);
	out_buf = (uint8 *) palloc(Max(in_len, 1));
	obf_des3_cbc_execute((const uint8 *) VARDATA_ANY(in_arg), in_len,
						 (const uint8 *) VARDATA_ANY(key_arg),
						 VARSIZE_ANY_EXHDR(key_arg),
						 which, iv_ptr, iv_len, iv_isnull,
						 false, out_buf);

	res = make_bytea_result(out_buf, in_len);
	pfree(out_buf);
	PG_RETURN_BYTEA_P(res);
}

Datum
ora_dbms_obf_des3_decrypt_text(PG_FUNCTION_ARGS)
{
	VarChar    *in_arg;
	VarChar    *key_arg;
	int32		which;
	bool		iv_isnull;
	const uint8 *iv_ptr = NULL;
	int			iv_len = 0;
	int			in_len;
	uint8	   *out_buf;
	VarChar    *res;

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("no data passed to obfuscation toolkit")));
	if (PG_ARGISNULL(1))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("key not provided")));
	if (PG_ARGISNULL(2))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid Triple DES mode")));

	in_arg = PG_GETARG_VARCHAR_PP(0);
	key_arg = PG_GETARG_VARCHAR_PP(1);
	which = PG_GETARG_INT32(2);
	iv_isnull = PG_ARGISNULL(3);
	if (!iv_isnull)
	{
		VarChar    *iv_arg = PG_GETARG_VARCHAR_PP(3);

		iv_ptr = (const uint8 *) VARDATA_ANY(iv_arg);
		iv_len = VARSIZE_ANY_EXHDR(iv_arg);
	}

	in_len = VARSIZE_ANY_EXHDR(in_arg);
	out_buf = (uint8 *) palloc(Max(in_len, 1));
	obf_des3_cbc_execute((const uint8 *) VARDATA_ANY(in_arg), in_len,
						 (const uint8 *) VARDATA_ANY(key_arg),
						 VARSIZE_ANY_EXHDR(key_arg),
						 which, iv_ptr, iv_len, iv_isnull,
						 false, out_buf);

	res = make_varchar_result(out_buf, in_len);
	pfree(out_buf);
	PG_RETURN_VARCHAR_P(res);
}

Datum
ora_dbms_obf_des_getkey_raw(PG_FUNCTION_ARGS)
{
	bytea	   *seed_arg;
	uint8		key_buf[OBF_DES_KEY_LEN];

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("no data passed to obfuscation toolkit")));

	seed_arg = PG_GETARG_BYTEA_PP(0);
	obf_generate_key((const uint8 *) VARDATA_ANY(seed_arg),
					 VARSIZE_ANY_EXHDR(seed_arg),
					 OBF_DES_KEY_LEN, key_buf);

	PG_RETURN_BYTEA_P(make_bytea_result(key_buf, OBF_DES_KEY_LEN));
}

Datum
ora_dbms_obf_des_getkey_text(PG_FUNCTION_ARGS)
{
	VarChar    *seed_arg;
	uint8		key_buf[OBF_DES_KEY_LEN];

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("no data passed to obfuscation toolkit")));

	seed_arg = PG_GETARG_VARCHAR_PP(0);
	obf_generate_key((const uint8 *) VARDATA_ANY(seed_arg),
					 VARSIZE_ANY_EXHDR(seed_arg),
					 OBF_DES_KEY_LEN, key_buf);

	PG_RETURN_VARCHAR_P(make_varchar_result(key_buf, OBF_DES_KEY_LEN));
}

Datum
ora_dbms_obf_des3_getkey_raw(PG_FUNCTION_ARGS)
{
	int32		which;
	bytea	   *seed_arg;
	int			key_len;
	uint8		key_buf[OBF_DES3_3KEY_LEN];

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid Triple DES mode")));
	which = PG_GETARG_INT32(0);
	if (which != OBF_TWO_KEY_MODE && which != OBF_THREE_KEY_MODE)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid Triple DES mode")));

	if (PG_ARGISNULL(1))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("no data passed to obfuscation toolkit")));

	seed_arg = PG_GETARG_BYTEA_PP(1);
	key_len = (which == OBF_TWO_KEY_MODE) ?
		OBF_DES3_2KEY_LEN : OBF_DES3_3KEY_LEN;
	obf_generate_key((const uint8 *) VARDATA_ANY(seed_arg),
					 VARSIZE_ANY_EXHDR(seed_arg),
					 key_len, key_buf);

	PG_RETURN_BYTEA_P(make_bytea_result(key_buf, key_len));
}

Datum
ora_dbms_obf_des3_getkey_text(PG_FUNCTION_ARGS)
{
	int32		which;
	VarChar    *seed_arg;
	int			key_len;
	uint8		key_buf[OBF_DES3_3KEY_LEN];

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid Triple DES mode")));
	which = PG_GETARG_INT32(0);
	if (which != OBF_TWO_KEY_MODE && which != OBF_THREE_KEY_MODE)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid Triple DES mode")));

	if (PG_ARGISNULL(1))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("no data passed to obfuscation toolkit")));

	seed_arg = PG_GETARG_VARCHAR_PP(1);
	key_len = (which == OBF_TWO_KEY_MODE) ?
		OBF_DES3_2KEY_LEN : OBF_DES3_3KEY_LEN;
	obf_generate_key((const uint8 *) VARDATA_ANY(seed_arg),
					 VARSIZE_ANY_EXHDR(seed_arg),
					 key_len, key_buf);

	PG_RETURN_VARCHAR_P(make_varchar_result(key_buf, key_len));
}

Datum
ora_dbms_obf_md5_raw(PG_FUNCTION_ARGS)
{
	bytea	   *in_arg;
	uint8		digest[OBF_MD5_DIGEST_LEN];

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("no data passed to obfuscation toolkit")));

	in_arg = PG_GETARG_BYTEA_PP(0);
	obf_compute_md5((const uint8 *) VARDATA_ANY(in_arg),
					VARSIZE_ANY_EXHDR(in_arg),
					digest);

	PG_RETURN_BYTEA_P(make_bytea_result(digest, OBF_MD5_DIGEST_LEN));
}

Datum
ora_dbms_obf_md5_text(PG_FUNCTION_ARGS)
{
	VarChar    *in_arg;
	uint8		digest[OBF_MD5_DIGEST_LEN];

	if (PG_ARGISNULL(0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("no data passed to obfuscation toolkit")));

	in_arg = PG_GETARG_VARCHAR_PP(0);
	obf_compute_md5((const uint8 *) VARDATA_ANY(in_arg),
					VARSIZE_ANY_EXHDR(in_arg),
					digest);

	PG_RETURN_VARCHAR_P(make_varchar_result(digest, OBF_MD5_DIGEST_LEN));
}
