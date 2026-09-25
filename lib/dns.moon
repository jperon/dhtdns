-- Pas de `ffi` ici : le cdef d'inet_pton était vestigial. `bit` est le module
-- natif de LuaJIT sous LuaJIT ; sous Cosmo, l'APE embarque cosmo/bit.lua
-- (opérateurs Lua 5.4 &/|) sous le nom de module "bit", chargé par le même
-- `require`.
bit = require "bit"
u16 = (n) -> string.char math.floor(n / 256) % 256, n % 256
u32 = (n) -> string.char math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256
read_u16 = (d, o) -> string.byte(d, o) * 256 + string.byte(d, o + 1)

encode_name = (name) ->
  out = {}
  if name ~= "" and name ~= "."
    for label in (name\gsub("%.$", ""))\gmatch("[^%.]+")
      assert #label <= 63, "label DNS trop long"
      table.insert out, string.char #label
      table.insert out, label
  table.insert out, "\0"
  table.concat out

decode_name = (data, offset) ->
  labels = {}
  original = offset
  jumped = false
  while true
    length = string.byte data, offset
    return nil, nil, "dns: nom tronqué" unless length
    if length == 0
      offset += 1
      break
    if length >= 192
      pointer = (length - 0xc0) * 256 + (string.byte(data, offset + 1) or 0)
      return nil, nil, "dns: pointeur invalide" if pointer >= #data
      if not jumped then original = offset + 2
      offset = pointer
      jumped = true
    elseif bit.band(length, 0xc0) ~= 0
      return nil, nil, "dns: label invalide"
    else
      return nil, nil, "dns: label tronqué" if offset + length >= #data
      table.insert labels, data\sub(offset + 1, offset + length)
      offset += length + 1
  if jumped then return table.concat(labels, "."), original, nil
  return table.concat(labels, "."), offset, nil

parse_query = (data) ->
  return nil, "dns: message trop court" if #data < 12
  id = read_u16 data, 1
  flags = read_u16 data, 3
  count = read_u16 data, 5
  offset = 13
  questions = {}
  for i = 1, count
    name, offset, err = decode_name data, offset
    return nil, err if err
    return nil, "dns: question tronquée" if offset + 3 > #data
    question = {}
    question["name"] = name
    question["type"] = read_u16 data, offset
    question["class"] = read_u16 data, offset + 2
    table.insert questions, question
    offset += 4
  result = {}
  result["id"] = id
  result["flags"] = flags
  result["questions"] = questions
  result

build_response = (query, answers, rcode) ->
  answers = answers or {}
  rcode = rcode or 0
  flags = bit.bor(0x8000, 0x0400, 0x0080, rcode)
  out = { u16(query.id), u16(flags), u16(#query.questions), u16(#answers), u16(0), u16(0) }
  for question in *query.questions
    table.insert out, encode_name(question.name)
    table.insert out, u16(question.type)
    table.insert out, u16(question.class)
  for answer in *answers
    table.insert out, encode_name(answer.name)
    table.insert out, u16(answer.type)
    table.insert out, u16(answer.class)
    table.insert out, u32(answer.ttl or 0)
    rdata = answer.rdata
    table.insert out, u16 #rdata
    table.insert out, rdata
  table.concat out

{ :parse_query, :build_response, :decode_name, :encode_name }
