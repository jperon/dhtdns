require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local net = require "lib.net"

describe("net", function()
  it("lit l'adresse globale de l'interface demandée", function()
    local content = "20010db8000000000000000000000001 03 40 00 0 tun0\n20010db8000000000000000000000002 01 40 40 0 eth0\n20010db8000000000000000000000003 02 40 00 0 tun0"
    assert.are.equal("2001:db8::1", net.parse_proc_if_inet6(content, "tun0"))
  end)

  it("formate les adresses IPv6", function()
    assert.are.equal("::1", net.format_ipv6(string.rep("0", 31) .. "1"))
    assert.are.equal("2001:db8::1", net.format_ipv6("20010db8" .. string.rep("0", 23) .. "1"))
  end)

  it("formate les adresses IPv4 en quad pointé sans crochets", function()
    assert.are.equal("192.168.1.20", net.format_ipv4("\192\168\1\20"))
    assert.are.equal("0.0.0.0", net.format_ipv4("\0\0\0\0"))
    assert.are.equal("255.255.255.255", net.format_ipv4("\255\255\255\255"))
    assert.is_nil(net.format_ipv4("\1\2\3"))
    assert.is_nil(net.format_ipv4("192.168.1.20"))
  end)

  local function is_quad(text)
    return type(text) == "string" and text:match("^%d+%.%d+%.%d+%.%d+$") ~= nil
  end

  it("découvre l'adresse IPv4 locale par socket connecté", function()
    -- Aucun pair exploitable : repli sur la route par défaut. C'est le cas
    -- d'un groupe découvert automatiquement, qui n'a justement AUCUN pair
    -- configuré — sans ce repli, son démarrage échouerait.
    assert.is_true(is_quad(net.own_ipv4({})))
    assert.is_true(is_quad(net.own_ipv4({ "[2001:db8::1]:5354" })))
    -- Sur loopback, l'adresse source locale pour 127.0.0.1 est 127.0.0.1.
    -- L'adresse est rendue seule (sans port), comme own_ipv6.
    local addr = net.own_ipv4({ "127.0.0.1:5354" })
    assert.is_truthy(addr)
    assert.are.equal("127.0.0.1", addr)
  end)
end)
