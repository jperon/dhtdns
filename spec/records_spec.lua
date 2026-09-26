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
  it("annonce le nœud via le service _dhtdns._udp", function()
    local id = string.rep("a", 40)
    local values = records.build { host = "peron", zone = "y", address = "200:1:db8::1", origin = id, ttl = 300, ts = 1234,
      services = { { name = "_dhtdns._udp", port = 5354, instance = "peron", target = "peron", txt = { v = "1", id = id } } } }
    local ptr = values[records.key("_dhtdns._udp.y")]
    assert.are.equal("set", ptr.kind)
    assert.are.equal(1, #ptr.entries[id .. "|peron"].records)
    assert.are.equal(12, ptr.entries[id .. "|peron"].records[1].type)
    local rrset = values[records.key("peron._dhtdns._udp.y")]
    assert.are.equal("rrset", rrset.kind)
    assert.are.equal(1234, rrset.ts)
    assert.are.equal(2, #rrset.records)
    assert.are.equal(33, rrset.records[1].type)
    assert.are.equal(16, rrset.records[2].type)
    -- TXT : deux chaînes "v=1" et "id=<node>", dans un ordre indifférent
    local txt = crypto.hex_decode(rrset.records[2].rdata)
    local items = {}
    local pos = 1
    while pos <= #txt do
      local len = string.byte(txt, pos)
      items[#items + 1] = txt:sub(pos + 1, pos + len)
      pos = pos + 1 + len
    end
    table.sort(items)
    assert.are.equal("id=" .. id, items[1])
    assert.are.equal("v=1", items[2])
    local meta = values[records.key("_services._dns-sd._udp.y")]
    assert.are.equal("set", meta.kind)
    assert.are.equal(1, #meta.entries[id .. "|_dhtdns._udp.y"].records)
  end)
  it("fusionne les services méta pour une même origine", function()
    local values = records.build { host = "peron", zone = "y", address = "200:1:db8::1", origin = string.rep("a", 40), ttl = 300, services = { { name = "_http._tcp", port = 80 }, { name = "_ssh._tcp", port = 22 } } }
    local meta = values[records.key("_services._dns-sd._udp.y")]
    local entries = meta.entries
    local count = 0
    for _ in pairs(entries) do count = count + 1 end
    assert.are.equal(2, count)
  end)
  it("fusionne deux origines pour le même service", function()
    local function make(origin)
      return records.build { host = "host" .. origin, zone = "y", address = "200:1:db8::1", origin = origin, ttl = 300, services = { { name = "_http._tcp", port = 80 } } }[records.key("_http._tcp.y")]
    end
    local merged = records.merge_set(make(string.rep("a", 40)), make(string.rep("b", 40)), 0)
    local count = 0
    for _ in pairs(merged) do count = count + 1 end
    assert.are.equal(2, count)
  end)
  it("horodate les rrset et les entrées de set avec opts.ts", function()
    local values = records.build { host = "a", zone = "y", address = "::1", origin = string.rep("0", 40), ttl = 60, ts = 1234, services = { { name = "_http._tcp", port = 80 } } }
    local rrsets, sets = 0, 0
    for _, value in pairs(values) do
      if value.kind == "rrset" then
        rrsets = rrsets + 1
        assert.are.equal(1234, value.ts)
      else
        sets = sets + 1
        for _, entry in pairs(value.entries) do
          assert.are.equal(1234, entry.ts)
        end
      end
    end
    assert.is_true(rrsets > 0)
    assert.is_true(sets > 0)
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
