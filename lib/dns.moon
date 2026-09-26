-- Pas de `ffi` ici : le cdef d'inet_pton était vestigial. `bit` est le module
-- natif de LuaJIT sous LuaJIT ; sous Cosmo, l'APE embarque cosmo/bit.lua
-- (opérateurs Lua 5.4 &/|) sous le nom de module "bit", chargé par le même
-- `require`.
bit = require "bit"
u16 = (n) -> string.char math.floor(n / 256) % 256, n % 256
u32 = (n) -> string.char math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256
read_u16 = (d, o) -> string.byte(d, o) * 256 + string.byte(d, o + 1)
read_u32 = (d, o) -> string.byte(d, o) * 16777216 + string.byte(d, o + 1) * 65536 +
  string.byte(d, o + 2) * 256 + string.byte(d, o + 3)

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

-- En-tête d'un RR + longueur des données : {type, class, ttl} et l'offset
-- suivant. Les sections réponse/autorité ne sont pas interprétées, seulement
-- sautées proprement (RFC 1035 §4).
skip_rr = (data, offset) ->
  name, offset, err = decode_name data, offset
  return nil, nil, err if err
  return nil, nil, "dns: RR tronquée" if offset + 9 > #data
  rdlength = read_u16 data, offset + 8
  return nil, nil, "dns: rdata tronqué" if offset + 9 + rdlength > #data
  {
    type: read_u16(data, offset)
    class: read_u16(data, offset + 2)
    ttl: read_u32(data, offset + 4)
  }, offset + 10 + rdlength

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
  -- Réponse et autorité : purement sautées, ANCOUNT vaut normalement 0 en
  -- requête. Le TTL d'un OPT est ext-rcode(8) | version(8) | flags(16)
  -- (RFC 6891 §6.1.2).
  for i = 1, read_u16(data, 7) + read_u16(data, 9)
    rr, offset, err = skip_rr data, offset
    return nil, err if err
  edns = nil
  for i = 1, read_u16 data, 11
    rr, offset, err = skip_rr data, offset
    return nil, err if err
    if rr.type == 41
      return nil, "dns: plusieurs OPT" if edns
      edns = {
        size: rr.class
        version: math.floor(rr.ttl / 65536) % 256
        ["do"]: bit.band(rr.ttl % 65536, 0x8000) ~= 0
      }
  result = {}
  result["id"] = id
  result["flags"] = flags
  result["questions"] = questions
  result["edns"] = edns if edns
  result

-- dhtdns ne sert qu'en UDP : sans EDNS la limite est 512 octets (RFC 1035
-- §4.2.1) ; avec EDNS la taille annoncée par le client, ramenée à
-- [512, 1232] (RFC 6891 §6.2.3). Au-delà, on retire des RR entiers depuis la
-- fin et on pose TC (RFC 2181 §9).
build_response = (query, answers, rcode) ->
  answers = answers or {}
  rcode = rcode or 0
  ext_rcode = 0
  if rcode > 15
    ext_rcode = math.floor rcode / 16
    rcode = rcode % 16
  limit = 512
  limit = math.max(512, math.min(query.edns.size, 1232)) if query.edns
  opt = nil
  if query.edns
    opt = "\0" .. u16(41) .. u16(1232) .. u32(ext_rcode * 16777216) .. u16(0)
  head = {}
  for question in *query.questions
    table.insert head, encode_name(question.name)
    table.insert head, u16(question.type)
    table.insert head, u16(question.class)
  parts = {}
  for answer in *answers
    part = { encode_name(answer.name) }
    table.insert part, u16(answer.type)
    table.insert part, u16(answer.class)
    table.insert part, u32(answer.ttl or 0)
    rdata = answer.rdata
    table.insert part, u16 #rdata
    table.insert part, rdata
    table.insert parts, table.concat(part)
  base = 12 + #table.concat(head) + (opt and #opt or 0)
  kept = #parts
  total = base
  for part in *parts
    total += #part
  while kept > 0 and total > limit
    total -= #parts[kept]
    kept -= 1
  flags = bit.bor(0x8000, 0x0400, 0x0080, rcode)
  flags = bit.bor(flags, 0x0200) if kept < #parts
  out = { u16(query.id), u16(flags), u16(#query.questions), u16(kept), u16(0), u16(opt and 1 or 0) }
  for part in *head
    table.insert out, part
  for i = 1, kept
    table.insert out, parts[i]
  table.insert out, opt if opt
  table.concat out

{ :parse_query, :build_response, :decode_name, :encode_name }
