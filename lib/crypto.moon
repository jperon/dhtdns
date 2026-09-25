-- lib/crypto.moon — primitives cryptographiques via FFI (Monocypher)
-- Charge la bibliothèque dans l'ordre : DHTDNS_LIBMONOCYPHER, "monocypher",
-- "libmonocypher.so", puis scan du store Nix pour les chemins absolus.

-- Backend : ffi + Monocypher sous LuaJIT (comportement historique), dhtmod
-- (module C natif) sous Cosmo/Lua 5.4 où `ffi` n'existe pas.
ffi_ok, ffi = pcall require, "ffi"
dhtmod = require "dhtmod" unless ffi_ok

-- Sans ffi, les cdefs ci-dessous sont sans objet : on neutralise l'objet pour
-- garder le chargement inconditionnel. Les branches `dhtmod` retournent avant
-- tout usage réel de ffi.
unless ffi_ok
  ffi = { cdef: -> nil, C: {}, new: -> nil, string: -> nil, copy: -> nil, cast: -> nil }

ffi.cdef[[
typedef struct {
  uint64_t hash[8];
  uint64_t input_offset[2];
  uint64_t input[16];
  size_t input_idx;
  size_t hash_size;
} crypto_blake2b_ctx;

typedef struct {
  uint64_t counter;
  uint8_t key[32];
  uint8_t nonce[8];
} crypto_aead_ctx;

void crypto_blake2b(uint8_t *hash, size_t hash_size,
                    const uint8_t *message, size_t message_size);
void crypto_blake2b_keyed(uint8_t *hash, size_t hash_size,
                          const uint8_t *key, size_t key_size,
                          const uint8_t *message, size_t message_size);
void crypto_blake2b_init(crypto_blake2b_ctx *ctx, size_t hash_size);
void crypto_blake2b_keyed_init(crypto_blake2b_ctx *ctx, size_t hash_size,
                               const uint8_t *key, size_t key_size);
void crypto_blake2b_update(crypto_blake2b_ctx *ctx,
                           const uint8_t *message, size_t message_size);
void crypto_blake2b_final(crypto_blake2b_ctx *ctx, uint8_t *hash);
void crypto_aead_lock(uint8_t *cipher_text, uint8_t mac[16],
                      const uint8_t key[32], const uint8_t nonce[24],
                      const uint8_t *ad, size_t ad_size,
                      const uint8_t *plain_text, size_t text_size);
int crypto_aead_unlock(uint8_t *plain_text, const uint8_t mac[16],
                       const uint8_t key[32], const uint8_t nonce[24],
                       const uint8_t *ad, size_t ad_size,
                       const uint8_t *cipher_text, size_t text_size);
int crypto_verify16(const uint8_t a[16], const uint8_t b[16]);
int crypto_verify32(const uint8_t a[32], const uint8_t b[32]);
int crypto_verify64(const uint8_t a[64], const uint8_t b[64]);
void crypto_wipe(void *secret, size_t size);
]]

-- getrandom(2) sur x86_64 (appel système, pas de dépendance libcrypto)
ffi.cdef "long syscall(long number, ...);"

nix_store_monocypher = ->
  -- Chemins candidats libmonocypher.so dans le store Nix (s'il existe).
  p = io.popen "ls -d /nix/store/*monocypher*/lib/libmonocypher.so 2>/dev/null"
  return {} unless p
  paths = [line\gsub("%s+$", "") for line in p\lines!]
  p\close!
  paths

locate_libmonocypher = ->
  -- Ordre imposé par la spec : DHTDNS_LIBMONOCYPHER, "monocypher", "libmonocypher.so".
  names = {}
  env = os.getenv "DHTDNS_LIBMONOCYPHER"
  table.insert names, env if env
  table.insert names, "monocypher"
  table.insert names, "libmonocypher.so"
  for name in *names
    local ok, lib
    ok, lib = pcall ffi.load, name
    return lib, name if ok
  -- Repli : chemins absolus usuels, puis scan du store Nix.
  for path in *{
    "/usr/lib/libmonocypher.so"
    "/usr/lib64/libmonocypher.so"
    "/lib/libmonocypher.so"
    "/lib64/libmonocypher.so"
  }
    local ok, lib
    ok, lib = pcall ffi.load, path
    return lib, path if ok
  for path in *nix_store_monocypher!
    local ok, lib
    ok, lib = pcall ffi.load, path
    return lib, path if ok
  error "libmonocypher introuvable (essayez DHTDNS_LIBMONOCYPHER=<chemin>)"

embedded, lib, libname = nil, nil, nil
if ffi_ok
  embedded = _G.DHTDNS_EMBEDDED_MONOCYPHER
  lib, libname = locate_libmonocypher! unless embedded

blake2b = (s, out_len = 32) ->
  assert type(s) == "string", "blake2b : entrée chaîne requise"
  assert out_len >= 1 and out_len <= 64, "blake2b : sortie 1-64 octets"
  return dhtmod.blake2b(s, out_len) if dhtmod
  return embedded.blake2b(s, out_len) if embedded
  buf = ffi.new "uint8_t[?]", out_len
  lib.crypto_blake2b buf, out_len, s, #s
  ffi.string buf, out_len

blake2b_keyed = (key, s, out_len = 32) ->
  assert type(key) == "string", "blake2b_keyed : clé chaîne requise"
  assert type(s) == "string", "blake2b_keyed : message chaîne requise"
  assert out_len >= 1 and out_len <= 64, "blake2b_keyed : sortie 1-64 octets"
  return dhtmod.blake2b_keyed(key, s, out_len) if dhtmod
  return embedded.blake2b_keyed(key, s, out_len) if embedded
  buf = ffi.new "uint8_t[?]", out_len
  lib.crypto_blake2b_keyed buf, out_len, key, #key, s, #s
  ffi.string buf, out_len

aead_lock = (key, nonce, ad, plaintext) ->
  assert #key == 32, "aead_lock : clé 32 octets requise"
  assert #nonce == 24, "aead_lock : nonce 24 octets requis"
  return dhtmod.aead_lock(key, nonce, ad, plaintext) if dhtmod
  return embedded.aead_lock(key, nonce, ad, plaintext) if embedded
  ciphertext = ffi.new("uint8_t[?]", #plaintext)
  mac = ffi.new("uint8_t[16]")
  lib.crypto_aead_lock ciphertext, mac, key, nonce, ad, #ad, plaintext, #plaintext
  ffi.string(ciphertext, #plaintext), ffi.string(mac, 16)

aead_unlock = (key, nonce, ad, ciphertext, mac16) ->
  assert #key == 32, "aead_unlock : clé 32 octets requise"
  assert #nonce == 24, "aead_unlock : nonce 24 octets requis"
  assert #mac16 == 16, "aead_unlock : mac 16 octets requis"
  return dhtmod.aead_unlock(key, nonce, ad, ciphertext, mac16) if dhtmod
  return embedded.aead_unlock(key, nonce, ad, ciphertext, mac16) if embedded
  plaintext = ffi.new("uint8_t[?]", #ciphertext)
  ok = lib.crypto_aead_unlock plaintext, mac16, key, nonce, ad, #ad, ciphertext, #ciphertext
  if ok == 0
    ffi.string(plaintext, #ciphertext)
  else
    nil

constant_time_eq = (a, b) ->
  return false if #a != #b
  -- dhtmod n'expose pas crypto_verify* : comparaison en temps constant en Lua.
  unless dhtmod
    if #a == 16
      return embedded.verify16(a, b) if embedded
      return lib.crypto_verify16(a, b) == 0
    elseif #a == 32
      return embedded.verify32(a, b) if embedded
      return lib.crypto_verify32(a, b) == 0
    elseif #a == 64
      return embedded.verify64(a, b) if embedded
      return lib.crypto_verify64(a, b) == 0
  diff = 0
  for i = 1, #a
    diff += math.abs(string.byte(a, i) - string.byte(b, i))
  diff == 0

random_bytes = (n) ->
  return "" if n == 0
  return dhtmod.random_bytes(n) if dhtmod
  return embedded.random_bytes(n) if embedded
  buf = ffi.new("uint8_t[?]", n)
  filled = 0
  while filled < n
    result = ffi.C.syscall(318, ffi.cast("void*", buf + filled), n - filled, 0)
    if result < 0
      f = io.open "/dev/urandom", "rb"
      assert f, "random_bytes : impossible d'ouvrir /dev/urandom"
      while filled < n
        chunk = f\read(n - filled)
        assert chunk and #chunk > 0, "random_bytes : échec de lecture"
        ffi.copy(buf + filled, chunk, #chunk)
        filled += #chunk
      f\close!
      break
    filled += tonumber(result)
  ffi.string(buf, n)

hex_encode = (bin) ->
  return dhtmod.hex_encode(bin) if dhtmod
  (bin\gsub ".", (c) -> string.format "%02x", string.byte c)

hex_decode = (hex) ->
  assert #hex % 2 == 0, "hex_decode : longueur impaire"
  return dhtmod.hex_decode(hex) if dhtmod
  out = [string.char(tonumber(hex\sub(i, i + 1), 16)) for i = 1, #hex, 2]
  table.concat out

wipe = (s) ->
  return nil if dhtmod
  return embedded.wipe(s) if embedded
  buf = ffi.new("uint8_t[?]", #s)
  ffi.copy(buf, s, #s)
  lib.crypto_wipe(buf, #s)
  nil

{
  :blake2b
  :blake2b_keyed
  :aead_lock
  :aead_unlock
  :constant_time_eq
  :random_bytes
  :hex_encode
  :hex_decode
  :wipe
}
