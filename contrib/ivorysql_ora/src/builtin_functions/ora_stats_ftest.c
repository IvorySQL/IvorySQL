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
 * ora_stats_ftest.c
 *
 * Oracle-compatible two-sample variance-ratio F-test aggregate function:
 *   - STATS_F_TEST(expr1, expr2 [, return_value [, expr3]])
 *
 * Supported return_value options:
 *   - 'TWO_SIDED_SIG' (default; 4th argument expr3 is not permitted)
 *   - 'ONE_SIDED_SIG' (upper-tail probability P(F_{df_num, df_den} >= f))
 *   - 'STATISTIC'     (variance ratio s_num^2 / s_den^2)
 *   - 'DF_NUM'        (numerator degrees of freedom n_num - 1)
 *   - 'DF_DEN'        (denominator degrees of freedom n_den - 1)
 *
 * Uses an exact fixed-point Kulisch superaccumulator over IEEE-754 float8
 * values and their exact 106-bit squares for overflow-, underflow-,
 * cancellation-, order-, and partition-invariant sample variance accumulation
 * and exact rational variance-tie resolution, normalized (mantissa, exp2)
 * variance ratios, complementary (x, y) regularized incomplete beta
 * evaluation (with Stirling log-beta and Temme's O(1/a^2) incomplete-gamma
 * reduction for extreme df), bit-exact datumSerialize/datumRestore parallel
 * state transfer, and full PARALLEL SAFE execution.
 *
 * Portions Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * contrib/ivorysql_ora/src/builtin_functions/ora_stats_ftest.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include <float.h>
#include <math.h>

#include "fmgr.h"
#include "lib/stringinfo.h"
#include "libpq/pqformat.h"
#include "utils/builtins.h"
#include "utils/datum.h"
#include "utils/lsyscache.h"
#include "utils/memutils.h"
#include "utils/typcache.h"

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

typedef enum FTestReturnKind
{
	FTEST_RET_UNSET = 0,
	FTEST_RET_TWO_SIDED_SIG = 1,
	FTEST_RET_ONE_SIDED_SIG = 2,
	FTEST_RET_STATISTIC = 3,
	FTEST_RET_DF_NUM = 4,
	FTEST_RET_DF_DEN = 5
} FTestReturnKind;

/*
 * Exact fixed-point Kulisch superaccumulator parameters for finite IEEE-754
 * float8 values:
 *   x = +/- mant * 2^exp_lsb, mant in [2^52, 2^53 - 1], exp_lsb in [-1126, 971].
 *
 * S1 stores 2^1152 * sum(x) as an exact two's-complement 71-limb (2272-bit)
 * integer, covering every finite double from DBL_TRUE_MIN (lsb bit 26) up to
 * 2^62 * DBL_MAX (msb bit 2237) with sign headroom.
 *
 * S2 stores 2^2304 * sum(x^2) as an exact unsigned 142-limb (4544-bit)
 * integer (2304 = 2 * 1152), covering every exact 106-bit square from
 * DBL_TRUE_MIN^2 (lsb bit 52) up to 2^62 * DBL_MAX^2 (msb bit 4413).
 *
 * Because S2's binary scale is exactly the square of S1's scale,
 *   M2_scaled = n * S2 - |S1|^2 = 2^2304 * n * sum((x_i - mean)^2)
 * is an exact non-negative integer with zero rounding error, zero
 * cancellation, and exact associativity/commutativity across arbitrary row
 * orders, partition boundaries, parallel combines, and FMA settings.
 */
#define FTEST_S1_OFFSET_BITS	1152
#define FTEST_S2_OFFSET_BITS	(2 * FTEST_S1_OFFSET_BITS)
#define FTEST_S1_LIMBS			71
#define FTEST_S2_LIMBS			142
#define FTEST_M2_LIMBS			(FTEST_S2_LIMBS + 2)
#define FTEST_DENOM_LIMBS		4
#define FTEST_CMP_LIMBS			(FTEST_M2_LIMBS + FTEST_DENOM_LIMBS)
#define FTEST_SUB_SHIFT_BITS	1075
#define FTEST_SUB_LIMBS			(FTEST_CMP_LIMBS + (FTEST_SUB_SHIFT_BITS / 32) + 2)

/*
 * Portable 106-bit double-double value (hi + lo, |lo| <= 0.5 ulp(hi)) used
 * to derive high-precision normalized variance ratios from exact M2_scaled.
 */
typedef struct FTestDD
{
	double		hi;
	double		lo;
}			FTestDD;

typedef struct FTestMoments
{
	int64		n;
	uint32		s1[FTEST_S1_LIMBS];
	uint32		s2[FTEST_S2_LIMBS];
	bool		has_nan;
	bool		has_inf;
}			FTestMoments;

/*
 * Exact normalized positive double-double variance representation:
 *   variance = (mant.hi + mant.lo) * 2^exp2, with mant.hi in [0.5, 1.0)
 * when !is_zero.
 */
typedef struct FTestVariance
{
	bool		is_zero;
	FTestDD		mant;
	int64		exp2;
}			FTestVariance;

/*
 * Exact integer representation of M2_scaled = 2^2304 * n * sum((x_i - mean)^2),
 * paired with the normalized 106-bit variance summary derived from it.
 */
typedef struct FTestExactVar
{
	FTestVariance var;
	uint32		m2[FTEST_M2_LIMBS];
	int			m2_len;
	uint64		n;
}			FTestExactVar;

typedef struct FTestState
{
	Oid			grp_type;
	Oid			grp_collation;
	int16		grp_typlen;
	bool		grp_typbyval;
	FmgrInfo	cmp_finfo;
	bool		cmp_initialized;

	FTestReturnKind ret_kind;
	bool		has_high_arg;
	bool		high_is_null;
	bool		has_high_val;
	Datum		high_val;

	int32		ngroups;
	Datum		grp_key[2];
	FTestMoments grp_m[2];
}			FTestState;

PG_FUNCTION_INFO_V1(ora_stats_ftest_transfn2);
PG_FUNCTION_INFO_V1(ora_stats_ftest_transfn3);
PG_FUNCTION_INFO_V1(ora_stats_ftest_transfn4);
PG_FUNCTION_INFO_V1(ora_stats_ftest_combine);
PG_FUNCTION_INFO_V1(ora_stats_ftest_serialize);
PG_FUNCTION_INFO_V1(ora_stats_ftest_deserialize);
PG_FUNCTION_INFO_V1(ora_stats_ftest_finalfn);

static double
ftest_ldexp_safe(double val, int64 exp_shift)
{
	if (val == 0.0)
		return 0.0;
	if (exp_shift > 2100)
		return (val > 0.0) ? INFINITY : -INFINITY;
	if (exp_shift < -2100)
		return 0.0;
	return ldexp(val, (int) exp_shift);
}

static inline FTestDD
ftest_dd_zero(void)
{
	FTestDD		r = {0.0, 0.0};

	return r;
}

static inline FTestDD
ftest_dd_quick_two_sum(double a, double b)
{
	FTestDD		r;
	double		s = a + b;

	r.hi = s;
	r.lo = b - (s - a);
	return r;
}

static inline FTestDD
ftest_dd_two_sum(double a, double b)
{
	FTestDD		r;
	double		s = a + b;
	double		bb = s - a;

	r.hi = s;
	r.lo = (a - (s - bb)) + (b - bb);
	return r;
}

static inline FTestDD
ftest_dd_from_uint64(uint64 v)
{
	double		hi_part = (double) (v >> 32) * 4294967296.0;
	double		lo_part = (double) (uint32) v;

	return ftest_dd_two_sum(hi_part, lo_part);
}

static inline FTestDD
ftest_dd_add(FTestDD a, FTestDD b)
{
	FTestDD		s = ftest_dd_two_sum(a.hi, b.hi);
	FTestDD		t = ftest_dd_two_sum(a.lo, b.lo);

	s.lo += t.hi;
	s = ftest_dd_quick_two_sum(s.hi, s.lo);
	s.lo += t.lo;
	return ftest_dd_quick_two_sum(s.hi, s.lo);
}

static inline FTestDD
ftest_dd_sub(FTestDD a, FTestDD b)
{
	FTestDD		nb;

	nb.hi = -b.hi;
	nb.lo = -b.lo;
	return ftest_dd_add(a, nb);
}

static inline FTestDD
ftest_dd_mul(FTestDD a, FTestDD b)
{
	double		p = a.hi * b.hi;
	double		e = fma(a.hi, b.hi, -p);

	e += a.hi * b.lo + a.lo * b.hi;
	return ftest_dd_quick_two_sum(p, e);
}

static inline FTestDD
ftest_dd_div(FTestDD a, FTestDD b)
{
	double		q1;
	double		q2;
	double		q3;
	FTestDD		r;
	FTestDD		s;
	FTestDD		q1d;
	FTestDD		q2d;
	FTestDD		q3d;

	if (a.hi == 0.0 && a.lo == 0.0)
		return ftest_dd_zero();

	q1 = a.hi / b.hi;
	q1d.hi = q1;
	q1d.lo = 0.0;
	r = ftest_dd_sub(a, ftest_dd_mul(q1d, b));

	q2 = r.hi / b.hi;
	q2d.hi = q2;
	q2d.lo = 0.0;
	r = ftest_dd_sub(r, ftest_dd_mul(q2d, b));

	q3 = r.hi / b.hi;
	q3d.hi = q3;
	q3d.lo = 0.0;
	s = ftest_dd_quick_two_sum(q1, q2);
	return ftest_dd_add(s, q3d);
}

static void
ftest_s1_add_shifted(uint32 *s1, uint64 mant, int bit_pos, bool neg)
{
	int			word_idx = bit_pos / 32;
	int			bit_off = bit_pos % 32;
	uint32		v0 = (uint32) mant;
	uint32		v1 = (uint32) (mant >> 32);
	uint32		u[3];
	int			j;

	Assert(bit_pos >= 0 && word_idx + 2 < FTEST_S1_LIMBS);

	if (bit_off == 0)
	{
		u[0] = v0;
		u[1] = v1;
		u[2] = 0U;
	}
	else
	{
		u[0] = v0 << bit_off;
		u[1] = (v0 >> (32 - bit_off)) | (v1 << bit_off);
		u[2] = v1 >> (32 - bit_off);
	}

	if (!neg)
	{
		uint64		carry = 0;

		for (j = 0; (j < 3 || carry != 0) && word_idx + j < FTEST_S1_LIMBS; j++)
		{
			uint64		addend = (j < 3) ? (uint64) u[j] : 0;

			carry += (uint64) s1[word_idx + j] + addend;
			s1[word_idx + j] = (uint32) carry;
			carry >>= 32;
		}
	}
	else
	{
		uint64		borrow = 0;

		for (j = 0; (j < 3 || borrow != 0) && word_idx + j < FTEST_S1_LIMBS; j++)
		{
			uint64		sub = (j < 3) ? (uint64) u[j] : 0;
			uint64		cur = (uint64) s1[word_idx + j];
			uint64		diff = cur - sub - borrow;

			s1[word_idx + j] = (uint32) diff;
			borrow = (cur < sub + borrow) ? 1 : 0;
		}
	}
}

static void
ftest_s2_add_shifted(uint32 *s2, uint64 mant, int bit_pos)
{
	int			word_idx = bit_pos / 32;
	int			bit_off = bit_pos % 32;
	uint64		m_lo = mant & UINT64CONST(0xFFFFFFFF);
	uint64		m_hi = mant >> 32;
	uint64		p0 = m_lo * m_lo;
	uint64		p1 = m_lo * m_hi;
	uint64		p2 = m_hi * m_hi;
	uint64		t1;
	uint64		t2;
	uint32		w0;
	uint32		w1;
	uint32		w2;
	uint32		w3;
	uint32		q[5];
	uint64		carry = 0;
	int			j;

	Assert(bit_pos >= 0 && word_idx + 4 < FTEST_S2_LIMBS);

	w0 = (uint32) p0;
	t1 = (p0 >> 32) + ((p1 & UINT64CONST(0xFFFFFFFF)) << 1);
	w1 = (uint32) t1;
	t2 = (t1 >> 32) + ((p1 >> 32) << 1) + (p2 & UINT64CONST(0xFFFFFFFF));
	w2 = (uint32) t2;
	w3 = (uint32) ((t2 >> 32) + (p2 >> 32));

	if (bit_off == 0)
	{
		q[0] = w0;
		q[1] = w1;
		q[2] = w2;
		q[3] = w3;
		q[4] = 0U;
	}
	else
	{
		int			rshift = 32 - bit_off;

		q[0] = w0 << bit_off;
		q[1] = (w0 >> rshift) | (w1 << bit_off);
		q[2] = (w1 >> rshift) | (w2 << bit_off);
		q[3] = (w2 >> rshift) | (w3 << bit_off);
		q[4] = w3 >> rshift;
	}

	for (j = 0; (j < 5 || carry != 0) && word_idx + j < FTEST_S2_LIMBS; j++)
	{
		uint64		addend = (j < 5) ? (uint64) q[j] : 0;

		carry += (uint64) s2[word_idx + j] + addend;
		s2[word_idx + j] = (uint32) carry;
		carry >>= 32;
	}
}

static void
ftest_moments_add(FTestMoments * m, double x)
{
	int			e;
	double		f;
	uint64		mant;
	int			exp_lsb;
	bool		neg;

	if (isnan(x))
	{
		m->has_nan = true;
		return;
	}
	if (isinf(x))
	{
		m->has_inf = true;
		return;
	}

	m->n++;
	if (x == 0.0)
		return;

	neg = (x < 0.0);
	f = frexp(fabs(x), &e);
	mant = (uint64) ldexp(f, 53);
	exp_lsb = e - 53;

	ftest_s1_add_shifted(m->s1, mant, exp_lsb + FTEST_S1_OFFSET_BITS, neg);
	ftest_s2_add_shifted(m->s2, mant, 2 * exp_lsb + FTEST_S2_OFFSET_BITS);
}

static void
ftest_moments_combine(FTestMoments * dst, const FTestMoments * src)
{
	bool		has_nan = dst->has_nan || src->has_nan;
	bool		has_inf = dst->has_inf || src->has_inf;
	uint64		carry;
	int			i;

	if (src->n == 0)
	{
		dst->has_nan = has_nan;
		dst->has_inf = has_inf;
		return;
	}

	if (dst->n == 0)
	{
		*dst = *src;
		dst->has_nan = has_nan;
		dst->has_inf = has_inf;
		return;
	}

	dst->has_nan = has_nan;
	dst->has_inf = has_inf;
	dst->n += src->n;

	carry = 0;
	for (i = 0; i < FTEST_S1_LIMBS; i++)
	{
		carry += (uint64) dst->s1[i] + (uint64) src->s1[i];
		dst->s1[i] = (uint32) carry;
		carry >>= 32;
	}

	carry = 0;
	for (i = 0; i < FTEST_S2_LIMBS; i++)
	{
		carry += (uint64) dst->s2[i] + (uint64) src->s2[i];
		dst->s2[i] = (uint32) carry;
		carry >>= 32;
	}
}

static void
ftest_send_limbs(StringInfo buf, const uint32 *limbs, int nlimbs, uint32 fill)
{
	int			hi = nlimbs - 1;
	int			lo = 0;
	int			len;
	int			i;

	while (hi >= 0 && limbs[hi] == fill)
		hi--;

	if (hi < 0)
	{
		lo = 0;
		len = 0;
	}
	else
	{
		while (lo <= hi && limbs[lo] == 0U)
			lo++;
		len = (lo <= hi) ? (hi - lo + 1) : 0;
	}

	pq_sendint16(buf, (uint16) lo);
	pq_sendint16(buf, (uint16) len);
	for (i = 0; i < len; i++)
		pq_sendint32(buf, limbs[lo + i]);
}

static void
ftest_recv_limbs(StringInfo buf, uint32 *limbs, int nlimbs, uint32 fill)
{
	int			lo = (int) (uint16) pq_getmsgint(buf, 2);
	int			len = (int) (uint16) pq_getmsgint(buf, 2);
	int			i;

	if (lo < 0 || len < 0 || lo > nlimbs || len > nlimbs - lo)
		elog(ERROR, "corrupt serialized accumulator span (%d, %d) in STATS_F_TEST",
			 lo, len);

	for (i = 0; i < lo; i++)
		limbs[i] = 0U;
	for (i = 0; i < len; i++)
		limbs[lo + i] = (uint32) pq_getmsgint(buf, 4);
	for (i = lo + len; i < nlimbs; i++)
		limbs[i] = fill;
}

static void
ftest_moments_send(StringInfo buf, const FTestMoments * m)
{
	uint8		flags = 0;
	bool		s1_neg = (m->s1[FTEST_S1_LIMBS - 1] & 0x80000000U) != 0;

	pq_sendint64(buf, m->n);
	if (m->has_nan)
		flags |= 1;
	if (m->has_inf)
		flags |= 2;
	if (s1_neg)
		flags |= 4;
	pq_sendbyte(buf, flags);

	ftest_send_limbs(buf, m->s1, FTEST_S1_LIMBS, s1_neg ? 0xFFFFFFFFU : 0U);
	ftest_send_limbs(buf, m->s2, FTEST_S2_LIMBS, 0U);
}

static void
ftest_moments_recv(StringInfo buf, FTestMoments * m)
{
	uint8		flags;
	bool		s1_neg;

	m->n = pq_getmsgint64(buf);
	flags = (uint8) pq_getmsgbyte(buf);
	m->has_nan = (flags & 1) != 0;
	m->has_inf = (flags & 2) != 0;
	s1_neg = (flags & 4) != 0;

	ftest_recv_limbs(buf, m->s1, FTEST_S1_LIMBS, s1_neg ? 0xFFFFFFFFU : 0U);
	ftest_recv_limbs(buf, m->s2, FTEST_S2_LIMBS, 0U);
}

static void
ftest_mul_limbs(uint32 *dst, int dst_len,
				const uint32 *a, int a_len,
				const uint32 *b, int b_len)
{
	int			i;
	int			j;

	memset(dst, 0, sizeof(uint32) * (Size) dst_len);

	for (i = 0; i < a_len; i++)
	{
		uint64		ai = (uint64) a[i];
		uint64		carry = 0;

		if (ai == 0)
			continue;

		for (j = 0; j < b_len; j++)
		{
			uint64		prod = ai * (uint64) b[j] + (uint64) dst[i + j] + carry;

			dst[i + j] = (uint32) prod;
			carry = prod >> 32;
		}

		for (j = i + b_len; carry != 0 && j < dst_len; j++)
		{
			uint64		sum = (uint64) dst[j] + carry;

			dst[j] = (uint32) sum;
			carry = sum >> 32;
		}
	}
}

/*
 * Compute exact M2_scaled = 2^2304 * n * sum((x_i - mean)^2) = n * S2 - |S1|^2
 * and derive the normalized 106-bit sample variance summary:
 *   s^2 = M2_scaled / (2^2304 * n * (n - 1)).
 */
static void
ftest_compute_exact_variance(const FTestMoments * m, FTestExactVar * out)
{
	uint32		abs_s1[FTEST_S1_LIMBS];
	uint32		s1_sq[FTEST_M2_LIMBS];
	uint32		n_s2[FTEST_M2_LIMBS];
	uint32		n_limbs[2];
	bool		s1_neg;
	int			s1_lo;
	int			s1_hi;
	int			s2_hi;
	int			top;
	uint64		borrow;
	int			i;

	memset(out, 0, sizeof(FTestExactVar));
	out->n = (uint64) m->n;

	if (m->n < 2)
	{
		out->var.is_zero = true;
		return;
	}

	s1_neg = (m->s1[FTEST_S1_LIMBS - 1] & 0x80000000U) != 0;
	if (s1_neg)
	{
		uint64		carry = 1;

		for (i = 0; i < FTEST_S1_LIMBS; i++)
		{
			carry += (uint64) (~m->s1[i]);
			abs_s1[i] = (uint32) carry;
			carry >>= 32;
		}
	}
	else
		memcpy(abs_s1, m->s1, sizeof(abs_s1));

	s1_hi = FTEST_S1_LIMBS - 1;
	while (s1_hi >= 0 && abs_s1[s1_hi] == 0U)
		s1_hi--;
	s1_lo = 0;
	while (s1_lo <= s1_hi && abs_s1[s1_lo] == 0U)
		s1_lo++;

	memset(s1_sq, 0, sizeof(s1_sq));
	if (s1_lo <= s1_hi)
		ftest_mul_limbs(s1_sq + 2 * s1_lo, FTEST_M2_LIMBS - 2 * s1_lo,
						abs_s1 + s1_lo, s1_hi - s1_lo + 1,
						abs_s1 + s1_lo, s1_hi - s1_lo + 1);

	s2_hi = FTEST_S2_LIMBS - 1;
	while (s2_hi >= 0 && m->s2[s2_hi] == 0U)
		s2_hi--;

	n_limbs[0] = (uint32) out->n;
	n_limbs[1] = (uint32) (out->n >> 32);
	memset(n_s2, 0, sizeof(n_s2));
	if (s2_hi >= 0)
		ftest_mul_limbs(n_s2, FTEST_M2_LIMBS,
						m->s2, s2_hi + 1,
						n_limbs, (n_limbs[1] != 0U) ? 2 : 1);

	borrow = 0;
	for (i = 0; i < FTEST_M2_LIMBS; i++)
	{
		uint64		a_i = (uint64) n_s2[i];
		uint64		b_i = (uint64) s1_sq[i];
		uint64		diff = a_i - b_i - borrow;

		out->m2[i] = (uint32) diff;
		borrow = (a_i < b_i + borrow) ? 1 : 0;
	}
	Assert(borrow == 0);

	top = FTEST_M2_LIMBS - 1;
	while (top >= 0 && out->m2[top] == 0U)
		top--;

	if (top < 0)
	{
		out->var.is_zero = true;
		out->m2_len = 0;
		return;
	}

	out->m2_len = top + 1;

	/*
	 * Convert the leading >=128 bits of exact M2_scaled into a normalized
	 * 106-bit double-double mantissa, then divide by exact n * (n - 1).
	 */
	{
		FTestDD		acc = ftest_dd_zero();
		FTestDD		raw;
		int			k;
		int			e1;
		int			e2;

		for (k = 0; k < 5 && top - k >= 0; k++)
		{
			FTestDD		term;

			term.hi = ldexp((double) out->m2[top - k], -32 * k);
			term.lo = 0.0;
			acc = ftest_dd_add(acc, term);
		}

		acc.hi = frexp(acc.hi, &e1);
		acc.lo = ftest_ldexp_safe(acc.lo, -(int64) e1);

		raw = ftest_dd_div(acc, ftest_dd_from_uint64(out->n));
		raw = ftest_dd_div(raw, ftest_dd_from_uint64(out->n - 1));

		out->var.is_zero = false;
		out->var.mant.hi = frexp(raw.hi, &e2);
		out->var.mant.lo = ftest_ldexp_safe(raw.lo, -(int64) e2);
		out->var.exp2 = (int64) top * 32 + (int64) e1 -
			(int64) FTEST_S2_OFFSET_BITS + (int64) e2;
	}
}

static void
ftest_build_var_denom(uint64 n, uint32 denom[FTEST_DENOM_LIMBS])
{
	uint32		n_l[2];
	uint32		nm1_l[2];
	uint64		nm1 = n - 1;

	n_l[0] = (uint32) n;
	n_l[1] = (uint32) (n >> 32);
	nm1_l[0] = (uint32) nm1;
	nm1_l[1] = (uint32) (nm1 >> 32);

	ftest_mul_limbs(denom, FTEST_DENOM_LIMBS,
					n_l, (n_l[1] != 0U) ? 2 : 1,
					nm1_l, (nm1_l[1] != 0U) ? 2 : 1);
}

/*
 * Exact comparison of two sample variances without any floating-point
 * tolerance band:
 *   s_a^2 ? s_b^2  <=>  m2_a * (n_b * (n_b - 1)) ? m2_b * (n_a * (n_a - 1))
 * Returns >0 if s_a^2 > s_b^2, <0 if s_a^2 < s_b^2, 0 iff mathematically
 * equal as exact rationals over the observed IEEE-754 float8 inputs.
 */
static int
ftest_exact_variance_cmp(const FTestExactVar * a, const FTestExactVar * b)
{
	uint32		denom_a[FTEST_DENOM_LIMBS];
	uint32		denom_b[FTEST_DENOM_LIMBS];
	uint32		lhs[FTEST_CMP_LIMBS];
	uint32		rhs[FTEST_CMP_LIMBS];
	int			da_len;
	int			db_len;
	int			i;

	if (a->var.is_zero && b->var.is_zero)
		return 0;
	if (a->var.is_zero)
		return -1;
	if (b->var.is_zero)
		return 1;

	ftest_build_var_denom(a->n, denom_a);
	ftest_build_var_denom(b->n, denom_b);

	da_len = FTEST_DENOM_LIMBS;
	while (da_len > 1 && denom_a[da_len - 1] == 0U)
		da_len--;
	db_len = FTEST_DENOM_LIMBS;
	while (db_len > 1 && denom_b[db_len - 1] == 0U)
		db_len--;

	ftest_mul_limbs(lhs, FTEST_CMP_LIMBS,
					a->m2, a->m2_len,
					denom_b, db_len);
	ftest_mul_limbs(rhs, FTEST_CMP_LIMBS,
					b->m2, b->m2_len,
					denom_a, da_len);

	for (i = FTEST_CMP_LIMBS - 1; i >= 0; i--)
	{
		if (lhs[i] != rhs[i])
			return (lhs[i] > rhs[i]) ? 1 : -1;
	}
	return 0;
}

static int
ftest_limbs_bitlen(const uint32 *a, int len)
{
	int			top = len - 1;
	uint32		w;
	int			bits = 0;

	while (top >= 0 && a[top] == 0U)
		top--;
	if (top < 0)
		return 0;

	w = a[top];
	while (w != 0U)
	{
		bits++;
		w >>= 1;
	}
	return top * 32 + bits;
}

static inline uint32
ftest_shifted_limb(const uint32 *a, int a_len, int ws, int bs, int idx)
{
	int			src = idx - ws;
	uint32		v = 0U;

	if (src >= 0 && src < a_len)
		v = a[src] << bs;
	if (bs != 0 && src - 1 >= 0 && src - 1 < a_len)
		v |= a[src - 1] >> (32 - bs);
	return v;
}

/*
 * Round exact variance ratio P / Q in the binary64 subnormal range (and across
 * the DBL_MIN boundary, f_exp <= -1021) to the nearest IEEE-754 float8 using
 * ties-to-even from the full untruncated Kulisch M2_scaled integers and exact
 * sample-size factors:
 *   P = num->m2 * (den->n * (den->n - 1))
 *   Q = den->m2 * (num->n * (num->n - 1))
 * Computes exact floor((P * 2^1075) / Q) and exact remainder sign so an exact
 * ratio of 2^-1075 rounds to 0 (ties-to-even) while any ratio strictly above
 * 2^-1075 (such as 2^-1075 + 3*2^-1404) rounds to 2^-1074.
 */
static double
ftest_exact_subnormal_statistic(const FTestExactVar * num,
								const FTestExactVar * den,
								double f_mant, int64 f_exp)
{
	uint32		denom_num[FTEST_DENOM_LIMBS];
	uint32		denom_den[FTEST_DENOM_LIMBS];
	uint32		p[FTEST_CMP_LIMBS];
	uint32		q_den[FTEST_CMP_LIMBS];
	uint32		rem[FTEST_SUB_LIMBS];
	int			dn_len;
	int			dd_len;
	int			p_len;
	int			q_len;
	int			ws_init = FTEST_SUB_SHIFT_BITS / 32;
	int			bs_init = FTEST_SUB_SHIFT_BITS % 32;
	int			p_bits;
	int			q_bits;
	int			max_bit;
	int			shift;
	int			i;
	uint64		twice_q = 0;
	uint64		q;
	bool		half;
	bool		has_rem = false;

	ftest_build_var_denom(num->n, denom_num);
	ftest_build_var_denom(den->n, denom_den);

	dn_len = FTEST_DENOM_LIMBS;
	while (dn_len > 1 && denom_num[dn_len - 1] == 0U)
		dn_len--;
	dd_len = FTEST_DENOM_LIMBS;
	while (dd_len > 1 && denom_den[dd_len - 1] == 0U)
		dd_len--;

	ftest_mul_limbs(p, FTEST_CMP_LIMBS,
					num->m2, num->m2_len,
					denom_den, dd_len);
	ftest_mul_limbs(q_den, FTEST_CMP_LIMBS,
					den->m2, den->m2_len,
					denom_num, dn_len);

	p_len = FTEST_CMP_LIMBS;
	while (p_len > 0 && p[p_len - 1] == 0U)
		p_len--;
	q_len = FTEST_CMP_LIMBS;
	while (q_len > 0 && q_den[q_len - 1] == 0U)
		q_len--;

	if (p_len == 0 || q_len == 0)
		return 0.0;

	/* rem = P << 1075 (exact integer 2 * P * 2^1074) */
	memset(rem, 0, sizeof(rem));
	for (i = 0; i < p_len; i++)
	{
		uint64		shifted = ((uint64) p[i]) << bs_init;

		rem[i + ws_init] |= (uint32) shifted;
		rem[i + ws_init + 1] |= (uint32) (shifted >> 32);
	}

	p_bits = ftest_limbs_bitlen(rem, FTEST_SUB_LIMBS);
	q_bits = ftest_limbs_bitlen(q_den, q_len);
	if (p_bits < q_bits)
		return 0.0;

	max_bit = p_bits - q_bits;
	if (max_bit > 54)
		return ftest_ldexp_safe(f_mant, f_exp);

	for (shift = max_bit; shift >= 0; shift--)
	{
		int			ws = shift >> 5;
		int			bs = shift & 31;
		bool		ge = true;

		for (i = FTEST_SUB_LIMBS - 1; i >= 0; i--)
		{
			uint32		qv = ftest_shifted_limb(q_den, q_len, ws, bs, i);

			if (rem[i] != qv)
			{
				ge = (rem[i] > qv);
				break;
			}
		}

		if (ge)
		{
			uint64		borrow = 0;

			for (i = 0; i < FTEST_SUB_LIMBS; i++)
			{
				uint64		a_i = (uint64) rem[i];
				uint64		b_i = (uint64) ftest_shifted_limb(q_den, q_len, ws, bs, i);
				uint64		diff = a_i - b_i - borrow;

				rem[i] = (uint32) diff;
				borrow = (a_i < b_i + borrow) ? 1 : 0;
			}
			Assert(borrow == 0);
			twice_q |= (UINT64CONST(1) << shift);
		}
	}

	for (i = 0; i < FTEST_SUB_LIMBS; i++)
	{
		if (rem[i] != 0U)
		{
			has_rem = true;
			break;
		}
	}

	q = twice_q >> 1;
	half = (twice_q & UINT64CONST(1)) != 0;
	if (half && (has_rem || (q & UINT64CONST(1)) != 0))
		q++;

	return ldexp((double) q, -1074);
}

/*
 * Stirling correction series for lgamma(z) - ((z - 0.5)*log(z) - z + 0.5*log(2*pi))
 * for z >= 10.0, accurate to full IEEE-754 float8 precision.
 */
static double
stirling_corr(double z)
{
	double		inv = 1.0 / z;
	double		inv2 = inv * inv;

	return inv * (1.0 / 12.0 -
				  inv2 * (1.0 / 360.0 -
						  inv2 * (1.0 / 1260.0 - inv2 / 1680.0)));
}

/*
 * Cancellation-free log Beta(a, b) = lgamma(a) + lgamma(b) - lgamma(a + b).
 */
static double
log_beta_exact(double a, double b)
{
	if (a < b)
	{
		double		tmp = a;

		a = b;
		b = tmp;
	}

	if (a >= 10.0 && b >= 10.0)
	{
		double		ab = a + b;
		double		r = b / ab;

		return 0.5 * log(2.0 * M_PI) - 0.5 * log(ab) +
			(a - 0.5) * log1p(-r) + (b - 0.5) * log(r) +
			stirling_corr(a) + stirling_corr(b) - stirling_corr(ab);
	}

	if (a >= 10.0)
	{
		double		r = b / a;

		return lgamma(b) - b * log(a) - (a + b - 0.5) * log1p(r) + b +
			stirling_corr(a) - stirling_corr(a + b);
	}

	return lgamma(a) + lgamma(b) - lgamma(a + b);
}

/*
 * Regularized incomplete gamma P(a, z) (upper = false) or Q(a, z) (upper = true)
 * without 1 - x cancellation in either tail.
 */
static double
reg_inc_gamma(double a, double z, bool upper)
{
	if (z <= 0.0)
		return upper ? 1.0 : 0.0;

	if (z < a + 1.0)
	{
		double		ap = a;
		double		sum = 1.0 / a;
		double		del = sum;
		double		log_p;
		double		p;
		int			n;

		for (n = 1; n <= 500; n++)
		{
			ap += 1.0;
			del *= z / ap;
			sum += del;
			if (fabs(del) < fabs(sum) * 1.0e-15)
				break;
		}
		log_p = a * log(z) - z - lgamma(a) + log(sum);
		p = (log_p < -745.0) ? 0.0 : exp(log_p);
		if (p > 1.0)
			p = 1.0;
		return upper ? (1.0 - p) : p;
	}
	else
	{
		const double fpmin = 1.0e-300;
		double		bb = z + 1.0 - a;
		double		c = 1.0 / fpmin;
		double		d = 1.0 / bb;
		double		h = d;
		double		log_q;
		double		q;
		int			i;

		for (i = 1; i <= 500; i++)
		{
			double		an = -(double) i * ((double) i - a);
			double		del;

			bb += 2.0;
			d = an * d + bb;
			if (fabs(d) < fpmin)
				d = fpmin;
			c = bb + an / c;
			if (fabs(c) < fpmin)
				c = fpmin;
			d = 1.0 / d;
			del = d * c;
			h *= del;
			if (fabs(del - 1.0) <= 1.0e-15)
				break;
		}
		log_q = a * log(z) - z - lgamma(a) + log(h);
		q = (log_q < -745.0) ? 0.0 : exp(log_q);
		if (q > 1.0)
			q = 1.0;
		return upper ? q : (1.0 - q);
	}
}

/*
 * Modified Lentz continued fraction for regularized incomplete beta I_x(a, b).
 */
static double
betacf(double a, double b, double x)
{
	const int	maxit = 2000;
	const double eps = 1.0e-15;
	const double fpmin = 1.0e-300;
	double		qab = a + b;
	double		qap = a + 1.0;
	double		qam = a - 1.0;
	double		c = 1.0;
	double		d = 1.0 - qab * x / qap;
	double		h;
	int			m;

	if (fabs(d) < fpmin)
		d = fpmin;
	d = 1.0 / d;
	h = d;

	for (m = 1; m <= maxit; m++)
	{
		int			m2 = 2 * m;
		double		dm = (double) m;
		double		aa;
		double		del;

		/* Even step */
		aa = dm * (b - dm) * x / ((qam + m2) * (a + m2));
		d = 1.0 + aa * d;
		if (fabs(d) < fpmin)
			d = fpmin;
		c = 1.0 + aa / c;
		if (fabs(c) < fpmin)
			c = fpmin;
		d = 1.0 / d;
		h *= d * c;

		/* Odd step */
		aa = -(a + dm) * (qab + dm) * x / ((a + m2) * (qap + m2));
		d = 1.0 + aa * d;
		if (fabs(d) < fpmin)
			d = fpmin;
		c = 1.0 + aa / c;
		if (fabs(c) < fpmin)
			c = fpmin;
		d = 1.0 / d;
		del = d * c;
		h *= del;

		if (fabs(del - 1.0) <= eps)
			break;
	}

	return h;
}

/*
 * Regularized incomplete beta I_x(a, b) using complementary y = 1 - x to avoid
 * catastrophic cancellation when x is close to 1.0.
 */
static double
reg_inc_beta(double a, double b, double x, double y)
{
	double		log_x;
	double		log_y;
	double		log_bt;
	double		bt;
	double		p;

	if (x <= 0.0)
		return 0.0;
	if (y <= 0.0)
		return 1.0;

	/*
	 * Temme's (1992) O(1/a^2) asymptotic reduction to Q(b, z) avoids slow
	 * continued-fraction convergence when a is huge, b is moderate, and x is
	 * near 1.
	 */
	if (a >= 1.0e6 && b <= 100.0 && y < 0.01)
	{
		double		z = -(a + 0.5 * (b - 1.0)) * log1p(-y);

		p = reg_inc_gamma(b, z, true);
		if (p < 0.0)
			p = 0.0;
		else if (p > 1.0)
			p = 1.0;
		return p;
	}
	if (b >= 1.0e6 && a <= 100.0 && x < 0.01)
	{
		double		z = -(b + 0.5 * (a - 1.0)) * log1p(-x);

		p = reg_inc_gamma(a, z, false);
		if (p < 0.0)
			p = 0.0;
		else if (p > 1.0)
			p = 1.0;
		return p;
	}

	log_x = (y < 0.5) ? log1p(-y) : log(x);
	log_y = (x < 0.5) ? log1p(-x) : log(y);
	log_bt = a * log_x + b * log_y - log_beta_exact(a, b);
	bt = (log_bt < -745.0) ? 0.0 : exp(log_bt);

	if (x * (a + b + 2.0) < (a + 1.0))
		p = bt * betacf(a, b, x) / a;
	else
		p = 1.0 - bt * betacf(b, a, y) / b;

	if (p < 0.0)
		p = 0.0;
	else if (p > 1.0)
		p = 1.0;

	return p;
}

/*
 * Compute upper-tail P(F_{d1, d2} >= F) and two-sided 2*min(P(F <= F_obs),
 * P(F >= F_obs)) directly from exact normalized (f_mant, f_exp) so intermediate
 * d1 * F / d2 never overflows or loses precision.
 */
static void
ftest_eval_pvals(double f_mant, int64 f_exp, double d1, double d2,
				 double *p_upper_out, double *p_two_sided_out)
{
	int			e_d;
	double		u_mant;
	int64		u_exp;
	double		x;
	double		y;
	double		a_u = 0.5 * d2;
	double		b_u = 0.5 * d1;
	double		p_up;
	double		p_lo;
	double		p_small;

	u_mant = frexp((d1 / d2) * f_mant, &e_d);
	u_exp = f_exp + (int64) e_d;

	/*
	 * For extreme ratios the smaller beta argument can underflow even
	 * when its probability is representable.  Use I_z(a,b) ~ z^a /
	 * (a * B(a,b)) in log space.  Here z <= 2^-1020, so even with
	 * int64 sample counts the relative correction O(b*z) is negligible.
	 */
	if (u_exp > 1020 || u_exp < -1020)
	{
		bool		upper = u_exp > 0;
		double		a = upper ? a_u : b_u;
		double		b = upper ? b_u : a_u;
		double		log_z = -fabs(log(u_mant) + u_exp * log(2.0));
		double		log_tail = a * log_z - log(a) - log_beta_exact(a, b);

		*p_upper_out = upper ? exp(log_tail) : 1.0;
		*p_two_sided_out = exp(log_tail + log(2.0));
		return;
	}

	/* Compute both beta arguments directly to avoid cancellation. */
	{
		double		u = ldexp(u_mant, (int) u_exp);

		if (u >= 1.0)
		{
			double		inv_u = 1.0 / u;

			x = inv_u / (1.0 + inv_u);
			y = 1.0 / (1.0 + inv_u);
		}
		else
		{
			x = 1.0 / (1.0 + u);
			y = u / (1.0 + u);
		}
	}

	/* Evaluate the smaller tail directly to avoid 1 - ... cancellation */
	if (x * (a_u + b_u + 2.0) < (a_u + 1.0))
	{
		p_up = reg_inc_beta(a_u, b_u, x, y);
		p_lo = 1.0 - p_up;
	}
	else
	{
		p_lo = reg_inc_beta(b_u, a_u, y, x);
		p_up = 1.0 - p_lo;
	}

	*p_upper_out = p_up;
	p_small = (p_up < p_lo) ? p_up : p_lo;
	*p_two_sided_out = (2.0 * p_small > 1.0) ? 1.0 : (2.0 * p_small);
}

static FTestReturnKind
parse_ftest_return_kind(const text *ret_text, bool has_high_arg)
{
	char	   *str;
	FTestReturnKind kind;

	str = text_to_cstring(ret_text);

	if (strcmp(str, "TWO_SIDED_SIG") == 0)
		kind = FTEST_RET_TWO_SIDED_SIG;
	else if (strcmp(str, "ONE_SIDED_SIG") == 0)
		kind = FTEST_RET_ONE_SIDED_SIG;
	else if (strcmp(str, "STATISTIC") == 0)
		kind = FTEST_RET_STATISTIC;
	else if (strcmp(str, "DF_NUM") == 0)
		kind = FTEST_RET_DF_NUM;
	else if (strcmp(str, "DF_DEN") == 0)
		kind = FTEST_RET_DF_DEN;
	else
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("invalid return_value \"%s\" for STATS_F_TEST", str),
				 errhint("Valid values are 'TWO_SIDED_SIG', 'ONE_SIDED_SIG', 'STATISTIC', 'DF_NUM', and 'DF_DEN'.")));

	pfree(str);

	if (has_high_arg && kind == FTEST_RET_TWO_SIDED_SIG)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("fourth argument expr3 is not allowed with 'TWO_SIDED_SIG' in STATS_F_TEST")));

	return kind;
}

static void
check_ftest_return_kind_consistent(FTestReturnKind * dst, FTestReturnKind kind)
{
	if (*dst == FTEST_RET_UNSET)
		*dst = kind;
	else if (*dst != kind)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("return_value argument to STATS_F_TEST must be constant across all rows")));
}

static void
init_ftest_typecache(FTestState * state, Oid grp_type, Oid collation,
					 MemoryContext cxt)
{
	TypeCacheEntry *typentry;

	typentry = lookup_type_cache(grp_type, TYPECACHE_CMP_PROC_FINFO);
	if (!OidIsValid(typentry->cmp_proc_finfo.fn_oid))
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_FUNCTION),
				 errmsg("could not identify a comparison function for type %s",
						format_type_be(grp_type))));

	state->grp_type = grp_type;
	state->grp_collation = collation;
	state->grp_typlen = typentry->typlen;
	state->grp_typbyval = typentry->typbyval;
	fmgr_info_cxt(typentry->cmp_proc_finfo.fn_oid, &state->cmp_finfo, cxt);
	state->cmp_initialized = true;
}

static int32
ftest_cmp(FTestState * state, Datum a, Datum b)
{
	return DatumGetInt32(FunctionCall2Coll(&state->cmp_finfo,
										   state->grp_collation,
										   a, b));
}

static void
record_ftest_high(FTestState * state, bool high_is_null, Datum high_val,
				  MemoryContext aggcontext)
{
	if (!state->has_high_arg)
	{
		state->has_high_arg = true;
		state->high_is_null = high_is_null;
		if (!high_is_null)
		{
			MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);

			state->high_val = datumCopy(high_val,
										state->grp_typbyval,
										state->grp_typlen);
			state->has_high_val = true;
			MemoryContextSwitchTo(oldcxt);
		}
		return;
	}

	if (state->high_is_null != high_is_null ||
		(!high_is_null && ftest_cmp(state, state->high_val, high_val) != 0))
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
				 errmsg("fourth argument expr3 to STATS_F_TEST must be constant across all rows")));
}

static Datum
ftest_transfn_common(FunctionCallInfo fcinfo, bool has_ret, bool has_high)
{
	MemoryContext aggcontext;
	FTestState *state;
	FTestReturnKind kind = FTEST_RET_TWO_SIDED_SIG;
	bool		grp_isnull;
	bool		val_isnull;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "aggregate function called in non-aggregate context");

	if (has_ret)
	{
		text	   *ret_text;

		if (PG_ARGISNULL(3))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
					 errmsg("return_value argument to STATS_F_TEST cannot be NULL")));

		ret_text = PG_GETARG_TEXT_PP(3);
		kind = parse_ftest_return_kind(ret_text, has_high);
		PG_FREE_IF_COPY(ret_text, 3);
	}

	state = PG_ARGISNULL(0) ? NULL : (FTestState *) PG_GETARG_POINTER(0);
	if (state == NULL)
	{
		Oid			grp_type = get_fn_expr_argtype(fcinfo->flinfo, 1);

		if (!OidIsValid(grp_type))
			elog(ERROR, "could not determine grouping type for STATS_F_TEST");

		state = (FTestState *) MemoryContextAllocZero(aggcontext,
													  sizeof(FTestState));
		init_ftest_typecache(state, grp_type, PG_GET_COLLATION(), aggcontext);
	}

	check_ftest_return_kind_consistent(&state->ret_kind, kind);

	if (has_high)
		record_ftest_high(state, PG_ARGISNULL(4),
						  PG_ARGISNULL(4) ? (Datum) 0 : PG_GETARG_DATUM(4),
						  aggcontext);

	grp_isnull = PG_ARGISNULL(1);
	val_isnull = PG_ARGISNULL(2);

	if (!grp_isnull && !val_isnull)
	{
		Datum		grp_val = PG_GETARG_DATUM(1);
		double		x = PG_GETARG_FLOAT8(2);
		int			i;
		bool		matched = false;

		for (i = 0; i < state->ngroups; i++)
		{
			if (ftest_cmp(state, state->grp_key[i], grp_val) == 0)
			{
				ftest_moments_add(&state->grp_m[i], x);
				matched = true;
				break;
			}
		}

		if (!matched)
		{
			if (state->ngroups < 2)
			{
				MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);
				int			idx = state->ngroups;

				state->grp_key[idx] = datumCopy(grp_val,
												state->grp_typbyval,
												state->grp_typlen);
				MemoryContextSwitchTo(oldcxt);
				ftest_moments_add(&state->grp_m[idx], x);
				state->ngroups++;
			}
			else
			{
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						 errmsg("grouping expression in STATS_F_TEST must have at most two distinct values")));
			}
		}
	}

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ftest_transfn2(PG_FUNCTION_ARGS)
{
	return ftest_transfn_common(fcinfo, false, false);
}

Datum
ora_stats_ftest_transfn3(PG_FUNCTION_ARGS)
{
	return ftest_transfn_common(fcinfo, true, false);
}

Datum
ora_stats_ftest_transfn4(PG_FUNCTION_ARGS)
{
	return ftest_transfn_common(fcinfo, true, true);
}

Datum
ora_stats_ftest_combine(PG_FUNCTION_ARGS)
{
	MemoryContext aggcontext;
	FTestState *state1;
	FTestState *state2;
	int			j;

	if (!AggCheckCallContext(fcinfo, &aggcontext))
		elog(ERROR, "aggregate function called in non-aggregate context");

	state1 = PG_ARGISNULL(0) ? NULL : (FTestState *) PG_GETARG_POINTER(0);
	state2 = PG_ARGISNULL(1) ? NULL : (FTestState *) PG_GETARG_POINTER(1);

	if (state2 == NULL)
	{
		if (state1 == NULL)
			PG_RETURN_NULL();
		PG_RETURN_POINTER(state1);
	}

	if (state1 == NULL)
	{
		MemoryContext oldcxt;
		int			i;

		state1 = (FTestState *) MemoryContextAllocZero(aggcontext,
													   sizeof(FTestState));
		init_ftest_typecache(state1, state2->grp_type,
							 state2->grp_collation, aggcontext);
		state1->ret_kind = state2->ret_kind;
		state1->has_high_arg = state2->has_high_arg;
		state1->high_is_null = state2->high_is_null;
		state1->has_high_val = state2->has_high_val;
		state1->ngroups = state2->ngroups;

		oldcxt = MemoryContextSwitchTo(aggcontext);
		if (state2->has_high_val)
			state1->high_val = datumCopy(state2->high_val,
										 state1->grp_typbyval,
										 state1->grp_typlen);
		for (i = 0; i < state2->ngroups; i++)
		{
			state1->grp_key[i] = datumCopy(state2->grp_key[i],
										   state1->grp_typbyval,
										   state1->grp_typlen);
			state1->grp_m[i] = state2->grp_m[i];
		}
		MemoryContextSwitchTo(oldcxt);

		PG_RETURN_POINTER(state1);
	}

	if (!state1->cmp_initialized)
		init_ftest_typecache(state1, state1->grp_type,
							 state1->grp_collation, aggcontext);

	if (state2->ret_kind != FTEST_RET_UNSET)
		check_ftest_return_kind_consistent(&state1->ret_kind, state2->ret_kind);

	if (state2->has_high_arg)
		record_ftest_high(state1, state2->high_is_null,
						  state2->has_high_val ? state2->high_val : (Datum) 0,
						  aggcontext);

	for (j = 0; j < state2->ngroups; j++)
	{
		int			i;
		bool		matched = false;

		for (i = 0; i < state1->ngroups; i++)
		{
			if (ftest_cmp(state1, state1->grp_key[i], state2->grp_key[j]) == 0)
			{
				ftest_moments_combine(&state1->grp_m[i], &state2->grp_m[j]);
				matched = true;
				break;
			}
		}

		if (!matched)
		{
			if (state1->ngroups < 2)
			{
				MemoryContext oldcxt = MemoryContextSwitchTo(aggcontext);
				int			idx = state1->ngroups;

				state1->grp_key[idx] = datumCopy(state2->grp_key[j],
												 state1->grp_typbyval,
												 state1->grp_typlen);
				MemoryContextSwitchTo(oldcxt);
				state1->grp_m[idx] = state2->grp_m[j];
				state1->ngroups++;
			}
			else
			{
				ereport(ERROR,
						(errcode(ERRCODE_INVALID_PARAMETER_VALUE),
						 errmsg("grouping expression in STATS_F_TEST must have at most two distinct values")));
			}
		}
	}

	PG_RETURN_POINTER(state1);
}

static void
ftest_send_datum(StringInfo buf, Datum val, bool typbyval, int16 typlen)
{
	Size		needed = datumEstimateSpace(val, false, typbyval, typlen);
	char	   *tmp = (char *) palloc(needed);
	char	   *ptr = tmp;

	datumSerialize(val, false, typbyval, typlen, &ptr);
	pq_sendint32(buf, (uint32) (ptr - tmp));
	pq_sendbytes(buf, tmp, (int) (ptr - tmp));
	pfree(tmp);
}

static Datum
ftest_recv_datum(StringInfo buf)
{
	int			len = pq_getmsgint(buf, 4);
	const char *raw;
	char	   *tmp;
	char	   *ptr;
	int			header;
	bool		isnull = false;
	Datum		val;

	if (len < (int) sizeof(int))
		elog(ERROR, "invalid serialized datum length %d in STATS_F_TEST", len);

	raw = pq_getmsgbytes(buf, len);
	tmp = (char *) palloc(len);
	memcpy(tmp, raw, len);

	/* Validate 4-byte datumSerialize header against total payload length */
	memcpy(&header, tmp, sizeof(int));
	if (header == -1)
	{
		if ((Size) len != sizeof(int) + sizeof(Datum))
			elog(ERROR, "corrupt pass-by-value datum length %d in STATS_F_TEST",
				 len);
	}
	else if (header > 0)
	{
		if ((Size) len != sizeof(int) + (Size) header)
			elog(ERROR, "corrupt pass-by-reference datum length %d (header %d) in STATS_F_TEST",
				 len, header);
	}
	else
	{
		elog(ERROR, "unexpected serialized datum header %d in STATS_F_TEST",
			 header);
	}

	ptr = tmp;
	val = datumRestore(&ptr, &isnull);
	if (ptr != tmp + len || isnull)
		elog(ERROR, "corrupt serialized datum payload in STATS_F_TEST");
	pfree(tmp);

	return val;
}

Datum
ora_stats_ftest_serialize(PG_FUNCTION_ARGS)
{
	FTestState *state = (FTestState *) PG_GETARG_POINTER(0);
	StringInfoData buf;
	uint8		flags = 0;
	int			i;

	if (!AggCheckCallContext(fcinfo, NULL))
		elog(ERROR, "aggregate function called in non-aggregate context");

	pq_begintypsend(&buf);
	pq_sendint32(&buf, (uint32) state->grp_type);
	pq_sendint32(&buf, (uint32) state->grp_collation);
	pq_sendbyte(&buf, (uint8) state->ret_kind);

	if (state->has_high_arg)
		flags |= 1;
	if (state->high_is_null)
		flags |= 2;
	if (state->has_high_val)
		flags |= 4;
	pq_sendbyte(&buf, flags);
	pq_sendbyte(&buf, (uint8) state->ngroups);

	if (state->has_high_val)
		ftest_send_datum(&buf, state->high_val,
						 state->grp_typbyval, state->grp_typlen);

	for (i = 0; i < state->ngroups; i++)
	{
		ftest_send_datum(&buf, state->grp_key[i],
						 state->grp_typbyval, state->grp_typlen);
		ftest_moments_send(&buf, &state->grp_m[i]);
	}

	PG_RETURN_BYTEA_P(pq_endtypsend(&buf));
}

Datum
ora_stats_ftest_deserialize(PG_FUNCTION_ARGS)
{
	bytea	   *sstate = PG_GETARG_BYTEA_PP(0);
	FTestState *state;
	StringInfoData buf;
	uint8		flags;
	int			i;

	if (!AggCheckCallContext(fcinfo, NULL))
		elog(ERROR, "aggregate function called in non-aggregate context");

	/*
	 * Allocate transient deserialized state and restored datums in
	 * CurrentMemoryContext so parallel combine never leaks per-worker states
	 * into aggcontext.
	 */
	state = (FTestState *) palloc0(sizeof(FTestState));

	initReadOnlyStringInfo(&buf, VARDATA_ANY(sstate), VARSIZE_ANY_EXHDR(sstate));
	state->grp_type = (Oid) pq_getmsgint(&buf, 4);
	state->grp_collation = (Oid) pq_getmsgint(&buf, 4);
	get_typlenbyval(state->grp_type, &state->grp_typlen, &state->grp_typbyval);
	state->cmp_initialized = false;

	state->ret_kind = (FTestReturnKind) pq_getmsgbyte(&buf);
	flags = (uint8) pq_getmsgbyte(&buf);
	state->has_high_arg = (flags & 1) != 0;
	state->high_is_null = (flags & 2) != 0;
	state->has_high_val = (flags & 4) != 0;
	state->ngroups = (int32) pq_getmsgbyte(&buf);

	if (state->ngroups < 0 || state->ngroups > 2)
		elog(ERROR, "invalid serialized group count %d in STATS_F_TEST",
			 state->ngroups);

	if (state->has_high_val)
		state->high_val = ftest_recv_datum(&buf);

	for (i = 0; i < state->ngroups; i++)
	{
		state->grp_key[i] = ftest_recv_datum(&buf);
		ftest_moments_recv(&buf, &state->grp_m[i]);
	}

	pq_getmsgend(&buf);
	PG_FREE_IF_COPY(sstate, 0);

	PG_RETURN_POINTER(state);
}

Datum
ora_stats_ftest_finalfn(PG_FUNCTION_ARGS)
{
	FTestState *state;
	FTestExactVar ev0;
	FTestExactVar ev1;
	int			idx_num;
	int			idx_den;
	const		FTestMoments *m_num;
	const		FTestMoments *m_den;
	const		FTestExactVar *ev_num;
	const		FTestExactVar *ev_den;
	FTestVariance v_num;
	FTestVariance v_den;
	double		df_num;
	double		df_den;
	double		f_mant;
	int64		f_exp;
	int			e_f;
	double		p_upper;
	double		p_two_sided;

	if (PG_ARGISNULL(0))
		PG_RETURN_NULL();

	state = (FTestState *) PG_GETARG_POINTER(0);

	if (!state->cmp_initialized)
	{
		MemoryContext aggcontext;

		if (AggCheckCallContext(fcinfo, &aggcontext))
			init_ftest_typecache(state, state->grp_type,
								 state->grp_collation, aggcontext);
		else
			init_ftest_typecache(state, state->grp_type,
								 state->grp_collation, CurrentMemoryContext);
	}

	if (state->has_high_arg && state->high_is_null)
		PG_RETURN_NULL();

	if (state->ngroups < 2)
		PG_RETURN_NULL();

	if (state->grp_m[0].has_nan || state->grp_m[0].has_inf ||
		state->grp_m[1].has_nan || state->grp_m[1].has_inf)
		PG_RETURN_NULL();

	if (state->grp_m[0].n < 2 || state->grp_m[1].n < 2)
		PG_RETURN_NULL();

	if (state->has_high_arg)
	{
		if (ftest_cmp(state, state->grp_key[0], state->high_val) == 0)
		{
			idx_num = 0;
			idx_den = 1;
		}
		else if (ftest_cmp(state, state->grp_key[1], state->high_val) == 0)
		{
			idx_num = 1;
			idx_den = 0;
		}
		else
			PG_RETURN_NULL();

		/*
		 * Explicit-key DF_NUM / DF_DEN depends only on the matched key and
		 * sample counts; skip exact variance computation on this path.
		 */
		if (state->ret_kind == FTEST_RET_DF_NUM)
			PG_RETURN_FLOAT8((double) (state->grp_m[idx_num].n - 1));
		if (state->ret_kind == FTEST_RET_DF_DEN)
			PG_RETURN_FLOAT8((double) (state->grp_m[idx_den].n - 1));

		ftest_compute_exact_variance(&state->grp_m[0], &ev0);
		ftest_compute_exact_variance(&state->grp_m[1], &ev1);
	}
	else
	{
		int			vcmp;

		ftest_compute_exact_variance(&state->grp_m[0], &ev0);
		ftest_compute_exact_variance(&state->grp_m[1], &ev1);

		/*
		 * When expr3 is omitted, Oracle places the larger variance in the
		 * numerator (F >= 1).  Break exact rational variance ties
		 * deterministically using the higher sort-order group key.
		 */
		vcmp = ftest_exact_variance_cmp(&ev0, &ev1);

		if (vcmp > 0 ||
			(vcmp == 0 &&
			 ftest_cmp(state, state->grp_key[0], state->grp_key[1]) >= 0))
		{
			idx_num = 0;
			idx_den = 1;
		}
		else
		{
			idx_num = 1;
			idx_den = 0;
		}
	}

	m_num = &state->grp_m[idx_num];
	m_den = &state->grp_m[idx_den];
	ev_num = (idx_num == 0) ? &ev0 : &ev1;
	ev_den = (idx_den == 0) ? &ev0 : &ev1;
	v_num = ev_num->var;
	v_den = ev_den->var;

	df_num = (double) (m_num->n - 1);
	df_den = (double) (m_den->n - 1);

	if (state->ret_kind == FTEST_RET_DF_NUM)
		PG_RETURN_FLOAT8(df_num);
	if (state->ret_kind == FTEST_RET_DF_DEN)
		PG_RETURN_FLOAT8(df_den);

	/* Zero-variance boundary cases */
	if (v_num.is_zero && v_den.is_zero)
		PG_RETURN_NULL();

	if (v_den.is_zero)
	{
		/*
		 * Positive variance over zero variance: F is undefined (division by
		 * zero) for STATISTIC / ONE_SIDED_SIG; two-sided significance is the
		 * exact limit 0.0 (symmetric with 0 / positive).
		 */
		if (state->ret_kind == FTEST_RET_TWO_SIDED_SIG)
			PG_RETURN_FLOAT8(0.0);
		PG_RETURN_NULL();
	}

	if (v_num.is_zero)
	{
		if (state->ret_kind == FTEST_RET_STATISTIC)
			PG_RETURN_FLOAT8(0.0);
		if (state->ret_kind == FTEST_RET_ONE_SIDED_SIG)
			PG_RETURN_FLOAT8(1.0);
		PG_RETURN_FLOAT8(0.0);
	}

	{
		FTestDD		f_dd = ftest_dd_div(v_num.mant, v_den.mant);

		f_mant = frexp(f_dd.hi, &e_f);
		f_exp = v_num.exp2 - v_den.exp2 + (int64) e_f;
	}

	if (state->ret_kind == FTEST_RET_STATISTIC)
	{
		double		f_stat;

		if (f_exp <= -1021)
			f_stat = ftest_exact_subnormal_statistic(ev_num, ev_den,
													 f_mant, f_exp);
		else
			f_stat = ftest_ldexp_safe(f_mant, f_exp);

		if (isinf(f_stat) || isnan(f_stat))
			PG_RETURN_NULL();
		PG_RETURN_FLOAT8(f_stat);
	}

	ftest_eval_pvals(f_mant, f_exp, df_num, df_den, &p_upper, &p_two_sided);

	if (state->ret_kind == FTEST_RET_ONE_SIDED_SIG)
		PG_RETURN_FLOAT8(p_upper);

	PG_RETURN_FLOAT8(p_two_sided);
}
