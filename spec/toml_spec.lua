require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local parse = require "lib.toml"

describe("toml", function()
  it("parse les tables, clés pointées et valeurs", function()
    local c = parse [==[
# commentaire
[node]
name = "a\nb"
port = 5354
ratio = 1.5
ok = true
peers = ["a", "b"]
meta = { path = "/x", count = 2 }
]==]
    assert.are.equal("a\nb", c.node.name)
    assert.are.equal(5354, c.node.port)
    assert.are.equal(1.5, c.node.ratio)
    assert.is_true(c.node.ok)
    assert.are.same({"a", "b"}, c.node.peers)
    assert.are.equal("/x", c.node.meta.path)
  end)
  it("parse les tableaux de tables", function()
    local c = parse [==[
[[services]]
name = "_http._tcp"
port = 80
[[services]]
name = "_ssh._tcp"
port = 22
]==]
    assert.are.equal(2, #c.services)
    assert.are.equal("_ssh._tcp", c.services[2].name)
  end)
  it("parse un tableau multiligne avec virgule finale", function()
    local c = parse [==[
[group]
peers = [
    "[200:81c7:7b37:a83a:da61:ba72:d4e6:cfe7]:5354",
    "[200:f47b:29ac:b70d:f276:ff96:8180:b1cd]:5354",
    "[200:a9e3:3d63:f14:a2aa:45d5:2a6a:6b00]:5354",
]
psk_file = "/var/lib/dhtdns/psk"
]==]
    assert.are.same({
      "[200:81c7:7b37:a83a:da61:ba72:d4e6:cfe7]:5354",
      "[200:f47b:29ac:b70d:f276:ff96:8180:b1cd]:5354",
      "[200:a9e3:3d63:f14:a2aa:45d5:2a6a:6b00]:5354",
    }, c.group.peers)
    assert.are.equal("/var/lib/dhtdns/psk", c.group.psk_file)
  end)
  it("parse un tableau multiligne sans virgule finale", function()
    local c = parse [==[
[group]
peers = [
    "[2001:db8::1]:5354",
    "[2001:db8::2]:5354"
]
]==]
    assert.are.same({ "[2001:db8::1]:5354", "[2001:db8::2]:5354" }, c.group.peers)
  end)
  it("rejette un tableau multiligne non fermé", function()
    local ok, err = pcall(parse, "peers = [\n    \"a\",\n")
    assert.is_false(ok)
    -- Le message vient de tinytoml, pas de l'ancien analyseur maison.
    assert.is_truthy(tostring(err):find("closing bracket", 1, true))
  end)
  it("rejette les entrées invalides", function()
    assert.has_error(function() parse "x = nope" end)
    assert.has_error(function() parse "a = " end)
    assert.has_error(function() parse "[a\nx = 1" end)
  end)
  it("prend le config généré par NixOS tel quel", function()
    -- Format exact de pkgs.formats.toml : tableau `peers` multi-lignes,
    -- crochets dans les chaînes, virgule finale, tables [[groups]].
    local c = parse [==[
[[groups]]
zone = "famille"
peers = [
  "[fd00::42]:5354",
  "[fd00::43]:5354",
]
psk_file = "/var/lib/dhtdns/psk"
]==]
    assert.are.equal(1, #c.groups)
    assert.are.equal("famille", c.groups[1].zone)
    assert.are.equal("/var/lib/dhtdns/psk", c.groups[1].psk_file)
    assert.are.same({ "[fd00::42]:5354", "[fd00::43]:5354" }, c.groups[1].peers)
  end)
  it("ne prend pas le # d'une chaîne pour un commentaire", function()
    local c = parse 'url = "http://a/#b" # vrai commentaire'
    assert.are.equal("http://a/#b", c.url)
  end)
  it("parse les chaînes littérales", function()
    local c = parse [[w = 'C:\x' # pas d'échappement en littéral
other = 'a # b']]
    assert.are.equal("C:\\x", c.w)
    assert.are.equal("a # b", c.other)
  end)
  it("parse les chaînes multi-lignes", function()
    local c = parse [==[
basic = """
ligne 1
ligne 2"""
literal = '''
littéral 1
littéral 2'''
]==]
    assert.are.equal("ligne 1\nligne 2", c.basic)
    assert.are.equal("littéral 1\nlittéral 2", c.literal)
  end)
  it("parse les clés entre guillemets et les clés pointées", function()
    local c = parse [==[
"a.b" = 1
"x y" = 2
site."db host".ip = "fd00::1"
]==]
    assert.are.equal(1, c["a.b"])
    assert.are.equal(2, c["x y"])
    assert.are.equal("fd00::1", c.site["db host"].ip)
  end)
  it("parse les tableaux imbriqués et heterogenes", function()
    local c = parse 'v = [[1, 2], ["a", ["b"]], []]'
    assert.are.same({ { 1, 2 }, { "a", { "b" } }, {} }, c.v)
  end)
  it("parse un tableau multiligne avec commentaires et virgule finale", function()
    local c = parse [==[
v = [
  1, # un
  2,
  # ligne de commentaire
  3, # un autre
]
]==]
    assert.are.same({ 1, 2, 3 }, c.v)
  end)
  it("parse les tables inline", function()
    local c = parse 'm = { path = "/x", count = 2, deep = { k = "v" }, list = [1, 2] }'
    assert.are.equal("/x", c.m.path)
    assert.are.equal(2, c.m.count)
    assert.are.equal("v", c.m.deep.k)
    assert.are.same({ 1, 2 }, c.m.list)
  end)
  it("parse les entiers et flottants", function()
    local c = parse [==[
h = 0xff
o = 0o755
b = 0b1010
u = 1_000
neg = -42
f = 6.02e23
g = 1.5
inf1 = inf
inf2 = +inf
]==]
    assert.are.equal(255, c.h)
    assert.are.equal(493, c.o)
    assert.are.equal(10, c.b)
    assert.are.equal(1000, c.u)
    assert.are.equal(-42, c.neg)
    assert.are.equal(6.02e23, c.f)
    assert.are.equal(1.5, c.g)
    assert.are.equal(math.huge, c.inf1)
    assert.are.equal(math.huge, c.inf2)
  end)
  it("rejette une clé dupliquée avec le préfixe toml:", function()
    local ok, err = pcall(parse, "a = 1\na = 2")
    assert.is_false(ok)
    assert.are.equal("toml: ", tostring(err):sub(1, 6))
  end)
  it("rejette une table redéfinie", function()
    local ok, err = pcall(parse, "[a]\n[a]")
    assert.is_false(ok)
    assert.are.equal("toml: ", tostring(err):sub(1, 6))
  end)
  it("rejette un document invalide avec le préfixe toml:", function()
    local ok, err = pcall(parse, "a = ")
    assert.is_false(ok)
    assert.are.equal("toml: ", tostring(err):sub(1, 6))
  end)
  it("rejette une clé nue en fin de fichier sans saut de ligne final", function()
    -- Bogue de tinytoml, corrigé par lib/toml.moon : sans le saut de ligne
    -- final ajouté par l'enveloppe, `x` seul était accepté (rc=0).
    for _, text in ipairs({ "x", "a = 1\nx", "[t]\nx" }) do
      local ok, err = pcall(parse, text)
      assert.is_false(ok)
      assert.are.equal("toml: ", tostring(err):sub(1, 6))
    end
  end)
  it("accepte un document valide sans saut de ligne final", function()
    local sans = {
      ["a = 1"] = { a = 1 },
      ['a = "x"'] = { a = "x" },
      ["[t]\nb = [1, 2]"] = { t = { b = { 1, 2 } } },
    }
    for text, attendu in pairs(sans) do
      assert.are.same(attendu, parse(text))
      assert.are.same(attendu, parse(text .. "\n"))
    end
  end)
end)
