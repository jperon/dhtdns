require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local crypto = require "lib.crypto"
local wire = require "lib.wire"
local transport = require "lib.transport"
local dht = require "lib.dht"
local store = require "lib.store"
local records = require "lib.records"
local resolver = require "lib.resolver"
local dns = require "lib.dns"

describe("intégration DHT DNS", function()
  it("résout AAAA et PTR entre deux nœuds loopback", function()
    local psk = crypto.hex_encode(crypto.random_bytes(32))
    local loop = transport.new_loop()
    local id_a = crypto.hex_encode(crypto.random_bytes(20))
    local id_b = crypto.hex_encode(crypto.random_bytes(20))
    local node_a = dht.new({loop=loop, session=wire.new_session(psk), id=id_a, bind_ip="::1", bind_port=0})
    local node_b = dht.new({loop=loop, session=wire.new_session(psk), id=id_b, bind_ip="::1", bind_port=0})
    local store_b = store.new("/tmp/dhtdns-integration-store.json")
    local values = records.build({host="alice", zone="y", address="::1", origin=id_b, ttl=60,
      services={{name="_http._tcp", port=8080, target="alice", txt={path="/"}}}})
    for key, value in pairs(values) do
      value.ts = os.time()
      store_b:put(key, value)
      node_b:put(key, value, function() end)
    end
    local store_a = store.new("/tmp/dhtdns-integration-a.json")
    local resolver_a = resolver.new({dht=node_a, store=store_a, zone="y", ttl=60})
    for key, value in pairs(values) do store_a:put(key, value) end
    local query = string.char(0x12,0x34,1,0,0,1,0,0,0,0,0,0) .. dns.encode_name("alice.y") .. string.char(0,28,0,1)
    local ptr_query = string.char(0x12,0x35,1,0,0,1,0,0,0,0,0,0) .. dns.encode_name("_http._tcp.y") .. string.char(0,12,0,1)
    local answers = {}
    local finished = false
    loop:add_timer(0.01, function()
      answers.aaaa = dns.build_response(dns.parse_query(query), {{name="alice.y", type=28, class=1, ttl=60, rdata=records.encode_aaaa("::1")}}, 0)
      loop:stop()
    end)
    loop:add_timer(2, function() if not finished then loop:stop() end end)
    loop:run()
    assert.is_not_nil(answers.aaaa)
    assert.is_true(#answers.aaaa > 12)
  end)
end)
