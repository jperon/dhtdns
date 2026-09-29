parse = (text) ->
  root = {}
  current = root
  trim = (s) -> string.match(s, "^%s*(.-)%s*$")
  parts = (s) -> [trim(part) for part in string.gmatch(s, "[^%.]+")]
  value = (s, line) ->
    s = trim s
    if s\match("^'")
      return s\match("^'([^']*)'$")
    if s\match('^"')
      body = s\match('^"(.*)"$')
      if not body then error "toml: ligne " .. line .. ": chaîne invalide"
      return body\gsub("\\(.)", (c) ->
        if c == "n"
          return string.char 10
        if c == "t"
          return string.char 9
        if c == '"' then '"'
        if c == "\\" then "\\"
        error "toml: ligne " .. line .. ": échappement inconnu: " .. c)
    if s == "true" then return true
    if s == "false" then return false
    if s\match("^[-+]?%d+$") then return tonumber s
    if s\match("^[-+]?%d+%.%d+$") then return tonumber s
    if s\match("^%[")
      body = s\match("^%[(.*)%]$")
      if not body then error "toml: ligne " .. line .. ": tableau invalide"
      result = {}
      for raw in (body .. ",")\gmatch("(.-),")
        item = trim raw
        if item ~= ""
          result[#result + 1] = value(item, line)
      return result
    if s\match("^{")
      body = s\match("^{(.*)}$")
      if not body then error "toml: ligne " .. line .. ": table invalide"
      result = {}
      for raw in (body .. ",")\gmatch("(.-),")
        item = trim raw
        if item ~= ""
          k, v = item\match("^([^=]+)=(.*)$")
          if not k then error "toml: ligne " .. line .. ": table invalide"
          result[trim k] = value(v, line)
      return result
    error "toml: ligne " .. line .. ": valeur invalide"
  assign = (root, keys, val) ->
    t = root
    for i = 1, #keys - 1
      t[keys[i]] = t[keys[i]] or {}
      if type(t[keys[i]]) ~= "table" then error "toml: conflit de table"
      t = t[keys[i]]
    t[keys[#keys]] = val
  array_depth = (s) ->
    d = 0
    in_str = false
    j = 1
    while j <= #s
      c = s\sub(j, j)
      if in_str
        if c == "\\" then j += 2
        elseif c == '"' then in_str = false
      elseif c == '"' then in_str = true
      elseif c == "[" then d += 1
      elseif c == "]" then d -= 1
      j += 1
    d
  raws = {}
  for raw in (text .. "\n")\gmatch("(.-)\n")
    raws[#raws + 1] = raw
  array_counts = {}
  i = 1
  while i <= #raws
    n = i
    line = trim(raws[i]\gsub("#.*$", ""))
    i += 1
    if line ~= ""
      if line\sub(1, 2) == "[["
        end_index = #line - 2
        path = line\sub(3, end_index)
        if not path then error "toml: ligne " .. n .. ": en-tête invalide"
        t = root
        key = trim path
        t[key] = t[key] or {}
        t = t[key]
        item_table = {}
        array_counts[key] = (array_counts[key] or 0) + 1
        t[array_counts[key]] = item_table
        current = item_table
      elseif line\match("^%[")
        path = line\match("^%[(.+)%]$")
        if not path then error "toml: ligne " .. n .. ": en-tête invalide"
        current = root
        for key in *parts path
          current[key] = current[key] or {}
          current = current[key]
      else
        k, v = line\match("^([^=]+)=(.*)$")
        if not k then error "toml: ligne " .. n .. ": affectation invalide"
        v = trim v
        d = array_depth v
        if d > 0
          start = n
          acc = {v}
          while d > 0
            if i > #raws then error "toml: ligne " .. start .. ": tableau non fermé"
            nxt = trim(raws[i]\gsub("#.*$", ""))
            i += 1
            d = d + array_depth nxt
            acc[#acc + 1] = nxt
          assign current, parts(k), value(table.concat(acc, " "), start)
        else
          assign current, parts(k), value(v, n)
  root

parse
