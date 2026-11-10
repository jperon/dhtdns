require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local records = require "lib.records"
local crypto = require "lib.crypto"

describe("records", function()
  local opts = {
    host = "peron", address = "200:1:db8::1",
    origin = string.rep("a", 40), ttl = 300,
    services = { { name = "_http._tcp", port = 8080, txt = { path = "/" } } }
  }
  it("dérive la clé du nom relatif préfixé v2:", function()
    assert.are.equal(crypto.hex_encode(crypto.blake2b "v2:peron"), records.key "peron")
    assert.are.equal(crypto.hex_encode(crypto.blake2b "v2:peron._dhtdns._udp"), records.key "peron._dhtdns._udp")
    -- La clé ignore la casse et ne dépend d'aucune zone.
    assert.are.equal(records.key "Peron", records.key "peron")
    assert.is_not.equal(records.key "peron", records.key "peron.x")
  end)
  it("construit les familles AAAA, PTR, SRV et TXT sous des noms relatifs", function()
    local values = records.build(opts)
    local aaaa = values[records.key "peron"]
    assert.are.equal("rrset", aaaa.kind)
    assert.are.equal("peron", aaaa.name)
    assert.are.equal(2, aaaa.v)
    assert.are.equal(16, #crypto.hex_decode(aaaa.records[1].rdata))
    local service = values[records.key "peron._http._tcp"]
    assert.are.equal("rrset", service.kind)
    assert.are.equal("peron._http._tcp", service.name)
    assert.are.equal(2, service.v)
    assert.are.equal(2, #service.records)
    assert.are.equal(33, service.records[1].type)
    assert.are.equal(0, service.records[1].priority)
    assert.are.equal(0, service.records[1].weight)
    assert.are.equal(8080, service.records[1].port)
    assert.are.equal("peron", service.records[1].target)
    assert.is_nil(service.records[1].rdata)
    assert.are.equal(16, service.records[2].type)
    assert.are.equal("set", values[records.key "_http._tcp"].kind)
    assert.are.equal("set", values[records.key "_services._dns-sd._udp"].kind)
  end)
  it("stocke les PTR en cible relative structurée", function()
    local values = records.build(opts)
    local ptr = values[records.key "_http._tcp"]
    assert.are.equal("_http._tcp", ptr.name)
    assert.are.equal(2, ptr.v)
    assert.are.equal(1, #ptr.entries[string.rep("a", 40) .. "|peron"].records)
    local record = ptr.entries[string.rep("a", 40) .. "|peron"].records[1]
    assert.are.equal(12, record.type)
    assert.are.equal("peron._http._tcp", record.target)
    assert.is_nil(record.rdata)
    local meta = values[records.key "_services._dns-sd._udp"]
    assert.are.equal("_http._tcp", meta.entries[string.rep("a", 40) .. "|_http._tcp"].records[1].target)
  end)
  it("encode une IPv4 en pur Lua", function()
    assert.are.equal("\192\168\1\20", records.encode_a "192.168.1.20")
    assert.are.equal("\0\0\0\0", records.encode_a "0.0.0.0")
    assert.are.equal("\255\255\255\255", records.encode_a "255.255.255.255")
    assert.has_error(function() records.encode_a "300.1.1.1" end)
    assert.has_error(function() records.encode_a "1.2.3" end)
    assert.has_error(function() records.encode_a "1.2.3.4.5" end)
    assert.has_error(function() records.encode_a "a.b.c.d" end)
    assert.has_error(function() records.encode_a "1..2.3" end)
    assert.has_error(function() records.encode_a "192.168.1.20." end)
    assert.has_error(function() records.encode_a ".192.168.1.20" end)
    assert.has_error(function() records.encode_a "::1" end)
    assert.has_error(function() records.encode_a(nil) end)
  end)
  it("publie les [[hosts]] sous leur propre clé relative", function()
    local id = string.rep("a", 40)
    local values = records.build { host = "peron", address = "200:1:db8::1", origin = id, ttl = 300, ts = 1234,
      services = { { name = "_ipp._tcp", port = 631, instance = "imprimante", target = "imprimante" } },
      hosts = { { name = "imprimante", address = "200:1234::1", address4 = "192.168.1.20" } } }
    local extra = values[records.key "imprimante"]
    assert.are.equal("rrset", extra.kind)
    assert.are.equal("imprimante", extra.name)
    assert.are.equal(2, extra.v)
    assert.are.equal(id, extra.origin)
    assert.are.equal(300, extra.ttl)
    assert.are.equal(1234, extra.ts)
    assert.are.equal(2, #extra.records)
    assert.are.equal(28, extra.records[1].type)
    assert.are.equal(16, #crypto.hex_decode(extra.records[1].rdata))
    assert.are.equal(1, extra.records[2].type)
    assert.are.equal("\192\168\1\20", crypto.hex_decode(extra.records[2].rdata))
    -- Le service DNS-SD pointe bien sur ce nom.
    local srv = values[records.key "imprimante._ipp._tcp"]
    assert.are.equal("imprimante", srv.records[1].target)
  end)
  it("publie en A seul un [[hosts]] sans IPv6", function()
    local values = records.build { host = "peron", address = "200:1:db8::1", origin = string.rep("a", 40), ttl = 300,
      hosts = { { name = "nas", address4 = "10.0.0.9" } } }
    local extra = values[records.key "nas"]
    assert.are.equal(1, #extra.records)
    assert.are.equal(1, extra.records[1].type)
    assert.are.equal("\10\0\0\9", crypto.hex_decode(extra.records[1].rdata))
  end)
  it("publie le nom principal en A seul quand address est absente (SPEC §5)", function()
    -- Un groupe « inet » n'a pas d'IPv6 : le rrset du nom porte un A, et
    -- l'AAAA est omis (SPEC.md §5 : « selon les champs présents »).
    local values = records.build { host = "peron", address4 = "192.168.1.20", origin = string.rep("a", 40), ttl = 300 }
    local rrset = values[records.key "peron"]
    assert.are.equal("rrset", rrset.kind)
    assert.are.equal(1, #rrset.records)
    assert.are.equal(1, rrset.records[1].type)
    assert.are.equal("\192\168\1\20", crypto.hex_decode(rrset.records[1].rdata))
  end)
  it("publie le nom principal en A et AAAA quand les deux sont présents", function()
    local values = records.build { host = "peron", address = "200:1:db8::1", address4 = "192.168.1.20", origin = string.rep("a", 40), ttl = 300 }
    local rrset = values[records.key "peron"]
    assert.are.equal(2, #rrset.records)
    assert.are.equal(28, rrset.records[1].type)
    assert.are.equal(1, rrset.records[2].type)
    assert.are.equal("\192\168\1\20", crypto.hex_decode(rrset.records[2].rdata))
  end)
  it("encode les utilitaires", function()
    assert.are.equal(16, #records.encode_aaaa "200:1:db8::1")
    assert.are.equal(4, #records.encode_txt { a = "b" })
    assert.are.equal(0, #records.encode_txt {})
  end)
  it("annonce le nœud via le service _dhtdns._udp", function()
    local id = string.rep("a", 40)
    local values = records.build { host = "peron", address = "200:1:db8::1", origin = id, ttl = 300, ts = 1234,
      services = { { name = "_dhtdns._udp", port = 5354, instance = "peron", target = "peron", txt = { v = "1", id = id } } } }
    local ptr = values[records.key "_dhtdns._udp"]
    assert.are.equal("set", ptr.kind)
    assert.are.equal(1, #ptr.entries[id .. "|peron"].records)
    assert.are.equal(12, ptr.entries[id .. "|peron"].records[1].type)
    assert.are.equal("peron._dhtdns._udp", ptr.entries[id .. "|peron"].records[1].target)
    local rrset = values[records.key "peron._dhtdns._udp"]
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
    local meta = values[records.key "_services._dns-sd._udp"]
    assert.are.equal("set", meta.kind)
    assert.are.equal(1, #meta.entries[id .. "|_dhtdns._udp"].records)
  end)
  it("fusionne les services méta pour une même origine", function()
    local values = records.build { host = "peron", address = "200:1:db8::1", origin = string.rep("a", 40), ttl = 300, services = { { name = "_http._tcp", port = 80 }, { name = "_ssh._tcp", port = 22 } } }
    local meta = values[records.key "_services._dns-sd._udp"]
    local entries = meta.entries
    local count = 0
    for _ in pairs(entries) do count = count + 1 end
    assert.are.equal(2, count)
  end)
  it("fusionne deux origines pour le même service", function()
    local function make(origin)
      return records.build { host = "host" .. origin, address = "200:1:db8::1", origin = origin, ttl = 300, services = { { name = "_http._tcp", port = 80 } } }[records.key "_http._tcp"]
    end
    local merged = records.merge_set(make(string.rep("a", 40)), make(string.rep("b", 40)), 0)
    local count = 0
    for _ in pairs(merged) do count = count + 1 end
    assert.are.equal(2, count)
  end)
  it("horodate les rrset et les entrées de set avec opts.ts", function()
    local values = records.build { host = "a", address = "::1", origin = string.rep("0", 40), ttl = 60, ts = 1234, services = { { name = "_http._tcp", port = 80 } } }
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
  it("garde l'entrée la plus récente d'un set, jamais une copie ancienne", function()
    local now = os.time()
    local function set(ts, target)
      return { entries = { noeud = { ts = ts, ttl = 300, records = { { type = 12, ttl = 300, target = target } } } } }
    end
    -- `new` porte une copie ANCIENNE du même nœud (ts plus petit) : elle ne
    -- doit pas écraser l'entrée fraîche de `old`.
    local merged = records.merge_set(set(now, "frais"), set(now - 250, "vieux"), now)
    assert.are.equal("frais", merged.noeud.records[1].target)
    assert.are.equal(now, merged.noeud.ts)
    -- Dans l'autre sens, une entrée plus récente remplace bien l'ancienne.
    local merged2 = records.merge_set(set(now - 250, "vieux"), set(now, "frais"), now)
    assert.are.equal("frais", merged2.noeud.records[1].target)
  end)
end)
