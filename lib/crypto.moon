-- lib/crypto.moon — primitives cryptographiques via FFI libcrypto (OpenSSL 3)
-- Charge la bibliothèque dans l'ordre : DHTDNS_LIBCRYPTO, crypto, libcrypto.so.3,
-- puis repli sur des chemins absolus usuels (NixOS) et un scan du store Nix.

ffi = require "ffi"

ffi.cdef [[
const void *EVP_sha256(void);
unsigned char *SHA256(const unsigned char *d, size_t n, unsigned char *md);
unsigned char *HMAC(const void *evp_md, const void *key, int key_len,
                    const unsigned char *d, size_t n,
                    unsigned char *md, unsigned int *md_len);
int RAND_bytes(unsigned char *buf, int num);
]]

nix_store_libcrypto = ->
  -- Chemins candidats libcrypto.so.3 dans le store Nix (s'il existe).
  p = io.popen "ls -d /nix/store/*openssl*/lib/libcrypto.so.3 2>/dev/null"
  return {} unless p
  paths = [line\gsub("%s+$", "") for line in p\lines!]
  p\close!
  paths

locate_libcrypto = ->
  -- Ordre imposé par la spec : DHTDNS_LIBCRYPTO, "crypto", "libcrypto.so.3".
  names = {}
  env = os.getenv "DHTDNS_LIBCRYPTO"
  table.insert names, env if env
  table.insert names, "crypto"
  table.insert names, "libcrypto.so.3"
  for name in *names
    local ok, lib
    ok, lib = pcall ffi.load, name
    return lib, name if ok
  -- Repli : chemins absolus usuels, puis scan du store Nix.
  for path in *{
    "/usr/lib/libcrypto.so.3"
    "/usr/lib64/libcrypto.so.3"
    "/lib/libcrypto.so.3"
    "/lib64/libcrypto.so.3"
  }
    local ok, lib
    ok, lib = pcall ffi.load, path
    return lib, path if ok
  for path in *nix_store_libcrypto!
    local ok, lib
    ok, lib = pcall ffi.load, path
    return lib, path if ok
  error "libcrypto introuvable (essayez DHTDNS_LIBCRYPTO=<chemin>)"

lib, libname = locate_libcrypto!

-- Handle du digest SHA-256 (stables en OpenSSL 3).
evp_sha256_md = lib.EVP_sha256!

u32be = (n) ->
  -- Entier 32 bits non signé en big-endian (compteur de bloc keystream).
  string.char math.floor(n / 0x1000000) % 256,
              math.floor(n / 0x10000) % 256,
              math.floor(n / 0x100) % 256,
              n % 256

sha256 = (s) ->
  md = ffi.new "unsigned char[32]"
  lib.SHA256 s, #s, md
  ffi.string md, 32

hmac_sha256 = (key, msg) ->
  md = ffi.new "unsigned char[32]"
  md_len = ffi.new "unsigned int[1]"
  md_len[0] = 32
  lib.HMAC evp_sha256_md, key, #key, msg, #msg, md, md_len
  ffi.string md, md_len[0]

hkdf_sha256 = (ikm, salt, info, length) ->
  -- RFC 5869 : Extract = HMAC(salt, ikm), Expand = chaîne de blocs HMAC(PRK, T|info|i).
  prk = hmac_sha256 salt, ikm
  blocks = {}
  t = ""
  i = 1
  while #t < length
    t = hmac_sha256 prk, (t .. info .. u32be i)
    table.insert blocks, t
    i += 1
  (table.concat blocks)\sub 1, length

xor_bytes = (a, b) ->
  assert #a == #b, "xor_bytes : longueurs différentes"
  out = [string.char bit.bxor(string.byte(a, i), string.byte(b, i)) for i = 1, #a]
  table.concat out

keystream = (enc_key, nonce, length) ->
  -- blocs HMAC-SHA256(enc_key, nonce || u32be(i)), concaténés puis tronqués.
  out = {}
  n = 0
  i = 0
  while n < length
    block = hmac_sha256 enc_key, (nonce .. u32be i)
    take = math.min #block, length - n
    table.insert out, block\sub(1, take)
    n += take
    i += 1
  table.concat out

constant_time_eq = (a, b) ->
  return false if #a != #b
  diff = 0
  for i = 1, #a
    diff = bit.bor diff, bit.bxor(string.byte(a, i), string.byte(b, i))
  diff == 0

random_bytes = (n) ->
  buf = ffi.new "unsigned char[?]", n
  ok = lib.RAND_bytes buf, n
  assert ok == 1, "RAND_bytes a échoué"
  ffi.string buf, n

hex_encode = (bin) ->
  (bin\gsub ".", (c) -> string.format "%02x", string.byte c)

hex_decode = (hex) ->
  assert #hex % 2 == 0, "hex_decode : longueur impaire"
  out = [string.char(tonumber(hex\sub(i, i + 1), 16)) for i = 1, #hex, 2]
  table.concat out

{
  :sha256
  :hmac_sha256
  :hkdf_sha256
  :xor_bytes
  :keystream
  :constant_time_eq
  :random_bytes
  :hex_encode
  :hex_decode
}