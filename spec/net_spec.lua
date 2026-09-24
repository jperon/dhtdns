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
end)
