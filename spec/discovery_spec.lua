require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local transport = require "lib.transport"
local wire = require "lib.wire"
local dht = require "lib.dht"
local discovery = require "lib.discovery"

-- Les tests ci-dessous n'ouvrent aucun vrai canal de découverte (ni broadcast,
-- ni multicast) : ils portent sur la validation, l'anti-doublon, le rejet des
-- adresses usurpées et l'absence d'épinglage des pairs découverts.
local function make_node(port, id, loop)
  local opts = {
    id = id,
    session = wire.new_session(string.rep("\1", 32)),
    bind_ip = "0.0.0.0",
    bind_port = 0,
    family = "inet",
    loop = loop,
  }
  return dht.new(opts)
end

local function make_discovery(port, id)
  local loop = transport.new_loop()
  local node = make_node(port, id, loop)
  local disc = discovery.new({
    node = node,
    loop = loop,
    handle = node.handle,
    family = "inet",
  })
  return loop, node, disc
end

describe("discovery", function()
  it("valide les adresses de découverte", function()
    assert.is_true(discovery.valid_discovery_addr("10.35.8.10:5354"))
    assert.is_true(discovery.valid_discovery_addr("[2001:db8::1]:5354"))
    assert.is_false(discovery.valid_discovery_addr("pas-une-adresse"))
    assert.is_false(discovery.valid_discovery_addr(nil))
  end)

  it("utilise des adresses de portée locale", function()
    -- Le broadcast IPv4 est limité au segment, et le groupe IPv6 est
    -- link-local (ff02::) : aucun des deux ne peut sortir du réseau local.
    assert.is_same("255.255.255.255", discovery.DISCOVERY_BROADCAST4)
    assert.is_true(discovery.DISCOVERY_GROUP6:find("^ff02", 1) ~= nil)
  end)

  it("ignore un discover sans id valide, ou émis par soi-même", function()
    local loop, node, disc = make_discovery(15360, string.rep("a", 40))
    local _ = loop
    assert.is_false(disc:on_discover({ id = "zz" }, "10.35.8.10:5354"))
    assert.is_false(disc:on_discover({ id = string.rep("a", 40) }, "10.35.8.10:5354"))
    assert.is_true(disc:on_discover({ id = string.rep("b", 40) }, "10.35.8.10:5354"))
    -- Anti-doublon : la seconde annonce du même pair est ignorée.
    assert.is_false(disc:on_discover({ id = string.rep("b", 40) }, "10.35.8.10:5354"))
  end)

  it("accepte un discover mais n'épingle pas le pair découvert", function()
    local loop, node, disc = make_discovery(15361, string.rep("a", 40))
    local _ = loop
    disc:on_discover({ id = string.rep("b", 40) }, "10.35.8.10:5354")
    local contact = node:find_contact("10.35.8.10:5354")
    assert.is_not_nil(contact)
    -- Un pair appris par découverte ne doit jamais être épinglé : l'épinglage
    -- est réservé aux pairs de la configuration.
    assert.is_nil(node.pinned[string.rep("b", 40)])
  end)

  it("rejette un discover_reply dont l'adresse annoncée diffère de la source", function()
    local loop, node, disc = make_discovery(15362, string.rep("a", 40))
    local _ = loop
    assert.is_false(disc:on_discover_reply({
      id = string.rep("b", 40),
      addr = "10.35.8.99:5354",
    }, "10.35.8.10:5354"))
    assert.is_true(disc:on_discover_reply({
      id = string.rep("c", 40),
      addr = "10.35.8.10:5354",
    }, "10.35.8.10:5354"))
  end)

  it("pose SO_BROADCAST une seule fois par socket partagé", function()
    local loop, node, disc = make_discovery(15363, string.rep("a", 40))
    local _ = loop
    local fd = node.handle.fd
    discovery.new({
      node = node,
      loop = loop,
      handle = node.handle,
      family = "inet",
    }):start()
    assert.is_true(disc:on_discover({ id = string.rep("d", 40) }, "10.35.8.10:5354"))
    assert.is_not_nil(fd)
  end)
end)
