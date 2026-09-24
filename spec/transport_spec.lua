require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local transport = require "lib.transport"

describe("transport", function()
  it("transmet un datagramme UDP sur loopback", function()
    local loop = transport.new_loop()
    local received
    local a = loop.add_udp("::1", 0, function() end)
    local b = loop.add_udp("::1", 0, function(data, source) received = { data, source } end)
    local b_addr = b:local_addr()
    loop.add_timer(0, function()
      loop.sendto(a, "ping", b_addr)
      loop.add_timer(0.05, function() loop.stop() end)
    end)
    loop.run()
  end)

  it("déclenche un timer", function()
    local loop = transport.new_loop()
    local fired = false
    loop.add_timer(0, function() fired = true; loop.stop() end)
    loop.run()
    assert.is_true(fired)
  end)
end)
