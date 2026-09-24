require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local store = require "lib.store"

describe("store", function()
  it("stocke et relit les valeurs", function()
    local s = store.new(nil)
    s.put("key", { ts = os.time(), ttl = 300 })
    assert.is_not_nil(s.get("key"))
    s.delete("key")
    assert.is_nil(s.get("key"))
  end)

  it("purge les valeurs et entrées expirées", function()
    local s = store.new(nil)
    local now = os.time()
    s.put("old", { kind = "rrset", ts = now - 10, ttl = 1 })
    s.put("set", { kind = "set", entries = {
      old = { ts = now - 10, ttl = 1 },
      live = { ts = now, ttl = 300 }
    } })
    assert.is_nil(s.get("old"))
    assert.is_not_nil(s.get("set"))
    assert.is_nil(s.get("set").entries.old)
  end)

  it("retourne seulement les entrées vivantes avec all", function()
    local s = store.new(nil)
    local now = os.time()
    s.put("live", { ts = now, ttl = 300 })
    s.put("dead", { kind = "set", entries = { old = { ts = now - 10, ttl = 1 } } })
    local values = s.all()
    assert.is_not_nil(values.live)
    assert.is_nil(values.dead)
  end)

  it("sauvegarde puis charge un fichier JSON", function()
    local path = os.tmpname()
    local s = store.new(path)
    local now = os.time()
    s.put("key", { kind = "rrset", ts = now, ttl = 300, records = {} })
    s.save()
    local loaded = store.new(path)
    assert(loaded.load())
    assert.are.same(s.get("key"), loaded.get("key"))
    os.remove(path)
  end)
end)
