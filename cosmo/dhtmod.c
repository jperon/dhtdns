/*
 * dhtmod.c — Lua 5.5 C module for the dhtdns APE POC.
 *
 * Exposes the primitives needed by lib/crypto.moon, lib/wire.moon and
 * lib/transport.moon, built only against Cosmopolitan libc (no Nix runtime
 * dependency, no external crypto library).
 *
 * Design notes / deviations from the Monocypher-based dhtdns:
 *
 *  - BLAKE2b: Cosmopolitan only ships unkeyed BLAKE2b-256. We therefore
 *    embed a self-contained BLAKE2b (RFC 7693) supporting 1..64 byte
 *    digests AND the keyed/PRF mode. Validated against Python hashlib.
 *
 *  - AEAD: dhtdns uses Monocypher's crypto_aead_lock, i.e. XChaCha20-
 *    Poly1305 with a 24-byte nonce (draft-irtf-cfrg-xchacha). Everything
 *    is implemented here from RFC 8439: HChaCha20 derives a subkey from
 *    nonce[0..16], then ChaCha20-Poly1305 runs with the 12-byte nonce
 *    0x00000000 || nonce[16..24]. Wire-compatible with Monocypher.
 */
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <lauxlib.h>
#include <lua.h>
#include <lualib.h>
#include <netinet/in.h>
#include <net/if.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/random.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#if defined(__APPLE__)
#include <ifaddrs.h>
#endif

/* ------------------------------------------------------------------ */
/* BLAKE2b (RFC 7693), self-contained                                  */
/* ------------------------------------------------------------------ */

#define B2B_BLOCK 128
#define B2B_OUTMAX 64

static const uint64_t b2b_IV[8] = {
    0x6a09e667f3bcc908ULL, 0xbb67ae8584caa73bULL, 0x3c6ef372fe94f82bULL,
    0xa54ff53a5f1d36f1ULL, 0x510e527fade682d1ULL, 0x9b05688c2b3e6c1fULL,
    0x1f83d9abfb41bd6bULL, 0x5be0cd19137e2179ULL};

static const uint8_t b2b_sigma[12][16] = {
    {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15},
    {14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3},
    {11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4},
    {7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8},
    {9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13},
    {2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9},
    {12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11},
    {13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10},
    {6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5},
    {10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0},
    {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15},
    {14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3}};

typedef struct {
  uint64_t h[8];
  uint64_t t[2];
  uint8_t buf[B2B_BLOCK];
  size_t buflen;
  size_t outlen;
} b2b_ctx;

static inline uint64_t b2b_rotr64(uint64_t x, unsigned n) {
  return (x >> n) | (x << (64 - n));
}

static void b2b_compress(b2b_ctx *S, const uint8_t block[B2B_BLOCK], int last) {
  uint64_t m[16], v[16];
  for (int i = 0; i < 16; i++) {
    uint64_t w = 0;
    for (int j = 0; j < 8; j++) w |= (uint64_t)block[i * 8 + j] << (8 * j);
    m[i] = w;
  }
  for (int i = 0; i < 8; i++) {
    v[i] = S->h[i];
    v[i + 8] = b2b_IV[i];
  }
  v[12] ^= S->t[0];
  v[13] ^= S->t[1];
  if (last) v[14] = ~v[14];

#define B2B_G(a, b, c, d, x, y)          \
  do {                                   \
    v[a] = v[a] + v[b] + (x);            \
    v[d] = b2b_rotr64(v[d] ^ v[a], 32);  \
    v[c] = v[c] + v[d];                  \
    v[b] = b2b_rotr64(v[b] ^ v[c], 24);  \
    v[a] = v[a] + v[b] + (y);            \
    v[d] = b2b_rotr64(v[d] ^ v[a], 16);  \
    v[c] = v[c] + v[d];                  \
    v[b] = b2b_rotr64(v[b] ^ v[c], 63);  \
  } while (0)

  for (int r = 0; r < 12; r++) {
    const uint8_t *s = b2b_sigma[r];
    B2B_G(0, 4, 8, 12, m[s[0]], m[s[1]]);
    B2B_G(1, 5, 9, 13, m[s[2]], m[s[3]]);
    B2B_G(2, 6, 10, 14, m[s[4]], m[s[5]]);
    B2B_G(3, 7, 11, 15, m[s[6]], m[s[7]]);
    B2B_G(0, 5, 10, 15, m[s[8]], m[s[9]]);
    B2B_G(1, 6, 11, 12, m[s[10]], m[s[11]]);
    B2B_G(2, 7, 8, 13, m[s[12]], m[s[13]]);
    B2B_G(3, 4, 9, 14, m[s[14]], m[s[15]]);
  }
#undef B2B_G

  for (int i = 0; i < 8; i++) S->h[i] ^= v[i] ^ v[i + 8];
}

static void b2b_init(b2b_ctx *S, size_t outlen, const uint8_t *key,
                     size_t keylen) {
  for (int i = 0; i < 8; i++) S->h[i] = b2b_IV[i];
  S->h[0] ^= 0x01010000ULL ^ ((uint64_t)keylen << 8) ^ (uint64_t)outlen;
  S->t[0] = S->t[1] = 0;
  S->buflen = 0;
  S->outlen = outlen;
  if (keylen > 0) {
    memset(S->buf, 0, B2B_BLOCK);
    memcpy(S->buf, key, keylen);
    S->buflen = B2B_BLOCK;
  }
}

static void b2b_increment(b2b_ctx *S, uint64_t inc) {
  S->t[0] += inc;
  S->t[1] += (S->t[0] < inc);
}

static void b2b_update(b2b_ctx *S, const uint8_t *in, size_t inlen) {
  if (inlen == 0) return;
  size_t left = S->buflen;
  size_t fill = B2B_BLOCK - left;
  if (inlen > fill) {
    S->buflen = 0;
    memcpy(S->buf + left, in, fill);
    b2b_increment(S, B2B_BLOCK);
    b2b_compress(S, S->buf, 0);
    in += fill;
    inlen -= fill;
    while (inlen > B2B_BLOCK) {
      b2b_increment(S, B2B_BLOCK);
      b2b_compress(S, in, 0);
      in += B2B_BLOCK;
      inlen -= B2B_BLOCK;
    }
  }
  memcpy(S->buf + S->buflen, in, inlen);
  S->buflen += inlen;
}

static void b2b_final(b2b_ctx *S, uint8_t *out) {
  b2b_increment(S, S->buflen);
  memset(S->buf + S->buflen, 0, B2B_BLOCK - S->buflen);
  b2b_compress(S, S->buf, 1);
  uint8_t full[64];
  for (int i = 0; i < 8; i++)
    for (int j = 0; j < 8; j++) full[i * 8 + j] = (uint8_t)(S->h[i] >> (8 * j));
  memcpy(out, full, S->outlen);
  memset(full, 0, sizeof(full));
}

static int b2b_hash(uint8_t *out, size_t outlen, const uint8_t *key,
                    size_t keylen, const uint8_t *msg, size_t msglen) {
  if (outlen == 0 || outlen > B2B_OUTMAX) return -1;
  if (keylen > 64) return -1;
  b2b_ctx S;
  b2b_init(&S, outlen, key, keylen);
  b2b_update(&S, msg, msglen);
  b2b_final(&S, out);
  memset(&S, 0, sizeof(S));
  return 0;
}

/* ------------------------------------------------------------------ */
/* ChaCha20 (RFC 8439), Poly1305 (RFC 8439) and XChaCha20-Poly1305     */
/* ------------------------------------------------------------------ */

static inline uint32_t rotl32(uint32_t x, int n) {
  return (x << n) | (x >> (32 - n));
}

static inline uint32_t load32_le(const uint8_t *p) {
  return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 |
         (uint32_t)p[3] << 24;
}

static inline void store32_le(uint8_t *p, uint32_t v) {
  p[0] = (uint8_t)v;
  p[1] = (uint8_t)(v >> 8);
  p[2] = (uint8_t)(v >> 16);
  p[3] = (uint8_t)(v >> 24);
}

/* 20 ChaCha rounds: 10 column rounds interleaved with 10 diagonal rounds. */
static void chacha20_permute(uint32_t x[16]) {
#define QR(a, b, c, d)                     \
  do {                                     \
    x[a] += x[b]; x[d] ^= x[a]; x[d] = rotl32(x[d], 16); \
    x[c] += x[d]; x[b] ^= x[c]; x[b] = rotl32(x[b], 12); \
    x[a] += x[b]; x[d] ^= x[a]; x[d] = rotl32(x[d], 8);  \
    x[c] += x[d]; x[b] ^= x[c]; x[b] = rotl32(x[b], 7);  \
  } while (0)
  for (int i = 0; i < 10; i++) {
    QR(0, 4, 8, 12);  QR(1, 5, 9, 13);  QR(2, 6, 10, 14);  QR(3, 7, 11, 15);
    QR(0, 5, 10, 15); QR(1, 6, 11, 12); QR(2, 7, 8, 13);   QR(3, 4, 9, 14);
  }
#undef QR
}

static void chacha20_state(uint32_t x[16], const uint8_t key[32],
                           uint32_t counter, const uint8_t nonce12[12]) {
  static const char *sigma = "expand 32-byte k";
  const uint8_t *s = (const uint8_t *)sigma;
  x[0] = load32_le(s);
  x[1] = load32_le(s + 4);
  x[2] = load32_le(s + 8);
  x[3] = load32_le(s + 12);
  for (int i = 0; i < 8; i++) x[4 + i] = load32_le(key + i * 4);
  x[12] = counter;
  for (int i = 0; i < 3; i++) x[13 + i] = load32_le(nonce12 + i * 4);
}

static void hchacha20(const uint8_t key[32], const uint8_t nonce16[16],
                      uint8_t out[32]) {
  uint32_t x[16];
  static const char *sigma = "expand 32-byte k";
  const uint8_t *s = (const uint8_t *)sigma;
  for (int i = 0; i < 4; i++) x[i] = load32_le(s + i * 4);
  for (int i = 0; i < 8; i++) x[4 + i] = load32_le(key + i * 4);
  for (int i = 0; i < 4; i++) x[12 + i] = load32_le(nonce16 + i * 4);
  chacha20_permute(x);
  uint32_t o[8] = {x[0], x[1], x[2], x[3], x[12], x[13], x[14], x[15]};
  for (int i = 0; i < 8; i++) store32_le(out + i * 4, o[i]);
}

static void chacha20_block(const uint8_t key[32], uint32_t counter,
                           const uint8_t nonce12[12], uint8_t out[64]) {
  uint32_t x[16], w[16];
  chacha20_state(x, key, counter, nonce12);
  memcpy(w, x, sizeof(w));
  chacha20_permute(w);
  for (int i = 0; i < 16; i++) store32_le(out + i * 4, x[i] + w[i]);
}

static void chacha20_xor(const uint8_t key[32], uint32_t counter,
                         const uint8_t nonce12[12], const uint8_t *in,
                         uint8_t *out, size_t len) {
  uint8_t block[64];
  size_t i = 0;
  while (i < len) {
    chacha20_block(key, counter++, nonce12, block);
    size_t n = len - i < 64 ? len - i : (size_t)64;
    for (size_t j = 0; j < n; j++) out[i + j] = in[i + j] ^ block[j];
    i += n;
  }
  memset(block, 0, sizeof(block));
}

/* Poly1305, 26-bit limb implementation (poly1305-donna-32). */
#define POLY_MASK 0x3ffffff

typedef struct {
  uint32_t r[5];
  uint32_t h[5];
  uint32_t pad[4];
  uint8_t buf[16];
  size_t leftover;
} poly1305_ctx;

static void poly1305_init(poly1305_ctx *ctx, const uint8_t key[32]) {
  ctx->r[0] = load32_le(key + 0) & 0x3ffffff;
  ctx->r[1] = (load32_le(key + 3) >> 2) & 0x3ffff03;
  ctx->r[2] = (load32_le(key + 6) >> 4) & 0x3ffc0ff;
  ctx->r[3] = (load32_le(key + 9) >> 6) & 0x3f03fff;
  ctx->r[4] = (load32_le(key + 12) >> 8) & 0x00fffff;
  ctx->pad[0] = load32_le(key + 16);
  ctx->pad[1] = load32_le(key + 20);
  ctx->pad[2] = load32_le(key + 24);
  ctx->pad[3] = load32_le(key + 28);
  memset(ctx->h, 0, sizeof(ctx->h));
  ctx->leftover = 0;
}

static void poly1305_blocks(poly1305_ctx *ctx, const uint8_t *m, size_t bytes,
                            uint32_t hibit) {
  uint32_t r0 = ctx->r[0], r1 = ctx->r[1], r2 = ctx->r[2], r3 = ctx->r[3],
           r4 = ctx->r[4];
  uint32_t s1 = r1 * 5, s2 = r2 * 5, s3 = r3 * 5, s4 = r4 * 5;
  uint32_t h0 = ctx->h[0], h1 = ctx->h[1], h2 = ctx->h[2], h3 = ctx->h[3],
           h4 = ctx->h[4];
  while (bytes >= 16) {
    h0 += load32_le(m + 0) & POLY_MASK;
    h1 += (load32_le(m + 3) >> 2) & POLY_MASK;
    h2 += (load32_le(m + 6) >> 4) & POLY_MASK;
    h3 += (load32_le(m + 9) >> 6) & POLY_MASK;
    h4 += (load32_le(m + 12) >> 8) | hibit;
    uint64_t d0 = (uint64_t)h0 * r0 + (uint64_t)h1 * s4 + (uint64_t)h2 * s3 +
                  (uint64_t)h3 * s2 + (uint64_t)h4 * s1;
    uint64_t d1 = (uint64_t)h0 * r1 + (uint64_t)h1 * r0 + (uint64_t)h2 * s4 +
                  (uint64_t)h3 * s3 + (uint64_t)h4 * s2;
    uint64_t d2 = (uint64_t)h0 * r2 + (uint64_t)h1 * r1 + (uint64_t)h2 * r0 +
                  (uint64_t)h3 * s4 + (uint64_t)h4 * s3;
    uint64_t d3 = (uint64_t)h0 * r3 + (uint64_t)h1 * r2 + (uint64_t)h2 * r1 +
                  (uint64_t)h3 * r0 + (uint64_t)h4 * s4;
    uint64_t d4 = (uint64_t)h0 * r4 + (uint64_t)h1 * r3 + (uint64_t)h2 * r2 +
                  (uint64_t)h3 * r1 + (uint64_t)h4 * r0;
    uint32_t c;
    c = (uint32_t)(d0 >> 26); h0 = (uint32_t)d0 & POLY_MASK; d1 += c;
    c = (uint32_t)(d1 >> 26); h1 = (uint32_t)d1 & POLY_MASK; d2 += c;
    c = (uint32_t)(d2 >> 26); h2 = (uint32_t)d2 & POLY_MASK; d3 += c;
    c = (uint32_t)(d3 >> 26); h3 = (uint32_t)d3 & POLY_MASK; d4 += c;
    c = (uint32_t)(d4 >> 26); h4 = (uint32_t)d4 & POLY_MASK; h0 += c * 5;
    c = h0 >> 26; h0 &= POLY_MASK; h1 += c;
    m += 16;
    bytes -= 16;
  }
  ctx->h[0] = h0;
  ctx->h[1] = h1;
  ctx->h[2] = h2;
  ctx->h[3] = h3;
  ctx->h[4] = h4;
}

static void poly1305_update(poly1305_ctx *ctx, const uint8_t *m, size_t bytes) {
  if (ctx->leftover) {
    size_t want = 16 - ctx->leftover;
    if (bytes < want) {
      memcpy(ctx->buf + ctx->leftover, m, bytes);
      ctx->leftover += bytes;
      return;
    }
    memcpy(ctx->buf + ctx->leftover, m, want);
    poly1305_blocks(ctx, ctx->buf, 16, (uint32_t)1 << 24);
    m += want;
    bytes -= want;
    ctx->leftover = 0;
  }
  while (bytes >= 16) {
    poly1305_blocks(ctx, m, 16, (uint32_t)1 << 24);
    m += 16;
    bytes -= 16;
  }
  if (bytes) {
    memcpy(ctx->buf, m, bytes);
    ctx->leftover = bytes;
  }
}

static void poly1305_final(poly1305_ctx *ctx, uint8_t mac[16]) {
  if (ctx->leftover) {
    size_t i = ctx->leftover;
    ctx->buf[i++] = 1;
    while (i < 16) ctx->buf[i++] = 0;
    poly1305_blocks(ctx, ctx->buf, 16, 0);
  }
  uint32_t h0 = ctx->h[0], h1 = ctx->h[1], h2 = ctx->h[2], h3 = ctx->h[3],
           h4 = ctx->h[4], c;
  c = h1 >> 26; h1 &= POLY_MASK; h2 += c;
  c = h2 >> 26; h2 &= POLY_MASK; h3 += c;
  c = h3 >> 26; h3 &= POLY_MASK; h4 += c;
  c = h4 >> 26; h4 &= POLY_MASK; h0 += c * 5;
  c = h0 >> 26; h0 &= POLY_MASK; h1 += c;
  uint32_t g0 = h0 + 5; c = g0 >> 26; g0 &= POLY_MASK;
  uint32_t g1 = h1 + c; c = g1 >> 26; g1 &= POLY_MASK;
  uint32_t g2 = h2 + c; c = g2 >> 26; g2 &= POLY_MASK;
  uint32_t g3 = h3 + c; c = g3 >> 26; g3 &= POLY_MASK;
  uint32_t g4 = h4 + c - ((uint32_t)1 << 26);
  uint32_t mask = (g4 >> 31) - 1;
  g0 &= mask; g1 &= mask; g2 &= mask; g3 &= mask; g4 &= mask;
  mask = ~mask;
  h0 = (h0 & mask) | g0;
  h1 = (h1 & mask) | g1;
  h2 = (h2 & mask) | g2;
  h3 = (h3 & mask) | g3;
  h4 = (h4 & mask) | g4;
  h0 = (h0 | (h1 << 26)) & 0xffffffff;
  h1 = ((h1 >> 6) | (h2 << 20)) & 0xffffffff;
  h2 = ((h2 >> 12) | (h3 << 14)) & 0xffffffff;
  h3 = ((h3 >> 18) | (h4 << 8)) & 0xffffffff;
  uint64_t f;
  f = (uint64_t)h0 + ctx->pad[0]; store32_le(mac + 0, (uint32_t)f);
  f = (uint64_t)h1 + ctx->pad[1] + (f >> 32); store32_le(mac + 4, (uint32_t)f);
  f = (uint64_t)h2 + ctx->pad[2] + (f >> 32); store32_le(mac + 8, (uint32_t)f);
  f = (uint64_t)h3 + ctx->pad[3] + (f >> 32); store32_le(mac + 12, (uint32_t)f);
}

static void xchacha_derive(const uint8_t key[32], const uint8_t nonce24[24],
                           uint8_t subkey[32], uint8_t nonce12[12]) {
  hchacha20(key, nonce24, subkey);
  nonce12[0] = nonce12[1] = nonce12[2] = nonce12[3] = 0;
  memcpy(nonce12 + 4, nonce24 + 16, 8);
}

/* ChaCha20-Poly1305 (RFC 8439), 12-byte nonce. */
static void chachapoly_tag(const uint8_t key[32], const uint8_t nonce12[12],
                           const uint8_t *ad, size_t adlen, const uint8_t *ct,
                           size_t ctlen, uint8_t mac[16]) {
  uint8_t polykey[64];
  chacha20_block(key, 0, nonce12, polykey);
  poly1305_ctx p;
  poly1305_init(&p, polykey);
  static const uint8_t zeros[16] = {0};
  poly1305_update(&p, ad, adlen);
  poly1305_update(&p, zeros, (16 - (adlen % 16)) % 16);
  poly1305_update(&p, ct, ctlen);
  poly1305_update(&p, zeros, (16 - (ctlen % 16)) % 16);
  uint8_t lens[16];
  uint64_t a = adlen, c = ctlen;
  for (int i = 0; i < 8; i++) {
    lens[i] = (uint8_t)(a >> (8 * i));
    lens[8 + i] = (uint8_t)(c >> (8 * i));
  }
  poly1305_update(&p, lens, 16);
  poly1305_final(&p, mac);
  memset(polykey, 0, sizeof(polykey));
  memset(&p, 0, sizeof(p));
}

static int aead_encrypt(const uint8_t key[32], const uint8_t nonce24[24],
                        const uint8_t *ad, size_t adlen, const uint8_t *pt,
                        size_t ptlen, uint8_t *ct, uint8_t mac[16]) {
  uint8_t subkey[32], nonce12[12];
  xchacha_derive(key, nonce24, subkey, nonce12);
  chacha20_xor(subkey, 1, nonce12, pt, ct, ptlen);
  chachapoly_tag(subkey, nonce12, ad, adlen, ct, ptlen, mac);
  memset(subkey, 0, sizeof(subkey));
  return 0;
}

static int aead_decrypt(const uint8_t key[32], const uint8_t nonce24[24],
                        const uint8_t *ad, size_t adlen, const uint8_t *ct,
                        size_t ctlen, const uint8_t mac[16], uint8_t *pt) {
  uint8_t subkey[32], nonce12[12], expect[16];
  xchacha_derive(key, nonce24, subkey, nonce12);
  chachapoly_tag(subkey, nonce12, ad, adlen, ct, ctlen, expect);
  uint8_t diff = 0;
  for (int i = 0; i < 16; i++) diff |= (uint8_t)(expect[i] ^ mac[i]);
  memset(expect, 0, sizeof(expect));
  if (diff != 0) {
    memset(subkey, 0, sizeof(subkey));
    return -1;
  }
  chacha20_xor(subkey, 1, nonce12, ct, pt, ctlen);
  memset(subkey, 0, sizeof(subkey));
  return 0;
}

/* ------------------------------------------------------------------ */
/* Lua glue helpers                                                    */
/* ------------------------------------------------------------------ */

static const char *check_lstring(lua_State *L, int idx, size_t *len) {
  return luaL_checklstring(L, idx, len);
}

static int l_blake2b(lua_State *L) {
  size_t mlen;
  const uint8_t *msg = (const uint8_t *)check_lstring(L, 1, &mlen);
  lua_Integer out = luaL_optinteger(L, 2, 32);
  if (out < 1 || out > 64) return luaL_error(L, "blake2b: out_len must be 1..64");
  uint8_t hash[64];
  if (b2b_hash(hash, (size_t)out, NULL, 0, msg, mlen) != 0)
    return luaL_error(L, "blake2b failed");
  lua_pushlstring(L, (const char *)hash, (size_t)out);
  return 1;
}

static int l_blake2b_keyed(lua_State *L) {
  size_t klen, mlen;
  const uint8_t *key = (const uint8_t *)check_lstring(L, 1, &klen);
  const uint8_t *msg = (const uint8_t *)check_lstring(L, 2, &mlen);
  lua_Integer out = luaL_optinteger(L, 3, 32);
  if (out < 1 || out > 64) return luaL_error(L, "blake2b_keyed: out_len 1..64");
  if (klen > 64) return luaL_error(L, "blake2b_keyed: key too long");
  uint8_t hash[64];
  if (b2b_hash(hash, (size_t)out, key, klen, msg, mlen) != 0)
    return luaL_error(L, "blake2b_keyed failed");
  lua_pushlstring(L, (const char *)hash, (size_t)out);
  return 1;
}

static int l_aead_lock(lua_State *L) {
  size_t klen, nlen, alen, plen;
  const uint8_t *key = (const uint8_t *)check_lstring(L, 1, &klen);
  const uint8_t *nonce = (const uint8_t *)check_lstring(L, 2, &nlen);
  const uint8_t *ad = (const uint8_t *)check_lstring(L, 3, &alen);
  const uint8_t *pt = (const uint8_t *)check_lstring(L, 4, &plen);
  luaL_argcheck(L, klen == 32, 1, "key must be 32 bytes");
  luaL_argcheck(L, nlen == 24, 2, "nonce must be 24 bytes");
  uint8_t *ct = plen ? (uint8_t *)malloc(plen) : NULL;
  if (plen && !ct) return luaL_error(L, "oom");
  uint8_t mac[16];
  if (aead_encrypt(key, nonce, ad, alen, pt, plen, ct, mac) != 0) {
    free(ct);
    return luaL_error(L, "aead_lock failed");
  }
  lua_pushlstring(L, (const char *)ct, plen);
  lua_pushlstring(L, (const char *)mac, 16);
  free(ct);
  return 2;
}

static int l_aead_unlock(lua_State *L) {
  size_t klen, nlen, alen, clen, mlen;
  const uint8_t *key = (const uint8_t *)check_lstring(L, 1, &klen);
  const uint8_t *nonce = (const uint8_t *)check_lstring(L, 2, &nlen);
  const uint8_t *ad = (const uint8_t *)check_lstring(L, 3, &alen);
  const uint8_t *ct = (const uint8_t *)check_lstring(L, 4, &clen);
  const uint8_t *mac = (const uint8_t *)check_lstring(L, 5, &mlen);
  luaL_argcheck(L, klen == 32, 1, "key must be 32 bytes");
  luaL_argcheck(L, nlen == 24, 2, "nonce must be 24 bytes");
  luaL_argcheck(L, mlen == 16, 5, "mac must be 16 bytes");
  uint8_t *pt = clen ? (uint8_t *)malloc(clen) : NULL;
  if (clen && !pt) return luaL_error(L, "oom");
  if (aead_decrypt(key, nonce, ad, alen, ct, clen, mac, pt) != 0) {
    free(pt);
    lua_pushnil(L);
    return 1;
  }
  lua_pushlstring(L, (const char *)pt, clen);
  free(pt);
  return 1;
}

static int l_random_bytes(lua_State *L) {
  lua_Integer n = luaL_checkinteger(L, 1);
  if (n < 0) return luaL_error(L, "random_bytes: negative");
  if (n == 0) {
    lua_pushliteral(L, "");
    return 1;
  }
  uint8_t *buf = (uint8_t *)malloc((size_t)n);
  if (!buf) return luaL_error(L, "oom");
  size_t filled = 0;
  while (filled < (size_t)n) {
#if defined(__APPLE__)
    /* macOS: getrandom(2) n'existe pas ; getentropy(2) est limité à 256
     * octets par appel. */
    size_t chunk = (size_t)n - filled;
    if (chunk > 256) chunk = 256;
    if (getentropy(buf + filled, chunk) == 0) {
      filled += chunk;
      continue;
    }
#else
    ssize_t r = getrandom(buf + filled, (size_t)n - filled, 0);
    if (r > 0) {
      filled += (size_t)r;
      continue;
    }
    if (r < 0 && errno == EINTR) continue;
#endif
    /* getrandom n'existe pas avant Linux 3.17 (ENOSYS) : la Kobo Mini
     * tourne en 2.6.35. /dev/urandom est alors la seule source disponible. */
    FILE *f = fopen("/dev/urandom", "rb");
    if (!f) break;
    size_t got = fread(buf + filled, 1, (size_t)n - filled, f);
    fclose(f);
    if (got == 0) break;
    filled += got;
  }
  if (filled < (size_t)n) {
    free(buf);
    return luaL_error(L, "random_bytes: aucune source d'aleas disponible");
  }
  lua_pushlstring(L, (const char *)buf, (size_t)n);
  free(buf);
  return 1;
}

static int l_hex_encode(lua_State *L) {
  size_t len;
  const uint8_t *in = (const uint8_t *)check_lstring(L, 1, &len);
  static const char *hex = "0123456789abcdef";
  luaL_Buffer b;
  char *p = luaL_buffinitsize(L, &b, len * 2);
  for (size_t i = 0; i < len; i++) {
    p[i * 2] = hex[in[i] >> 4];
    p[i * 2 + 1] = hex[in[i] & 15];
  }
  luaL_pushresultsize(&b, len * 2);
  return 1;
}

static int hexval(int c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}

static int l_hex_decode(lua_State *L) {
  size_t len;
  const char *in = check_lstring(L, 1, &len);
  if (len % 2) return luaL_error(L, "hex_decode: odd length");
  luaL_Buffer b;
  char *p = luaL_buffinitsize(L, &b, len / 2);
  for (size_t i = 0; i < len / 2; i++) {
    int hi = hexval((unsigned char)in[i * 2]);
    int lo = hexval((unsigned char)in[i * 2 + 1]);
    if (hi < 0 || lo < 0) return luaL_error(L, "hex_decode: invalid digit");
    p[i] = (char)((hi << 4) | lo);
  }
  luaL_pushresultsize(&b, len / 2);
  return 1;
}

/* ---- sockets ---- */

/* Famille depuis le nom Lua : "inet" -> AF_INET, tout le reste (dont "inet6"
 * et l'absence d'argument) -> AF_INET6. La valeur par défaut est strictement
 * l'ancien comportement : un socket AF_INET6, sans option à poser. */
static int family_from_name(const char *name) {
  if (name && strcmp(name, "inet") == 0) return AF_INET;
  return AF_INET6;
}

/* Famille réelle d'un socket : seule source fiable, valide même avant bind. */
static int socket_family(int fd) {
  struct sockaddr_storage ss;
  socklen_t sl = sizeof(ss);
  if (getsockname(fd, (struct sockaddr *)&ss, &sl) != 0) return -1;
  return ss.ss_family;
}

static int l_socket_udp(lua_State *L) {
  const char *fam = luaL_optstring(L, 1, "inet6");
  int fd = socket(family_from_name(fam), SOCK_DGRAM, 0);
  if (fd < 0) {
    lua_pushnil(L);
    lua_pushstring(L, strerror(errno));
    return 2;
  }
  int one = 1;
  setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
  if (fcntl(fd, F_SETFL, O_NONBLOCK) < 0) {
    close(fd);
    lua_pushnil(L);
    lua_pushstring(L, strerror(errno));
    return 2;
  }
  lua_pushinteger(L, fd);
  return 1;
}

/* Adresse non spécifiée (tous les groupes à zéro) : "::", "0::", "::0",
   "0:0:0:0:0:0:0:0", etc. Sous Cosmo/Windows, inet_pton(AF_INET6, "::", ...)
   échoue alors qu'il faut la traiter comme l'adresse nulle. */
static int ipv6_is_unspecified(const char *s) {
  int seen_colon = 0;
  int double_colon = 0;
  int groups = 0;
  const char *p = s;
  if (*p == ':') {
    if (p[1] != ':') return 0;
    double_colon = 1;
    p += 2;
  }
  while (*p) {
    if (*p == ':') {
      if (seen_colon) return 0;
      seen_colon = 1;
      p++;
      if (*p == ':') {
        if (double_colon) return 0;
        double_colon = 1;
        seen_colon = 0;
        p++;
      }
      continue;
    }
    if (*p != '0') return 0;
    while (*p == '0') p++;
    if (*p && *p != ':') return 0;
    groups++;
    seen_colon = 0;
  }
  if (!double_colon) return groups == 8;
  return groups <= 7;
}

static int parse_ipv6(const char *host, struct in6_addr *out) {
  size_t n = strlen(host);
  char tmp[INET6_ADDRSTRLEN];
  if (n >= 2 && host[0] == '[' && host[n - 1] == ']') {
    host++;
    n -= 2;
  }
  if (n == 0 || n >= sizeof(tmp)) return 0;
  memcpy(tmp, host, n);
  tmp[n] = 0;
  if (ipv6_is_unspecified(tmp)) {
    memset(out, 0, sizeof(*out));
    return 1;
  }
  return inet_pton(AF_INET6, tmp, out) == 1;
}

/* Adresse IPv4 littérale (ex. "127.0.0.1", "0.0.0.0") : renvoyée sous forme
   IPv4-mapped (::ffff:a.b.c.d) pour rester sur un socket AF_INET6. inet_pton
   refuse "0.0.0.0" sous Cosmo/Windows, on la traite donc explicitement. */
static int parse_ipv4(const char *host, struct in6_addr *out) {
  size_t n = strlen(host);
  char tmp[INET_ADDRSTRLEN];
  if (n >= 2 && host[0] == '[' && host[n - 1] == ']') {
    host++;
    n -= 2;
  }
  if (n == 0 || n >= sizeof(tmp)) return 0;
  memcpy(tmp, host, n);
  tmp[n] = 0;
  memset(out, 0, sizeof(*out));
  out->s6_addr[10] = 0xff;
  out->s6_addr[11] = 0xff;
  if (strcmp(tmp, "0.0.0.0") == 0) return 1;
  return inet_pton(AF_INET, tmp, &out->s6_addr[12]) == 1;
}

static int l_bind(lua_State *L) {
  int fd = (int)luaL_checkinteger(L, 1);
  const char *ip = luaL_checkstring(L, 2);
  int port = (int)luaL_checkinteger(L, 3);
  /* opts.v6only (optionnel) : à 1, le socket AF_INET6 reste strictement
     IPv6. Indispensable quand deux sockets partagent le même port, une par
     famille : sans lui, le socket IPv6 double pile capterait le trafic IPv4
     et le bind AF_INET échouerait en EADDRINUSE. */
  int v6only = 0;
  if (lua_gettop(L) >= 4 && !lua_isnil(L, 4)) {
    luaL_checktype(L, 4, LUA_TTABLE);
    lua_getfield(L, 4, "v6only");
    v6only = lua_toboolean(L, -1);
    lua_pop(L, 1);
  }
  int af = socket_family(fd);
  if (af == AF_INET) {
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    /* Sur un socket AF_INET, « :: » n'est pas bindable : l'adresse non
       spécifiée de la famille est 0.0.0.0. */
    const char *target = ip;
    char unspecified[INET_ADDRSTRLEN];
    if (strcmp(ip, "::") == 0) {
      strcpy(unspecified, "0.0.0.0");
      target = unspecified;
    }
    if (inet_pton(AF_INET, target, &addr.sin_addr) != 1)
      return luaL_error(L, "bind: invalid address");
    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
      lua_pushnil(L);
      lua_pushstring(L, strerror(errno));
      return 2;
    }
    lua_pushboolean(L, 1);
    return 1;
  }
  if (af != AF_INET6) return luaL_error(L, "bind: famille de socket inconnue");
  struct sockaddr_in6 addr;
  memset(&addr, 0, sizeof(addr));
  addr.sin6_family = AF_INET6;
  addr.sin6_port = htons((uint16_t)port);
  if (!parse_ipv6(ip, &addr.sin6_addr)) {
    if (!parse_ipv4(ip, &addr.sin6_addr))
      return luaL_error(L, "bind: invalid address");
    /* Windows crée les sockets IPv6 en V6ONLY par défaut, ce qui interdit le
       bind d'une adresse IPv4-mapped ; on repasse en double pile. Un bind
       mapped sous V6ONLY=1 est impossible, d'où le refus explicite. */
    if (v6only)
      return luaL_error(L, "bind: adresse IPv4 avec v6only");
    int off = 0;
    setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &off, sizeof(off));
  } else if (v6only) {
    int on = 1;
    setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &on, sizeof(on));
  }
  if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
    lua_pushnil(L);
    lua_pushstring(L, strerror(errno));
    return 2;
  }
  lua_pushboolean(L, 1);
  return 1;
}

/* Forme texte d'une adresse de socket, selon sa famille : "[ipv6]:port" pour
 * AF_INET6 (les DHT comparent les adresses en texte), "ipv4:port" sans
 * crochets pour AF_INET. */
static int format_sockaddr(const struct sockaddr *sa, char *out,
                            size_t outlen) {
  char host[INET6_ADDRSTRLEN];
  unsigned port;
  if (sa->sa_family == AF_INET) {
    const struct sockaddr_in *a = (const struct sockaddr_in *)sa;
    if (!inet_ntop(AF_INET, &a->sin_addr, host, sizeof(host))) return 0;
    port = (unsigned)ntohs(a->sin_port);
    snprintf(out, outlen, "%s:%u", host, port);
    return 1;
  }
  const struct sockaddr_in6 *a = (const struct sockaddr_in6 *)sa;
  if (!inet_ntop(AF_INET6, &a->sin6_addr, host, sizeof(host))) return 0;
  port = (unsigned)ntohs(a->sin6_port);
  snprintf(out, outlen, "[%s]:%u", host, port);
  return 1;
}

static int l_recvfrom(lua_State *L) {
  int fd = (int)luaL_checkinteger(L, 1);
  uint8_t buf[65536];
  struct sockaddr_storage src;
  socklen_t slen = sizeof(src);
  ssize_t n = recvfrom(fd, buf, sizeof(buf), 0, (struct sockaddr *)&src, &slen);
  if (n < 0) {
    lua_pushnil(L);
    return 1;
  }
  char endpoint[INET6_ADDRSTRLEN + 16];
  if (!format_sockaddr((struct sockaddr *)&src, endpoint,
                       sizeof(endpoint))) {
    lua_pushnil(L);
    return 1;
  }
  lua_pushlstring(L, (const char *)buf, (size_t)n);
  lua_pushstring(L, endpoint);
  return 2;
}

static int l_sendto(lua_State *L) {
  int fd = (int)luaL_checkinteger(L, 1);
  size_t len;
  const char *data = luaL_checklstring(L, 2, &len);
  const char *ip = luaL_checkstring(L, 3);
  int port = (int)luaL_checkinteger(L, 4);
  /* Portée (scope_id) optionnelle, 5e argument : indispensable pour une
     adresse link-local multicast (ff02::/16), sinon sendto rend ENOKEY
     (« Required key not available ») sur Linux. */
  int scope_id = 0;
  if (lua_gettop(L) >= 5 && !lua_isnil(L, 5))
    scope_id = (int)luaL_checkinteger(L, 5);
  int af = socket_family(fd);
  if (af == AF_INET) {
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    if (inet_pton(AF_INET, ip, &addr.sin_addr) != 1)
      return luaL_error(L, "sendto: adresse IPv6 sur socket IPv4");
    ssize_t n =
        sendto(fd, data, len, 0, (struct sockaddr *)&addr, sizeof(addr));
    if (n < 0) {
      lua_pushnil(L);
      lua_pushstring(L, strerror(errno));
      return 2;
    }
    lua_pushinteger(L, (lua_Integer)n);
    return 1;
  }
  if (af != AF_INET6) return luaL_error(L, "sendto: famille de socket inconnue");
  struct sockaddr_in6 addr;
  memset(&addr, 0, sizeof(addr));
  addr.sin6_family = AF_INET6;
  addr.sin6_port = htons((uint16_t)port);
  if (!parse_ipv6(ip, &addr.sin6_addr) &&
      !parse_ipv4(ip, &addr.sin6_addr))
    return luaL_error(L, "sendto: invalid address");
  addr.sin6_scope_id = (uint32_t)scope_id;
  ssize_t n = sendto(fd, data, len, 0, (struct sockaddr *)&addr, sizeof(addr));
  if (n < 0) {
    lua_pushnil(L);
    lua_pushstring(L, strerror(errno));
    return 2;
  }
  lua_pushinteger(L, (lua_Integer)n);
  return 1;
}

static int l_poll(lua_State *L) {
  luaL_checktype(L, 1, LUA_TTABLE);
  int timeout = (int)luaL_optinteger(L, 2, -1);
  int n = (int)luaL_len(L, 1);
  if (n < 0) n = 0;
  struct pollfd *pfds = n ? (struct pollfd *)calloc((size_t)n, sizeof(*pfds))
                          : NULL;
  if (n && !pfds) return luaL_error(L, "oom");
  for (int i = 0; i < n; i++) {
    lua_rawgeti(L, 1, i + 1);
    pfds[i].fd = (int)luaL_checkinteger(L, -1);
    pfds[i].events = POLLIN;
    lua_pop(L, 1);
  }
  int rc = poll(pfds, (nfds_t)n, timeout);
  if (rc < 0) {
    free(pfds);
    lua_pushnil(L);
    lua_pushstring(L, strerror(errno));
    return 2;
  }
  lua_createtable(L, rc, 0);
  int k = 0;
  for (int i = 0; i < n; i++) {
    if (pfds[i].revents & (POLLIN | POLLERR | POLLHUP)) {
      lua_pushinteger(L, pfds[i].fd);
      lua_rawseti(L, -2, ++k);
    }
  }
  free(pfds);
  return 1;
}

static int l_local_addr(lua_State *L) {
  int fd = (int)luaL_checkinteger(L, 1);
  struct sockaddr_storage addr;
  socklen_t len = sizeof(addr);
  char endpoint[INET6_ADDRSTRLEN + 16];
  if (getsockname(fd, (struct sockaddr *)&addr, &len) != 0 ||
      !format_sockaddr((struct sockaddr *)&addr, endpoint,
                       sizeof(endpoint))) {
    lua_pushnil(L);
    return 1;
  }
  lua_pushstring(L, endpoint);
  return 1;
}

/* Adresse source locale vers un pair : ouvre un socket de la famille donnée,
 * connect() (UDP : aucun octet émis, la route suffit), getsockname, ferme.
 * Sert à découvrir l'adresse locale d'un groupe « inet » sans lire
 * /proc, qui n'a pas d'équivalent IPv4 portable. */
static int l_local_addr_for(lua_State *L) {
  const char *fam = luaL_checkstring(L, 1);
  const char *ip = luaL_checkstring(L, 2);
  int port = (int)luaL_checkinteger(L, 3);
  int af = family_from_name(fam);
  int fd = socket(af, SOCK_DGRAM, 0);
  if (fd < 0) {
    lua_pushnil(L);
    lua_pushstring(L, strerror(errno));
    return 2;
  }
  struct sockaddr_storage peer;
  memset(&peer, 0, sizeof(peer));
  socklen_t plen;
  if (af == AF_INET) {
    struct sockaddr_in *a = (struct sockaddr_in *)&peer;
    a->sin_family = AF_INET;
    a->sin_port = htons((uint16_t)port);
    if (inet_pton(AF_INET, ip, &a->sin_addr) != 1) {
      close(fd);
      return luaL_error(L, "local_addr_for: adresse IPv4 invalide");
    }
    plen = sizeof(*a);
  } else {
    struct sockaddr_in6 *a = (struct sockaddr_in6 *)&peer;
    a->sin6_family = AF_INET6;
    a->sin6_port = htons((uint16_t)port);
    if (!parse_ipv6(ip, &a->sin6_addr) &&
        !parse_ipv4(ip, &a->sin6_addr)) {
      close(fd);
      return luaL_error(L, "local_addr_for: adresse invalide");
    }
    plen = sizeof(*a);
  }
  if (connect(fd, (struct sockaddr *)&peer, plen) != 0) {
    int err = errno;
    close(fd);
    lua_pushnil(L);
    lua_pushstring(L, strerror(err));
    return 2;
  }
  struct sockaddr_storage local;
  socklen_t llen = sizeof(local);
  char endpoint[INET6_ADDRSTRLEN + 16];
  int ok = getsockname(fd, (struct sockaddr *)&local, &llen) == 0 &&
           format_sockaddr((struct sockaddr *)&local, endpoint,
                           sizeof(endpoint));
  close(fd);
  if (!ok) {
    lua_pushnil(L);
    lua_pushstring(L, "local_addr_for: getsockname a échoué");
    return 2;
  }
  lua_pushstring(L, endpoint);
  return 1;
}

static int l_now(lua_State *L) {
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
    lua_pushnil(L);
    return 1;
  }
  lua_pushnumber(L, (lua_Number)ts.tv_sec + (lua_Number)ts.tv_nsec / 1e9);
  return 1;
}

static int l_close(lua_State *L) {
  int fd = (int)luaL_checkinteger(L, 1);
  lua_pushboolean(L, close(fd) == 0);
  return 1;
}

/* ---- address conversion (af: 10 = IPv6, 2 = IPv4) ---- */

static int family_from_af(int af) {
  if (af == 10) return AF_INET6;
  if (af == 2) return AF_INET;
  return af;
}

static int l_inet_pton(lua_State *L) {
  int af = (int)luaL_checkinteger(L, 1);
  const char *text = luaL_checkstring(L, 2);
  int fam = family_from_af(af);
  if (fam != AF_INET && fam != AF_INET6)
    return luaL_error(L, "inet_pton: unsupported af");
  uint8_t buf[16];
  if (inet_pton(fam, text, buf) != 1) {
    lua_pushnil(L);
    return 1;
  }
  lua_pushlstring(L, (const char *)buf, fam == AF_INET6 ? 16 : 4);
  return 1;
}

static int l_inet_ntop(lua_State *L) {
  int af = (int)luaL_checkinteger(L, 1);
  size_t len;
  const uint8_t *bin = (const uint8_t *)check_lstring(L, 2, &len);
  int fam = family_from_af(af);
  size_t need = fam == AF_INET6 ? 16 : (fam == AF_INET ? 4 : 0);
  if (need == 0) return luaL_error(L, "inet_ntop: unsupported af");
  if (len != need) {
    lua_pushnil(L);
    return 1;
  }
  char out[INET6_ADDRSTRLEN];
  if (!inet_ntop(fam, bin, out, sizeof(out))) {
    lua_pushnil(L);
    return 1;
  }
  lua_pushstring(L, out);
  return 1;
}

/* ---- filesystem ---- */

static int l_access(lua_State *L) {
  const char *path = luaL_checkstring(L, 1);
  int mode = (int)luaL_optinteger(L, 2, F_OK);
  if (access(path, mode) == 0) {
    lua_pushinteger(L, 0);
    return 1;
  }
  lua_pushnil(L);
  lua_pushinteger(L, errno);
  return 2;
}

static int l_mkdir(lua_State *L) {
  const char *path = luaL_checkstring(L, 1);
  unsigned int mode = (unsigned int)luaL_optinteger(L, 2, 0755);
  if (mkdir(path, (mode_t)mode) == 0) {
    lua_pushinteger(L, 0);
    return 1;
  }
  lua_pushnil(L);
  lua_pushinteger(L, errno);
  return 2;
}

static int l_gethostname(lua_State *L) {
  char buf[256];
  if (gethostname(buf, sizeof(buf)) != 0) {
    lua_pushliteral(L, "");
    return 1;
  }
  buf[sizeof(buf) - 1] = 0;
  lua_pushstring(L, buf);
  return 1;
}

/* Test hooks: expose HChaCha20 + raw ChaCha20-Poly1305 so the selftest can
 * verify against published vectors. */
static int l_hchacha20(lua_State *L) {
  size_t klen, nlen;
  const uint8_t *key = (const uint8_t *)check_lstring(L, 1, &klen);
  const uint8_t *nonce = (const uint8_t *)check_lstring(L, 2, &nlen);
  luaL_argcheck(L, klen == 32, 1, "key 32");
  luaL_argcheck(L, nlen == 16, 2, "nonce 16");
  uint8_t out[32];
  hchacha20(key, nonce, out);
  lua_pushlstring(L, (const char *)out, 32);
  return 1;
}

/* Test hook: raw ChaCha20 keystream (RFC 8439), 12-byte nonce. */
static int l_chacha20(lua_State *L) {
  size_t klen, nlen, dlen;
  const uint8_t *key = (const uint8_t *)check_lstring(L, 1, &klen);
  uint32_t counter = (uint32_t)luaL_checkinteger(L, 2);
  const uint8_t *nonce = (const uint8_t *)check_lstring(L, 3, &nlen);
  const uint8_t *data = (const uint8_t *)check_lstring(L, 4, &dlen);
  luaL_argcheck(L, klen == 32, 1, "key 32");
  luaL_argcheck(L, nlen == 12, 3, "nonce 12");
  uint8_t *out = dlen ? (uint8_t *)malloc(dlen) : NULL;
  if (dlen && !out) return luaL_error(L, "oom");
  chacha20_xor(key, counter, nonce, data, out, dlen);
  lua_pushlstring(L, (const char *)out, dlen);
  free(out);
  return 1;
}

/* Test hook: raw Poly1305 MAC (RFC 8439). */
static int l_poly1305(lua_State *L) {
  size_t klen, mlen;
  const uint8_t *key = (const uint8_t *)check_lstring(L, 1, &klen);
  const uint8_t *msg = (const uint8_t *)check_lstring(L, 2, &mlen);
  luaL_argcheck(L, klen == 32, 1, "key 32");
  poly1305_ctx p;
  uint8_t mac[16];
  poly1305_init(&p, key);
  poly1305_update(&p, msg, mlen);
  poly1305_final(&p, mac);
  memset(&p, 0, sizeof(p));
  lua_pushlstring(L, (const char *)mac, 16);
  return 1;
}

/* ---- multicast / broadcast (découverte locale) ---- */

/* SO_BROADCAST : autorise l'envoi vers 255.255.255.255 (IPv4). */
static int l_set_broadcast(lua_State *L) {
  int fd = (int)luaL_checkinteger(L, 1);
  int on = 1;
  if (setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, sizeof(on)) != 0) {
    lua_pushnil(L);
    lua_pushstring(L, strerror(errno));
    return 2;
  }
  lua_pushboolean(L, 1);
  return 1;
}

/* IP_ADD_MEMBERSHIP (IPv4) : joint le groupe multicast sur l'interface
 * donnée (if_index, 0 = défaut). */
static int l_join_multicast4(lua_State *L) {
  int fd = (int)luaL_checkinteger(L, 1);
  const char *group = luaL_checkstring(L, 2);
  int if_index = (int)luaL_optinteger(L, 3, 0);
  struct ip_mreq mreq;
  memset(&mreq, 0, sizeof(mreq));
  if (inet_pton(AF_INET, group, &mreq.imr_multiaddr) != 1)
    return luaL_error(L, "join_multicast4: adresse multicast invalide");
  if (if_index > 0)
    mreq.imr_interface.s_addr = htonl(if_index);
  if (setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, sizeof(mreq)) != 0) {
    lua_pushnil(L);
    lua_pushstring(L, strerror(errno));
    return 2;
  }
  lua_pushboolean(L, 1);
  return 1;
}

/* IPV6_JOIN_GROUP (IPv6) : joint le groupe multicast link-local sur
 * l'interface donnée (if_index). */
static int l_join_multicast6(lua_State *L) {
  int fd = (int)luaL_checkinteger(L, 1);
  const char *group = luaL_checkstring(L, 2);
  int if_index = (int)luaL_optinteger(L, 3, 0);
  struct ipv6_mreq mreq;
  memset(&mreq, 0, sizeof(mreq));
  if (inet_pton(AF_INET6, group, &mreq.ipv6mr_multiaddr) != 1)
    return luaL_error(L, "join_multicast6: adresse multicast invalide");
  mreq.ipv6mr_interface = (unsigned)if_index;
  if (setsockopt(fd, IPPROTO_IPV6, IPV6_JOIN_GROUP, &mreq, sizeof(mreq)) != 0) {
    lua_pushnil(L);
    lua_pushstring(L, strerror(errno));
    return 2;
  }
  lua_pushboolean(L, 1);
  return 1;
}

/* IP_MULTICAST_TTL / IPV6_MULTICAST_HOPS : limite la portée du multicast.
 * 1 = link-local uniquement (jamais routé au-delà du segment). */
static int l_set_multicast_ttl(lua_State *L) {
  int fd = (int)luaL_checkinteger(L, 1);
  int ttl = (int)luaL_checkinteger(L, 2);
  int af = socket_family(fd);
  if (af == AF_INET) {
    if (setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, sizeof(ttl)) != 0) {
      lua_pushnil(L);
      lua_pushstring(L, strerror(errno));
      return 2;
    }
  } else if (af == AF_INET6) {
    if (setsockopt(fd, IPPROTO_IPV6, IPV6_MULTICAST_HOPS, &ttl, sizeof(ttl)) != 0) {
      lua_pushnil(L);
      lua_pushstring(L, strerror(errno));
      return 2;
    }
  } else {
    return luaL_error(L, "set_multicast_ttl: famille de socket inconnue");
  }
  lua_pushboolean(L, 1);
  return 1;
}

/* ---- interface par nom ---- */

/* Numéro d'une interface réseau (0 si introuvable) : portée (scope_id) des
 * adresses link-local multicast ff02::, qui ne sont pas routables sans elle
 * (sendto rend ENOKEY, « Required key not available », sans elle sur Linux).
 * La source privilégiée est le sysfs (`/sys/class/net/<if>/ifindex`) : un
 * simple fichier, disponible sur tous nos binaires (Linux) y compris l'APE
 * Cosmo, dont l'ioctl(SIOCGIFINDEX) n'est pas implémenté. `if_nametoindex`
 * n'existe pas sous Cosmopolitan. Repli : ioctl(SIOCGIFINDEX). */
static int l_if_index(lua_State *L) {
  char name[IFNAMSIZ];
  const char *requested = luaL_optstring(L, 1, NULL);
  if (!requested || !*requested) {
    lua_pushinteger(L, 0);
    return 1;
  }
  strncpy(name, requested, sizeof(name) - 1);
  name[sizeof(name) - 1] = 0;
  /* Un nom d'interface ne peut pas contenir de séparateur de chemin : on
     refuse tout de suite au lieu de lire un autre fichier du sysfs. */
  if (strchr(name, '/') || strchr(name, '\0') != name + strlen(name)) {
    lua_pushinteger(L, 0);
    return 1;
  }
#if defined(__APPLE__)
  lua_pushinteger(L, (lua_Integer)if_nametoindex(name));
  return 1;
#else
  char sysfs_path[128];
  snprintf(sysfs_path, sizeof(sysfs_path), "/sys/class/net/%s/ifindex", name);
  int probe = open(sysfs_path, O_RDONLY);
  if (probe >= 0) {
    char buf[16];
    ssize_t n = read(probe, buf, sizeof(buf) - 1);
    close(probe);
    if (n > 0) {
      buf[n] = 0;
      long value = strtol(buf, NULL, 10);
      if (value > 0) {
        lua_pushinteger(L, (lua_Integer)value);
        return 1;
      }
    }
  }
  /* Repli ioctl (glibc, musl) */
  int fd = socket(AF_INET, SOCK_DGRAM, 0);
  if (fd < 0) {
    lua_pushinteger(L, 0);
    return 1;
  }
  struct ifreq ifr;
  memset(&ifr, 0, sizeof(ifr));
  strncpy(ifr.ifr_name, name, IFNAMSIZ - 1);
  int index = 0;
  if (ioctl(fd, SIOCGIFINDEX, &ifr) == 0) index = (int)ifr.ifr_ifindex;
  close(fd);
  lua_pushinteger(L, (lua_Integer)index);
  return 1;
#endif
}

/* IP_MULTICAST_IF / IPV6_MULTICAST_IF : force l'interface d'émission
 * multicast (if_index, 0 = défaut). */
static int l_set_multicast_if(lua_State *L) {
  int fd = (int)luaL_checkinteger(L, 1);
  int if_index = (int)luaL_checkinteger(L, 2);
  int af = socket_family(fd);
  if (af == AF_INET) {
    struct in_addr addr;
#if defined(__APPLE__)
    /* macOS attend l'adresse de l'interface (pas l'index comme ip_mreqn). */
    addr.s_addr = htonl(INADDR_ANY);
    struct ifaddrs *ifa = NULL;
    if (if_index > 0 && getifaddrs(&ifa) == 0) {
      for (struct ifaddrs *p = ifa; p; p = p->ifa_next) {
        if (p->ifa_addr && p->ifa_addr->sa_family == AF_INET &&
            (int)if_nametoindex(p->ifa_name) == if_index) {
          addr = ((struct sockaddr_in *)p->ifa_addr)->sin_addr;
          break;
        }
      }
      freeifaddrs(ifa);
    }
#else
    addr.s_addr = htonl((uint32_t)if_index);
#endif
    if (setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &addr, sizeof(addr)) != 0) {
      lua_pushnil(L);
      lua_pushstring(L, strerror(errno));
      return 2;
    }
  } else if (af == AF_INET6) {
    if (setsockopt(fd, IPPROTO_IPV6, IPV6_MULTICAST_IF, &if_index, sizeof(if_index)) != 0) {
      lua_pushnil(L);
      lua_pushstring(L, strerror(errno));
      return 2;
    }
  } else {
    return luaL_error(L, "set_multicast_if: famille de socket inconnue");
  }
  lua_pushboolean(L, 1);
  return 1;
}

static const luaL_Reg dhtmod_funcs[] = {
    {"blake2b", l_blake2b},
    {"blake2b_keyed", l_blake2b_keyed},
    {"aead_lock", l_aead_lock},
    {"aead_unlock", l_aead_unlock},
    {"random_bytes", l_random_bytes},
    {"hex_encode", l_hex_encode},
    {"hex_decode", l_hex_decode},
    {"socket_udp", l_socket_udp},
    {"bind", l_bind},
    {"recvfrom", l_recvfrom},
    {"sendto", l_sendto},
    {"poll", l_poll},
    {"local_addr", l_local_addr},
    {"local_addr_for", l_local_addr_for},
    {"now", l_now},
    {"close", l_close},
    {"inet_pton", l_inet_pton},
    {"inet_ntop", l_inet_ntop},
    {"access", l_access},
    {"mkdir", l_mkdir},
    {"gethostname", l_gethostname},
    {"hchacha20", l_hchacha20},
    {"chacha20", l_chacha20},
    {"poly1305", l_poly1305},
    {"set_broadcast", l_set_broadcast},
    {"join_multicast4", l_join_multicast4},
    {"join_multicast6", l_join_multicast6},
    {"set_multicast_ttl", l_set_multicast_ttl},
    {"set_multicast_if", l_set_multicast_if},
    {"if_index", l_if_index},
    {NULL, NULL}};

int luaopen_dhtmod(lua_State *L) {
  luaL_newlib(L, dhtmod_funcs);
  return 1;
}
