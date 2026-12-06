require "moonscript"
package.moonpath = "?.moon;lib/?.moon;" .. package.moonpath
local cli = require "dhtdns"
local config = require "lib.config"

local PSK1 = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
local PSK2 = "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"

local function temp_config(text)
  local path = os.tmpname()
  local file = assert(io.open(path, "wb"))
  file:write(text)
  file:close()
  return path
end

describe("CLI dhtdns", function()
  it("parse run --config", function()
    cli.parse_args({"run", "--config", "a.toml"})
    assert.is_true(cli.main ~= nil)
  end)
  it("parse config before run", function()
    assert.has_no.errors(function() cli.parse_args({"--config", "a.toml", "run"}) end)
  end)
end)

describe("CLI dhtdns : choix du groupe pour resolve", function()
  local function two_groups()
    local path = temp_config('[host]\nname = "peron"\n[[groups]]\nzone = "x"\npsk = "' .. PSK1 ..
      '"\npeers = []\n[[groups]]\nzone = "z"\npsk = "' .. PSK2 .. '"\npeers = []\n')
    local cfg = assert(config.load(path))
    os.remove(path)
    return cfg
  end
  it("retient le groupe dont la zone est un suffixe du nom", function()
    local cfg = two_groups()
    assert.are.equal("x", cli.pick_group(cfg, "b.x").zone)
    assert.are.equal("z", cli.pick_group(cfg, "c.z").zone)
    -- le nom peut être une valeur simple de la zone
    assert.are.equal("z", cli.pick_group(cfg, "mail.z").zone)
  end)
  it("retombe sur le premier groupe hors zone", function()
    local cfg = two_groups()
    -- apex de zone exclu, point final de zone exclu
    assert.are.equal("x", cli.pick_group(cfg, "x").zone)
    assert.are.equal("x", cli.pick_group(cfg, "phone").zone)
    -- `ax` n'est pas dans la zone `x`
    assert.are.equal("x", cli.pick_group(cfg, "ax").zone)
  end)
end)

describe("CLI dhtdns : publication de l'adresse locale du groupe", function()
  local store = require "lib.store"
  local records = require "lib.records"
  local crypto = require "lib.crypto"

  -- Remonte les valeurs publiées par `cli.publish` avec un nœud factice : pas
  -- de réseau, seul l'aiguillage vers `records.build` est vérifié (c'est là
  -- qu'une variable hors de portée faisait perdre silencieusement les deux
  -- adresses du rrset principal).
  local function publish_with(address, address4)
    local put = {}
    local node = { put = function(_, key, value) put[key] = value end }
    local path = os.tmpname()
    local store_obj = store.new(path)
    local cfg = {
      node = { port = 5354 },
      host = { name = "peron" },
      dns = { ttl = 300 },
      services = {},
      hosts = {},
    }
    local id = crypto.hex_encode(crypto.random_bytes(20))
    local values = cli.publish(node, store_obj, cfg, id, nil, address, address4)
    os.remove(path)
    return values, put
  end

  it("publie l'AAAA et l'A du groupe dans le rrset du nom principal", function()
    local values, put = publish_with("200:1:db8::1", "192.168.1.20")
    local rrset = values[records.key "peron"]
    assert.is_not_nil(rrset)
    assert.are.equal(2, #rrset.records)
    assert.are.equal(28, rrset.records[1].type)
    assert.are.equal(1, rrset.records[2].type)
    assert.are.equal("\192\168\1\20", crypto.hex_decode(rrset.records[2].rdata))
    -- Les valeurs partent aussi dans le nœud (donc sur le fil vers les pairs).
    assert.are.equal(rrset, put[records.key "peron"])
  end)

  it("omet l'AAAA pour un groupe inet et ne garde que le A", function()
    local values, put = publish_with(nil, "192.168.1.20")
    local rrset = values[records.key "peron"]
    assert.are.equal(1, #rrset.records)
    assert.are.equal(1, rrset.records[1].type)
    assert.are.equal("\192\168\1\20", crypto.hex_decode(rrset.records[1].rdata))
    assert.are.equal(rrset, put[records.key "peron"])
  end)

  it("omet le A pour un groupe inet6 et ne garde que l'AAAA", function()
    local values, put = publish_with("200:1:db8::1", nil)
    local rrset = values[records.key "peron"]
    assert.are.equal(1, #rrset.records)
    assert.are.equal(28, rrset.records[1].type)
    assert.are.equal(rrset, put[records.key "peron"])
  end)

  it("fusionne les PTR agrégés au lieu de les écraser à la republication", function()
    local path = os.tmpname()
    local store_obj = store.new(path)
    local ptr_key = records.key "_dhtdns._udp"
    local foreign_id = crypto.hex_encode(crypto.random_bytes(20))
    local foreign = records.build({
      host = "alice",
      origin = foreign_id,
      ttl = 300,
      services = { { name = "_dhtdns._udp", port = 5354, instance = "alice", target = "alice", txt = { v = "1", id = foreign_id } } },
      ts = os.time(),
    })
    store_obj.put(ptr_key, foreign[ptr_key])
    local put = {}
    local node = { put = function(_, key, value) put[key] = value end }
    local cfg = {
      node = { port = 5354 },
      host = { name = "peron" },
      dns = { ttl = 300 },
      services = {},
      hosts = {},
    }
    local id = crypto.hex_encode(crypto.random_bytes(20))
    cli.publish(node, store_obj, cfg, id, nil, "200:1:db8::1", nil)
    local merged = store_obj.get(ptr_key)
    assert.are.equal(2, (function() local n = 0; for _ in pairs(merged.entries) do n = n + 1 end; return n end)())
    assert.are.equal(2, (function() local n = 0; for _ in pairs(put[ptr_key].entries) do n = n + 1 end; return n end)())
    os.remove(path)
  end)

  it("relit le set par find_value avant de republier (lecture-modification-écriture)", function()
    local path = os.tmpname()
    local store_obj = store.new(path)
    local ptr_key = records.key "_dhtdns._udp"
    local function foreign_set(host)
      local other_id = crypto.hex_encode(crypto.random_bytes(20))
      local values = records.build({
        host = host,
        origin = other_id,
        ttl = 300,
        services = { { name = "_dhtdns._udp", port = 5354, instance = host, target = host, txt = { v = "1", id = other_id } } },
        ts = os.time(),
      })
      return values[ptr_key]
    end
    store_obj.put(ptr_key, foreign_set "alice")
    local remote = foreign_set "bob"
    local fetched = 0
    local saw_ptr = false
    local put = {}
    local node = {
      put = function(_, key, value) put[key] = value end,
      fetch = function(_, key, cb)
        fetched = fetched + 1
        if key == ptr_key then
          saw_ptr = true
          cb(remote)
        end
      end,
    }
    local cfg = {
      node = { port = 5354 },
      host = { name = "peron" },
      dns = { ttl = 300 },
      services = {},
      hosts = {},
    }
    local id = crypto.hex_encode(crypto.random_bytes(20))
    cli.publish(node, store_obj, cfg, id, nil, "200:1:db8::1", nil)
    -- Deux `set` sont publiés : `_dhtdns._udp` et `_services._dns-sd._udp`.
    assert.are.equal(2, fetched)
    assert.is_true(saw_ptr)
    local function count(value)
      local n = 0
      for _ in pairs(value.entries) do n = n + 1 end
      return n
    end
    -- alice (locale) + bob (relu par find_value) + peron (la nôtre).
    assert.are.equal(3, count(store_obj.get(ptr_key)))
    assert.are.equal(3, count(put[ptr_key]))
    os.remove(path)
  end)
end)

describe("CLI dhtdns : selftest sur un noyau sans IPv6", function()
  it("ne plante pas quand socket_udp() échoue (régression Kobo Mini)", function()
    -- La Kobo Mini a `# CONFIG_IPV6 is not set` : `socket(AF_INET6)` rend
    -- EAFNOSUPPORT, donc `socket_udp()` rend nil. Le selftest doit alors
    -- ouvrir un vrai socket AF_INET. Le code compilait
    -- `dhtmod.socket_udp()("inet")` (piège MoonScript : `f! "inet"` appelle
    -- le résultat de `f()`), et plantait sur nil — mesuré sur la machine :
    -- « dhtdns: [string "dhtdns"]:379: attempt to call a nil value ».
    local dhtmod = require "dhtmod"
    local cli = require "dhtdns"
    local saved_socket_udp = dhtmod.socket_udp
    local saved_write = io.write
    local ran, result
    dhtmod.socket_udp = function()
      return nil, "Address family not supported by protocol"
    end
    io.write = function() end
    ran, result = pcall(cli.selftest)
    io.write = saved_write
    dhtmod.socket_udp = saved_socket_udp
    assert.is_true(ran, "selftest a levé : " .. tostring(result))
    assert.is_true(result)
  end)
end)

describe("CLI dhtdns : rendu des enregistrements par resolve", function()
  local cli = require "dhtdns"

  it("rend un A en quad pointé (pas l'hex du rdata)", function()
    -- Mesuré sur la Kobo Mini : `resolve kobo 1` affichait « 0a23087b », l'hex
    -- brut du rdata, faute d'une branche pour le type 1 dans `show_record`.
    local line = cli.show_record({ type = 1, rdata = "0a23087b" }, 1, "y")
    assert.are.equal("10.35.8.123", line)
  end)

  it("rend un AAAA en texte", function()
    local line = cli.show_record({ type = 28, rdata = "20010db8000000000000000000000001" }, 28, "y")
    assert.are.equal("2001:db8::1", line)
  end)
end)

describe("CLI dhtdns : adresses locales du groupe", function()
  local cli = require "dhtdns"
  local net = require "lib.net"
  local saved_ipv4, saved_ipv6

  before_each(function()
    saved_ipv4, saved_ipv6 = net.own_ipv4, net.own_ipv6
  end)
  after_each(function()
    net.own_ipv4, net.own_ipv6 = saved_ipv4, saved_ipv6
  end)

  it("découvre l'IPv4 quand address4 vaut la chaîne vide", function()
    -- `""` est truthy en Lua : sans traitement explicite, `config.node.address4 or
    -- net.own_ipv4(...)` ne découvrait jamais (lib/config.moon l.153 accepte "").
    local calls, seen_peers = 0, nil
    local peers = { "10.0.0.1:5354" }
    net.own_ipv4 = function(list)
      calls = calls + 1
      seen_peers = list
      return "10.0.0.5"
    end
    local address, address4 = cli.local_addresses({ node = { address4 = "" } },
      { address_family = "inet", peers = peers })
    assert.is_nil(address)
    assert.are.equal("10.0.0.5", address4)
    assert.are.equal(1, calls)
    assert.are.same(peers, seen_peers)
  end)

  it("garde address4 explicite prioritaire sur la découverte", function()
    local calls = 0
    net.own_ipv4 = function()
      calls = calls + 1
      return "10.0.0.5"
    end
    local _, address4 = cli.local_addresses({ node = { address4 = "192.168.1.20" } },
      { address_family = "inet", peers = {} })
    assert.are.equal("192.168.1.20", address4)
    assert.are.equal(0, calls)
  end)
end)
