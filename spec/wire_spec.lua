require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local wire = require "lib.wire"

local psk = string.rep("k", 32)

describe("wire", function()
  it("effectue un aller-retour seal/open", function()
    local session = wire.new_session(psk)
    local payload = { t = "ping", ts = os.time() }
    local frame = session:seal(payload)
    assert.are.equal("DDNS", frame:sub(1, 4))
    assert.are.equal("\1", frame:sub(5, 5))
    local opened, err = session:open(frame)
    assert.is_nil(err)
    assert.are.same(payload, opened)
  end)

  it("rejette un mac altéré et une mauvaise PSK", function()
    local session = wire.new_session(psk)
    local frame = session:seal { t = "ping", ts = os.time() }
    local altered = frame:sub(1, #frame - 1) .. string.char(string.byte(frame, #frame) == 0 and 1 or 0)
    local opened, err = session:open(altered)
    assert.is_nil(opened)
    assert.are.equal("mac invalide", err)
    opened, err = wire.new_session(string.rep("x", 32)):open(frame)
    assert.is_nil(opened)
    assert.are.equal("mac invalide", err)
  end)

  it("rejette une trame tronquée", function()
    local session = wire.new_session(psk)
    local frame = session:seal { t = "ping", ts = os.time() }
    local opened, err = session:open(frame:sub(1, 20))
    assert.is_nil(opened)
    assert.are.equal("trame tronquée", err)
  end)

  it("rejette un rejeu et un horodatage ancien", function()
    local session = wire.new_session(psk)
    local frame = session:seal { t = "ping", ts = os.time() }
    assert.is_not_nil(session:open(frame))
    local opened, err = session:open(frame)
    assert.is_nil(opened)
    assert.are.equal("rejeu", err)

    local old = session:seal { t = "ping", ts = os.time() - 301 }
    opened, err = session:open(old)
    assert.is_nil(opened)
    assert.are.equal("horodatage", err)
  end)
end)
