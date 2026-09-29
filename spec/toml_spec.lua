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
    assert.is_truthy(tostring(err):find("tableau non fermé", 1, true))
  end)
  it("rejette les entrées invalides", function()
    assert.has_error(function() parse "x = nope" end)
    assert.has_error(function() parse "x" end)
    assert.has_error(function() parse "[a\nx = 1" end)
  end)
end)
