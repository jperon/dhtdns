require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local crypto = require "lib.crypto"

describe("crypto", function()
  it("calcule BLAKE2b-512", function()
    assert.are.equal("ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d17d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923", crypto.hex_encode(crypto.blake2b("abc", 64)))
  end)

  it("calcule BLAKE2b-256", function()
    assert.are.equal("0e5751c026e543b2e8ab2eb06099daa1d1e5df47778f7787faab45cdf12fe3a8", crypto.hex_encode(crypto.blake2b("", 32)))
  end)

  it("calcule BLAKE2b keyed", function()
    local key = string.char()
    for i = 0, 31 do key = key .. string.char(i) end
    assert.are.equal("84bfa69f0d90df7db2a3ee026042988b5bd9caa2320af1f371823dd28351202f8e6277c40c050711c8dd4e2c1ac30c34c9aed0bddd468b031287fe872675e0cc", crypto.hex_encode(crypto.blake2b_keyed(key, "", 64)))
  end)

  it("chiffre et authentifie avec XChaCha20-Poly1305", function()
    local key = string.rep("k", 32)
    local nonce = string.rep("n", 24)
    local ad = "DDNS\1"
    local plaintext = "payload authentifié"
    local ciphertext, mac = crypto.aead_lock(key, nonce, ad, plaintext)
    assert.are.equal(16, #mac)
    assert.is_not_equal(plaintext, ciphertext)
    assert.are.equal(plaintext, crypto.aead_unlock(key, nonce, ad, ciphertext, mac))
    assert.is_nil(crypto.aead_unlock(key, nonce, "DDNS\2", ciphertext, mac))
    local altered_mac = mac:sub(1, 15) .. string.char((mac:byte(16) + 1) % 256)
    assert.is_nil(crypto.aead_unlock(key, nonce, ad, ciphertext, altered_mac))
    assert.is_nil(crypto.aead_unlock(string.rep("x", 32), nonce, ad, ciphertext, mac))
  end)

  it("fournit les utilitaires binaires", function()
    assert.are.equal("000102", crypto.hex_encode("\0\1\2"))
    assert.are.equal("abc", crypto.hex_decode "616263")
    assert.is_true(crypto.constant_time_eq("abc", "abc"))
    assert.is_false(crypto.constant_time_eq("abc", "abd"))
    assert.is_true(crypto.constant_time_eq(string.rep("a", 16), string.rep("a", 16)))
    assert.is_false(crypto.constant_time_eq(string.rep("a", 16), string.rep("b", 16)))
    assert.are.equal(32, #(crypto.random_bytes(32)))
  end)
end)
