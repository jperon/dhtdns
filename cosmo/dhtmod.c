/*
 * dhtmod.c — Lua 5.4 C module for the dhtdns APE POC.
 *
 * Exposes the primitives needed by lib/crypto.moon, lib/wire.moon and
 * lib/transport.moon, built only against Cosmopolitan libc + the vendored
 * mbedtls (no Nix runtime dependency).
 *
 * Design notes / deviations from the Monocypher-based dhtdns:
 *
 *  - BLAKE2b: Cosmopolitan only ships unkeyed BLAKE2b-256. We therefore
 *    embed a self-contained BLAKE2b (RFC 7693) supporting 1..64 byte
 *    digests AND the keyed/PRF mode. Validated against Python hashlib.
 *
 *  - AEAD: mbedtls has ChaCha20-Poly1305 (12-byte nonce) but NOT XChaCha20
 *    (24-byte nonce). dhtdns uses Monocypher's crypto_aead_lock, i.e.
 *    XChaCha20-Poly1305 with a 24-byte nonce. We reproduce it exactly by
 *    deriving a subkey with HChaCha20 (draft-irtf-cfrg-xchacha) and then
 *    calling mbedtls_chachapoly with nonce = 0x00000000 || nonce[16..24].
 *    So the API keeps the 24-byte nonce and is wire-compatible with
 *    Monocypher (same construction), unlike a plain 12-byte ChaCha20.
 */
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <lauxlib.h>
#include <lua.h>
#include <lualib.h>
#include <netinet/in.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/random.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "third_party/mbedtls/chachapoly.h"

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
/* HChaCha20 + XChaCha20-Poly1305 via mbedtls                          */
/* ------------------------------------------------------------------ */

static inline uint32_t rotl32(uint32_t x, int n) {
  return (x << n) | (x >> (32 - n));
}

static void hchacha20(const uint8_t key[32], const uint8_t nonce16[16],
                      uint8_t out[32]) {
  uint32_t x[16];
  static const char *sigma = "expand 32-byte k";
  const uint8_t *s = (const uint8_t *)sigma;
  x[0] = (uint32_t)s[0] | (uint32_t)s[1] << 8 | (uint32_t)s[2] << 16 |
         (uint32_t)s[3] << 24;
  x[1] = (uint32_t)s[4] | (uint32_t)s[5] << 8 | (uint32_t)s[6] << 16 |
         (uint32_t)s[7] << 24;
  x[2] = (uint32_t)s[8] | (uint32_t)s[9] << 8 | (uint32_t)s[10] << 16 |
         (uint32_t)s[11] << 24;
  x[3] = (uint32_t)s[12] | (uint32_t)s[13] << 8 | (uint32_t)s[14] << 16 |
         (uint32_t)s[15] << 24;
  for (int i = 0; i < 8; i++) {
    x[4 + i] = (uint32_t)key[i * 4] | (uint32_t)key[i * 4 + 1] << 8 |
               (uint32_t)key[i * 4 + 2] << 16 | (uint32_t)key[i * 4 + 3] << 24;
  }
  for (int i = 0; i < 4; i++) {
    x[12 + i] = (uint32_t)nonce16[i * 4] |
                (uint32_t)nonce16[i * 4 + 1] << 8 |
                (uint32_t)nonce16[i * 4 + 2] << 16 |
                (uint32_t)nonce16[i * 4 + 3] << 24;
  }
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
  uint32_t o[8] = {x[0], x[1], x[2], x[3], x[12], x[13], x[14], x[15]};
  for (int i = 0; i < 8; i++) {
    out[i * 4] = (uint8_t)o[i];
    out[i * 4 + 1] = (uint8_t)(o[i] >> 8);
    out[i * 4 + 2] = (uint8_t)(o[i] >> 16);
    out[i * 4 + 3] = (uint8_t)(o[i] >> 24);
  }
}

static void xchacha_derive(const uint8_t key[32], const uint8_t nonce24[24],
                           uint8_t subkey[32], uint8_t nonce12[12]) {
  hchacha20(key, nonce24, subkey);
  nonce12[0] = nonce12[1] = nonce12[2] = nonce12[3] = 0;
  memcpy(nonce12 + 4, nonce24 + 16, 8);
}

static int aead_encrypt(const uint8_t key[32], const uint8_t nonce24[24],
                        const uint8_t *ad, size_t adlen, const uint8_t *pt,
                        size_t ptlen, uint8_t *ct, uint8_t mac[16]) {
  uint8_t subkey[32], nonce12[12];
  xchacha_derive(key, nonce24, subkey, nonce12);
  mbedtls_chachapoly_context ctx;
  mbedtls_chachapoly_init(&ctx);
  int rc = mbedtls_chachapoly_setkey(&ctx, subkey);
  if (rc == 0)
    rc = mbedtls_chachapoly_encrypt_and_tag(&ctx, ptlen, nonce12, ad, adlen, pt,
                                            ct, mac);
  mbedtls_chachapoly_free(&ctx);
  memset(subkey, 0, sizeof(subkey));
  return rc;
}

static int aead_decrypt(const uint8_t key[32], const uint8_t nonce24[24],
                        const uint8_t *ad, size_t adlen, const uint8_t *ct,
                        size_t ctlen, const uint8_t mac[16], uint8_t *pt) {
  uint8_t subkey[32], nonce12[12];
  xchacha_derive(key, nonce24, subkey, nonce12);
  mbedtls_chachapoly_context ctx;
  mbedtls_chachapoly_init(&ctx);
  int rc = mbedtls_chachapoly_setkey(&ctx, subkey);
  if (rc == 0)
    rc = mbedtls_chachapoly_auth_decrypt(&ctx, ctlen, nonce12, ad, adlen, mac,
                                         ct, pt);
  mbedtls_chachapoly_free(&ctx);
  memset(subkey, 0, sizeof(subkey));
  return rc;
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
    ssize_t r = getrandom(buf + filled, (size_t)n - filled, 0);
    if (r < 0) {
      free(buf);
      lua_pushnil(L);
      lua_pushstring(L, "getrandom failed");
      return 2;
    }
    filled += (size_t)r;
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

static int l_socket_udp(lua_State *L) {
  int fd = socket(AF_INET6, SOCK_DGRAM, 0);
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
  return inet_pton(AF_INET6, tmp, out) == 1;
}

static int l_bind(lua_State *L) {
  int fd = (int)luaL_checkinteger(L, 1);
  const char *ip = luaL_checkstring(L, 2);
  int port = (int)luaL_checkinteger(L, 3);
  struct sockaddr_in6 addr;
  memset(&addr, 0, sizeof(addr));
  addr.sin6_family = AF_INET6;
  addr.sin6_port = htons((uint16_t)port);
  if (!parse_ipv6(ip, &addr.sin6_addr))
    return luaL_error(L, "bind: invalid IPv6 address");
  if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
    lua_pushnil(L);
    lua_pushstring(L, strerror(errno));
    return 2;
  }
  lua_pushboolean(L, 1);
  return 1;
}

static int format_sockaddr(const struct sockaddr_in6 *a, char *out,
                           size_t outlen) {
  char host[INET6_ADDRSTRLEN];
  if (!inet_ntop(AF_INET6, &a->sin6_addr, host, sizeof(host))) return 0;
  snprintf(out, outlen, "[%s]:%u", host, (unsigned)ntohs(a->sin6_port));
  return 1;
}

static int l_recvfrom(lua_State *L) {
  int fd = (int)luaL_checkinteger(L, 1);
  uint8_t buf[65536];
  struct sockaddr_in6 src;
  socklen_t slen = sizeof(src);
  ssize_t n = recvfrom(fd, buf, sizeof(buf), 0, (struct sockaddr *)&src, &slen);
  if (n < 0) {
    lua_pushnil(L);
    return 1;
  }
  char endpoint[INET6_ADDRSTRLEN + 16];
  if (!format_sockaddr(&src, endpoint, sizeof(endpoint))) {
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
  struct sockaddr_in6 addr;
  memset(&addr, 0, sizeof(addr));
  addr.sin6_family = AF_INET6;
  addr.sin6_port = htons((uint16_t)port);
  if (!parse_ipv6(ip, &addr.sin6_addr))
    return luaL_error(L, "sendto: invalid IPv6 address");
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
  struct sockaddr_in6 addr;
  socklen_t len = sizeof(addr);
  char endpoint[INET6_ADDRSTRLEN + 16];
  if (getsockname(fd, (struct sockaddr *)&addr, &len) != 0 ||
      !format_sockaddr(&addr, endpoint, sizeof(endpoint))) {
    lua_pushnil(L);
    return 1;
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
    {"now", l_now},
    {"close", l_close},
    {"inet_pton", l_inet_pton},
    {"inet_ntop", l_inet_ntop},
    {"access", l_access},
    {"mkdir", l_mkdir},
    {"gethostname", l_gethostname},
    {"hchacha20", l_hchacha20},
    {NULL, NULL}};

int luaopen_dhtmod(lua_State *L) {
  luaL_newlib(L, dhtmod_funcs);
  return 1;
}
