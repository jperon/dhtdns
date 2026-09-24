require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local dns = require "lib.dns"
local crypto = require "lib.crypto"

local function u16(n) return string.char(math.floor(n / 256) % 256, n % 256) end
local function query(data)
  return string.char(0x12, 0x34) .. u16(0x0100) .. u16(1) .. u16(0) .. u16(0) .. u16(0) .. data
end

describe("dns", function()
  it("parse une question AAAA", function()
    local q = query(dns.encode_name("peron.y") .. u16(28) .. u16(1))
    local parsed, err = dns.parse_query(q)
    assert.is_nil(err)
    assert.are.equal(0x1234, parsed.id)
    assert.are.equal("peron.y", parsed.questions[1].name)
    assert.are.equal(28, parsed.questions[1].type)
  end)
  it("décode un pointeur de compression", function()
    local data = "\1\192\4" .. dns.encode_name("peron.y")
    local name, offset = dns.decode_name(data, 2)
    assert.are.equal("peron.y", name)
    assert.are.equal(4, offset)
  end)
  it("construit plusieurs réponses et NXDOMAIN", function()
    local q, err = dns.parse_query(query(dns.encode_name("peron.y") .. u16(28) .. u16(1)))
    assert.is_nil(err)
    local answer = { name = "peron.y", type = 28, class = 1, ttl = 300, rdata = crypto.hex_decode("20010db8000000000000000000000001") }
    local response = dns.build_response(q, { answer }, 3)
    local parsed_response = { id = string.byte(response, 1) * 256 + string.byte(response, 2) }
    assert.are.equal(0x1234, parsed_response.id)
    assert.are.equal(1, string.byte(response, 7) * 256 + string.byte(response, 8))
    assert.are.equal(3, string.byte(response, 4) % 16)
  end)
end)
