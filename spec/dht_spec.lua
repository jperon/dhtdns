require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local crypto = require "lib.crypto"
local dht = require "lib.dht"
require "lib.net"
local transport = require "lib.transport"
local wire = require "lib.wire"

local id = function(prefix)
  return prefix .. string.rep("0", 40 - #prefix)
end

describe("dht", function()
  it("calcule et compare les distances XOR", function()
    local target = id("00")
    local x = id("40")
    local y = id("10")
    assert.are.equal(40, #dht.distance(target, x))
    assert.are.equal("40" .. string.rep("0", 38), dht.distance(target, x))
    assert.is_true(dht.xor_closer(id("f0"), x, y))
    assert.is_false(dht.xor_closer(id("f0"), y, x))
  end)

  it("trie et tronque les contacts proches", function()
    local contacts = {
      { id = id("40"), addr = "far" },
      { id = id("10"), addr = "near" },
      { id = id("20"), addr = "middle" },
    }
    local result = dht.closest_contacts(contacts, id("00") .. "ab", 2)
    assert.are.same({ id("10"), id("20") }, { result[1].id, result[2].id })
  end)

  it("met à jour, refuse un bucket plein et évince un contact en échec", function()
    local loop = transport.new_loop()
    local session = wire.new_session(string.rep("k", 32))
    local node = dht.new { loop = loop, session = session, id = id("00"), bind_ip = "::1", bind_port = 0, k = 2 }
    local first = id("01")
    local second = id("02")
    local third = id("03")
    assert.is_true(node:add_contact(first, "first"))
    assert.is_true(node:add_contact(second, "second"))
    assert.is_true(node:add_contact(first, "updated"))
    assert.are.same({ contacts = 2, buckets = 161 }, node:stats())
    for _, bucket in pairs(node.buckets) do
      for _, contact in ipairs(bucket) do
        if contact.id == first then contact.failures = 3 end
      end
    end
    assert.is_true(node:add_contact(third, "third"))
    assert.is_true(node:add_contact(id("04"), "fourth") == false)
    local closest = node:closest(id("00"), 3)
    assert.are.equal(2, #closest)
  end)

  it("enchaîne cinq ping sans perdre de transaction", function()
    local loop = transport.new_loop()
    local a = dht.new {
      loop = loop,
      session = wire.new_session(string.rep("p", 32)),
      id = id("a0"),
      bind_ip = "::1",
      bind_port = 0,
    }
    local b = dht.new {
      loop = loop,
      session = wire.new_session(string.rep("p", 32)),
      id = id("b0"),
      bind_ip = "::1",
      bind_port = 0,
    }
    assert.is_true(a:add_contact(b.id, b.addr))
    local successes = 0
    local send
    send = function()
      a:ping(b.addr, function(response)
        if response and response.t == "pong" then
          successes = successes + 1
        end
        if successes < 5 then
          send()
        else
          assert.are.same({}, a.transactions)
          loop:stop()
        end
      end)
    end
    loop:add_timer(0, send)
    loop:add_timer(1, function() loop:stop() end)
    loop:run()
    assert.are.equal(5, successes)
  end)

  it("effectue les RPC, stocke et relit les valeurs", function()
    local loop = transport.new_loop()
    local session_a = wire.new_session(string.rep("s", 32))
    local session_b = wire.new_session(string.rep("s", 32))
    local a = dht.new { loop = loop, session = session_a, id = id("a0"), bind_ip = "::1", bind_port = 0 }
    local b = dht.new { loop = loop, session = session_b, id = id("b0"), bind_ip = "::1", bind_port = 0 }
    a:add_contact(b.id, b.addr)
    a:add_contact(a.id, a.addr)
    b:add_contact(a.id, a.addr)
    b:add_contact(b.id, b.addr)
    local key = crypto.hex_encode(crypto.blake2b "example")
    local seen = {}
    loop:add_timer(0, function()
      a:ping(b.addr, function(response)
        seen.ping = response.t == "pong"
        loop:add_timer(0.1, function()
          a:find_node(b.addr, a.id, function(nodes)
            seen.nodes = nodes ~= nil
            loop:add_timer(0.1, function()
              a:store(b.addr, key, { kind = "rrset", seq = 1 }, function(stored)
                seen.store = stored.t == "stored"
                loop:add_timer(0.1, function()
                  a:find_value(b.addr, key, function(value)
                    seen.value = value.value.kind == "rrset"
                    loop:stop()
                  end)
                end)
              end)
            end)
          end)
        end)
      end)
    end)
    loop:add_timer(1, function() loop:stop() end)
    loop:run()
    assert.are.same({ ping = true, nodes = true, store = true, value = true }, seen)
  end)

  it("fait un put/get itératif sur trois nœuds", function()
    local loop = transport.new_loop()
    local session = wire.new_session(string.rep("x", 32))
    local a = dht.new { loop = loop, session = session, id = id("a0"), bind_ip = "::1", bind_port = 0 }
    local b = dht.new { loop = loop, session = session, id = id("b0"), bind_ip = "::1", bind_port = 0 }
    local c = dht.new { loop = loop, session = session, id = id("c0"), bind_ip = "::1", bind_port = 0 }
    a:add_contact(b.id, b.addr)
    b:add_contact(a.id, a.addr)
    b:add_contact(c.id, c.addr)
    c:add_contact(b.id, b.addr)
    local key = crypto.hex_encode(crypto.blake2b "iterative")
    local value = { kind = "rrset", seq = 1 }
    local got
    loop:add_timer(0, function()
      a:put(key, value, function(count)
        assert.is_true(count >= 1)
        assert.are.same(value, b.storage[key] or c.storage[key])
        c:get(key, function(result)
          got = result
          loop:stop()
        end)
      end)
    end)
    loop:add_timer(8, function() loop:stop() end)
    loop:run()
    assert.are.same(value, got)
  end)

  it("coalesce les get concurrents d'une même clé et nettoie la table", function()
    local loop = transport.new_loop()
    local node = dht.new { loop = loop, session = wire.new_session(string.rep("z", 32)), id = id("a0"), bind_ip = "::1", bind_port = 0 }
    local lookups = 0
    local complete = nil
    node.lookup = function(_, key, value_request, cb)
      lookups = lookups + 1
      complete = cb
    end
    local key = crypto.hex_encode(crypto.blake2b "coalesce")
    local got = {}
    node:get(key, function(result) got[1] = result end)
    node:get(key, function(result) got[2] = result end)
    assert.are.equal(1, lookups)
    local value = { kind = "rrset", name = "coalesce.y", ts = os.time(), ttl = 300 }
    complete(value)
    assert.are.same(value, got[1])
    assert.are.same(value, got[2])
    assert.is_nil(node.pending_get[key])
    -- Un lookup qui rend nil (délai global de 10 s) vide aussi la table.
    local key2 = crypto.hex_encode(crypto.blake2b "timeout")
    node:get(key2, function(result) got[3] = result end)
    node:get(key2, function(result) got[4] = result end)
    assert.are.equal(2, lookups)
    complete(nil)
    assert.is_nil(got[3])
    assert.is_nil(got[4])
    assert.is_nil(node.pending_get[key2])
    loop:stop()
  end)

  it("fetch interroge tous les plus proches et fusionne les sets", function()
    local loop = transport.new_loop()
    local node = dht.new { loop = loop, session = wire.new_session(string.rep("f", 32)), id = id("a0"), bind_ip = "::1", bind_port = 0 }
    local key = crypto.hex_encode(crypto.blake2b "fetch")
    local now = os.time()
    node.storage[key] = { kind = "set", name = "_http._tcp", entries = {
      local_entry = { records = {}, ts = now, ttl = 300 },
    } }
    local asked = {}
    node.closest = function(_, target, count)
      return { { id = id("b0"), addr = "b" }, { id = id("c0"), addr = "c" } }
    end
    node.find_value = function(_, addr, k, handler)
      asked[#asked + 1] = { addr = addr, handler = handler }
    end
    local got
    node:get(key, function(result) got = result end)
    assert.are.equal(0, #asked)
    assert.is_not_nil(got.entries.local_entry)
    -- Un set local vivant ne doit pas empêcher la relecture réseau.
    local fetched
    node:fetch(key, function(result) fetched = result end)
    assert.are.equal(2, #asked)
    -- b porte une copie ANCIENNE de notre entrée : elle ne l'écrase pas.
    asked[1].handler({ t = "value", value = { kind = "set", name = "_http._tcp", entries = {
      local_entry = { records = {}, ts = now - 200, ttl = 300 },
      remote_b = { records = {}, ts = now, ttl = 300 },
    } } })
    asked[2].handler({ t = "value", value = { kind = "set", name = "_http._tcp", entries = {
      local_entry = { records = {}, ts = now, ttl = 300 },
      remote_c = { records = {}, ts = now, ttl = 300 },
    } } })
    assert.is_not_nil(fetched.entries.local_entry)
    assert.is_not_nil(fetched.entries.remote_b)
    assert.is_not_nil(fetched.entries.remote_c)
    assert.are.equal(now, fetched.entries.local_entry.ts)
    assert.is_nil(node.pending_get[key])
    -- Réseau muet : fetch retombe sur la valeur locale encore vivante.
    asked = {}
    local got2
    node:fetch(key, function(result) got2 = result end)
    assert.are.equal(2, #asked)
    asked[1].handler(nil)
    asked[2].handler(nil)
    assert.is_not_nil(got2.entries.local_entry)
    assert.is_not_nil(got2.entries.remote_c)
    loop:stop()
  end)

  it("détecte l'expiration selon le kind", function()
    local now = 1000
    assert.is_true(dht.value_expired("chaine", now))
    assert.is_false(dht.value_expired({ kind = "rrset", seq = 1 }, now))
    assert.is_false(dht.value_expired({ kind = "rrset", ts = now - 10, ttl = 20 }, now))
    assert.is_true(dht.value_expired({ kind = "rrset", ts = now - 30, ttl = 20 }, now))
    assert.is_false(dht.value_expired({
      kind = "set",
      entries = { ["a"] = { records = {}, ts = now - 10, ttl = 20 } },
    }, now))
    assert.is_true(dht.value_expired({
      kind = "set",
      entries = { ["a"] = { records = {}, ts = now - 30, ttl = 20 } },
    }, now))
    assert.is_true(dht.value_expired({ kind = "set", entries = {} }, now))
  end)

  it("applique la règle de remplacement d'un rrset", function()
    local now = 1000
    local old = { kind = "rrset", origin = "o1", seq = 1, ts = now - 5, ttl = 300 }
    assert.are.same(old, dht.accept_value(nil, old, now))
    assert.are.same(old, dht.accept_value("non-table", old, now))
    assert.is_nil(dht.accept_value(old, nil, now))
    local newer = { kind = "rrset", origin = "o2", seq = 2, ts = now, ttl = 300 }
    assert.are.same(newer, dht.accept_value(old, newer, now))
    local same_origin = { kind = "rrset", origin = "o1", seq = 1, ts = now, ttl = 300 }
    assert.are.same(same_origin, dht.accept_value(old, same_origin, now))
    local older = { kind = "rrset", origin = "o1", seq = 1, ts = now - 50, ttl = 300 }
    assert.is_nil(dht.accept_value(old, older, now))
    local other = { kind = "rrset", origin = "o2", seq = 1, ts = now, ttl = 300 }
    assert.is_nil(dht.accept_value(old, other, now))
    local dead = { kind = "rrset", origin = "o1", seq = 5, ts = now - 900, ttl = 1 }
    assert.are.same(other, dht.accept_value(dead, other, now))
    assert.are.same(other, dht.accept_value({ kind = "set", entries = {} }, other, now))
  end)

  it("fusionne les entrées d'un set et retire les expirées", function()
    local now = 1000
    local old = { kind = "set", entries = {
      ["a"] = { records = { "ra" }, ts = now - 10, ttl = 20 },
      ["z"] = { records = { "rz" }, ts = now - 900, ttl = 1 },
    } }
    local new = { kind = "set", entries = {
      ["b"] = { records = { "rb" }, ts = now, ttl = 20 },
    } }
    local merged = dht.accept_value(old, new, now)
    assert.are.same("set", merged.kind)
    assert.are.same({ "rb" }, merged.entries.b.records)
    assert.are.same({ "ra" }, merged.entries.a.records)
    assert.is_nil(merged.entries.z)
  end)

  it("ignore une copie locale expirée et prend celle du pair", function()
    local loop = transport.new_loop()
    local session = wire.new_session(string.rep("y", 32))
    local a = dht.new { loop = loop, session = session, id = id("a0"), bind_ip = "::1", bind_port = 0 }
    local b = dht.new { loop = loop, session = session, id = id("b0"), bind_ip = "::1", bind_port = 0 }
    a:add_contact(b.id, b.addr)
    b:add_contact(a.id, a.addr)
    local key = crypto.hex_encode(crypto.blake2b "stale")
    local now = os.time()
    a.storage[key] = { kind = "rrset", name = "stale.y", origin = "o1", seq = 1, ts = now - 900, ttl = 1 }
    local fresh = { kind = "rrset", name = "stale.y", origin = "o2", seq = 1, ts = now, ttl = 300 }
    b.storage[key] = fresh
    local got
    loop:add_timer(0, function()
      a:get(key, function(result)
        got = result
        loop:stop()
      end)
    end)
    loop:add_timer(5, function() loop:stop() end)
    loop:run()
    assert.are.same(fresh, got)
  end)

  it("enregistre le contact avant d'appeler le callback de transaction", function()
    -- Un `dht\get` émis depuis le callback d'un ping (c'est ce que fait
    -- `dhtdns resolve`) doit déjà voir le pair dans sa table de routage :
    -- `on_datagram` ajoute donc le contact avant `finish_transaction`.
    local loop = transport.new_loop()
    local session = wire.new_session(string.rep("c", 32))
    local a = dht.new { loop = loop, session = session, id = id("a0"), bind_ip = "::1", bind_port = 0 }
    local b = dht.new { loop = loop, session = session, id = id("b0"), bind_ip = "::1", bind_port = 0 }
    assert.are.equal(0, a:stats().contacts)
    local seen
    loop:add_timer(0, function()
      a:ping(b.addr, function(response)
        seen = { t = response and response.t, contacts = a:stats().contacts }
        loop:stop()
      end)
    end)
    loop:add_timer(5, function() loop:stop() end)
    loop:run()
    assert.are.same({ t = "pong", contacts = 1 }, seen)
    assert.are.equal(1, a:stats().contacts)
  end)

  it("signale le timeout d'une adresse morte", function()
    local loop = transport.new_loop()
    local session = wire.new_session(string.rep("t", 32))
    local node = dht.new { loop = loop, session = session, id = id("a0"), bind_ip = "::1", bind_port = 0 }
    local result
    loop:add_timer(0, function() node:ping("[::1]:1", function(err, reason) result = reason end) end)
    loop:add_timer(5, function() loop:stop() end)
    loop:run()
    assert.are.equal("timeout", result)
  end)

  it("parcourt aussi le bucket 0", function()
    -- `node.buckets` est indexé de 0 à 160 : un parcours par `ipairs`
    -- sauterait le bucket 0, soit la majorité des pairs (common_prefix = 0).
    local loop = transport.new_loop()
    local session = wire.new_session(string.rep("b", 32))
    local node = dht.new { loop = loop, session = session, id = id("00"), bind_ip = "::1", bind_port = 0 }
    local far = id("10")
    assert.is_true(node:add_contact(far, "a"))
    assert.are.equal(1, node:stats().contacts)
    assert.is_true(node:add_contact(far, "b"))
    assert.are.equal(1, node:stats().contacts)
    assert.is_true(node:note_failure(far))
    assert.are.equal(1, node:stats().contacts)
    assert.is_true(node:note_success(far))
    local contacts = node:contacts()
    assert.are.equal(1, #contacts)
    assert.are.equal(far, contacts[1].id)
    loop:stop()
  end)

  it("épingle un pair de la configuration et le protège", function()
    local loop = transport.new_loop()
    local session = wire.new_session(string.rep("e", 32))
    local node = dht.new { loop = loop, session = session, id = id("00"), bind_ip = "::1", bind_port = 0, k = 2 }
    local pinned_id = id("05")
    local first = id("01")
    local second = id("02")
    assert.is_true(node:add_contact(first, "first"))
    assert.is_true(node:add_contact(second, "second"))
    -- Bucket plein, aucun remplaçable : le plus ancien (`first`, adresse
    -- injoignable) est sondé et, muet, remplacé sur-le-champ par le nouveau
    -- venu — d'où 2 contacts, et non 3.
    -- Le nouveau venu n'est pas inséré de façon synchrone : il attend la
    -- réponse de la sonde, et n'est abandonné que si l'ancien répond.
    assert.is_false(node:add_contact(pinned_id, "pinned"))
    loop:add_timer(5, function() loop:stop() end)
    loop:run()
    assert.are.equal(2, node:stats().contacts)
    local replaced = false
    for _, contact in ipairs(node.buckets[1]) do
      if contact.id == pinned_id then replaced = true end
    end
    assert.is_true(replaced)
    -- Épinglé : reste en place malgré le bucket plein.
    node.pinned[pinned_id] = true
    assert.is_true(node:add_contact(pinned_id, "pinned"))
    assert.are.equal(2, node:stats().contacts)
    local live = 0
    for _, contact in ipairs(node:closest(id("00"), 8)) do
      if contact.id == pinned_id then live = live + 1 end
    end
    assert.are.equal(1, live)
    -- Jamais remplacé dans un bucket plein, même avec 3 échecs.
    for _, bucket in pairs(node.buckets) do
      for _, contact in ipairs(bucket) do
        contact.failures = 3
      end
    end
    node.pinned[id("06")] = true
    assert.is_true(node:add_contact(pinned_id, "pinned2"))
    for _, bucket in pairs(node.buckets) do
      for _, contact in ipairs(bucket) do
        if contact.id == pinned_id then
          assert.are.equal("pinned2", contact.addr)
          assert.is_true(contact.pinned)
        end
      end
    end
    -- Survit au tick, mais n'est pas interrogé par `closest` une fois mort.
    node:tick()
    local found = false
    for _, bucket in pairs(node.buckets) do
      for _, contact in ipairs(bucket) do
        if contact.id == pinned_id then found = true end
      end
    end
    assert.is_true(found)
    assert.are.equal(0, #node:closest(id("00"), 8))
    -- Un `note_success` ressuscite l'épinglé revenu.
    assert.is_true(node:note_success(pinned_id))
    assert.are.equal(1, #node:closest(id("00"), 8))
    loop:stop()
  end)

  it("épingle et découvre les pairs via un bootstrap réel", function()
    local loop = transport.new_loop()
    local session = wire.new_session(string.rep("r", 32))
    local a = dht.new { loop = loop, session = session, id = id("a0"), bind_ip = "::1", bind_port = 0 }
    local b = dht.new { loop = loop, session = session, id = id("b0"), bind_ip = "::1", bind_port = 0 }
    local c = dht.new { loop = loop, session = session, id = id("c0"), bind_ip = "::1", bind_port = 0 }
    assert.is_true(b:add_contact(c.id, c.addr))
    a:set_configured({ b.addr })
    a:bootstrap({ b.addr }, function() loop:stop() end)
    loop:add_timer(5, function() loop:stop() end)
    loop:run()
    assert.is_true(a.pinned[b.id])
    local knows_c = false
    for _, contact in ipairs(a:contacts()) do
      if contact.id == c.id then knows_c = true end
    end
    assert.is_true(knows_c)
  end)

  it("épingle le pair configuré même si son bucket est déjà plein", function()
    -- `on_datagram` appelle `add_contact` avant le callback du ping, donc
    -- avant l'épinglage : sur un bucket déjà plein (k = 1), le pair
    -- configuré n'était pas entré du tout. Le bootstrap doit le réinsérer.
    local loop = transport.new_loop()
    local session = wire.new_session(string.rep("f", 32))
    local a = dht.new { loop = loop, session = session, id = id("a0"), bind_ip = "::1", bind_port = 0, k = 1 }
    local b = dht.new { loop = loop, session = session, id = id("b0"), bind_ip = "::1", bind_port = 0 }
    -- a0 et b0 diffèrent au premier chiffre : même bucket 0.
    assert.are.equal(0, dht.common_prefix(a.id, b.id))
    assert.is_true(a:add_contact(id("c0"), "[::1]:9"))
    assert.are.equal(1, a:stats().contacts)
    a:set_configured({ b.addr })
    -- On observe la table de A juste après le callback du ping émis par
    -- `bootstrap`, c'est-à-dire à l'instant du marquage : la réponse au
    -- `find_node` qui suit ré-insère B et masquerait sinon le défaut.
    local snapshot, was_pinned
    local inner_ping = a.ping
    a.ping = function(self, addr, cb)
      return inner_ping(self, addr, function(response, err)
        cb(response, err)
        if not snapshot then
          snapshot = {}
          for _, bucket in pairs(self.buckets) do
            for _, contact in ipairs(bucket) do
              if contact.id == b.id then
                snapshot[1] = contact
                was_pinned = contact.pinned == true
              end
            end
          end
        end
      end)
    end
    a:bootstrap({ b.addr }, function() loop:stop() end)
    loop:add_timer(5, function() loop:stop() end)
    loop:run()
    a.ping = inner_ping
    assert.is_true(a.pinned[b.id])
    assert.is_not_nil(snapshot)
    assert.is_true(was_pinned)
    local entry
    for _, contact in ipairs(a:contacts()) do
      if contact.id == b.id then entry = contact end
    end
    assert.is_not_nil(entry)
    local pinned = false
    for _, bucket in pairs(a.buckets) do
      for _, contact in ipairs(bucket) do
        if contact.id == b.id then pinned = contact.pinned == true end
      end
    end
    assert.is_true(pinned)
  end)

  it("sonde le plus ancien contact avant d'écarter un nouveau venu", function()
    -- Bucket 1 (premier chiffre hexa commun entre `00`, `01` et `02`), k = 1.
    local loop = transport.new_loop()
    local session = wire.new_session(string.rep("q", 32))
    local a = dht.new { loop = loop, session = session, id = id("00"), bind_ip = "::1", bind_port = 0, k = 1 }
    assert.are.equal(1, dht.common_prefix(a.id, id("01")))
    assert.are.equal(1, dht.common_prefix(a.id, id("02")))
    local dead = id("01")
    local fresh = id("02")
    assert.is_true(a:add_contact(dead, "[::1]:1"))
    assert.is_false(a:add_contact(fresh, "x"))
    assert.is_true(a.probing[1])
    -- Le ping fait 2 tentatives à 2 s : ~4 s avant l'échec.
    loop:add_timer(5, function() loop:stop() end)
    loop:run()
    local ids = {}
    for _, contact in ipairs(a.buckets[1]) do ids[contact.id] = true end
    assert.is_true(ids[fresh])
    assert.is_nil(ids[dead])
    assert.are.same({}, a.probing)
    assert.are.equal(1, a:stats().contacts)
  end)

  it("conserve un contact vivant qui répond à la sonde", function()
    local loop = transport.new_loop()
    local session = wire.new_session(string.rep("q", 32))
    -- a0, b0 et c0 partagent le premier chiffre hexa : même bucket 0.
    local a = dht.new { loop = loop, session = session, id = id("a0"), bind_ip = "::1", bind_port = 0, k = 1 }
    local b = dht.new { loop = loop, session = session, id = id("b0"), bind_ip = "::1", bind_port = 0 }
    local newcomer = id("c0")
    assert.are.equal(0, dht.common_prefix(a.id, b.id))
    assert.are.equal(0, dht.common_prefix(a.id, newcomer))
    assert.is_true(a:add_contact(b.id, b.addr))
    assert.is_false(a:add_contact(newcomer, "inconnu"))
    assert.is_true(a.probing[0])
    loop:add_timer(2, function() loop:stop() end)
    loop:run()
    local ids = {}
    for _, contact in ipairs(a.buckets[0]) do ids[contact.id] = true end
    assert.is_true(ids[b.id])
    assert.is_nil(ids[newcomer])
    assert.are.same({}, a.probing)
    assert.are.equal(1, a:stats().contacts)
  end)

  it("ne sonde jamais un contact épinglé", function()
    local loop = transport.new_loop()
    local session = wire.new_session(string.rep("q", 32))
    local a = dht.new { loop = loop, session = session, id = id("00"), bind_ip = "::1", bind_port = 0, k = 1 }
    local pinned = id("01")
    a.pinned[pinned] = true
    assert.is_true(a:add_contact(pinned, "[::1]:1"))
    assert.is_false(a:add_contact(id("02"), "x"))
    assert.are.same({}, a.probing)
    assert.are.same({}, a.transactions)
    assert.are.equal(1, a:stats().contacts)
    loop:stop()
  end)

  it("tire un identifiant dans le bucket demandé", function()
    local self = id("00")
    for _, index in ipairs { 0, 1, 5, 39 } do
      for _ = 1, 50 do
        local r = dht.random_id_in_bucket(self, index)
        assert.are.equal(40, #r)
        assert.is_not_nil(r:match("^[0-9a-f]+$"))
        assert.are.equal(index, dht.common_prefix(self, r))
        assert.are.equal(self:sub(1, index), r:sub(1, index))
      end
    end
  end)

  it("rafraîchit les buckets inactifs et seulement eux", function()
    local loop = transport.new_loop()
    local session = wire.new_session(string.rep("r", 32))
    local a = dht.new {
      loop = loop, session = session, id = id("00"),
      bind_ip = "::1", bind_port = 0, refresh_interval = 900,
    }
    -- `lookup` espion : aucun trafic réel, seul le compte des appels.
    local calls = {}
    a.lookup = function(_, key)
      calls[#calls + 1] = key
    end
    -- Buckets 1 et 2 : `add_contact` marque `touched`.
    assert.is_true(a:add_contact(id("01"), "[::1]:1"))
    assert.is_true(a:add_contact(id("001"), "[::1]:2"))
    assert.is_not_nil(a.touched[1])
    assert.is_not_nil(a.touched[2])
    -- `deepest` vaut 2 : on rafraîchit 0..3, donc les deux buckets non touchés.
    assert.are.equal(2, a:refresh(os.time()))
    assert.are.equal(2, #calls)
    -- Les quatre sont désormais marqués : plus rien à relancer.
    assert.are.equal(0, a:refresh(os.time()))
    -- Un quart d'heure plus tard, tout est périmé.
    assert.are.equal(4, a:refresh(os.time() + 1000))
    for _, key in ipairs(calls) do
      assert.is_not_nil(key:match("^[0-9a-f]+$"))
    end
    loop:stop()
  end)

  it("ne rafraîchit rien sans contact", function()
    local loop = transport.new_loop()
    local session = wire.new_session(string.rep("s", 32))
    local a = dht.new { loop = loop, session = session, id = id("00"), bind_ip = "::1", bind_port = 0 }
    a.lookup = function() error("lookup inattendu") end
    assert.are.equal(0, a:refresh(os.time()))
    loop:stop()
  end)

  it("expose les contacts persistables", function()
    local loop = transport.new_loop()
    local session = wire.new_session(string.rep("p", 32))
    local node = dht.new { loop = loop, session = session, id = id("00"), bind_ip = "::1", bind_port = 0 }
    local first = id("01")
    local second = id("02")
    assert.is_true(node:add_contact(first, "first"))
    assert.is_true(node:add_contact(second, "second"))
    assert.are.equal(2, #node:contacts())
    for _, bucket in pairs(node.buckets) do
      for _, contact in ipairs(bucket) do
        if contact.id == first then contact.failures = 3 end
      end
    end
    local contacts = node:contacts()
    assert.are.equal(1, #contacts)
    assert.are.equal(second, contacts[1].id)
    assert.are.equal("second", contacts[1].addr)
  end)

  it("combine adresses de config et contacts relus", function()
    local configured = { "[::1]:1", "[::2]:2" }
    local saved = {
      { id = id("01"), addr = "[::2]:2" },
      { id = id("02"), addr = "[::3]:3" },
    }
    assert.are.same({ "[::1]:1", "[::2]:2", "[::3]:3" }, dht.bootstrap_addrs(configured, saved))
    assert.are.same(configured, dht.bootstrap_addrs(configured, nil))
    assert.are.same({ "[::9]:9" }, dht.bootstrap_addrs({}, { { id = id("03"), addr = "[::9]:9" } }))
  end)

  it("partage un seul socket entre deux groupes", function()
    local loop = transport.new_loop()
    local mux = dht.new_mux { loop = loop, bind_ip = "::1", bind_port = 0 }
    local m1 = mux:add { id = id("a0"), session = wire.new_session(string.rep("1", 32)) }
    local m2 = mux:add { id = id("a0"), session = wire.new_session(string.rep("2", 32)) }
    assert.are.equal(mux.addr, m1.addr)
    assert.are.equal(mux.addr, m2.addr)
    assert.are.equal(2, #mux.nodes)
    loop:stop()
  end)

  it("aiguille le ping vers le seul groupe concerné", function()
    local loop = transport.new_loop()
    local mux = dht.new_mux { loop = loop, bind_ip = "::1", bind_port = 0 }
    local m1 = mux:add { id = id("a0"), session = wire.new_session(string.rep("1", 32)) }
    local m2 = mux:add { id = id("a0"), session = wire.new_session(string.rep("2", 32)) }
    local b = dht.new { loop = loop, session = wire.new_session(string.rep("1", 32)), id = id("b0"), bind_ip = "::1", bind_port = 0 }
    local c = dht.new { loop = loop, session = wire.new_session(string.rep("2", 32)), id = id("c0"), bind_ip = "::1", bind_port = 0 }
    local seen = {}
    loop:add_timer(0, function()
      b:ping(mux.addr, function(response)
        seen.b = response ~= nil and response.t == "pong"
        c:ping(mux.addr, function(response2)
          seen.c = response2 ~= nil and response2.t == "pong"
          loop:stop()
        end)
      end)
    end)
    loop:add_timer(2, function() loop:stop() end)
    loop:run()
    assert.are.same({ b = true, c = true }, seen)
    assert.is_not_nil(m1:find_contact(b.addr))
    assert.is_nil(m1:find_contact(c.addr))
    assert.is_not_nil(m2:find_contact(c.addr))
    assert.is_nil(m2:find_contact(b.addr))
  end)

  it("isole le stockage entre deux groupes du même socket", function()
    local loop = transport.new_loop()
    local mux = dht.new_mux { loop = loop, bind_ip = "::1", bind_port = 0 }
    mux:add { id = id("a0"), session = wire.new_session(string.rep("1", 32)) }
    local m2 = mux:add { id = id("a0"), session = wire.new_session(string.rep("2", 32)) }
    local b = dht.new { loop = loop, session = wire.new_session(string.rep("1", 32)), id = id("b0"), bind_ip = "::1", bind_port = 0 }
    local c = dht.new { loop = loop, session = wire.new_session(string.rep("2", 32)), id = id("c0"), bind_ip = "::1", bind_port = 0 }
    local key = crypto.hex_encode(crypto.blake2b "groupe")
    local value = { kind = "rrset", seq = 1 }
    local seen = {}
    loop:add_timer(0, function()
      -- C est le seul contact de G2 : il y entre en interrogeant le socket.
      c:ping(mux.addr, function()
        m2:put(key, value, function(count)
          seen.put = count
          b:find_value(mux.addr, key, function(response)
            seen.b = response ~= nil and response.value ~= nil
            c:get(key, function(result)
              seen.c = result
              loop:stop()
            end)
          end)
        end)
      end)
    end)
    loop:add_timer(8, function() loop:stop() end)
    loop:run()
    assert.are.equal(1, seen.put)
    assert.is_false(seen.b)
    assert.are.same(value, seen.c)
  end)

  it("ignore une trame à la mauvaise PSK", function()
    local loop = transport.new_loop()
    local mux = dht.new_mux { loop = loop, bind_ip = "::1", bind_port = 0 }
    local m1 = mux:add { id = id("a0"), session = wire.new_session(string.rep("1", 32)) }
    local m2 = mux:add { id = id("a0"), session = wire.new_session(string.rep("2", 32)) }
    local d = dht.new { loop = loop, session = wire.new_session(string.rep("3", 32)), id = id("d0"), bind_ip = "::1", bind_port = 0 }
    local answered = "unset"
    local failure = nil
    loop:add_timer(0, function()
      d:ping(mux.addr, function(response, err)
        answered = response
        failure = err
      end)
    end)
    loop:add_timer(5, function() loop:stop() end)
    loop:run()
    assert.is_nil(answered)
    assert.are.equal("timeout", failure)
    for _, node in ipairs { m1, m2 } do
      for _, bucket in pairs(node.buckets) do
        for _, contact in ipairs(bucket) do
          assert.are_not.equal(d.id, contact.id)
        end
      end
    end
  end)

  it("ouvre un socket par famille et les fait cohabiter sur le même port", function()
    -- Deux familles sur le même port : le socket AF_INET6 est créé en
    -- IPV6_V6ONLY, sinon le bind AF_INET échouerait en EADDRINUSE (le AF_INET6
    -- avec V6ONLY=0 capte aussi le trafic IPv4-mappé). `add_udp` assert le
    -- bind : si la cohabitation échoue, le test échoue ici.
    local dhtmod = require "dhtmod"
    local probe = dhtmod.socket_udp("inet6")
    dhtmod.bind(probe, "127.0.0.1", 0)
    local free_port = tonumber(dhtmod.local_addr(probe):match(":(%d+)$"))
    dhtmod.close(probe)
    local loop = transport.new_loop()
    local mux = dht.new_mux { loop = loop, bind_ip = "::", bind_port = free_port, families = { "inet6", "inet" } }
    assert.are.equal(2, #mux.families)
    assert.are.equal("inet6", mux.families[1])
    assert.are.equal("inet", mux.families[2])
    assert.is_not_nil(mux.handles["inet6"])
    assert.is_not_nil(mux.handles["inet"])
    -- bind_for_family : « :: » sur le socket inet devient « 0.0.0.0 ».
    assert.are.equal("0.0.0.0", mux.handles["inet"]:local_addr():match("^(%d+%.%d+%.%d+%.%d+):"))
    -- Les deux sockets écoutent le même port.
    local port6 = mux.handles["inet6"]:local_addr():match(":(%d+)$")
    assert.are.equal(port6, mux.handles["inet"]:local_addr():match(":(%d+)$"))
    loop:stop()
  end)

  it("donne à chaque nœud le handle de sa famille", function()
    local loop = transport.new_loop()
    local mux = dht.new_mux { loop = loop, bind_ip = "::", bind_port = 0, families = { "inet6", "inet" } }
    local n6 = mux:add { id = id("a0"), session = wire.new_session(string.rep("1", 32)), family = "inet6" }
    local n4 = mux:add { id = id("a0"), session = wire.new_session(string.rep("2", 32)), family = "inet" }
    assert.are.equal("inet6", n6.family)
    assert.are.equal("inet", n4.family)
    assert.are.equal(mux.handles["inet6"].fd, n6.handle.fd)
    assert.are.equal(mux.handles["inet"].fd, n4.handle.fd)
    loop:stop()
  end)

  it("refuse une famille sans socket dans le mux", function()
    local loop = transport.new_loop()
    local mux = dht.new_mux { loop = loop, bind_ip = "::", bind_port = 0, families = { "inet6" } }
    assert.has_error(function()
      mux:add { id = id("a0"), session = wire.new_session(string.rep("1", 32)), family = "inet" }
    end)
    loop:stop()
  end)

  it("aiguille chaque famille vers son groupe sur deux sockets", function()
    local loop = transport.new_loop()
    local mux = dht.new_mux { loop = loop, bind_ip = "::", bind_port = 0, families = { "inet6", "inet" } }
    local m6 = mux:add { id = id("a0"), session = wire.new_session(string.rep("1", 32)), family = "inet6" }
    local m4 = mux:add { id = id("a0"), session = wire.new_session(string.rep("2", 32)), family = "inet" }
    -- Pair IPv6 : pingue le socket IPv6 du mux, n'est connu que du groupe inet6.
    local p6 = dht.new { loop = loop, session = wire.new_session(string.rep("1", 32)), id = id("b0"), bind_ip = "::1", bind_port = 0 }
    -- Pair IPv4 : pingue le socket IPv4 du mux, n'est connu que du groupe inet.
    local p4 = dht.new { loop = loop, session = wire.new_session(string.rep("2", 32)), id = id("c0"), bind_ip = "127.0.0.1", bind_port = 0, family = "inet" }
    -- Les sockets du mux écoutent sur l'adresse non spécifiée (« :: » /
    -- 0.0.0.0) : on pingue donc par loopback, sur le port de chaque socket.
    local addr6 = "[::1]:" .. mux.handles["inet6"]:local_addr():match(":(%d+)$")
    local addr4 = "127.0.0.1:" .. mux.handles["inet"]:local_addr():match(":(%d+)$")
    local seen = {}
    loop:add_timer(0, function()
      p6:ping(addr6, function(response)
        seen.p6 = response ~= nil and response.t == "pong"
        p4:ping(addr4, function(response2)
          seen.p4 = response2 ~= nil and response2.t == "pong"
          loop:stop()
        end)
      end)
    end)
    loop:add_timer(5, function() loop:stop() end)
    loop:run()
    assert.are.same({ p6 = true, p4 = true }, seen)
    assert.is_not_nil(m6:find_contact(p6.addr))
    assert.is_nil(m6:find_contact(p4.addr))
    assert.is_not_nil(m4:find_contact(p4.addr))
    assert.is_nil(m4:find_contact(p6.addr))
  end)

  it("donne au nœud le socket de sa famille déclarée", function()
    local loop = transport.new_loop()
    -- `bind_ip` en quad pointé : sans transmission de la famille, le socket
    -- serait AF_INET et les pairs IPv6 injoignables, là où l'historique
    -- bindait « 127.0.0.1 » en adresse mapped sur un socket AF_INET6.
    local node6 = dht.new { loop = loop, session = wire.new_session(string.rep("1", 32)), id = id("b0"), bind_ip = "127.0.0.1", bind_port = 0, family = "inet6" }
    local node4 = dht.new { loop = loop, session = wire.new_session(string.rep("2", 32)), id = id("c0"), bind_ip = "::", bind_port = 0, family = "inet" }
    assert.are.equal("inet6", node6.handle.family)
    assert.are.equal("inet", node4.handle.family)
    loop:stop()
  end)
end)
