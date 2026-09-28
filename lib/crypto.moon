-- lib/crypto.moon — primitives cryptographiques via dhtmod (module C natif,
-- Lua 5.4 : builds statiques zig et APE Cosmo).

dhtmod = require "dhtmod"

blake2b = (s, out_len = 32) ->
  assert type(s) == "string", "blake2b : entrée chaîne requise"
  assert out_len >= 1 and out_len <= 64, "blake2b : sortie 1-64 octets"
  dhtmod.blake2b(s, out_len)

blake2b_keyed = (key, s, out_len = 32) ->
  assert type(key) == "string", "blake2b_keyed : clé chaîne requise"
  assert type(s) == "string", "blake2b_keyed : message chaîne requise"
  assert out_len >= 1 and out_len <= 64, "blake2b_keyed : sortie 1-64 octets"
  dhtmod.blake2b_keyed(key, s, out_len)

aead_lock = (key, nonce, ad, plaintext) ->
  assert #key == 32, "aead_lock : clé 32 octets requise"
  assert #nonce == 24, "aead_lock : nonce 24 octets requis"
  dhtmod.aead_lock(key, nonce, ad, plaintext)

aead_unlock = (key, nonce, ad, ciphertext, mac16) ->
  assert #key == 32, "aead_unlock : clé 32 octets requise"
  assert #nonce == 24, "aead_unlock : nonce 24 octets requis"
  assert #mac16 == 16, "aead_unlock : mac 16 octets requis"
  dhtmod.aead_unlock(key, nonce, ad, ciphertext, mac16)

constant_time_eq = (a, b) ->
  return false if #a != #b
  -- dhtmod n'expose pas crypto_verify* : comparaison en temps constant en Lua.
  diff = 0
  for i = 1, #a
    diff += math.abs(string.byte(a, i) - string.byte(b, i))
  diff == 0

random_bytes = (n) ->
  return "" if n == 0
  dhtmod.random_bytes(n)

hex_encode = (bin) ->
  dhtmod.hex_encode(bin)

hex_decode = (hex) ->
  assert #hex % 2 == 0, "hex_decode : longueur impaire"
  dhtmod.hex_decode(hex)

wipe = (s) ->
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
