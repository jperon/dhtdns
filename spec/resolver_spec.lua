require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local dns = require "lib.dns"
local records = require "lib.records"
local store = require "lib.store"
local resolver = require "lib.resolver"

local function u16(n) return string.char(math.floor(n / 256) % 256, n % 256) end
local function query(name, rtype)
  return string.char(0x12, 0x34) .. u16(0x0100) .. u16(1) .. u16(0) .. u16(0) .. u16(0) .. dns.encode_name(name) .. u16(rtype) .. u16(1)
end
local function u32(n) return string.char(math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256) end
-- Requête EDNS version 1 : OPT racine, type 41, class 1232, TTL version<<16.
local function edns_query_v1(name, rtype)
  return string.char(0x12, 0x34) .. u16(0x0100) .. u16(1) .. u16(0) .. u16(0) .. u16(1) ..
    dns.encode_name(name) .. u16(rtype) .. u16(1) .. "\0" .. u16(41) .. u16(1232) .. u32(1 * 65536) .. u16(0)
end
local function response_rdata(response)
  local _, offset = dns.decode_name(response, 13)
  offset = offset + 4
  return response:sub(offset + 10, offset + 9 + 16), string.byte(response, offset - 4) * 256 + string.byte(response, offset - 3)
end

describe("resolver", function()
  local s
  local r
  before_each(function()
    s = store.new(nil)
    s.put(records.key("peron.y"), { kind = "rrset", name = "peron.y", ts = os.time(), ttl = 300,
      records = { { type = 28, ttl = 300, rdata = "20010db8000000000000000000000001" } } })
    s.put(records.key("_http._tcp.y"), { kind = "set", name = "_http._tcp.y", entries = {
      one = { ts = os.time(), ttl = 300, records = { { type = 12, ttl = 300, rdata = "0168" } } },
      two = { ts = os.time(), ttl = 300, records = { { type = 12, ttl = 300, rdata = "0169" } } }
    } })
    r = resolver.new({ store = s, zone = "y", ttl = 300 })
  end)
  it("résout un AAAA", function()
    local response, rcode = r:handle(query("peron.y", 28))
    assert.are.equal(0, rcode)
    local rdata = response:sub(-16)
    assert.are.equal("20010db8000000000000000000000001", require("lib.crypto").hex_encode(response:sub(-16)))
  end)
  it("retourne NXDOMAIN pour un nom inconnu", function()
    local response, rcode = r:handle(query("inconnu.y", 28))
    assert.is_not_nil(response)
    assert.are.equal(3, rcode)
    assert.are.equal(3, string.byte(response, 4) % 16)
    assert.are.equal(0, string.byte(response, 7) * 256 + string.byte(response, 8))
  end)
  it("refuse une question hors zone", function()
    local response, rcode = r:handle(query("example.com", 28))
    assert.are.equal(5, rcode)
    assert.are.equal(5, string.byte(response, 4) % 16)
    assert.are.equal(0, string.byte(response, 7) * 256 + string.byte(response, 8))
  end)
  it("handle_async répond NXDOMAIN sans DHT", function()
    local r3 = resolver.new({ store = s, zone = "y" })
    local response, rcode
    r3:handle_async(query("inconnu.y", 28), function(rep, rc) response, rcode = rep, rc end)
    assert.is_not_nil(response)
    assert.are.equal(3, rcode)
    assert.are.equal(3, string.byte(response, 4) % 16)
  end)
  it("handle_async refuse une question hors zone", function()
    local response, rcode
    r:handle_async(query("example.com", 28), function(rep, rc) response, rcode = rep, rc end)
    assert.is_not_nil(response)
    assert.are.equal(5, rcode)
    assert.are.equal(5, string.byte(response, 4) % 16)
  end)
  it("retourne NODATA pour un type absent", function()
    local response, rcode = r:handle(query("peron.y", 16))
    assert.are.equal(0, rcode)
    assert.are.equal(0, string.byte(response, 7) * 256 + string.byte(response, 8))
  end)
  it("agrège les entrées d'un set", function()
    local response = r:handle(query("_http._tcp.y", 12))
    assert.are.equal(2, string.byte(response, 7) * 256 + string.byte(response, 8))
    assert.are.equal(2, string.byte(response, 7) * 256 + string.byte(response, 8))
  end)
  it("répond BADVERS à une version EDNS inconnue", function()
    local response, rcode = r:handle(edns_query_v1("peron.y", 28))
    assert.are.equal(16, rcode)
    assert.are.equal(0, string.byte(response, 4) % 16)
    local _, offset = dns.decode_name(response, 13)
    offset = offset + 4
    assert.are.equal(41, string.byte(response, offset + 1) * 256 + string.byte(response, offset + 2))
    assert.are.equal(1, string.byte(response, offset + 5))
  end)
  it("handle_async répond BADVERS", function()
    local response, rcode
    r:handle_async(edns_query_v1("peron.y", 28), function(rep, rc) response, rcode = rep, rc end)
    assert.are.equal(16, rcode)
    assert.are.equal(0, string.byte(response, 4) % 16)
  end)
  it("met en cache la réponse DHT sous la bonne clé", function()
    local s2 = store.new(nil)
    local remote = { kind = "rrset", name = "remote.y", ts = os.time(), ttl = 300,
      records = { { type = 28, ttl = 300, rdata = "20010db8000000000000000000000002" } } }
    local dht = { get = function(self, key, cb) cb(remote) end }
    local r2 = resolver.new({ store = s2, dht = dht, zone = "y", ttl = 300 })
    local response
    r2:handle_async(query("remote.y", 28), function(rep) response = rep end)
    -- rcode dans les flags (octets 3-4) : handle_async ne le renvoie pas séparément
    local flags = string.byte(response, 3) * 256 + string.byte(response, 4)
    assert.are.equal(0, flags - 0x8480)
    assert.are.same(remote, s2.get(records.key("remote.y")))
    for key in pairs(s2.all()) do
      assert.is_falsy(key:match("^table:"))
    end
  end)
end)
