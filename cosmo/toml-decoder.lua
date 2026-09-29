-- toml-decoder.lua — décodeur toml-test pour dhtdns.
--
-- Protocole (toml-test 2.2.0, `toml-test help test`) :
--   stdin  = document TOML 1.0.0
--   stdout = JSON « tagged » : chaque scalaire est {"type": T, "value": "V"},
--            les tables sont des objets, les tableaux des tableaux JSON.
--   code de sortie 0 = document valide décrit ; 1 = document invalide
--   (message d'erreur sur stderr, comme le recommande toml-test).
--
-- Usage : nix develop -c lua cosmo/toml-decoder.lua < fichier.toml
--
-- `lib/toml.moon` est chargé via moonscript depuis la racine du dépôt
-- (même réglage que spec/*.lua : package.moonpath).
local here = (debug.getinfo(1, "S").source:sub(2))
local root = here:match("^(.*)[/\\]cosmo[/\\][^/\\]+$") or "."
package.path = root .. "/lib/?.lua;" .. package.path
require "moonscript"
package.moonpath = root .. "/lib/?.moon;" .. package.moonpath

local parse = require "lib.toml"

-- --- lecture de stdin -------------------------------------------------
local text = io.read "*a"

local ok, result = pcall(parse, text)
if not ok then
  io.stderr:write("toml-decoder: " .. tostring(result) .. "\n")
  os.exit(1)
end

-- --- reconnaissance des dates -----------------------------------------
-- Reconnaissance des dates : deux formes possibles pour l'analyseur.
--  1. chaîne  : le littéral TOML tel quel (cas de l'analyseur actuel, qui
--     renvoyait du texte ; séparateur espace normalisé en « T »).
--  2. table   : table à champs dont les clés sont exactement des champs de
--     date (year/month[/day/hour/min/sec/nanosecond/offset/zone]) et dont
--     toutes les valeurs sont des nombres ou l'offset. Cette forme est
--     prioritaires sur la détection tableau/objet. Réserve : une table TOML
--     en ligne dont les uniques champs seraient year/month/day serait prise
--     pour une date ; c'est le seul cas ambigu, il n'apparaît pas dans les
--     fichiers de test de toml-test.
local function date_from_table(t)
  local allowed = {
    year = true, month = true, day = true,
    hour = true, min = true, sec = true, nanosecond = true, nsec = true,
    offset = true, zone = true, utc_offset = true,
  }
  local has_date = false
  for k in pairs(t) do
    if type(k) ~= "string" or not allowed[k] then return nil end
    if k == "year" or k == "month" then has_date = true end
  end
  if not (has_date and t.year and t.month and (t.day or t.hour)) then return nil end
  for _, v in pairs(t) do
    if type(v) ~= "number" and type(v) ~= "string" then return nil end
  end
  local d = string.format("%04d-%02d-%02d", t.year, t.month, t.day or 1)
  if t.hour then
    d = d .. string.format("T%02d:%02d", t.hour, t.min or 0)
    local frac = ""
    if t.nanosecond or t.nsec then
      -- 9 chiffres : forme canonique RFC 3339, sans perte de précision.
      frac = string.format(".%09d", t.nanosecond or t.nsec)
    end
    d = d .. string.format(":%02d", t.sec or 0) .. frac
    if t.offset then
      local o = tostring(t.offset)
      if not o:match "^[Zz]" and not o:match "^[+-]" then o = "+" .. o end
      d = d .. o
    end
  end
  return d
end

-- Une chaîne est une date si elle ressemble à l'un des quatre types TOML.
-- Le séparateur espace est normalisé en `T` (TOML 1.0 l'autorise, RFC 3339 non).
-- Validation : AAAA-MM-JJ, suivi facultativement de `THH:MM:SS`, lui-même
-- suivi facultativement d'une fraction et d'un offset ; ou bien HH:MM:SS
-- seul (avec fraction facultative). Les motifs Lua n'ont pas de
-- backtracking : on enchaîne donc les tests explicitement.
local function valid_offset(off)
  return off == "" or off:match "^[Zz]$" ~= nil or off:match "^[+-]%d%d:%d%d$" ~= nil
end

local function valid_timetail(rest)
  local after = rest:match "^T%d%d:%d%d:%d%d(.*)$"
  if not after then return nil end
  local frac, off = after:match "^(%.[%d]+)(.*)$"
  if not frac then off = after end
  if not valid_offset(off) then return nil end
  return true
end

local function date_from_string(s)
  local d, rest = s:match "^(%d%d%d%d%-%d%d%-%d%d)(.*)$"
  if d then
    if rest == "" then return d end
    rest = rest:gsub("^[tT ]", "T")
    if not valid_timetail(rest) then return nil end
    return d .. rest
  end
  local tm = s:match "^(%d%d:%d%d:%d%d.*)$"
  if not tm then return nil end
  if tm:match "^%d%d:%d%d:%d%d$" or tm:match "^%d%d:%d%d:%d%d%.[%d]+$" then
    return tm
  end
  return nil
end

local function type_of_date(s)
  -- s est déjà validé comme date par l'appelant.
  if s:match "^[%d%-]+$" then return "date-local" end
  if s:match "^%d%d:%d%d" then return "time-local" end
  if s:match "[Zz]$" or s:match "[+-]%d%d:%d%d$" then return "datetime" end
  return "datetime-local"
end

-- --- encodage JSON ----------------------------------------------------
local escape_map = {
  ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
  ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
}

local function json_string(s)
  local body = s:gsub('[%z\1-\31\\"]', function(c)
    return escape_map[c] or string.format("\\u%04x", string.byte(c))
  end)
  return '"' .. body .. '"'
end

-- Une table Lua dont les clés sont exactement 1..n est un tableau ;
-- toute autre table (y compris vide) est un objet TOML.
local function is_array(t)
  local n = 0
  for k in pairs(t) do
    if type(k) ~= "number" then return false end
    n = n + 1
  end
  return n > 0 and n == #t
end

local encode

local function tagged(kind, value)
  return '{"type":' .. json_string(kind) .. ',"value":' .. json_string(value) .. '}'
end

local function encode_number(v)
  if math.type(v) == "integer" then
    return tagged("integer", string.format("%d", v))
  end
  if v ~= v then return tagged("float", "nan") end
  if v == math.huge then return tagged("float", "inf") end
  if v == -math.huge then return tagged("float", "-inf") end
  -- %.17g se relit exactement (round-trip float64).
  return tagged("float", string.format("%.17g", v))
end

local function encode_scalar(v)
  local tv = type(v)
  if tv == "string" then
    local d = date_from_string(v)
    if d then return tagged(type_of_date(d), d) end
    return tagged("string", v)
  end
  if tv == "number" then return encode_number(v) end
  if tv == "boolean" then return tagged("bool", v and "true" or "false") end
  if tv == "table" then
    local d = date_from_table(v)
    if d then return tagged(type_of_date(d), d) end
  end
  error("toml-decoder: type de valeur non pris en charge : " .. tv, 0)
end

encode = function(v)
  if type(v) ~= "table" then return encode_scalar(v) end
  -- Une table de date (year/month/…) n'est jamais un objet TOML.
  local d = date_from_table(v)
  if d then return tagged(type_of_date(d), d) end
  if is_array(v) then
    local parts = {}
    for i = 1, #v do parts[i] = encode(v[i]) end
    return "[" .. table.concat(parts, ",") .. "]"
  end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  local parts = {}
  for _, k in ipairs(keys) do
    parts[#parts + 1] = json_string(tostring(k)) .. ":" .. encode(v[k])
  end
  return "{" .. table.concat(parts, ",") .. "}"
end

local written, err = pcall(function()
  io.stdout:write(encode(result), "\n")
end)
if not written then
  io.stderr:write("toml-decoder: " .. tostring(err) .. "\n")
  os.exit(1)
end
