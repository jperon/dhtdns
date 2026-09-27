require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local config = require "lib.config"

local function temp_config(text)
  local path = os.tmpname()
  local file = assert(io.open(path, "wb"))
  file:write(text)
  file:close()
  return path
end

describe("config", function()
  it("charge une configuration complète", function()
    local path = temp_config([==[
[node]
name = "node1"
port = 6000
id_file = "/tmp/dhtdns-node.id"
[group]
psk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
peers = ["[2001:db8::1]:5354"]
[dns]
zone = "y"
[host]
name = "peron"
[[services]]
name = "_http._tcp"
port = 8080
target = "peron"
]==])
    local cfg = assert(config.load(path))
    assert.are.equal("peron.y", cfg.host_fqdn)
    assert.are.equal(32, #cfg.psk_bin)
    assert.are.equal("_http._tcp", cfg.services[1].name)
    assert.are.equal(6000, cfg.node.port)
    os.remove(path)
  end)
  it("applique les valeurs par défaut", function()
    local defaults = config.defaults()
    assert.are.equal("/var/lib/dhtdns", defaults.node.state_dir)
    assert.are.equal(8053, defaults.dns.port)
    local path = temp_config('[host]\nname = "peron"\n[group]\npsk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"\n')
    local cfg = assert(config.load(path))
    assert.are.equal("y", cfg.dns.zone)
    assert.are.equal(300, cfg.dns.ttl)
    os.remove(path)
  end)
  it("lit une PSK depuis un fichier", function()
    local psk_path = os.tmpname()
    local psk_file = assert(io.open(psk_path, "wb"))
    psk_file:write("0123456789abcdef 0123456789abcdef\n0123456789abcdef 0123456789abcdef\n")
    psk_file:close()
    local path = temp_config('[host]\nname = "peron"\n[group]\npsk_file = "' .. psk_path .. '"\n')
    local cfg = assert(config.load(path))
    assert.are.equal(32, #cfg.psk_bin)
    os.remove(path)
    os.remove(psk_path)
  end)
  it("rejette une configuration sans PSK", function()
    local path = temp_config('[host]\nname = "peron"\n')
    assert.has_error(function() config.load(path) end)
    os.remove(path)
  end)
  it("rejette un peer mal formé", function()
    local path = temp_config('[host]\nname = "peron"\n[group]\npsk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"\npeers = ["2001:db8::1"]\n')
    assert.has_error(function() config.load(path) end)
    os.remove(path)
  end)
  it("utilise node.name quand [host] est absent", function()
    local path = temp_config('[node]\nname = "peron"\n[group]\npsk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"\n[dns]\nzone = "y"\n')
    local cfg = assert(config.load(path))
    assert.are.equal("peron.y", cfg.host_fqdn)
    assert.are.equal("peron", cfg.host.name)
    os.remove(path)
  end)
  it("utilise node.name quand host.name est vide", function()
    local path = temp_config('[node]\nname = "peron"\n[group]\npsk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"\n[host]\nname = ""\n')
    local cfg = assert(config.load(path))
    assert.are.equal("peron.y", cfg.host_fqdn)
    assert.are.equal("peron", cfg.host.name)
    os.remove(path)
  end)
  it("utilise host.name lorsqu'il est défini", function()
    local path = temp_config('[node]\nname = "peron"\n[group]\npsk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"\n[host]\nname = "alice"\n')
    local cfg = assert(config.load(path))
    assert.are.equal("alice.y", cfg.host_fqdn)
    assert.are.equal("alice", cfg.host.name)
    os.remove(path)
  end)
  it("rejette un host.name contenant un point", function()
    local path = temp_config('[node]\nname = "peron"\n[group]\npsk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"\n[host]\nname = "a.b"\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("label simple"), tostring(err))
    os.remove(path)
  end)
  it("réduit à son premier label un node.name FQDN utilisé par défaut", function()
    local path = temp_config('[node]\nname = "a.b.c"\n[group]\npsk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"\n')
    local cfg = assert(config.load(path))
    assert.are.equal("a", cfg.host.name)
    assert.are.equal("a.y", cfg.host_fqdn)
    -- node.name reste le nom complet : c'est l'identité du nœud, pas celle
    -- de l'hôte publié.
    assert.are.equal("a.b.c", cfg.node.name)
    os.remove(path)
  end)
end)
