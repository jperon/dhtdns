-- bit.lua — shim minimal de l'API `bit` de LuaJIT pour le runtime dhtdns.
--
-- lib/dns.moon n'utilise que bit.band et bit.bor. Le runtime embarqué est
-- Lua 5.5, qui n'a pas de module `bit` (PUC-Lua) ; l'APE et les builds
-- statiques embarquent ce fichier sous le nom de module "bit" et
-- `require "bit"` charge donc ces opérateurs natifs (Lua >= 5.3). Aucune
-- modification de lib/dns.moon n'est nécessaire.
--
-- band et bor sont VARIADIQUES, comme ceux de LuaJIT : `bit.bor(0x8000, 0x0400,
-- 0x0080, rcode)` doit combiner les quatre valeurs, pas seulement les deux
-- premières (le cas de lib/dns.moon:71 exige 0x8483 avec rcode = 3).
local M = {}

function M.band(...)
  local r = ...
  for i = 2, select("#", ...) do
    r = r & (select(i, ...))
  end
  return r
end

function M.bor(...)
  local r = ...
  for i = 2, select("#", ...) do
    r = r | (select(i, ...))
  end
  return r
end

return M
