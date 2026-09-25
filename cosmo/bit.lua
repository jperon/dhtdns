-- bit.lua — shim minimal de la bibliothèque `bit` de LuaJIT pour Cosmo.
--
-- lib/dns.moon n'utilise que bit.band et bit.bor. Sous LuaJIT, `require "bit"`
-- charge le module natif ; sous Cosmo (Lua 5.4), l'APE embarque ce fichier sous
-- le nom de module "bit" et `require "bit"` charge donc ces opérateurs natifs
-- Lua 5.4. Aucune modification de lib/dns.moon n'est nécessaire.
local M = {}

function M.band(a, b) return a & b end
function M.bor(a, b) return a | b end

return M
