#include <metal_stdlib>
using namespace metal;
#include "base16_precomp.inc"
#include "base58_bounds.inc"

// =============================================================================
// Philox-4x32-10 Counter-Based PRNG for Metal
// =============================================================================

constant uint PHILOX_M0 = 0xD2511F53u;
constant uint PHILOX_M1 = 0xCD9E8D57u;
constant uint PHILOX_W0 = 0x9E3779B9u;
constant uint PHILOX_W1 = 0xBB67AE85u;

inline uint2 mulhilo32(uint a, uint b) {
    ulong product = ulong(a) * ulong(b);
    return uint2(uint(product), uint(product >> 32));
}

inline uint4 philox_round(uint4 ctr, uint2 key) {
    uint2 p0 = mulhilo32(ctr.x, PHILOX_M0);
    uint2 p1 = mulhilo32(ctr.z, PHILOX_M1);
    return uint4(
        p1.y ^ ctr.y ^ key.x,
        p1.x,
        p0.y ^ ctr.w ^ key.y,
        p0.x
    );
}

inline uint4 philox4x32_10(uint4 counter, uint2 key) {
    for (int round = 0; round < 10; round++) {
        counter = philox_round(counter, key);
        key.x += PHILOX_W0;
        key.y += PHILOX_W1;
    }
    return counter;
}

// =============================================================================
// Phase 1 Kernel: Generate candidate seeds (retained for compatibility)
// =============================================================================

kernel void generate_seeds(
    device uint8_t*       output_seeds [[buffer(0)]],
    device atomic_uint*   hit_count    [[buffer(1)]],
    constant uint*        params       [[buffer(2)]],
    uint tid       [[thread_position_in_grid]],
    uint grid_size [[threads_per_grid]]
) {
    uint key_lo           = params[0];
    uint key_hi           = params[1];
    uint counter_lo       = params[2];
    uint counter_hi       = params[3];
    uint seeds_per_thread = params[4];
    uint max_seeds        = params[5];

    uint2 key = uint2(key_lo, key_hi);
    ulong counter_base = (ulong(counter_hi) << 32) | ulong(counter_lo);

    for (uint k = 0; k < seeds_per_thread; k++) {
        ulong global_idx = ulong(tid) * ulong(seeds_per_thread) + ulong(k);
        ulong counter_val = counter_base + global_idx;

        uint4 ctr_a = uint4(
            uint(counter_val & 0xFFFFFFFF),
            uint(counter_val >> 32),
            0u, 0u
        );
        uint4 ctr_b = uint4(
            uint(counter_val & 0xFFFFFFFF),
            uint(counter_val >> 32),
            1u, 0u
        );

        uint4 rand_a = philox4x32_10(ctr_a, key);
        uint4 rand_b = philox4x32_10(ctr_b, key);

        uint idx = atomic_fetch_add_explicit(hit_count, 1, memory_order_relaxed);
        if (idx >= max_seeds) {
            return;
        }

        uint offset = idx * 32;
        for (int i = 0; i < 4; i++) {
            uint val = rand_a[i];
            output_seeds[offset + i * 4 + 0] = uint8_t(val & 0xFF);
            output_seeds[offset + i * 4 + 1] = uint8_t((val >> 8) & 0xFF);
            output_seeds[offset + i * 4 + 2] = uint8_t((val >> 16) & 0xFF);
            output_seeds[offset + i * 4 + 3] = uint8_t((val >> 24) & 0xFF);
        }
        for (int i = 0; i < 4; i++) {
            uint val = rand_b[i];
            output_seeds[offset + 16 + i * 4 + 0] = uint8_t(val & 0xFF);
            output_seeds[offset + 16 + i * 4 + 1] = uint8_t((val >> 8) & 0xFF);
            output_seeds[offset + 16 + i * 4 + 2] = uint8_t((val >> 16) & 0xFF);
            output_seeds[offset + 16 + i * 4 + 3] = uint8_t((val >> 24) & 0xFF);
        }
    }
}

// =============================================================================
// Phase 2: GPU-side Ed25519 pipeline
// =============================================================================

// ---------------------------------------------------------------------------
// Field element mod p = 2^255 - 19 (5 x 51-bit limbs in ulong)
// ---------------------------------------------------------------------------
struct Fe {
    ulong v[5];
};

constant ulong MASK51 = (1UL << 51) - 1UL;

inline Fe fe_zero() {
    Fe r; r.v[0]=0; r.v[1]=0; r.v[2]=0; r.v[3]=0; r.v[4]=0; return r;
}
inline Fe fe_one() {
    Fe r; r.v[0]=1; r.v[1]=0; r.v[2]=0; r.v[3]=0; r.v[4]=0; return r;
}

inline Fe fe_add(Fe a, Fe b) {
    Fe r;
    r.v[0] = a.v[0] + b.v[0];
    r.v[1] = a.v[1] + b.v[1];
    r.v[2] = a.v[2] + b.v[2];
    r.v[3] = a.v[3] + b.v[3];
    r.v[4] = a.v[4] + b.v[4];
    return r;
}

inline Fe fe_carry(Fe f) {
    ulong c;
    c = f.v[0] >> 51; f.v[0] &= MASK51; f.v[1] += c;
    c = f.v[1] >> 51; f.v[1] &= MASK51; f.v[2] += c;
    c = f.v[2] >> 51; f.v[2] &= MASK51; f.v[3] += c;
    c = f.v[3] >> 51; f.v[3] &= MASK51; f.v[4] += c;
    c = f.v[4] >> 51; f.v[4] &= MASK51; f.v[0] += c * 19;
    c = f.v[0] >> 51; f.v[0] &= MASK51; f.v[1] += c;
    return f;
}

inline Fe fe_sub(Fe a, Fe b) {
    Fe r;
    r.v[0] = (a.v[0] + 0xFFFFFFFFFFFDAUL) - b.v[0];
    r.v[1] = (a.v[1] + 0xFFFFFFFFFFFFEUL) - b.v[1];
    r.v[2] = (a.v[2] + 0xFFFFFFFFFFFFEUL) - b.v[2];
    r.v[3] = (a.v[3] + 0xFFFFFFFFFFFFEUL) - b.v[3];
    r.v[4] = (a.v[4] + 0xFFFFFFFFFFFFEUL) - b.v[4];
    return fe_carry(r);
}

// 64x64 -> 128-bit multiply using Metal's mul_hi
inline Fe fe_mul(Fe a, Fe b) {
    ulong a0=a.v[0], a1=a.v[1], a2=a.v[2], a3=a.v[3], a4=a.v[4];
    ulong b0=b.v[0], b1=b.v[1], b2=b.v[2], b3=b.v[3], b4=b.v[4];

    ulong b1_19 = b1 * 19, b2_19 = b2 * 19, b3_19 = b3 * 19, b4_19 = b4 * 19;

    // Use mul_hi for 64x64->128 multiply (native on Apple GPU)
    // h_lo = a * b, h_hi = mulhi(a, b)
    #define MUL128_ADD(acc_lo, acc_hi, x, y) { \
        ulong lo = (x) * (y); \
        ulong hi = mulhi((x), (y)); \
        ulong old_lo = acc_lo; \
        acc_lo += lo; \
        acc_hi += hi + (acc_lo < old_lo ? 1UL : 0UL); \
    }

    ulong h0_lo = 0, h0_hi = 0;
    MUL128_ADD(h0_lo, h0_hi, a0, b0);
    MUL128_ADD(h0_lo, h0_hi, a1, b4_19);
    MUL128_ADD(h0_lo, h0_hi, a2, b3_19);
    MUL128_ADD(h0_lo, h0_hi, a3, b2_19);
    MUL128_ADD(h0_lo, h0_hi, a4, b1_19);

    ulong h1_lo = 0, h1_hi = 0;
    MUL128_ADD(h1_lo, h1_hi, a0, b1);
    MUL128_ADD(h1_lo, h1_hi, a1, b0);
    MUL128_ADD(h1_lo, h1_hi, a2, b4_19);
    MUL128_ADD(h1_lo, h1_hi, a3, b3_19);
    MUL128_ADD(h1_lo, h1_hi, a4, b2_19);

    ulong h2_lo = 0, h2_hi = 0;
    MUL128_ADD(h2_lo, h2_hi, a0, b2);
    MUL128_ADD(h2_lo, h2_hi, a1, b1);
    MUL128_ADD(h2_lo, h2_hi, a2, b0);
    MUL128_ADD(h2_lo, h2_hi, a3, b4_19);
    MUL128_ADD(h2_lo, h2_hi, a4, b3_19);

    ulong h3_lo = 0, h3_hi = 0;
    MUL128_ADD(h3_lo, h3_hi, a0, b3);
    MUL128_ADD(h3_lo, h3_hi, a1, b2);
    MUL128_ADD(h3_lo, h3_hi, a2, b1);
    MUL128_ADD(h3_lo, h3_hi, a3, b0);
    MUL128_ADD(h3_lo, h3_hi, a4, b4_19);

    ulong h4_lo = 0, h4_hi = 0;
    MUL128_ADD(h4_lo, h4_hi, a0, b4);
    MUL128_ADD(h4_lo, h4_hi, a1, b3);
    MUL128_ADD(h4_lo, h4_hi, a2, b2);
    MUL128_ADD(h4_lo, h4_hi, a3, b1);
    MUL128_ADD(h4_lo, h4_hi, a4, b0);

    #undef MUL128_ADD

    // Carry propagation
    ulong c;
    c = (h0_hi << 13) | (h0_lo >> 51);
    ulong r0 = h0_lo & MASK51;
    h1_lo += c; h1_hi += (h1_lo < c ? 1UL : 0UL);

    c = (h1_hi << 13) | (h1_lo >> 51);
    ulong r1 = h1_lo & MASK51;
    h2_lo += c; h2_hi += (h2_lo < c ? 1UL : 0UL);

    c = (h2_hi << 13) | (h2_lo >> 51);
    ulong r2 = h2_lo & MASK51;
    h3_lo += c; h3_hi += (h3_lo < c ? 1UL : 0UL);

    c = (h3_hi << 13) | (h3_lo >> 51);
    ulong r3 = h3_lo & MASK51;
    h4_lo += c; h4_hi += (h4_lo < c ? 1UL : 0UL);

    c = (h4_hi << 13) | (h4_lo >> 51);
    ulong r4 = h4_lo & MASK51;
    r0 += c * 19;
    c = r0 >> 51; r0 &= MASK51; r1 += c;

    Fe r; r.v[0]=r0; r.v[1]=r1; r.v[2]=r2; r.v[3]=r3; r.v[4]=r4;
    return r;
}

// Optimized squaring (15 mul_hi calls instead of 25)
Fe fe_sq(Fe a) {
    ulong a0=a.v[0], a1=a.v[1], a2=a.v[2], a3=a.v[3], a4=a.v[4];
    ulong a0_2 = a0*2, a1_2 = a1*2;
    ulong a1_38 = a1*38, a2_38 = a2*38, a3_38 = a3*38;
    ulong a3_19 = a3*19, a4_19 = a4*19;

    #define MUL128_ADD(acc_lo, acc_hi, x, y) { \
        ulong lo = (x) * (y); \
        ulong hi = mulhi((x), (y)); \
        ulong old_lo = acc_lo; \
        acc_lo += lo; \
        acc_hi += hi + (acc_lo < old_lo ? 1UL : 0UL); \
    }

    ulong h0_lo=0, h0_hi=0;
    MUL128_ADD(h0_lo, h0_hi, a0, a0);
    MUL128_ADD(h0_lo, h0_hi, a1_38, a4);
    MUL128_ADD(h0_lo, h0_hi, a2_38, a3);

    ulong h1_lo=0, h1_hi=0;
    MUL128_ADD(h1_lo, h1_hi, a0_2, a1);
    MUL128_ADD(h1_lo, h1_hi, a2_38, a4);
    MUL128_ADD(h1_lo, h1_hi, a3_19, a3);

    ulong h2_lo=0, h2_hi=0;
    MUL128_ADD(h2_lo, h2_hi, a0_2, a2);
    MUL128_ADD(h2_lo, h2_hi, a1, a1);
    MUL128_ADD(h2_lo, h2_hi, a3_38, a4);

    ulong h3_lo=0, h3_hi=0;
    MUL128_ADD(h3_lo, h3_hi, a0_2, a3);
    MUL128_ADD(h3_lo, h3_hi, a1_2, a2);
    MUL128_ADD(h3_lo, h3_hi, a4_19, a4);

    ulong h4_lo=0, h4_hi=0;
    MUL128_ADD(h4_lo, h4_hi, a0_2, a4);
    MUL128_ADD(h4_lo, h4_hi, a1_2, a3);
    MUL128_ADD(h4_lo, h4_hi, a2, a2);

    #undef MUL128_ADD

    ulong c;
    c = (h0_hi << 13) | (h0_lo >> 51); ulong r0 = h0_lo & MASK51;
    h1_lo += c; h1_hi += (h1_lo < c ? 1UL : 0UL);
    c = (h1_hi << 13) | (h1_lo >> 51); ulong r1 = h1_lo & MASK51;
    h2_lo += c; h2_hi += (h2_lo < c ? 1UL : 0UL);
    c = (h2_hi << 13) | (h2_lo >> 51); ulong r2 = h2_lo & MASK51;
    h3_lo += c; h3_hi += (h3_lo < c ? 1UL : 0UL);
    c = (h3_hi << 13) | (h3_lo >> 51); ulong r3 = h3_lo & MASK51;
    h4_lo += c; h4_hi += (h4_lo < c ? 1UL : 0UL);
    c = (h4_hi << 13) | (h4_lo >> 51); ulong r4 = h4_lo & MASK51;
    r0 += c * 19; c = r0 >> 51; r0 &= MASK51; r1 += c;

    Fe r; r.v[0]=r0; r.v[1]=r1; r.v[2]=r2; r.v[3]=r3; r.v[4]=r4;
    return r;
}

// Full reduction to [0, p)
inline Fe fe_reduce(Fe f) {
    f = fe_carry(f);
    ulong c0=f.v[0]+19, c1, c2, c3, c4;
    ulong cc = c0 >> 51; c0 &= MASK51;
    c1 = f.v[1]+cc; cc = c1>>51; c1 &= MASK51;
    c2 = f.v[2]+cc; cc = c2>>51; c2 &= MASK51;
    c3 = f.v[3]+cc; cc = c3>>51; c3 &= MASK51;
    c4 = f.v[4]+cc; cc = c4>>51; c4 &= MASK51;
    if (cc > 0) { f.v[0]=c0; f.v[1]=c1; f.v[2]=c2; f.v[3]=c3; f.v[4]=c4; }
    return f;
}

Fe fe_invert(Fe a) {
    Fe z2 = fe_sq(a);
    Fe t = fe_sq(z2); t = fe_sq(t);
    Fe z9 = fe_mul(t, a);
    Fe z11 = fe_mul(z9, z2);
    t = fe_sq(z11);
    Fe z_5_0 = fe_mul(t, z9);
    t = fe_sq(z_5_0);
    #pragma clang loop unroll(disable)
    for (int i=0;i<4;i++) t = fe_sq(t);
    Fe z_10_0 = fe_mul(t, z_5_0);
    t = fe_sq(z_10_0);
    #pragma clang loop unroll(disable)
    for (int i=0;i<9;i++) t = fe_sq(t);
    Fe z_20_0 = fe_mul(t, z_10_0);
    t = fe_sq(z_20_0);
    #pragma clang loop unroll(disable)
    for (int i=0;i<19;i++) t = fe_sq(t);
    t = fe_mul(t, z_20_0);
    t = fe_sq(t);
    #pragma clang loop unroll(disable)
    for (int i=0;i<9;i++) t = fe_sq(t);
    Fe z_50_0 = fe_mul(t, z_10_0);
    t = fe_sq(z_50_0);
    #pragma clang loop unroll(disable)
    for (int i=0;i<49;i++) t = fe_sq(t);
    Fe z_100_0 = fe_mul(t, z_50_0);
    t = fe_sq(z_100_0);
    #pragma clang loop unroll(disable)
    for (int i=0;i<99;i++) t = fe_sq(t);
    t = fe_mul(t, z_100_0);
    t = fe_sq(t);
    #pragma clang loop unroll(disable)
    for (int i=0;i<49;i++) t = fe_sq(t);
    t = fe_mul(t, z_50_0);
    t = fe_sq(t);
    #pragma clang loop unroll(disable)
    for (int i=0;i<4;i++) t = fe_sq(t);
    t = fe_mul(t, z11);
    return t;
}

inline void fe_to_bytes(Fe f, thread uint8_t* out) {
    f = fe_reduce(f);
    ulong t0 = f.v[0] | (f.v[1] << 51);
    ulong t1 = (f.v[1] >> 13) | (f.v[2] << 38);
    ulong t2 = (f.v[2] >> 26) | (f.v[3] << 25);
    ulong t3 = (f.v[3] >> 39) | (f.v[4] << 12);
    for (int i=0;i<8;i++) out[i]    = uint8_t((t0>>(i*8)) & 0xFF);
    for (int i=0;i<8;i++) out[8+i]  = uint8_t((t1>>(i*8)) & 0xFF);
    for (int i=0;i<8;i++) out[16+i] = uint8_t((t2>>(i*8)) & 0xFF);
    for (int i=0;i<8;i++) out[24+i] = uint8_t((t3>>(i*8)) & 0xFF);
}

inline bool fe_is_negative(Fe a) {
    uint8_t b[32];
    fe_to_bytes(a, b);
    return (b[0] & 1) == 1;
}

// ---------------------------------------------------------------------------
// Extended point: (X, Y, Z, T)
// ---------------------------------------------------------------------------
struct GePoint { Fe x, y, z, t; };
struct GePrecomp { Fe yplusx, yminusx, xy2d; };

inline GePoint ge_neutral() {
    GePoint p; p.x=fe_zero(); p.y=fe_one(); p.z=fe_one(); p.t=fe_zero(); return p;
}

// Precomputed curve constant 2*d
inline Fe fe_d2() {
    Fe r;
    r.v[0]=1859910466990425UL; r.v[1]=932731440258426UL;
    r.v[2]=1072319116312658UL; r.v[3]=1815898335770999UL;
    r.v[4]=633789495995903UL;
    return r;
}

GePoint ge_madd(GePoint p, GePrecomp q) {
    Fe a = fe_mul(fe_sub(p.y, p.x), q.yminusx);
    Fe b = fe_mul(fe_add(p.y, p.x), q.yplusx);
    Fe c = fe_mul(p.t, q.xy2d);
    Fe dd = fe_add(p.z, p.z);
    Fe e = fe_sub(b, a);
    Fe f = fe_sub(dd, c);
    Fe g = fe_add(dd, c);
    Fe h = fe_add(b, a);
    GePoint r; r.x=fe_mul(e,f); r.y=fe_mul(g,h); r.z=fe_mul(f,g); r.t=fe_mul(e,h);
    return r;
}

inline GePrecomp ge_basewin_precomp_load(uint win, uint nibble) {
    GePrecomp q;
    q.yplusx.v[0] = BASEWIN_YPX[win][nibble][0];
    q.yplusx.v[1] = BASEWIN_YPX[win][nibble][1];
    q.yplusx.v[2] = BASEWIN_YPX[win][nibble][2];
    q.yplusx.v[3] = BASEWIN_YPX[win][nibble][3];
    q.yplusx.v[4] = BASEWIN_YPX[win][nibble][4];

    q.yminusx.v[0] = BASEWIN_YMX[win][nibble][0];
    q.yminusx.v[1] = BASEWIN_YMX[win][nibble][1];
    q.yminusx.v[2] = BASEWIN_YMX[win][nibble][2];
    q.yminusx.v[3] = BASEWIN_YMX[win][nibble][3];
    q.yminusx.v[4] = BASEWIN_YMX[win][nibble][4];

    q.xy2d.v[0] = BASEWIN_XY2D[win][nibble][0];
    q.xy2d.v[1] = BASEWIN_XY2D[win][nibble][1];
    q.xy2d.v[2] = BASEWIN_XY2D[win][nibble][2];
    q.xy2d.v[3] = BASEWIN_XY2D[win][nibble][3];
    q.xy2d.v[4] = BASEWIN_XY2D[win][nibble][4];
    return q;
}

// Fixed-base scalar multiplication using a per-window table:
// scalar = sum_{w=0}^{63} nibble_w * 16^w
// result = sum nibble_w * (16^w * B)
GePoint ge_scalar_mult_base_fixed(thread const uint8_t* scalar) {
    GePoint result = ge_neutral();
    #pragma clang loop unroll(disable)
    for (uint win = 0; win < 64; win++) {
        uint8_t byte = scalar[win >> 1];
        uint nibble = ((win & 1u) == 0u)
            ? uint(byte & 0x0Fu)
            : uint((byte >> 4) & 0x0Fu);
        if (nibble == 0u) continue;
        result = ge_madd(result, ge_basewin_precomp_load(win, nibble));
    }
    return result;
}

// Encode point as 32 bytes (y with x sign bit)
void ge_encode(GePoint p, thread uint8_t* out) {
    Fe z_inv = fe_invert(p.z);
    Fe x = fe_mul(p.x, z_inv);
    Fe y = fe_mul(p.y, z_inv);
    x = fe_carry(x);
    fe_to_bytes(y, out);
    if (fe_is_negative(x))
        out[31] |= 0x80;
}

// ---------------------------------------------------------------------------
// SHA-512 (optimized for 32-byte input)
// ---------------------------------------------------------------------------
constant ulong SHA512_K[80] = {
    0x428a2f98d728ae22UL, 0x7137449123ef65cdUL, 0xb5c0fbcfec4d3b2fUL, 0xe9b5dba58189dbbcUL,
    0x3956c25bf348b538UL, 0x59f111f1b605d019UL, 0x923f82a4af194f9bUL, 0xab1c5ed5da6d8118UL,
    0xd807aa98a3030242UL, 0x12835b0145706fbeUL, 0x243185be4ee4b28cUL, 0x550c7dc3d5ffb4e2UL,
    0x72be5d74f27b896fUL, 0x80deb1fe3b1696b1UL, 0x9bdc06a725c71235UL, 0xc19bf174cf692694UL,
    0xe49b69c19ef14ad2UL, 0xefbe4786384f25e3UL, 0x0fc19dc68b8cd5b5UL, 0x240ca1cc77ac9c65UL,
    0x2de92c6f592b0275UL, 0x4a7484aa6ea6e483UL, 0x5cb0a9dcbd41fbd4UL, 0x76f988da831153b5UL,
    0x983e5152ee66dfabUL, 0xa831c66d2db43210UL, 0xb00327c898fb213fUL, 0xbf597fc7beef0ee4UL,
    0xc6e00bf33da88fc2UL, 0xd5a79147930aa725UL, 0x06ca6351e003826fUL, 0x142929670a0e6e70UL,
    0x27b70a8546d22ffcUL, 0x2e1b21385c26c926UL, 0x4d2c6dfc5ac42aedUL, 0x53380d139d95b3dfUL,
    0x650a73548baf63deUL, 0x766a0abb3c77b2a8UL, 0x81c2c92e47edaee6UL, 0x92722c851482353bUL,
    0xa2bfe8a14cf10364UL, 0xa81a664bbc423001UL, 0xc24b8b70d0f89791UL, 0xc76c51a30654be30UL,
    0xd192e819d6ef5218UL, 0xd69906245565a910UL, 0xf40e35855771202aUL, 0x106aa07032bbd1b8UL,
    0x19a4c116b8d2d0c8UL, 0x1e376c085141ab53UL, 0x2748774cdf8eeb99UL, 0x34b0bcb5e19b48a8UL,
    0x391c0cb3c5c95a63UL, 0x4ed8aa4ae3418acbUL, 0x5b9cca4f7763e373UL, 0x682e6ff3d6b2b8a3UL,
    0x748f82ee5defb2fcUL, 0x78a5636f43172f60UL, 0x84c87814a1f0ab72UL, 0x8cc702081a6439ecUL,
    0x90befffa23631e28UL, 0xa4506cebde82bde9UL, 0xbef9a3f7b2c67915UL, 0xc67178f2e372532bUL,
    0xca273eceea26619cUL, 0xd186b8c721c0c207UL, 0xeada7dd6cde0eb1eUL, 0xf57d4f7fee6ed178UL,
    0x06f067aa72176fbaUL, 0x0a637dc5a2c898a6UL, 0x113f9804bef90daeUL, 0x1b710b35131c471bUL,
    0x28db77f523047d84UL, 0x32caab7b40c72493UL, 0x3c9ebe0a15c9bebcUL, 0x431d67c49c100d4cUL,
    0x4cc5d4becb3e42b6UL, 0x597f299cfc657e2aUL, 0x5fcb6fab3ad6faecUL, 0x6c44198c4a475817UL,
};

inline ulong rotr64(ulong x, uint n) { return (x >> n) | (x << (64 - n)); }

inline ulong load_be64(thread const uint8_t* p) {
    return (ulong(p[0])<<56) | (ulong(p[1])<<48) | (ulong(p[2])<<40) | (ulong(p[3])<<32)
         | (ulong(p[4])<<24) | (ulong(p[5])<<16) | (ulong(p[6])<<8)  | ulong(p[7]);
}

// SHA-512 of exactly 32 bytes
void sha512_32(thread const uint8_t* input, thread uint8_t* output) {
    ulong w[80];
    w[0] = load_be64(input);
    w[1] = load_be64(input + 8);
    w[2] = load_be64(input + 16);
    w[3] = load_be64(input + 24);
    w[4] = 0x8000000000000000UL;
    for (int i=5;i<15;i++) w[i] = 0;
    w[15] = 256;

    #pragma clang loop unroll(disable)
    for (int i=16;i<80;i++) {
        ulong s0 = rotr64(w[i-15],1) ^ rotr64(w[i-15],8) ^ (w[i-15]>>7);
        ulong s1 = rotr64(w[i-2],19) ^ rotr64(w[i-2],61) ^ (w[i-2]>>6);
        w[i] = s1 + w[i-7] + s0 + w[i-16];
    }

    ulong a=0x6a09e667f3bcc908UL, b=0xbb67ae8584caa73bUL;
    ulong c=0x3c6ef372fe94f82bUL, d=0xa54ff53a5f1d36f1UL;
    ulong e=0x510e527fade682d1UL, f=0x9b05688c2b3e6c1fUL;
    ulong g=0x1f83d9abfb41bd6bUL, h=0x5be0cd19137e2179UL;

    #pragma clang loop unroll(disable)
    for (int i=0;i<80;i++) {
        ulong S1 = rotr64(e,14) ^ rotr64(e,18) ^ rotr64(e,41);
        ulong ch = (e&f) ^ (~e&g);
        ulong t1 = h + S1 + ch + SHA512_K[i] + w[i];
        ulong S0 = rotr64(a,28) ^ rotr64(a,34) ^ rotr64(a,39);
        ulong maj = (a&b) ^ (a&c) ^ (b&c);
        ulong t2 = S0 + maj;
        h=g; g=f; f=e; e=d+t1; d=c; c=b; b=a; a=t1+t2;
    }

    a += 0x6a09e667f3bcc908UL; b += 0xbb67ae8584caa73bUL;
    c += 0x3c6ef372fe94f82bUL; d += 0xa54ff53a5f1d36f1UL;
    e += 0x510e527fade682d1UL; f += 0x9b05688c2b3e6c1fUL;
    g += 0x1f83d9abfb41bd6bUL; h += 0x5be0cd19137e2179UL;

    ulong hh[8] = {a,b,c,d,e,f,g,h};
    for (int i=0;i<8;i++) {
        for (int j=0;j<8;j++) {
            output[i*8+j] = uint8_t(hh[i] >> (56-j*8));
        }
    }
}

// ---------------------------------------------------------------------------
// Base58 prefix check (GPU-side)
// ---------------------------------------------------------------------------
constant uint8_t B58_ALPHABET[58] = {
    49,50,51,52,53,54,55,56,57, // 1-9
    65,66,67,68,69,70,71,72,74, // A-H,J
    75,76,77,78,80,81,82,83,84, // K-N,P-T
    85,86,87,88,89,90,           // U-Z
    97,98,99,100,101,102,103,104, // a-h
    105,106,107,109,             // i,j,k,m
    110,111,112,113,114,115,116,117, // n-u
    118,119,120,121,122          // v-z
};

// Encode 32 bytes to base58 and check prefix
// Returns true if the encoded string starts with the given prefix
inline int cmp_be32(
    thread const uint8_t* a,
    constant const uint8_t* b
) {
    for (uint i = 0; i < 32; i++) {
        uint8_t av = a[i];
        uint8_t bv = b[i];
        if (av < bv) return -1;
        if (av > bv) return 1;
    }
    return 0;
}

bool base58_check_prefix(
    thread const uint8_t* data,
    constant const uint8_t* prefix,
    uint prefix_len
) {
    if (prefix_len == 0) return true;

    // Fast reject for non-'1' prefixes using first-character numeric range.
    // This avoids full base58 conversion for most candidates.
    if (prefix[0] != 49) {
        // Leading zero bytes encode to leading '1', so they cannot match.
        if (data[0] == 0) return false;

        int digit = b58_ascii_to_digit(prefix[0]);
        if (digit < 0) return false;

        // 44-char encodings are values >= 58^43. For those values, first char
        // must lie in the precomputed range for the target digit.
        if (cmp_be32(data, B58_POW43_BE) >= 0) {
            if (B58_FIRST_VALID[digit] == 0) return false;
            if (cmp_be32(data, B58_FIRST_LOW_BE[digit]) < 0) return false;
            if (cmp_be32(data, B58_FIRST_HIGH_BE[digit]) > 0) return false;
        }
    }

    // Count leading zeros in data
    uint leading_zeros = 0;
    for (uint i = 0; i < 32; i++) {
        if (data[i] == 0) leading_zeros++;
        else break;
    }

    // base58 working buffer (max 44 chars for 32-byte pubkey)
    uint8_t b58[45];
    for (int i = 0; i < 45; i++) b58[i] = 0;
    uint b58_size = 45;

    // Convert base-256 to base-58
    for (uint i = leading_zeros; i < 32; i++) {
        uint carry = data[i];
        for (int j = b58_size - 1; j >= 0; j--) {
            carry += 256u * uint(b58[j]);
            b58[j] = uint8_t(carry % 58);
            carry /= 58;
        }
    }

    // Skip leading zeros in b58
    uint start = 0;
    while (start < b58_size && b58[start] == 0) start++;

    // Check prefix: first check leading '1' characters
    uint out_pos = 0;
    uint b58_pos = start;

    while (out_pos < leading_zeros && out_pos < prefix_len) {
        if (prefix[out_pos] != 49) return false; // '1' = 49
        out_pos++;
    }

    // Check encoded characters
    while (out_pos < prefix_len && b58_pos < b58_size) {
        if (B58_ALPHABET[b58[b58_pos]] != prefix[out_pos]) return false;
        out_pos++;
        b58_pos++;
    }

    return out_pos >= prefix_len;
}

bool base58_check_match(
    thread const uint8_t* data,
    constant const uint8_t* prefix,
    uint prefix_len,
    constant const uint8_t* suffix,
    uint suffix_len
) {
    if (suffix_len == 0) return base58_check_prefix(data, prefix, prefix_len);

    // Count leading zeros in data
    uint leading_zeros = 0;
    for (uint i = 0; i < 32; i++) {
        if (data[i] == 0) leading_zeros++;
        else break;
    }

    uint8_t b58[45];
    for (int i = 0; i < 45; i++) b58[i] = 0;
    uint b58_size = 45;

    for (uint i = leading_zeros; i < 32; i++) {
        uint carry = data[i];
        for (int j = b58_size - 1; j >= 0; j--) {
            carry += 256u * uint(b58[j]);
            b58[j] = uint8_t(carry % 58);
            carry /= 58;
        }
    }

    uint start = 0;
    while (start < b58_size && b58[start] == 0) start++;

    uint encoded_len = leading_zeros + (b58_size - start);
    if (prefix_len > encoded_len || suffix_len > encoded_len) return false;

    uint out_pos = 0;
    uint b58_pos = start;

    while (out_pos < leading_zeros && out_pos < prefix_len) {
        if (prefix[out_pos] != 49) return false;
        out_pos++;
    }

    while (out_pos < prefix_len && b58_pos < b58_size) {
        if (B58_ALPHABET[b58[b58_pos]] != prefix[out_pos]) return false;
        out_pos++;
        b58_pos++;
    }
    if (out_pos < prefix_len) return false;

    for (uint s = 0; s < suffix_len; s++) {
        uint encoded_pos = encoded_len - suffix_len + s;
        uint8_t actual;
        if (encoded_pos < leading_zeros) {
            actual = 49;
        } else {
            actual = B58_ALPHABET[b58[start + (encoded_pos - leading_zeros)]];
        }
        if (actual != suffix[s]) return false;
    }

    return true;
}

// =============================================================================
// Phase 2 Kernel: vanity_grind
// =============================================================================
// Complete pipeline per GPU thread:
//   Philox -> SHA-512 -> clamp -> scalar_mult -> encode -> prefix_check
// Only matching seeds are written to output buffer.
//
// Buffers:
//   buffer(0): output seeds (matching seeds only) - max_matches * 64 bytes
//   buffer(1): atomic match_count - 1 uint32
//   buffer(2): params - 6 uint32: key_lo, key_hi, ctr_lo, ctr_hi, seeds_per_thread, max_matches
//   buffer(3): prefix string bytes
//   buffer(4): match meta - 2 uint32: prefix_len, suffix_len
//   buffer(5): suffix string bytes
// =============================================================================

kernel void vanity_grind(
    device uint8_t*       output_seeds [[buffer(0)]],
    device atomic_uint*   match_count  [[buffer(1)]],
    constant uint*        params       [[buffer(2)]],
    constant uint8_t*     prefix       [[buffer(3)]],
    constant uint*        prefix_meta  [[buffer(4)]],
    constant uint8_t*     suffix       [[buffer(5)]],
    uint tid       [[thread_position_in_grid]]
) {
    uint key_lo     = params[0];
    uint key_hi     = params[1];
    uint counter_lo = params[2];
    uint counter_hi = params[3];
    uint seeds_per_thread = params[4];
    uint max_matches = params[5];
    uint prefix_len = prefix_meta[0];
    uint suffix_len = prefix_meta[1];
    if (seeds_per_thread == 0) seeds_per_thread = 1;

    uint2 key = uint2(key_lo, key_hi);
    ulong counter_base =
        ((ulong(counter_hi) << 32) | ulong(counter_lo)) +
        (ulong(tid) * ulong(seeds_per_thread));

    // Process multiple seeds per thread to amortize launch cost.
    for (uint work = 0; work < seeds_per_thread; work++) {
        ulong counter_val = counter_base + ulong(work);

        // 1. Generate 32-byte seed via Philox
        uint4 ctr_a = uint4(uint(counter_val & 0xFFFFFFFF), uint(counter_val >> 32), 0u, 0u);
        uint4 ctr_b = uint4(uint(counter_val & 0xFFFFFFFF), uint(counter_val >> 32), 1u, 0u);
        uint4 rand_a = philox4x32_10(ctr_a, key);
        uint4 rand_b = philox4x32_10(ctr_b, key);

        uint8_t seed[32];
        for (int i=0;i<4;i++) {
            uint v = rand_a[i];
            seed[i*4+0] = uint8_t(v&0xFF); seed[i*4+1] = uint8_t((v>>8)&0xFF);
            seed[i*4+2] = uint8_t((v>>16)&0xFF); seed[i*4+3] = uint8_t((v>>24)&0xFF);
        }
        for (int i=0;i<4;i++) {
            uint v = rand_b[i];
            seed[16+i*4+0] = uint8_t(v&0xFF); seed[16+i*4+1] = uint8_t((v>>8)&0xFF);
            seed[16+i*4+2] = uint8_t((v>>16)&0xFF); seed[16+i*4+3] = uint8_t((v>>24)&0xFF);
        }

        // 2. SHA-512(seed)
        uint8_t hash[64];
        sha512_32(seed, hash);

        // 3. Clamp scalar
        uint8_t scalar[32];
        for (int i=0;i<32;i++) scalar[i] = hash[i];
        scalar[0] &= 248;
        scalar[31] &= 127;
        scalar[31] |= 64;

        // 4. Scalar multiplication (fixed-base table)
        GePoint pubkey_point = ge_scalar_mult_base_fixed(scalar);

        // 5. Encode public key
        uint8_t pubkey[32];
        ge_encode(pubkey_point, pubkey);

        // 6. Check prefix/suffix
        if (!base58_check_match(pubkey, prefix, prefix_len, suffix, suffix_len))
            continue;

        // 7. Write matching seed + pubkey to output (64 bytes per match)
        uint idx = atomic_fetch_add_explicit(match_count, 1, memory_order_relaxed);
        if (idx >= max_matches) return;

        uint offset = idx * 64;
        for (int i=0;i<32;i++)
            output_seeds[offset + i] = seed[i];
        for (int i=0;i<32;i++)
            output_seeds[offset + 32 + i] = pubkey[i];
    }
}
