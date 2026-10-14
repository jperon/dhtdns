require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local socks5udp = require "lib.socks5udp"
local dht = require "lib.dht"
local wire = require "lib.wire"

local id = function(prefix)
  return prefix .. string.rep("0", 40 - #prefix)
end

local function fake_loop()
  local loop = { sent = {}, handle = nil }
  loop.add_udp = function(self, ip, port, callback)
    local handle = {}
    handle.local_addr = function() return "[::1]:5354" end
    handle.callback = callback
    loop.handle = handle
    return handle
  end
  loop.sendto = function(self, handle, data, address)
    loop.sent[#loop.sent + 1] = { data = data, address = address }
  end
  loop.add_timer = function(self, delay, callback) return 1 end
  loop.cancel_timer = function(self, timer) end
  loop.stop = function(self) end
  return loop
end

local function socks_node(loop, gateway)
  return dht.new {
    loop = loop,
    session = wire.new_session(string.rep("k", 32)),
    id = id("a0"),
    bind_ip = "::1",
    bind_port = 0,
    socks5_udp = gateway,
  }
end

describe("socks5udp", function()
  it("analyse puis reformate les adresses IPv6 en forme canonique", function()
    local cases = {
      { "200:f47b:29ac:b70d:f276:ff96:8180:b1cd", "200:f47b:29ac:b70d:f276:ff96:8180:b1cd" },
      { "::1", "::1" },
      { "::", "::" },
      { "2001:db8::1", "2001:db8::1" },
      { "2001:db8:0:0:1:0:0:1", "2001:db8::1:0:0:1" },
      { "2001:0db8:0000:0000:0000:ff00:0042:8329", "2001:db8::ff00:42:8329" },
      { "2001:db8:0:1:1:1:1:1", "2001:db8:0:1:1:1:1:1" },
      { "FE80::A", "fe80::a" },
      { "1:0:0:2:0:0:0:3", "1:0:0:2::3" },
      { "200:20ae:e37e:323b:58d6:4a1c:bb58:f169", "200:20ae:e37e:323b:58d6:4a1c:bb58:f169" },
    }
    for _, case in ipairs(cases) do
      local raw = socks5udp.parse_ipv6(case[1])
      assert.are.equal(16, #raw)
      assert.are.equal(case[2], socks5udp.format_ipv6(raw))
    end
  end)

  it("refuse les adresses IPv6 invalides", function()
    local invalid = { "1:::2", "12345::", "g::1", "1:2:3:4:5:6:7:8:9", "" }
    for _, text in ipairs(invalid) do
      assert.is_nil(socks5udp.parse_ipv6(text))
    end
  end)

  it("encapsule et décapsule un datagramme avec un en-tête exact", function()
    local wrapped = assert(socks5udp.wrap("[2001:db8::1]:5354", "hello"))
    local expected = string.char(0, 0, 0, 4) ..
      socks5udp.parse_ipv6("2001:db8::1") .. string.char(0x14, 0xEA) .. "hello"
    assert.are.equal(expected, wrapped)
    local data, endpoint = socks5udp.unwrap(wrapped)
    assert.are.equal("hello", data)
    assert.are.equal("[2001:db8::1]:5354", endpoint)
  end)

  it("rejette une trame tronquée, FRAG, RSV ou ATYP non nuls", function()
    local wrapped = assert(socks5udp.wrap("[::1]:5354", "data"))
    assert.is_nil(socks5udp.unwrap(wrapped:sub(1, 21)))
    assert.is_nil(socks5udp.unwrap(string.char(0, 0, 1, 4) .. wrapped:sub(5)))
    assert.is_nil(socks5udp.unwrap(string.char(1, 0, 0, 4) .. wrapped:sub(5)))
    assert.is_nil(socks5udp.unwrap(string.char(0, 0, 0, 3) .. wrapped:sub(5)))
  end)

  it("analyse et reformate les adresses IPv4 en quad pointé", function()
    local raw = socks5udp.parse_ipv4("192.168.1.20")
    assert.are.equal("\192\168\1\20", raw)
    assert.are.equal("192.168.1.20", socks5udp.format_ipv4(raw))
    assert.are.equal("0.0.0.0", socks5udp.format_ipv4(socks5udp.parse_ipv4("0.0.0.0")))
    -- Un littéral IPv6 contient des `:` : refusé.
    assert.is_nil(socks5udp.parse_ipv4("::1"))
    assert.is_nil(socks5udp.parse_ipv4("1.2.3"))
    assert.is_nil(socks5udp.parse_ipv4("1.2.3.4.5"))
    assert.is_nil(socks5udp.parse_ipv4("300.1.1.1"))
    assert.is_nil(socks5udp.parse_ipv4("1.2.3."))
    assert.is_nil(socks5udp.parse_ipv4(".1.2.3"))
    assert.is_nil(socks5udp.parse_ipv4(""))
  end)

  it("split_endpoint accepte les deux formes sans ambiguïté", function()
    assert.are.same({ "2001:db8::1", 5354 }, { socks5udp.split_endpoint("[2001:db8::1]:5354") })
    assert.are.same({ "192.168.1.20", 5354 }, { socks5udp.split_endpoint("192.168.1.20:5354") })
    assert.are.same({ "127.0.0.1", 8053 }, { socks5udp.split_endpoint("127.0.0.1:8053") })
    assert.is_nil((socks5udp.split_endpoint("192.168.1.20")))
    assert.is_nil((socks5udp.split_endpoint("[2001:db8::1]")))
    assert.is_nil((socks5udp.split_endpoint("[2001:db8::1]:5354 ")))
  end)

  it("encapsule un datagramme IPv4 avec l'en-tête SOCKS5 ATYP=1", function()
    local wrapped = assert(socks5udp.wrap("192.168.1.20:5354", "hello"))
    -- 00 00 00 (RSV) + 01 (ATYP) + 4 octets d'adresse + 2 octets de port
    -- = 10 octets d'en-tête.
    local expected = string.char(0, 0, 0, 1) .. "\192\168\1\20" .. string.char(0x14, 0xEA) .. "hello"
    assert.are.equal(expected, wrapped)
    assert.are.equal(15, #wrapped)
  end)

  it("décapsule une trame ATYP=1 et reformate le endpoint sans crochets", function()
    local wrapped = assert(socks5udp.wrap("192.168.1.20:5354", "payload"))
    local data, endpoint = socks5udp.unwrap(wrapped)
    assert.are.equal("payload", data)
    assert.are.equal("192.168.1.20:5354", endpoint)
  end)

  it("décapsule IPv6 et IPv4 indifféremment via ATYP", function()
    local v6 = assert(socks5udp.wrap("[2001:db8::1]:5354", "x"))
    local v4 = assert(socks5udp.wrap("10.0.0.9:8053", "y"))
    local d6, e6 = socks5udp.unwrap(v6)
    local d4, e4 = socks5udp.unwrap(v4)
    assert.are.equal("x", d6)
    assert.are.equal("[2001:db8::1]:5354", e6)
    assert.are.equal("y", d4)
    assert.are.equal("10.0.0.9:8053", e4)
  end)

  it("une trame ATYP=1 trop courte est rejetée sans planter", function()
    assert.is_nil(socks5udp.unwrap(string.char(0, 0, 0, 1) .. "\1\2\3"))
    -- ATYP inconnu (3 = domaine) : rejet propre, comme le ferait un pair
    -- ancien ne connaissant que ATYP=4.
    assert.is_nil(socks5udp.unwrap(string.char(0, 0, 0, 3) .. "example.com" .. string.char(0x14, 0xEA) .. "z"))
  end)

  it("sans option, envoie directement au pair", function()
    local loop = fake_loop()
    local node = socks_node(loop, nil)
    node:send_message("[200::1]:5354", { t = "ping" })
    assert.are.equal(1, #loop.sent)
    assert.are.equal("[200::1]:5354", loop.sent[1].address)
  end)

  it("envoie les datagrammes encapsulés à la passerelle", function()
    local loop = fake_loop()
    local node = socks_node(loop, "[::1]:5355")
    node:send_message("[200::1]:5354", { t = "ping" })
    assert.are.equal(1, #loop.sent)
    assert.are.equal("[::1]:5355", loop.sent[1].address)
    local data, endpoint = socks5udp.unwrap(loop.sent[1].data)
    assert.is_truthy(data)
    assert.are.equal("[200::1]:5354", endpoint)
  end)

  it("décapsule les datagrammes reçus de la passerelle", function()
    local loop = fake_loop()
    local node = socks_node(loop, "[::1]:5355")
    local frame = node.session:seal { t = "ping", id = id("b0"), v = 1, n = 7 }
    local wrapped = assert(socks5udp.wrap("[200::1]:5354", frame))
    loop.handle.callback(wrapped, "[::1]:5355")
    assert.are.equal(1, node:stats().contacts)
    assert.is_truthy(node:find_contact("[200::1]:5354"))
    assert.are.equal(1, #loop.sent)
    assert.are.equal("[::1]:5355", loop.sent[1].address)
    local _, endpoint = socks5udp.unwrap(loop.sent[1].data)
    assert.are.equal("[200::1]:5354", endpoint)
  end)

  it("ignore un datagramme d'une autre source que la passerelle", function()
    local loop = fake_loop()
    local node = socks_node(loop, "[::1]:5355")
    local frame = node.session:seal { t = "ping", id = id("b0"), v = 1, n = 7 }
    local wrapped = assert(socks5udp.wrap("[200::1]:5354", frame))
    loop.handle.callback(wrapped, "[::2]:5355")
    assert.are.equal(0, #loop.sent)
    assert.are.equal(0, node:stats().contacts)
  end)
end)
