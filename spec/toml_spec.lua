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
  it("rejette les entrées invalides", function()
    assert.has_error(function() parse "x = nope" end)
    assert.has_error(function() parse "x" end)
    assert.has_error(function() parse "[a\nx = 1" end)
  end)
end)
