require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local records = require "lib.records"
local dns = require "lib.dns"
local crypto = require "lib.crypto"

describe("records", function()
  local opts = {
    host = "peron", zone = "y", address = "200:1:db8::1",
    origin = string.rep("a", 40), ttl = 300,
    services = { { name = "_http._tcp", port = 8080, txt = { path = "/" } } }
  }
  it("construit les familles AAAA, PTR, SRV et TXT", function()
    local values = records.build(opts)
    assert.is_not_nil(values[records.key("peron.y")])
    local service = values[records.key("peron._http._tcp.y")]
    assert.are.equal("rrset", service.kind)
    assert.are.equal(2, #service.records)
    assert.are.equal(15, #crypto.hex_decode(service.records[1].rdata))
    assert.are.equal(16, #crypto.hex_decode(records.build(opts)[records.key("peron.y")].records[1].rdata))
    assert.are.equal(33, service.records[1].type)
    assert.are.equal(16, service.records[2].type)
    assert.are.equal("set", values[records.key("_http._tcp.y")].kind)
    assert.are.equal("set", values[records.key("_services._dns-sd._udp.y")].kind)
  end)
  it("encode les utilitaires", function()
    assert.are.equal("\4test\0", dns.encode_name "test")
    assert.are.equal(16, #records.encode_aaaa "200:1:db8::1")
    assert.are.equal(4, #records.encode_txt { a = "b" })
    assert.are.equal(0, #records.encode_txt {})
    assert.are.equal(7, #records.encode_ptr "a.b.y")
  end)
  it("fusionne les sets et purge les entrées expirées", function()
    local function set(id, ts, ttl)
      return { entries = { [id] = { ts = ts, ttl = ttl, records = {} } } }
    end
    local merged = records.merge_set(set("a", 15, 5), set("b", 10, 20), 20)
    assert.is_not_nil(merged.a)
    assert.is_not_nil(merged.b)
    assert.is_nil(records.merge_set(set("a", 1, 5), set("b", 10, 20), 20).a)
  end)
end)
