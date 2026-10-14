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
end)
