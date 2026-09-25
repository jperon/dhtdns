-- json.lua — codec JSON embarqué pour Cosmo, en remplacement de dkjson.
--
-- API volontairement compatible avec celle utilisée par lib/wire.moon et
-- lib/store.moon :
--   encode(v)        -> string | nil, err
--   decode(s[, pos]) -> value, nextpos | nil, pos, err
-- Le troisième retour de decode est le message d'erreur (comme dkjson), ce qui
-- permet à wire.moon/store.moon de faire `value, _, err = json.decode(s)`.
local M = {}

local escape_map = {
  ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
  ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
}

local function escape_string(s)
  return '"' .. s:gsub('[%z\1-\31\\"]', function(c)
    return escape_map[c] or string.format("\\u%04x", string.byte(c))
  end) .. '"'
end

-- Vide = objet (comme dkjson), pas tableau.
local function is_array(t)
  local n = 0
  for k in pairs(t) do
    if type(k) ~= "number" then return false end
    n = n + 1
  end
  return n > 0 and n == #t
end

local encode_value

local function encode_table(t)
  if is_array(t) then
    local parts = {}
    for i = 1, #t do parts[i] = encode_value(t[i]) end
    return "[" .. table.concat(parts, ",") .. "]"
  end
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  local parts = {}
  for _, k in ipairs(keys) do
    parts[#parts + 1] = escape_string(tostring(k)) .. ":" .. encode_value(t[k])
  end
  return "{" .. table.concat(parts, ",") .. "}"
end

encode_value = function(v)
  local tv = type(v)
  if v == nil then return "null"
  elseif tv == "boolean" then return v and "true" or "false"
  elseif tv == "number" then
    if v == math.floor(v) and math.abs(v) < 1e15 then
      return string.format("%d", v)
    end
    return string.format("%.17g", v)
  elseif tv == "string" then return escape_string(v)
  elseif tv == "table" then return encode_table(v)
  else error("json.encode: unsupported type " .. tv) end
end

function M.encode(v)
  local ok, result = pcall(encode_value, v)
  if not ok then return nil, result end
  return result
end

-- --- decoder ---------------------------------------------------------

local function skip_ws(s, i)
  while i <= #s do
    local c = s:sub(i, i)
    if c == " " or c == "\t" or c == "\n" or c == "\r" then i = i + 1 else break end
  end
  return i
end

local parse_value

local function parse_string(s, i)
  i = i + 1
  local out = {}
  while i <= #s do
    local c = s:sub(i, i)
    if c == '"' then return table.concat(out), i + 1 end
    if c == "\\" then
      local e = s:sub(i + 1, i + 1)
      if e == "u" then
        local code = tonumber(s:sub(i + 2, i + 5), 16) or 63
        if code < 128 then
          out[#out + 1] = string.char(code)
        elseif utf8 and utf8.char then
          out[#out + 1] = utf8.char(code)
        else
          out[#out + 1] = "?"
        end
        i = i + 6
      else
        local map = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b",
          f = "\f", n = "\n", r = "\r", t = "\t" }
        out[#out + 1] = map[e] or e
        i = i + 2
      end
    else
      out[#out + 1] = c
      i = i + 1
    end
  end
  error("json.decode: unterminated string")
end

parse_value = function(s, i)
  i = skip_ws(s, i)
  local c = s:sub(i, i)
  if c == "{" then
    local obj = {}
    i = skip_ws(s, i + 1)
    if s:sub(i, i) == "}" then return obj, i + 1 end
    while true do
      if s:sub(i, i) ~= '"' then error("json.decode: expected string key") end
      local k; k, i = parse_string(s, i)
      i = skip_ws(s, i)
      if s:sub(i, i) ~= ":" then error("json.decode: expected ':'") end
      local v; v, i = parse_value(s, i + 1)
      obj[k] = v
      i = skip_ws(s, i)
      local d = s:sub(i, i)
      if d == "," then i = skip_ws(s, i + 1)
      elseif d == "}" then return obj, i + 1
      else error("json.decode: expected ',' or '}'") end
    end
  elseif c == "[" then
    local arr = {}
    i = skip_ws(s, i + 1)
    if s:sub(i, i) == "]" then return arr, i + 1 end
    while true do
      local v; v, i = parse_value(s, i)
      arr[#arr + 1] = v
      i = skip_ws(s, i)
      local d = s:sub(i, i)
      if d == "," then i = skip_ws(s, i + 1)
      elseif d == "]" then return arr, i + 1
      else error("json.decode: expected ',' or ']'") end
    end
  elseif c == '"' then
    return parse_string(s, i)
  elseif s:sub(i, i + 3) == "true" then return true, i + 4
  elseif s:sub(i, i + 4) == "false" then return false, i + 5
  elseif s:sub(i, i + 3) == "null" then return nil, i + 4
  else
    local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", i)
    if not num or num == "" then error("json.decode: invalid value at " .. i) end
    return tonumber(num), i + #num
  end
end

function M.decode(s, pos)
  local start = pos or 1
  local ok, v, i = pcall(parse_value, s, start)
  if not ok then return nil, start, v end
  i = skip_ws(s, i)
  if i <= #s then return nil, i, "trailing data" end
  return v, i
end

return M
