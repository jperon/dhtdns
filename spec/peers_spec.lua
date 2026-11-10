require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local peers = require "lib.peers"

local id = function(prefix)
  return prefix .. string.rep("0", 40 - #prefix)
end

local write_file = function(path, content)
  local file = assert(io.open(path, "wb"))
  file:write(content)
  file:close()
end

local read_file = function(path)
  local file = assert(io.open(path, "rb"))
  local content = file:read("*a")
  file:close()
  return content
end

describe("peers", function()
  it("fait un aller-retour save/load", function()
    local path = os.tmpname()
    os.remove(path)
    local contacts = { { id = id("01"), addr = "[::1]:1" }, { id = id("02"), addr = "[::2]:2" } }
    assert.is_true(peers.save(path, contacts))
    assert.are.same(contacts, peers.load(path))
    os.remove(path)
  end)

  it("rend un objet vide si le fichier est absent", function()
    local path = os.tmpname()
    os.remove(path)
    assert.are.same({}, peers.load(path))
  end)

  it("ignore un JSON invalide", function()
    local path = os.tmpname()
    write_file(path, "{ pas du json")
    assert.are.same({}, peers.load(path))
    os.remove(path)
  end)

  it("ignore les entrées invalides", function()
    local path = os.tmpname()
    write_file(path, '{"v":1,"contacts":[{"id":"trop-court","addr":"[::1]:1"},{"id":"' ..
      id("02") .. '","addr":""},{"id":"' .. id("03") .. '","addr":"[::3]:3"}]}')
    assert.are.same({ { id = id("03"), addr = "[::3]:3" } }, peers.load(path))
    os.remove(path)
  end)

  it("ne réécrit pas peers.json sans mutation", function()
    local path = os.tmpname()
    os.remove(path)
    local contacts = { { id = id("01"), addr = "[::1]:1" } }
    assert.is_true(peers.save(path, contacts))
    local state = peers.new(path)
    assert.are.same(contacts, state.load())
    local marker = "marqueur-externe"
    write_file(path, marker)
    -- Chargement initial sans changement : ni update ni save ne réécrivent.
    assert.is_true(state.save())
    assert.are.equal(marker, read_file(path))
    os.remove(path)
  end)

  it("écrit après une mutation réelle, puis plus tant que rien ne change", function()
    local path = os.tmpname()
    os.remove(path)
    local state = peers.new(path)
    state.load()
    local first = { { id = id("02"), addr = "[::2]:2" }, { id = id("01"), addr = "[::1]:1" } }
    state.update(first)
    assert.is_true(state.dirty())
    assert.is_true(state.save())
    local saved = read_file(path)
    -- Même contenu, ordre différent : aucune mutation, aucune réécriture.
    state.update({ { id = id("01"), addr = "[::1]:1" }, { id = id("02"), addr = "[::2]:2" } })
    assert.is_false(state.dirty())
    assert.is_true(state.save())
    assert.are.equal(saved, read_file(path))
    -- Retrait d'un contact : mutation réelle, écriture.
    state.update({ { id = id("01"), addr = "[::1]:1" } })
    assert.is_true(state.dirty())
    assert.is_true(state.save())
    assert.are.same({ { id = id("01"), addr = "[::1]:1" } }, peers.load(path))
    os.remove(path)
  end)
end)
