-- bit.lua — shim minimal de la bibliothèque `bit` de LuaJIT pour Cosmo.
--
-- lib/dns.moon n'utilise que bit.band et bit.bor. Sous LuaJIT, `require "bit"`
-- charge le module natif ; sous Cosmo (Lua 5.4), l'APE embarque ce fichier sous
-- le nom de module "bit" et `require "bit"` charge donc ces opérateurs natifs
-- Lua 5.4. Aucune modification de lib/dns.moon n'est nécessaire.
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
