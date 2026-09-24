require "moonscript"
package.moonpath = "?.moon;lib/?.moon;" .. package.moonpath
local cli = require "dhtdns"

describe("CLI dhtdns", function()
  it("parse run --config", function()
    cli.parse_args({"run", "--config", "a.toml"})
    assert.is_true(cli.main ~= nil)
  end)
  it("parse config before run", function()
    assert.has_no.errors(function() cli.parse_args({"--config", "a.toml", "run"}) end)
  end)
end)
