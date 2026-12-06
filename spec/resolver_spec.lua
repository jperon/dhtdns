require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local dns = require "lib.dns"
local crypto = require "lib.crypto"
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
local function count_answers(response)
  return string.byte(response, 7) * 256 + string.byte(response, 8)
end
-- Nom du premier enregistrement de réponse (le nom de question mis à jour).
local function answer_name(response)
  local name = dns.decode_name(response, 13)
  return name
end

describe("resolver", function()
  local s
  local r
  -- Une seule et même valeur v2, publiée sous le nom relatif `peron`.
  local function put_peron()
    s.put(records.key "peron", { kind = "rrset", name = "peron", v = 2, ts = os.time(), ttl = 300,
      records = { { type = 28, ttl = 300, rdata = "20010db8000000000000000000000001" } } })
  end
  before_each(function()
    s = store.new(nil)
    put_peron()
    s.put(records.key "_http._tcp", { kind = "set", name = "_http._tcp", v = 2, entries = {
      one = { ts = os.time(), ttl = 300, records = { { type = 12, ttl = 300, target = "peron._http._tcp" } } },
      two = { ts = os.time(), ttl = 300, records = { { type = 12, ttl = 300, target = "autre._http._tcp" } } }
    } })
    r = resolver.new({ store = s, zone = "y", ttl = 300 })
  end)
  it("résout un AAAA stocké sous le nom relatif", function()
    local response, rcode = r:handle(query("peron.y", 28))
    assert.are.equal(0, rcode)
    assert.are.equal("20010db8000000000000000000000001", crypto.hex_encode(response:sub(-16)))
    assert.are.equal("peron.y", answer_name(response))
  end)
  it("sert la même valeur dans une autre zone locale", function()
    local rx = resolver.new({ store = s, zone = "x", ttl = 300 })
    local response, rcode = rx:handle(query("peron.x", 28))
    assert.are.equal(0, rcode)
    assert.are.equal("20010db8000000000000000000000001", crypto.hex_encode(response:sub(-16)))
    assert.are.equal("peron.x", answer_name(response))
    -- et toujours dans la zone d'origine
    assert.are.equal("peron.y", answer_name(r:handle(query("peron.y", 28))))
  end)
  it("résout un PTR vers la cible réécrite dans la zone locale", function()
    local response = r:handle(query("_http._tcp.y", 12))
    assert.are.equal(2, count_answers(response))
    assert.is_truthy(string.find(response, dns.encode_name "peron._http._tcp.y", 1, true))
    assert.is_truthy(string.find(response, dns.encode_name "autre._http._tcp.y", 1, true))
    local rx = resolver.new({ store = s, zone = "x", ttl = 300 })
    local response_x = rx:handle(query("_http._tcp.x", 12))
    assert.is_truthy(string.find(response_x, dns.encode_name "peron._http._tcp.x", 1, true))
    assert.is_falsy(string.find(response_x, dns.encode_name "peron._http._tcp.y", 1, true))
  end)
  it("résout un SRV vers la cible réécrite dans la zone locale", function()
    s.put(records.key "peron._dhtdns._udp", { kind = "rrset", name = "peron._dhtdns._udp", v = 2,
      ts = os.time(), ttl = 300,
      records = { { type = 33, ttl = 300, priority = 0, weight = 0, port = 5354, target = "peron" } } })
    local rx = resolver.new({ store = s, zone = "x", ttl = 300 })
    local response = rx:handle(query("peron._dhtdns._udp.x", 33))
    assert.are.equal(1, count_answers(response))
    local expected = u16(0) .. u16(0) .. u16(5354) .. dns.encode_name "peron.x"
    assert.is_truthy(string.find(response, expected, 1, true))
  end)
  it("sert les A et AAAA d'un nom publié pour une machine sans dhtdns", function()
    s.put(records.key "imprimante", { kind = "rrset", name = "imprimante", v = 2, ts = os.time(), ttl = 300,
      records = { { type = 28, ttl = 300, rdata = "20001234000000000000000000000099" },
                  { type = 1, ttl = 300, rdata = "c0a80114" } } })
    local aaaa = r:handle(query("imprimante.y", 28))
    assert.are.equal(0, (select(2, r:handle(query("imprimante.y", 28)))))
    assert.are.equal("20001234000000000000000000000099", crypto.hex_encode(aaaa:sub(-16)))
    local a, rcode = r:handle(query("imprimante.y", 1))
    assert.are.equal(0, rcode)
    assert.are.equal(1, count_answers(a))
    assert.are.equal("c0a80114", crypto.hex_encode(a:sub(-4)))
    assert.are.equal("imprimante.y", answer_name(a))
    -- Même valeur dans une zone locale différente.
    local rx = resolver.new({ store = s, zone = "x", ttl = 300 })
    assert.are.equal("c0a80114", crypto.hex_encode(rx:handle(query("imprimante.x", 1)):sub(-4)))
    assert.are.equal("20001234000000000000000000000099", crypto.hex_encode(rx:handle(query("imprimante.x", 28)):sub(-16)))
    -- NODATA pour un type absent de la valeur.
    local nodata, nodata_code = r:handle(query("imprimante.y", 16))
    assert.are.equal(0, nodata_code)
    assert.are.equal(0, count_answers(nodata))
  end)
  it("retourne NXDOMAIN pour l'apex de la zone", function()
    local response, rcode
    r:handle_async(query("y", 28), function(rep, rc) response, rcode = rep, rc end)
    assert.are.equal(3, rcode)
    assert.are.equal(3, string.byte(response, 4) % 16)
  end)
  it("retourne NXDOMAIN pour un nom inconnu", function()
    local response, rcode = r:handle(query("inconnu.y", 28))
    assert.is_not_nil(response)
    assert.are.equal(3, rcode)
    assert.are.equal(3, string.byte(response, 4) % 16)
    assert.are.equal(0, count_answers(response))
  end)
  it("refuse une question hors zone", function()
    local response, rcode = r:handle(query("example.com", 28))
    assert.are.equal(5, rcode)
    assert.are.equal(5, string.byte(response, 4) % 16)
    assert.are.equal(0, count_answers(response))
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
    assert.are.equal(0, count_answers(response))
  end)
  it("agrège les entrées d'un set", function()
    local response = r:handle(query("_http._tcp.y", 12))
    assert.are.equal(2, count_answers(response))
  end)
  it("fusionne un set DHT entrant avec les entrées déjà en cache", function()
    local s2 = store.new(nil)
    local key = records.key "_http._tcp"
    local now = os.time()
    s2.put(key, { kind = "set", name = "_http._tcp", v = 2, entries = {
      keep = { ts = now, ttl = 300, records = {} },
      replace = { ts = now, ttl = 300, records = {} }
    } })
    local remote = { kind = "set", name = "_http._tcp", v = 2, entries = {
      new = { ts = now, ttl = 300, records = {} },
      replace = { ts = now, ttl = 300, records = { { type = 12, ttl = 300, target = "neuf._http._tcp" } } }
    } }
    local dht = { get = function(_, _, cb) cb(remote) end }
    local r2 = resolver.new({ store = s2, dht = dht, zone = "y", ttl = 300 })
    r2:handle_async(query("_http._tcp.y", 12), function() end)
    local merged = s2.get(key)
    local count = 0
    for _ in pairs(merged.entries) do count = count + 1 end
    assert.are.equal(3, count)
    assert.is_not_nil(merged.entries.keep)
    assert.is_not_nil(merged.entries.new)
    assert.are.equal("neuf._http._tcp", merged.entries.replace.records[1].target)
    -- La valeur rendue par le nœud DHT n'est pas modifiée sur place.
    assert.is_nil(remote.entries.keep)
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
  it("met en cache la réponse DHT sous la clé du nom relatif", function()
    local s2 = store.new(nil)
    local remote = { kind = "rrset", name = "remote", v = 2, ts = os.time(), ttl = 300,
      records = { { type = 28, ttl = 300, rdata = "20010db8000000000000000000000002" } } }
    local dht = { get = function(self, key, cb) cb(remote) end }
    local r2 = resolver.new({ store = s2, dht = dht, zone = "y", ttl = 300 })
    local response
    r2:handle_async(query("remote.y", 28), function(rep) response = rep end)
    -- rcode dans les flags (octets 3-4) : handle_async ne le renvoie pas séparément
    local flags = string.byte(response, 3) * 256 + string.byte(response, 4)
    assert.are.equal(0, flags - 0x8480)
    assert.are.same(remote, s2.get(records.key "remote"))
    for key in pairs(s2.all()) do
      assert.is_falsy(key:match("^table:"))
    end
  end)
  it("ajoute age= au TXT d'un nœud _dhtdns._udp", function()
    local txt = records.encode_txt { v = "1", id = string.rep("a", 40) }
    s.put(records.key "peron._dhtdns._udp", { kind = "rrset", name = "peron._dhtdns._udp", v = 2,
      ts = os.time() - 42, ttl = 300,
      records = { { type = 16, ttl = 300, rdata = crypto.hex_encode(txt) } } })
    local response = r:handle(query("peron._dhtdns._udp.y", 16))
    local tail = response:sub(-(#txt + 6))
    local n = tonumber(tail:match "age=(%d+)")
    assert.is_not_nil(n)
    assert.is_true(n >= 41 and n <= 43, "age=" .. tostring(n))
    -- age= est présent quelle que soit la zone locale
    local rx = resolver.new({ store = s, zone = "x", ttl = 300 })
    assert.is_truthy(rx:handle(query("peron._dhtdns._udp.x", 16)):match "age=%d+")
  end)
  it("n'ajoute pas age= à un TXT hors _dhtdns._udp", function()
    s.put(records.key "peron._http._tcp", { kind = "rrset", name = "peron._http._tcp", v = 2,
      ts = os.time() - 42, ttl = 300,
      records = { { type = 16, ttl = 300, rdata = crypto.hex_encode(records.encode_txt { path = "/" }) } } })
    local response = r:handle(query("peron._http._tcp.y", 16))
    assert.is_nil(response:match "age=%d+")
  end)
  it("sert le TTL restant et non le TTL nominal", function()
    s.put(records.key "vieux", { kind = "rrset", name = "vieux", v = 2, ts = os.time() - 100, ttl = 300,
      records = { { type = 28, ttl = 300, rdata = "20010db8000000000000000000000003" } } })
    local response = r:handle(query("vieux.y", 28))
    local _, a = dns.decode_name(response, 26)
    local rttl = string.byte(response, a + 4) * 16777216 + string.byte(response, a + 5) * 65536 +
      string.byte(response, a + 6) * 256 + string.byte(response, a + 7)
    assert.is_true(rttl <= 200 and rttl >= 199, "ttl=" .. tostring(rttl))
  end)
  it("sert le store frais en fast-path puis rafraîchit le DHT", function()
    put_peron()
    local fresh = { kind = "rrset", name = "peron", v = 2, ts = os.time(), ttl = 300,
      records = { { type = 28, ttl = 300, rdata = "20010db8000000000000000000000009" } } }
    local refreshed = nil
    local dht = { get = function(self, key, cb) refreshed = key; cb(fresh) end }
    local r2 = resolver.new({ store = s, dht = dht, zone = "y", ttl = 300 })
    local response, rcode
    r2:handle_async(query("peron.y", 28), function(rep, rc) response, rcode = rep, rc end)
    -- Le store frais répond immédiatement (valeur d'origine), sans attendre le DHT.
    assert.are.equal(0, rcode)
    assert.are.equal("20010db8000000000000000000000001", crypto.hex_encode(response:sub(-16)))
    -- Le rafraîchissement DHT a bien été lancé en tâche de fond et a mis à jour le store.
    assert.are.equal(records.key "peron", refreshed)
    assert.are.equal("20010db8000000000000000000000009", s.get(records.key "peron").records[1].rdata)
  end)
  it("force un fetch DHT pour un set servi en fast-path", function()
    local s2 = store.new(nil)
    local key = records.key "_http._tcp"
    local now = os.time()
    s2.put(key, { kind = "set", name = "_http._tcp", v = 2, entries = {
      local_entry = { ts = now, ttl = 300, records = { { type = 12, ttl = 300, target = "peron._http._tcp" } } },
    } })
    local fetched, got_key, got = 0, nil, 0
    local dht = {
      get = function(self, k, cb) got = got + 1 end,
      fetch = function(self, k, cb)
        fetched = fetched + 1
        got_key = k
        cb({ kind = "set", name = "_http._tcp", v = 2, entries = {
          remote_entry = { ts = now, ttl = 300, records = { { type = 12, ttl = 300, target = "autre._http._tcp" } } },
        } })
      end,
    }
    local r2 = resolver.new({ store = s2, dht = dht, zone = "y", ttl = 300 })
    local response
    r2:handle_async(query("_http._tcp.y", 12), function(rep) response = rep end)
    assert.is_not_nil(response)
    assert.are.equal(1, fetched)
    assert.are.equal(key, got_key)
    assert.are.equal(0, got)
    -- L'entrée distante a été fusionnée dans le store.
    local merged = s2.get(key)
    assert.is_not_nil(merged.entries.local_entry)
    assert.is_not_nil(merged.entries.remote_entry)
    -- Deuxième requête immédiate : le throttle ttl/4 évite un second fetch.
    r2:handle_async(query("_http._tcp.y", 12), function() end)
    assert.are.equal(1, fetched)
  end)
  it("force un fetch DHT pour un rrset servi en fast-path", function()
    -- Un nœud qui change d'IP republic un rrset plus récent, mais `dht\get`
    -- rend le stockage local tant qu'il est vivant : sans fetch, le résolveur
    -- gardait l'ancienne adresse jusqu'à expiration du TTL.
    put_peron()
    local key = records.key "peron"
    local fetched, got = 0, 0
    local newer = { kind = "rrset", name = "peron", v = 2, ts = os.time(), ttl = 300,
      records = { { type = 28, ttl = 300, rdata = "20010db8000000000000000000000009" } } }
    local dht = {
      get = function(self, k, cb) got = got + 1 end,
      fetch = function(self, k, cb) fetched = fetched + 1; cb(newer) end,
    }
    local r2 = resolver.new({ store = s, dht = dht, zone = "y", ttl = 300 })
    r2:handle_async(query("peron.y", 28), function() end)
    assert.are.equal(1, fetched)
    assert.are.equal(0, got)
    -- La valeur plus récente a remplacé le cache.
    assert.are.equal("20010db8000000000000000000000009", s.get(key).records[1].rdata)
    -- Deuxième requête immédiate : le throttle ttl/4 évite un second fetch.
    r2:handle_async(query("peron.y", 28), function() end)
    assert.are.equal(1, fetched)
  end)
  it("handle_async retombe sur le cache si le DHT ne répond pas", function()
    put_peron()
    -- Le store ne rend sa valeur qu'à partir du second appel : le fast-path voie
    -- nil, le lookup DHT ne trouve rien, le repli retrouve la valeur arrivée entre-temps.
    local underlying = s
    local calls = 0
    local delayed = {
      get = function(key)
        calls = calls + 1
        if calls > 1 then return underlying.get(key) end
        return nil
      end,
      put = function(key, value) underlying.put(key, value) end,
      subscribe = function() end,
    }
    local dht = { get = function(self, key, cb) cb(nil) end }
    local r2 = resolver.new({ store = delayed, dht = dht, zone = "y", ttl = 300 })
    local response
    r2:handle_async(query("peron.y", 28), function(rep) response = rep end)
    assert.are.equal("20010db8000000000000000000000001", crypto.hex_encode(response:sub(-16)))
  end)
  it("déduplique les enregistrements identiques d'un set (RFC 2181 §5)", function()
    s.put(records.key "_services._dns-sd._udp", { kind = "set", name = "_services._dns-sd._udp", v = 2, entries = {
      un = { ts = os.time(), ttl = 300, records = { { type = 12, ttl = 300, target = "dnsdots" } } },
      deux = { ts = os.time(), ttl = 300, records = { { type = 12, ttl = 300, target = "dnsdots" } } }
    } })
    local response = r:handle(query("_services._dns-sd._udp.y", 12))
    assert.are.equal(0, string.byte(response, 4) % 16)
    assert.are.equal(1, count_answers(response))
  end)
  it("conserve les enregistrements distincts d'un set", function()
    s.put(records.key "_divers._udp", { kind = "set", name = "_divers._udp", v = 2, entries = {
      un = { ts = os.time(), ttl = 300, records = { { type = 12, ttl = 300, target = "dnsdots" } } },
      deux = { ts = os.time(), ttl = 300, records = { { type = 12, ttl = 300, target = "typ" } } }
    } })
    local response = r:handle(query("_divers._udp.y", 12))
    assert.are.equal(2, count_answers(response))
  end)
  it("handle_async répond SERVFAIL au délai global sans valeur en cache", function()
    local fired, cancelled = nil, false
    local loop = {}
    function loop:add_timer(t, fn) fired = fn return "timer" end
    function loop:cancel_timer() cancelled = true end
    local dht = { get = function(self, key, cb) end }
    local r2 = resolver.new({ store = store.new(nil), dht = dht, loop = loop, zone = "y", ttl = 300 })
    local response, rcode
    r2:handle_async(query("lent.y", 28), function(rep, rc) response, rcode = rep, rc end)
    assert.is_nil(response)
    fired()
    assert.are.equal(2, rcode)
    assert.are.equal(2, string.byte(response, 4) % 16)
  end)
  it("handle_async replie sur le store au délai global", function()
    put_peron()
    -- Valeur indisponible au fast-path, puis publiée avant l'échéance du timer.
    local underlying = s
    local available = false
    local delayed = {
      get = function(key) if available then return underlying.get(key) end return nil end,
      put = function(key, value) underlying.put(key, value) end,
      subscribe = function() end,
    }
    local fired, cancelled = nil, false
    local loop = {}
    function loop:add_timer(t, fn) fired = fn return "timer" end
    function loop:cancel_timer() cancelled = true end
    local dht = { get = function(self, key, cb) end }
    local r2 = resolver.new({ store = delayed, dht = dht, loop = loop, zone = "y", ttl = 300 })
    local response, rcode
    r2:handle_async(query("peron.y", 28), function(rep, rc) response, rcode = rep, rc end)
    assert.is_nil(response)
    available = true
    fired()
    assert.are.equal("20010db8000000000000000000000001", crypto.hex_encode(response:sub(-16)))
    assert.are.equal(0, string.byte(response, 4) % 16)
  end)
  it("mémorise un NXDOMAIN et ne relance pas le DHT", function()
    local lookups = 0
    local dht = { get = function(self, key, cb) lookups = lookups + 1; cb(nil) end }
    local r2 = resolver.new({ store = store.new(nil), dht = dht, zone = "y", ttl = 300 })
    local rc1, rc2
    r2:handle_async(query("absent.y", 28), function(_, rc) rc1 = rc end)
    r2:handle_async(query("absent.y", 28), function(_, rc) rc2 = rc end)
    assert.are.equal(3, rc1)
    assert.are.equal(3, rc2)
    assert.are.equal(1, lookups)
  end)
  it("invalide le cache négatif quand une valeur est publiée", function()
    local lookups = 0
    local dht = { get = function(self, key, cb) lookups = lookups + 1; cb(nil) end }
    local s2 = store.new(nil)
    local r2 = resolver.new({ store = s2, dht = dht, zone = "y", ttl = 300 })
    r2:handle_async(query("absent.y", 28), function() end)
    assert.are.equal(1, lookups)
    -- `put` (publication locale) invalide l'entrée négative ; on la supprime
    -- ensuite pour être sûr que seule l'invalidation explique le nouveau lookup.
    s2.put(records.key "absent", { kind = "rrset", name = "absent", v = 2, ts = os.time(), ttl = 300, records = {} })
    s2.delete(records.key "absent")
    r2:handle_async(query("absent.y", 28), function() end)
    assert.are.equal(2, lookups)
  end)
  it("mémorise le SERVFAIL du délai global", function()
    local fired = nil
    local lookups = 0
    local loop = {}
    function loop:add_timer(t, fn) fired = fn return "timer" end
    function loop:cancel_timer() end
    local dht = { get = function(self, key, cb) lookups = lookups + 1 end }
    local r2 = resolver.new({ store = store.new(nil), dht = dht, loop = loop, zone = "y", ttl = 300 })
    local rc1, rc2
    r2:handle_async(query("lent.y", 28), function(_, rc) rc1 = rc end)
    fired()
    r2:handle_async(query("lent.y", 28), function(_, rc) rc2 = rc end)
    assert.are.equal(2, rc1)
    assert.are.equal(2, rc2)
    assert.are.equal(1, lookups)
  end)
  it("n'empoisonne pas le cache par un SERVFAIL de délai (TTL court distinct)", function()
    local fired = nil
    local lookups = 0
    local loop = {}
    function loop:add_timer(t, fn) fired = fn return "timer" end
    function loop:cancel_timer() end
    local dht = { get = function(self, key, cb) lookups = lookups + 1 end }
    -- `servfail_ttl = 0` : le SERVFAIL de délai n'est pas mémorisé du tout, la
    -- requête suivante relance donc le DHT (et se coalesce sur le lookup en vol).
    local r2 = resolver.new({ store = store.new(nil), dht = dht, loop = loop, zone = "y", ttl = 300, servfail_ttl = 0 })
    local rc1
    r2:handle_async(query("lent.y", 28), function(_, rc) rc1 = rc end)
    fired()
    r2:handle_async(query("lent.y", 28), function() end)
    assert.are.equal(2, rc1)
    -- Aucune entrée négative : la seconde requête repart en lookup (pas de
    -- SERVFAIL instantané servi depuis le cache).
    assert.are.equal(2, lookups)
  end)
  it("enregistre rétroactivement le NXDOMAIN après un SERVFAIL de délai", function()
    local fired = nil
    local lookups = 0
    local late_cb, cancel_calls = nil, 0
    local loop = {}
    function loop:add_timer(t, fn) fired = fn return "timer" end
    function loop:cancel_timer() end
    local dht = { get = function(self, key, cb)
      lookups = lookups + 1
      late_cb = cb
      return function() cancel_calls = cancel_calls + 1 end
    end }
    local r2 = resolver.new({ store = store.new(nil), dht = dht, loop = loop, zone = "y", ttl = 300 })
    local deliveries, rc1, rc3 = 0, nil, nil
    r2:handle_async(query("absent.y", 28), function(_, rc) deliveries = deliveries + 1 rc1 = rc end)
    fired()
    assert.are.equal(2, rc1)
    assert.are.equal(1, deliveries)
    -- Le désabonnement du lookup en vol ne doit pas être demandé au délai :
    -- c'est le callback tardif qui corrige le cache.
    assert.are.equal(0, cancel_calls)
    assert.is_not_nil(late_cb)
    late_cb(nil)
    -- La requête déjà livrée n'est pas rappelée (pas de double réponse).
    assert.are.equal(1, deliveries)
    -- Les requêtes suivantes voient NXDOMAIN, sans nouveau lookup.
    r2:handle_async(query("absent.y", 28), function(_, rc) rc3 = rc end)
    assert.are.equal(3, rc3)
    assert.are.equal(1, lookups)
  end)
  it("garde le NXDOMAIN mémorisé d'un vrai lookup sans valeur", function()
    local lookups = 0
    local dht = { get = function(self, key, cb) lookups = lookups + 1; cb(nil) end }
    local r2 = resolver.new({ store = store.new(nil), dht = dht, zone = "y", ttl = 300 })
    local rc1, rc2, rc3
    r2:handle_async(query("absent.y", 28), function(_, rc) rc1 = rc end)
    r2:handle_async(query("absent.y", 28), function(_, rc) rc2 = rc end)
    r2:handle_async(query("absent.y", 28), function(_, rc) rc3 = rc end)
    assert.are.equal(3, rc1)
    assert.are.equal(3, rc2)
    assert.are.equal(3, rc3)
    assert.are.equal(1, lookups)
  end)
  it("handle_async annule le délai quand le DHT répond d'abord", function()
    local fired, cancelled = nil, false
    local loop = {}
    function loop:add_timer(t, fn) fired = fn return "timer" end
    function loop:cancel_timer() cancelled = true end
    local remote = { kind = "rrset", name = "vite", v = 2, ts = os.time(), ttl = 300,
      records = { { type = 28, ttl = 300, rdata = "20010db8000000000000000000000004" } } }
    local dht = { get = function(self, key, cb) cb(remote) end }
    local r2 = resolver.new({ store = s, dht = dht, loop = loop, zone = "y", ttl = 300 })
    local response, rcode
    r2:handle_async(query("vite.y", 28), function(rep, rc) response, rcode = rep, rc end)
    assert.are.equal("20010db8000000000000000000000004", crypto.hex_encode(response:sub(-16)))
    assert.are.equal(0, string.byte(response, 4) % 16)
    assert.is_true(cancelled)
    -- Le délai déclenché plus tard est sans effet : `settled` arrête le repli.
    fired()
  end)
end)

describe("resolver new_multi", function()
  local sx, sz, m
  before_each(function()
    sx = store.new(nil)
    sx.put(records.key "a", { kind = "rrset", name = "a", v = 2, ts = os.time(), ttl = 300,
      records = { { type = 28, ttl = 300, rdata = "20010db80000000000000000000000aa" } } })
    sz = store.new(nil)
    sz.put(records.key "a", { kind = "rrset", name = "a", v = 2, ts = os.time(), ttl = 300,
      records = { { type = 28, ttl = 300, rdata = "20010db80000000000000000000000bb" } } })
    m = resolver.new_multi { resolver.new({ store = sx, zone = "x", ttl = 300 }), resolver.new({ store = sz, zone = "ma-zone", ttl = 300 }) }
  end)
  it("aiguille a.x vers le résolveur x et a.ma-zone vers l'autre", function()
    local rx, rcx = m:handle(query("a.x", 28))
    assert.are.equal(0, rcx)
    assert.are.equal("20010db80000000000000000000000aa", crypto.hex_encode(rx:sub(-16)))
    assert.are.equal("a.x", answer_name(rx))
    local rz, rcz = m:handle(query("a.ma-zone", 28))
    assert.are.equal(0, rcz)
    assert.are.equal("20010db80000000000000000000000bb", crypto.hex_encode(rz:sub(-16)))
    assert.are.equal("a.ma-zone", answer_name(rz))
  end)
  it("aiguille aussi en handle_async", function()
    local response
    m:handle_async(query("a.ma-zone", 28), function(rep) response = rep end)
    -- rcode dans les flags (octets 3-4) : handle_async ne le rend pas séparément
    -- sur le chemin store.
    local flags = string.byte(response, 3) * 256 + string.byte(response, 4)
    assert.are.equal(0, flags - 0x8480)
    assert.are.equal("20010db80000000000000000000000bb", crypto.hex_encode(response:sub(-16)))
    assert.are.equal("a.ma-zone", answer_name(response))
  end)
  it("refuse un nom hors de toute zone", function()
    local response, rcode = m:handle(query("a.autre", 28))
    assert.are.equal(5, rcode)
    assert.are.equal(5, string.byte(response, 4) % 16)
    assert.are.equal(0, count_answers(response))
  end)
  it("traite l'apex comme le résolveur de la zone", function()
    -- Apex `x` : NXDOMAIN (3), exactement comme le résolveur x seul.
    local seul = resolver.new({ store = sx, zone = "x", ttl = 300 })
    local attendu, code_attendu = seul:handle(query("x", 28))
    local response, rcode = m:handle(query("x", 28))
    assert.are.equal(code_attendu, rcode)
    assert.are.equal(count_answers(attendu), count_answers(response))
    assert.are.equal(answer_name(attendu), answer_name(response))
    -- Apex `ma-zone` : le second résolveur est bien choisi, donc même réponse
    -- que le résolveur ma-zone seul.
    local seul2 = resolver.new({ store = sz, zone = "ma-zone", ttl = 300 })
    local attendu2, code2 = seul2:handle(query("ma-zone", 28))
    local reponse2, rcz = m:handle(query("ma-zone", 28))
    assert.are.equal(code2, rcz)
    assert.are.equal(count_answers(attendu2), count_answers(reponse2))
    assert.are.equal(answer_name(attendu2), answer_name(reponse2))
  end)
  it("n'aiguille pas sur un simple suffixe de chaîne", function()
    local mo = resolver.new_multi { resolver.new({ store = sx, zone = "one", ttl = 300 }) }
    -- `a.phone` ne finit pas par `.one` : hors zone, donc REFUSED.
    local response, rcode = mo:handle(query("a.phone", 28))
    assert.are.equal(5, rcode)
    assert.are.equal(5, string.byte(response, 4) % 16)
  end)
  it("expose la liste des résolveurs", function()
    assert.are.equal(2, #m.resolvers)
    assert.are.equal("x", m.resolvers[1].zone)
    assert.are.equal("ma-zone", m.resolvers[2].zone)
  end)
end)
