require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local transport = require "lib.transport"

describe("transport", function()
  it("transmet un datagramme UDP sur loopback", function()
    local loop = transport.new_loop()
    local received
    local a = loop:add_udp("::1", 0, function() end)
    local b = loop:add_udp("::1", 0, function(data, source) received = { data, source } end)
    local a_addr, b_addr = a:local_addr(), b:local_addr()
    loop:add_timer(0.05, function() assert.is_true((loop:sendto(a, "ping", b_addr)) > 0) end)
    loop:add_timer(0.3, function() loop:stop() end)
    loop:run()
    assert.are.same({ "ping", a_addr }, received)
  end)

  it("transmet un datagramme contenant un octet nul", function()
    local loop = transport.new_loop()
    local payload = string.rep("a", 40) .. "\0" .. string.rep("b", 80)
    local received
    local a = loop:add_udp("::1", 0, function() end)
    local b = loop:add_udp("::1", 0, function(data, source) received = { data, source } end)
    local a_addr, b_addr = a:local_addr(), b:local_addr()
    loop:add_timer(0.05, function() assert.is_true((loop:sendto(a, payload, b_addr)) > 0) end)
    loop:add_timer(0.3, function() loop:stop() end)
    loop:run()
    assert.are.same({ payload, a_addr }, received)
    assert.are.equal(#payload, #received[1])
  end)

  it("déclenche trois timers ordonnés", function()
    local loop = transport.new_loop()
    local order = {}
    loop:add_timer(0, function() order[#order + 1] = 1 end)
    loop:add_timer(0.05, function() order[#order + 1] = 2 end)
    loop:add_timer(0.1, function() order[#order + 1] = 3; loop:stop() end)
    loop:run()
    assert.are.same({ 1, 2, 3 }, order)
  end)

  it("annule un timer", function()
    local loop = transport.new_loop()
    local fired = false
    local cancelled = loop:add_timer(0.05, function() fired = true end)
    loop:add_timer(0, function() loop:cancel_timer(cancelled) end)
    loop:add_timer(0.1, function() loop:stop() end)
    loop:run()
    assert.is_false(fired)
  end)

  it("permet le réarmement depuis un callback", function()
    local loop = transport.new_loop()
    local count = 0
    local callback
    callback = function()
      count = count + 1
      if count == 1 then loop:add_timer(0.01, callback) end
      if count == 2 then loop:stop() end
    end
    loop:add_timer(0, callback)
    loop:run()
    assert.are.equal(2, count)
  end)

  it("exécute 1000 timers et vide la table", function()
    local loop = transport.new_loop()
    local count = 0
    for _ = 1, 1000 do
      loop:add_timer(0, function() count = count + 1 end)
    end
    loop:add_timer(0, function() loop:stop() end)
    loop:run()
    assert.are.equal(1000, count)
    assert.are.equal(0, loop:pending_timers())
  end)

  it("retire les timers annulés de la table", function()
    local loop = transport.new_loop()
    local fired = false
    for _ = 1, 1000 do
      local id = loop:add_timer(10, function() fired = true end)
      loop:cancel_timer(id)
    end
    assert.are.equal(0, loop:pending_timers())
    loop:add_timer(0, function() loop:stop() end)
    loop:run()
    assert.is_false(fired)
  end)

  it("exécute un timer réarmé depuis un callback", function()
    local loop = transport.new_loop()
    local rearmed_ran = false
    loop:add_timer(0, function()
      loop:add_timer(0, function()
        rearmed_ran = true
        loop:stop()
      end)
    end)
    loop:run()
    assert.is_true(rearmed_ran)
    assert.are.equal(0, loop:pending_timers())
  end)

  it("ignore l'annulation d'un timer échu ou inconnu", function()
    local loop = transport.new_loop()
    local fired = loop:add_timer(0, function() end)
    loop:add_timer(0, function() loop:stop() end)
    loop:run()
    assert.has_no.errors(function()
      loop:cancel_timer(fired)
      loop:cancel_timer(123456)
    end)
  end)

  it("déduit la famille du littéral d'adresse", function()
    assert.are.equal("inet6", transport.family_of("[2001:db8::1]:5354"))
    assert.are.equal("inet6", transport.family_of("::"))
    assert.are.equal("inet6", transport.family_of(nil))
    assert.are.equal("inet", transport.family_of("192.168.1.20:5354"))
    assert.are.equal("inet", transport.family_of("127.0.0.1"))
    assert.are.equal("inet", transport.family_of("0.0.0.0"))
  end)

  it("parse_addr accepte les deux formes d'endpoint", function()
    assert.are.same({ ip = "2001:db8::1", port = 5354, family = "inet6" }, transport.parse_addr("[2001:db8::1]:5354"))
    assert.are.same({ ip = "192.168.1.20", port = 5354, family = "inet" }, transport.parse_addr("192.168.1.20:5354"))
    assert.are.same({ ip = "127.0.0.1", port = 8053, family = "inet" }, transport.parse_addr("127.0.0.1:8053"))
    assert.is_nil(transport.parse_addr("192.168.1.20"))
    assert.is_nil(transport.parse_addr("[2001:db8::1]"))
  end)

  it("transmet un datagramme UDP sur loopback IPv4", function()
    local loop = transport.new_loop()
    local received
    local a = loop:add_udp("127.0.0.1", 0, function() end, "inet")
    local b = loop:add_udp("127.0.0.1", 0, function(data, source) received = { data, source } end, "inet")
    assert.are.equal("inet", a.family)
    local a_addr, b_addr = a:local_addr(), b:local_addr()
    assert.are.equal("127.0.0.1", a_addr:match("^(%d+%.%d+%.%d+%.%d+):"))
    loop:add_timer(0.05, function() assert.is_true((loop:sendto(a, "ping4", b_addr)) > 0) end)
    loop:add_timer(0.3, function() loop:stop() end)
    loop:run()
    assert.are.same({ "ping4", a_addr }, received)
  end)

  it("add_udp déduit la famille du littéral quand elle n'est pas donnée", function()
    local loop = transport.new_loop()
    local h4 = loop:add_udp("127.0.0.1", 0, function() end)
    local h6 = loop:add_udp("::1", 0, function() end)
    assert.are.equal("inet", h4.family)
    assert.are.equal("inet6", h6.family)
    loop:stop()
  end)

  it("fait cohabiter deux sockets sur le même port via v6only", function()
    -- C'est le cas qui exige IPV6_V6ONLY sur le socket AF_INET6 : sans lui,
    -- le bind IPv4 échouerait en EADDRINUSE (le AF_INET6 avec V6ONLY=0 capte
    -- aussi le trafic IPv4-mappé). `add_udp` assert le bind : si la
    -- cohabitation échoue, le test échoue ici.
    local loop = transport.new_loop()
    local h6 = loop:add_udp("::", 0, function() end, "inet6", { v6only = true })
    local port6 = tonumber(h6:local_addr():match(":(%d+)$"))
    local h4 = loop:add_udp("0.0.0.0", port6, function() end, "inet")
    assert.are.equal("inet", h4.family)
    loop:stop()
  end)
end)
