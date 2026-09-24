require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local crypto = require "lib.crypto"

describe("crypto", function()
  it("calcule SHA-256 RFC", function()
    assert.are.equal("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", crypto.hex_encode(crypto.sha256 "abc"))
  end)
  it("calcule HMAC-SHA256 RFC", function()
    assert.are.equal("f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8", crypto.hex_encode(crypto.hmac_sha256("key", "The quick brown fox jumps over the lazy dog")))
  end)
  it("fournit les utilitaires binaires", function()
    assert.are.equal("000102", crypto.hex_encode("\0\1\2"))
    assert.are.equal("abc", crypto.hex_decode "616263")
    assert.is_true(crypto.constant_time_eq("abc", "abc"))
    assert.is_false(crypto.constant_time_eq("abc", "abd"))
    assert.are.equal(32, #(crypto.random_bytes(32)))
  end)
end)
