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
  it("découvre AAAA et PTR d'un nœud publié dans une autre zone", function()
    local psk = crypto.random_bytes(32)
    local loop = transport.new_loop()
    local id_a = crypto.hex_encode(crypto.random_bytes(20))
    local id_b = crypto.hex_encode(crypto.random_bytes(20))
    local node_a = dht.new({loop=loop, session=wire.new_session(psk), id=id_a, bind_ip="::1", bind_port=0})
    local node_b = dht.new({loop=loop, session=wire.new_session(psk), id=id_b, bind_ip="::1", bind_port=0})
    node_a:add_contact(id_b, node_b.addr)
    node_b:add_contact(id_a, node_a.addr)
    local store_path = "/tmp/dhtdns-integration-" .. id_a .. ".json"
    local store_b = store.new(store_path)
    -- v2 : `alice` est publié sous la clé du nom relatif, sans zone.
    local values = records.build({host="alice", address="::1", origin=id_b, ttl=60,
      services={{name="_http._tcp", port=8080, target="alice", txt={path="/"}},
               {name="_dhtdns._udp", port=5354, instance="alice", target="alice", txt={v="1", id=id_b}}}, ts=os.time()})
    for key, value in pairs(values) do
      store_b.put(key, value)
      node_b:put(key, value, function() end)
    end
    -- Le résolveur de A sert la zone `x` : il résout le nom `alice.x` à partir
    -- d'une valeur publiée sans zone, et réécrit les cibles PTR dans `x`.
    local resolver_a = resolver.new({dht=node_a, store=store.new(store_path .. ".a"), zone="x", ttl=60})
    local function q(name, rtype, id)
      return string.char(0x12,id,1,0,0,1,0,0,0,0,0,0) .. dns.encode_name(name) .. string.char(0,rtype,0,1)
    end
    local query = q("alice.x", 28, 0x34)
    local ptr_query = q("_http._tcp.x", 12, 0x35)
    local sd_query = q("_dhtdns._udp.x", 12, 0x36)
    local txt_query = q("alice._dhtdns._udp.x", 16, 0x37)
    local answers = {}
    local finished = false
    node_a:get(records.key "alice", function(remote)
      assert.is_not_nil(remote)
      resolver_a:handle_async(query, function(response)
        answers.aaaa = response
        resolver_a:handle_async(ptr_query, function(ptr_response)
          answers.ptr = ptr_response
          resolver_a:handle_async(sd_query, function(sd_response)
            answers.sd = sd_response
            resolver_a:handle_async(txt_query, function(txt_response)
              answers.txt = txt_response
              finished = true
              loop:stop()
            end)
          end)
        end)
      end)
    end)
    loop:add_timer(12, function() loop:stop() end)
    loop:run()
    os.remove(store_path)
    os.remove(store_path .. ".a")
    assert.is_true(finished)
    assert.is_not_nil(answers.aaaa)
    assert.is_not_nil(answers.ptr)
    assert.is_truthy(string.find(answers.aaaa, records.encode_aaaa("::1"), 1, true))
    -- Le nom de réponse porte la zone locale du résolveur, pas celle d'origine.
    assert.is_truthy(string.find(answers.aaaa, dns.encode_name "alice.x", 1, true))
    assert.are.equal(1, string.byte(answers.ptr, 7) * 256 + string.byte(answers.ptr, 8))
    assert.is_truthy(string.find(answers.ptr, dns.encode_name "alice._http._tcp.x", 1, true))
    -- Le nœud se découvre lui-même en DNS-SD : un PTR sous _dhtdns._udp.x,
    -- et un TXT porteur de v, id et age.
    assert.are.equal(1, string.byte(answers.sd, 7) * 256 + string.byte(answers.sd, 8))
    assert.is_truthy(string.find(answers.sd, dns.encode_name "alice._dhtdns._udp.x", 1, true))
    assert.are.equal(1, string.byte(answers.txt, 7) * 256 + string.byte(answers.txt, 8))
    assert.is_truthy(string.find(answers.txt, "v=1", 1, true))
    assert.is_truthy(string.find(answers.txt, "id=" .. id_b, 1, true))
    assert.is_truthy(string.find(answers.txt, "age=", 1, true))
  end)
end)
