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
  it("charge une configuration au format pkgs.formats.toml (tableau multiligne)", function()
    local path = temp_config([==[
[node]
name = "node1"
port = 6000
[group]
psk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
peers = [
    "[2001:db8::1]:5354",
    "[2001:db8::2]:5354",
]
[dns]
zone = "y"
[host]
name = "peron"
]==])
    local cfg = assert(config.load(path))
    assert.are.equal("peron.y", cfg.host_fqdn)
    assert.are.equal(32, #cfg.psk_bin)
    assert.are.equal(2, #cfg.groups[1].peers)
    assert.are.equal("[2001:db8::1]:5354", cfg.groups[1].peers[1])
    assert.are.equal("[2001:db8::2]:5354", cfg.groups[1].peers[2])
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
  it("charge des entrées [[hosts]] valides", function()
    local path = temp_config([==[
[host]
name = "peron"
[group]
psk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
[[hosts]]
name = "imprimante"
address = "200:1234::1"
address4 = "192.168.1.20"
[[hosts]]
name = "nas"
address4 = "10.0.0.9"
]==])
    local cfg = assert(config.load(path))
    assert.are.equal(2, #cfg.hosts)
    assert.are.equal("imprimante", cfg.hosts[1].name)
    assert.are.equal("200:1234::1", cfg.hosts[1].address)
    assert.are.equal("192.168.1.20", cfg.hosts[1].address4)
    assert.are.equal("nas", cfg.hosts[2].name)
    assert.is_nil(cfg.hosts[2].address)
    os.remove(path)
  end)
  it("expose une liste hosts vide par défaut", function()
    local path = temp_config('[host]\nname = "peron"\n[group]\npsk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"\n')
    local cfg = assert(config.load(path))
    assert.are.same({}, cfg.hosts)
    os.remove(path)
  end)
  it("rejette une entrée [[hosts]] sans nom", function()
    local path = temp_config('[host]\nname = "peron"\n[group]\npsk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"\n[[hosts]]\naddress4 = "192.168.1.20"\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("hosts.name est requis"), tostring(err))
    os.remove(path)
  end)
  it("rejette une entrée [[hosts]] sans adresse", function()
    local path = temp_config('[host]\nname = "peron"\n[group]\npsk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"\n[[hosts]]\nname = "imprimante"\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("address"), tostring(err))
    os.remove(path)
  end)
  it("rejette une address4 IPv4 invalide", function()
    local path = temp_config('[host]\nname = "peron"\n[group]\npsk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"\n[[hosts]]\nname = "imprimante"\naddress4 = "300.1.1.1"\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("address4"), tostring(err))
    os.remove(path)
  end)
  it("rejette un [[hosts]] dont le nom contient un point", function()
    local path = temp_config('[host]\nname = "peron"\n[group]\npsk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"\n[[hosts]]\nname = "a.b"\naddress4 = "192.168.1.20"\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("label simple"), tostring(err))
    os.remove(path)
  end)
  it("rejette un [[hosts]] dont le nom égale host.name", function()
    local path = temp_config('[host]\nname = "peron"\n[group]\npsk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"\n[[hosts]]\nname = "peron"\naddress4 = "192.168.1.20"\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("ne peut pas être"), tostring(err))
    os.remove(path)
  end)
  it("rejette toute address4 qui n'est pas une IPv4 pointée", function()
    local psk = '[host]\nname = "peron"\n[group]\npsk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"\n'
    for _, bad in ipairs { "1.2.3", "1.2.3.4.5", "1..2.3", "1.2.3.4.", "a.b.c.d", "::1" } do
      local path = temp_config(psk .. '[[hosts]]\nname = "imprimante"\naddress4 = "' .. bad .. '"\n')
      local ok, err = pcall(config.load, path)
      assert.is_false(ok, bad)
      assert.is_truthy(tostring(err):match("address4"), tostring(err))
      os.remove(path)
    end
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

local PSK1 = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
local PSK2 = "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"

describe("config : [[groups]]", function()
  it("expose un groupe unique depuis la forme historique", function()
    local path = temp_config('[host]\nname = "peron"\n[group]\npsk = "' .. PSK1 .. '"\npeers = ["[2001:db8::1]:5354"]\n')
    local cfg = assert(config.load(path))
    assert.are.equal(1, #cfg.groups)
    assert.are.equal("y", cfg.groups[1].zone)
    assert.are.equal(cfg.psk_bin, cfg.groups[1].psk_bin)
    assert.are.equal(32, #cfg.groups[1].psk_bin)
    assert.are.same({ "[2001:db8::1]:5354" }, cfg.groups[1].peers)
    assert.are.same(cfg.groups[1].peers, cfg.group.peers)
    os.remove(path)
  end)
  it("reprend [dns] zone dans le groupe historique", function()
    local path = temp_config('[host]\nname = "peron"\n[group]\npsk = "' .. PSK1 .. '"\n[dns]\nzone = "z"\n')
    local cfg = assert(config.load(path))
    assert.are.equal("z", cfg.groups[1].zone)
    assert.are.equal("z", cfg.dns.zone)
    assert.are.equal("peron.z", cfg.host_fqdn)
    os.remove(path)
  end)
  it("charge plusieurs groupes dans l'ordre du fichier", function()
    local path = temp_config([==[
[host]
name = "peron"
[[groups]]
zone = "y"
psk = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
peers = ["[2001:db8::1]:5354"]
[[groups]]
zone = "famille"
psk = "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"
peers = []
]==])
    local cfg = assert(config.load(path))
    assert.are.equal(2, #cfg.groups)
    assert.are.equal("y", cfg.groups[1].zone)
    assert.are.equal("famille", cfg.groups[2].zone)
    assert.are.same({ "[2001:db8::1]:5354" }, cfg.groups[1].peers)
    assert.are.same({}, cfg.groups[2].peers)
    -- les champs hérités décrivent le premier groupe
    assert.are.equal("y", cfg.dns.zone)
    assert.are.equal(cfg.groups[1].psk_bin, cfg.psk_bin)
    assert.are.equal("peron.y", cfg.host_fqdn)
    assert.are.equal(PSK1, cfg.group.psk)
    os.remove(path)
  end)
  it("lit la PSK d'un groupe depuis un fichier", function()
    local psk_path = os.tmpname()
    local psk_file = assert(io.open(psk_path, "wb"))
    psk_file:write(PSK1 .. "\n")
    psk_file:close()
    local path = temp_config('[host]\nname = "peron"\n[[groups]]\nzone = "y"\npsk_file = "' .. psk_path .. '"\n[[groups]]\nzone = "famille"\npsk = "' .. PSK2 .. '"\n')
    local cfg = assert(config.load(path))
    assert.are.equal(32, #cfg.groups[1].psk_bin)
    assert.are.equal(32, #cfg.groups[2].psk_bin)
    os.remove(path)
    os.remove(psk_path)
  end)
  it("refuse deux groupes de même zone", function()
    local path = temp_config('[host]\nname = "peron"\n[[groups]]\nzone = "y"\npsk = "' .. PSK1 .. '"\n[[groups]]\nzone = "y"\npsk = "' .. PSK2 .. '"\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("chevauchent"), tostring(err))
    os.remove(path)
  end)
  it("refuse une zone qui est suffixe d'une autre", function()
    local path = temp_config('[host]\nname = "peron"\n[[groups]]\nzone = "a.y"\npsk = "' .. PSK1 .. '"\n[[groups]]\nzone = "y"\npsk = "' .. PSK2 .. '"\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("chevauchent"), tostring(err))
    os.remove(path)
  end)
  it("refuse deux groupes de même PSK", function()
    local path = temp_config('[host]\nname = "peron"\n[[groups]]\nzone = "y"\npsk = "' .. PSK1 .. '"\n[[groups]]\nzone = "famille"\npsk = "' .. PSK1 .. '"\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("mê%me PSK"), tostring(err))
    os.remove(path)
  end)
  it("refuse une zone invalide", function()
    for _, bad in ipairs { "Y", ".y", "y.", "a..b", "", "a b", "a_y" } do
      local path = temp_config('[host]\nname = "peron"\n[[groups]]\nzone = "' .. bad .. '"\npsk = "' .. PSK1 .. '"\n')
      local ok, err = pcall(config.load, path)
      assert.is_false(ok, bad)
      assert.is_truthy(tostring(err):match("zone invalide"), tostring(err))
      os.remove(path)
    end
  end)
  it("refuse un groupe sans zone", function()
    local path = temp_config('[host]\nname = "peron"\n[[groups]]\npsk = "' .. PSK1 .. '"\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("zone invalide"), tostring(err))
    os.remove(path)
  end)
  it("refuse [group] en même temps que [[groups]]", function()
    local path = temp_config('[host]\nname = "peron"\n[group]\npsk = "' .. PSK1 .. '"\n[[groups]]\nzone = "y"\npsk = "' .. PSK2 .. '"\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("exclusifs"), tostring(err))
    os.remove(path)
  end)
  it("refuse [group].peers en même temps que [[groups]]", function()
    local path = temp_config('[host]\nname = "peron"\n[group]\npeers = ["[2001:db8::1]:5354"]\n[[groups]]\nzone = "y"\npsk = "' .. PSK1 .. '"\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("exclusifs"), tostring(err))
    os.remove(path)
  end)
  it("refuse [dns] zone en même temps que [[groups]]", function()
    local path = temp_config('[host]\nname = "peron"\n[dns]\nzone = "z"\n[[groups]]\nzone = "y"\npsk = "' .. PSK1 .. '"\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("exclusifs"), tostring(err))
    os.remove(path)
  end)
  it("accepte [dns] sans zone en même temps que [[groups]]", function()
    local path = temp_config('[host]\nname = "peron"\n[dns]\nttl = 60\n[[groups]]\nzone = "y"\npsk = "' .. PSK1 .. '"\n')
    local cfg = assert(config.load(path))
    assert.are.equal(60, cfg.dns.ttl)
    assert.are.equal("y", cfg.dns.zone)
    os.remove(path)
  end)
  it("refuse un groupe sans PSK", function()
    local path = temp_config('[host]\nname = "peron"\n[[groups]]\nzone = "y"\n[[groups]]\nzone = "famille"\npsk = "' .. PSK2 .. '"\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("groups%[1%] : PSK"), tostring(err))
    os.remove(path)
  end)
  it("refuse un peer invalide dans un groupe", function()
    local path = temp_config('[host]\nname = "peron"\n[[groups]]\nzone = "y"\npsk = "' .. PSK1 .. '"\npeers = ["2001:db8::1"]\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("adresse peer invalide"), tostring(err))
    os.remove(path)
  end)
end)

describe("config : IPv4", function()
  local function load_ipv4(text)
    local path = temp_config(text)
    local cfg = assert(config.load(path))
    os.remove(path)
    return cfg
  end

  it("charge un groupe inet avec peers IPv4", function()
    local cfg = load_ipv4('[host]\nname = "peron"\n[node]\naddress_family = "inet"\n[[groups]]\nzone = "y"\npsk = "' .. PSK1 .. '"\npeers = ["192.168.1.20:5354"]\n')
    assert.are.equal("inet", cfg.node.address_family)
    assert.are.equal("inet", cfg.groups[1].address_family)
    assert.are.same({ "192.168.1.20:5354" }, cfg.groups[1].peers)
  end)

  it("accepte un [[groups]] inet sans address_family explicite sur [node] héritant d inet", function()
    local cfg = load_ipv4('[host]\nname = "peron"\n[node]\naddress_family = "inet"\n[[groups]]\nzone = "y"\npsk = "' .. PSK1 .. '"\npeers = ["10.0.0.9:5354"]\n')
    assert.are.equal("inet", cfg.groups[1].address_family)
  end)

  it("hérite de [node] quand address_family n'est pas sur le groupe", function()
    local cfg = load_ipv4('[host]\nname = "peron"\n[node]\naddress_family = "inet"\n[[groups]]\nzone = "y"\npsk = "' .. PSK1 .. '"\n[[groups]]\nzone = "z"\npsk = "' .. PSK2 .. '"\n')
    assert.are.equal("inet", cfg.groups[1].address_family)
    assert.are.equal("inet", cfg.groups[2].address_family)
  end)

  it("définit address_family par défaut à inet6", function()
    local cfg = load_ipv4('[host]\nname = "peron"\n[group]\npsk = "' .. PSK1 .. '"\npeers = ["[2001:db8::1]:5354"]\n')
    assert.are.equal("inet6", cfg.node.address_family)
    assert.are.equal("inet6", cfg.groups[1].address_family)
  end)

  it("refuse un peer IPv6 dans un groupe inet", function()
    local path = temp_config('[host]\nname = "peron"\n[node]\naddress_family = "inet"\n[group]\npsk = "' .. PSK1 .. '"\npeers = ["[2001:db8::1]:5354"]\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("de famille inet6 pour un groupe inet"), tostring(err))
    os.remove(path)
  end)

  it("refuse un peer IPv4 dans un groupe inet6", function()
    local path = temp_config('[host]\nname = "peron"\n[group]\npsk = "' .. PSK1 .. '"\npeers = ["192.168.1.20:5354"]\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("de famille inet pour un groupe inet6"), tostring(err))
    os.remove(path)
  end)

  it("refuse une passerelle SOCKS5 IPv6 pour un groupe inet", function()
    local path = temp_config('[host]\nname = "peron"\n[node]\naddress_family = "inet"\nsocks5_udp = "[2001:db8::1]:1080"\n[group]\npsk = "' .. PSK1 .. '"\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("de famille inet6 pour un groupe inet"), tostring(err))
    os.remove(path)
  end)

  it("accepte une passerelle SOCKS5 IPv4 pour un groupe inet", function()
    local cfg = load_ipv4('[host]\nname = "peron"\n[node]\naddress_family = "inet"\nsocks5_udp = "127.0.0.1:1080"\n[group]\npsk = "' .. PSK1 .. '"\n')
    assert.are.equal("127.0.0.1:1080", cfg.groups[1].socks5_udp)
  end)

  it("refuse un address_family inconnu", function()
    local path = temp_config('[host]\nname = "peron"\n[node]\naddress_family = "inet12"\n[group]\npsk = "' .. PSK1 .. '"\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("address_family"), tostring(err))
    os.remove(path)
  end)

  it("refuse une address4 IPv4 invalide", function()
    local path = temp_config('[host]\nname = "peron"\n[node]\naddress_family = "inet"\naddress4 = "300.1.1.1"\n[group]\npsk = "' .. PSK1 .. '"\n')
    local ok, err = pcall(config.load, path)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match("address4"), tostring(err))
    os.remove(path)
  end)

  it("accepte une address4 IPv4 valide", function()
    local cfg = load_ipv4('[host]\nname = "peron"\n[node]\naddress_family = "inet"\naddress4 = "192.168.1.5"\n[group]\npsk = "' .. PSK1 .. '"\n')
    assert.are.equal("192.168.1.5", cfg.node.address4)
  end)

  it("déduit la famille du service DNS de dns.listen", function()
    local cfg = load_ipv4('[host]\nname = "peron"\n[group]\npsk = "' .. PSK1 .. '"\n')
    assert.are.equal("inet", cfg.dns.address_family)
  end)

  it("le service DNS hérite de [node] quand celui-ci est explicite", function()
    local cfg = load_ipv4('[host]\nname = "peron"\n[node]\naddress_family = "inet6"\n[group]\npsk = "' .. PSK1 .. '"\n')
    assert.are.equal("inet6", cfg.dns.address_family)
  end)

  it("un [dns] address_family explicite prime sur tout", function()
    local cfg = load_ipv4('[host]\nname = "peron"\n[node]\naddress_family = "inet6"\n[dns]\naddress_family = "inet"\n[group]\npsk = "' .. PSK1 .. '"\n')
    assert.are.equal("inet", cfg.dns.address_family)
  end)

  it("deux groupes de familles différentes cohabitent", function()
    local cfg = load_ipv4('[host]\nname = "peron"\n[[groups]]\nzone = "y"\npsk = "' .. PSK1 .. '"\npeers = ["[2001:db8::1]:5354"]\naddress_family = "inet6"\n[[groups]]\nzone = "v4"\npsk = "' .. PSK2 .. '"\npeers = ["192.168.1.20:5354"]\naddress_family = "inet"\n')
    assert.are.equal(2, #cfg.groups)
    assert.are.equal("inet6", cfg.groups[1].address_family)
    assert.are.equal("inet", cfg.groups[2].address_family)
  end)
end)
