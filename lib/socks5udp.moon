-- Encapsulation SOCKS5 UDP (RFC 1928 §7), en pur Lua : le module est partagé
-- par tous les builds (statiques zig et APE Cosmo). En mode passerelle, la
-- socket DHT encapsule chaque datagramme vers une adresse locale, qui l'émet
-- sur le maillage et renvoie les réponses dans le même format, l'en-tête
-- portant l'adresse et le port SOURCE du pair.

hex_value = (character) ->
  return nil unless type(character) == "string" and #character == 1
  byte = string.byte character
  return byte - 48 if byte >= 48 and byte <= 57
  return byte - 87 if byte >= 97 and byte <= 102
  return byte - 55 if byte >= 65 and byte <= 70
  nil

parse_group = (group) ->
  return nil unless type(group) == "string" and #group >= 1 and #group <= 4
  value = 0
  for i = 1, #group
    digit = hex_value(group\sub(i, i))
    return nil unless digit
    value = value * 16 + digit
  value

split_colons = (text) ->
  return {} if text == ""
  return nil if text\sub(1, 1) == ":" or text\sub(-1) == ":"
  groups = {}
  for group in text\gmatch "[^:]+"
    groups[#groups + 1] = group
  return nil if #groups == 0
  groups

-- Analyse une adresse IPv6 littérale en 16 octets big-endian. `::` abrège une
-- suite d'au moins un groupe nul. L'IPv4 embarquée n'est pas gérée : renvoie
-- nil.
parse_ipv6 = (text) ->
  return nil unless type(text) == "string" and text ~= ""
  return nil if text\find("%.", 1)
  separator = text\find("::", 1, true)
  head, tail = nil, nil
  if separator
    return nil if text\find("::", separator + 1, true)
    head = text\sub 1, separator - 1
    tail = text\sub separator + 2
  else
    head = text
    tail = nil
  head_groups = split_colons head
  return nil unless head_groups
  tail_groups = {}
  if tail ~= nil
    tail_groups = split_colons tail
    return nil unless tail_groups
  total = #head_groups + #tail_groups
  fill = 0
  if separator
    return nil if total >= 8
    fill = 8 - total
  else
    return nil if total ~= 8
  values = {}
  for group in *head_groups
    value = parse_group group
    return nil unless value
    values[#values + 1] = value
  for _ = 1, fill
    values[#values + 1] = 0
  for group in *tail_groups
    value = parse_group group
    return nil unless value
    values[#values + 1] = value
  return nil unless #values == 8
  bytes = {}
  for _, value in ipairs values
    bytes[#bytes + 1] = string.char(math.floor(value / 256), value % 256)
  table.concat(bytes)

-- Forme canonique RFC 5952 : minuscules, zéros de tête supprimés, la plus
-- longue suite d'au moins deux groupes nuls remplacée par `::` (la première
-- en cas d'égalité).
format_ipv6 = (raw) ->
  return nil unless type(raw) == "string" and #raw == 16
  groups = {}
  for i = 0, 7
    groups[i + 1] = string.byte(raw, i * 2 + 1) * 256 + string.byte(raw, i * 2 + 2)
  best_start, best_len = nil, 0
  i = 1
  while i <= 8
    if groups[i] == 0
      run_start = i
      while i <= 8 and groups[i] == 0
        i += 1
      run_len = i - run_start
      if run_len > best_len
        best_len = run_len
        best_start = run_start
    else
      i += 1
  hex = (value) -> string.format("%x", value)
  if best_len >= 2
    left = {}
    for j = 1, best_start - 1
      left[#left + 1] = hex groups[j]
    right = {}
    for j = best_start + best_len, 8
      right[#right + 1] = hex groups[j]
    return (table.concat(left, ":")) .. "::" .. (table.concat(right, ":"))
  parts = {}
  for j = 1, 8
    parts[#parts + 1] = hex groups[j]
  table.concat(parts, ":")

-- Analyse une adresse IPv4 littérale en 4 octets big-endian. Formes refusées :
-- autre chose qu'un quad pointé (un IPv6 littéral contient des `:`).
parse_ipv4 = (text) ->
  return nil unless type(text) == "string"
  return nil if text\find(":", 1)
  pieces = {}
  for piece in text\gmatch "[^%.]+"
    pieces[#pieces + 1] = piece
  return nil unless #pieces == 4
  bytes = {}
  for i = 1, 4
    piece = pieces[i]
    return nil unless (piece\match "^%d+$") and tonumber(piece) <= 255
    bytes[i] = string.char(tonumber piece)
  table.concat(bytes)

-- Forme canonique d'une IPv4 (4 octets) : quad pointé, sans crochets.
format_ipv4 = (raw) ->
  return nil unless type(raw) == "string" and #raw == 4
  parts = {}
  for i = 1, 4
    parts[i] = tostring string.byte raw, i
  table.concat(parts, ".")

split_endpoint = (text) ->
  return nil, nil unless type(text) == "string"
  ip, port = text\match "^%[([^%]]+)%]:(%d+)$"
  if ip and port
    return ip, tonumber port
  ip, port = text\match "^(%d+%.%d+%.%d+%.%d+):(%d+)$"
  return nil, nil unless ip and port
  ip, tonumber port

wrap = (endpoint, data) ->
  ip, port = split_endpoint endpoint
  return nil, "endpoint invalide" unless ip and port
  return nil, "port invalide" if port < 0 or port > 65535
  raw = parse_ipv6 ip
  if raw
    header = string.char(0, 0, 0, 4) .. raw .. string.char((math.floor(port / 256)) % 256, port % 256)
    return header .. data
  raw = parse_ipv4 ip
  return nil, "adresse invalide" unless raw
  return nil, "données invalides" unless type(data) == "string"
  header = string.char(0, 0, 0, 1) .. raw .. string.char((math.floor(port / 256)) % 256, port % 256)
  header .. data

unwrap = (frame) ->
  return nil unless type(frame) == "string" and #frame >= 8
  return nil unless (string.byte(frame, 1) == 0) and (string.byte(frame, 2) == 0)
  return nil unless string.byte(frame, 3) == 0
  atyp = string.byte(frame, 4)
  if atyp == 4
    return nil unless #frame >= 22
    raw = frame\sub 5, 20
    port = string.byte(frame, 21) * 256 + string.byte(frame, 22)
    data = frame\sub 23
    return data, "[" .. format_ipv6(raw) .. "]:" .. tostring(port)
  else if atyp == 1
    return nil unless #frame >= 10
    raw = frame\sub 5, 8
    port = string.byte(frame, 9) * 256 + string.byte(frame, 10)
    data = frame\sub 11
    return data, format_ipv4(raw) .. ":" .. tostring(port)
  nil

{ :parse_ipv6, :format_ipv6, :parse_ipv4, :format_ipv4, :split_endpoint, :wrap, :unwrap }
