dhtmod = require "dhtmod"
crypto = require "lib.crypto"

u16 = (n) -> string.char math.floor(n / 256) % 256, n % 256
u32 = (n) -> string.char math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256

-- Format v2 (SPEC.md §3) : la clé DHT porte le nom *relatif* (sans zone) et
-- le préfixe "v2:", donc deux membres de zones différentes publient sous la
-- même clé pour un même nom.
FORMAT_VERSION = 2
key = (relative) -> crypto.hex_encode crypto.blake2b ("v2:" .. string.lower relative)
encode_aaaa = (address) ->
  out = dhtmod.inet_pton 10, address
  assert out, "adresse IPv6 invalide"
  out
-- IPv4 : pur Lua, aucune primitive native (une imprimante peut être hors
-- Yggdrasil, l'encodage n'a rien à voir avec le réseau).
encode_a = (address) ->
  invalid = "adresse IPv4 invalide: " .. tostring(address)
  assert type(address) == "string", invalid
  assert not string.match(address, "^%.") and not string.match(address, "%.$"), invalid
  pieces = {}
  for piece in string.gmatch address, "[^%.]+"
    table.insert pieces, piece
  assert #pieces == 4, invalid
  out = {}
  for i = 1, 4
    piece = pieces[i]
    assert string.match(piece, "^%d+$") and tonumber(piece) <= 255, invalid
    table.insert out, string.char(tonumber piece)
  table.concat out
encode_txt = (txt) ->
  out = {}
  for key, value in pairs txt or {}
    item = key .. "=" .. tostring(value)
    table.insert out, string.char #item
    table.insert out, item
  table.concat out

value_rrset = (name, origin, ttl, records, ts) ->
  value = {}
  value["kind"] = "rrset"
  value["name"] = name
  value["v"] = FORMAT_VERSION
  value["origin"] = origin
  value["seq"] = 1
  value["ts"] = ts
  value["ttl"] = ttl
  value["records"] = records
  value
value_set = (name, origin, ttl, records, entry_id, ts) ->
  entries = {}
  entry = {}
  entry["records"] = records
  entry["ts"] = ts
  entry["ttl"] = ttl
  entries[entry_id] = entry
  value = {}
  value["kind"] = "set"
  value["name"] = name
  value["v"] = FORMAT_VERSION
  value["entries"] = entries
  value

add_set = (values, value) ->
  value_key = key value.name
  current = values[value_key]
  if current
    for id, entry in pairs value.entries
      current.entries[id] = entry
  else
    values[value_key] = value

rr = (rtype, rttl, rdata) ->
  item = {}
  item["type"] = rtype
  item["ttl"] = rttl
  item["rdata"] = rdata
  item

-- Enregistrements PTR et SRV : en v2 ils ne portent plus de rdata binaire,
-- mais le nom cible *relatif* ; l'encodage wire se fait chez le résolveur,
-- qui seul connaît la zone locale (SPEC.md §8).
rr_ptr = (rttl, target) ->
  item = {}
  item["type"] = 12
  item["ttl"] = rttl
  item["target"] = target
  item
rr_srv = (rttl, port, target) ->
  item = {}
  item["type"] = 33
  item["ttl"] = rttl
  item["priority"] = 0
  item["weight"] = 0
  item["port"] = port
  item["target"] = target
  item

build = (opts) ->
  host = opts.host
  ttl = opts.ttl or 300
  ts = opts.ts or os.time!
  values = {}
  -- SPEC.md §5 : le nom principal porte l'AAAA de `address` (28) et/ou l'A de
  -- `address4` (1), selon les champs présents. Un groupe « inet » n'a pas
  -- d'`address` : l'AAAA est alors omis (un AAAA publié sur un réseau IPv4
  -- serait inutile), et réciproquement.
  host_records = {}
  if opts.address and opts.address ~= ""
    table.insert host_records, rr(28, ttl, crypto.hex_encode encode_aaaa(opts.address))
  if opts.address4 and opts.address4 ~= ""
    table.insert host_records, rr(1, ttl, crypto.hex_encode encode_a(opts.address4))
  values[key(host)] = value_rrset(host, opts.origin, ttl, host_records, ts)
  -- Noms publiés pour des machines SANS dhtdns : mêmes `origin`, `ttl` et
  -- `ts` que le reste, mais une clé par nom (SPEC.md §9).
  for extra in *opts.hosts or {}
    host_records = {}
    if extra.address and extra.address ~= ""
      table.insert host_records, rr(28, ttl, crypto.hex_encode encode_aaaa(extra.address))
    if extra.address4 and extra.address4 ~= ""
      table.insert host_records, rr(1, ttl, crypto.hex_encode encode_a(extra.address4))
    values[key(extra.name)] = value_rrset(extra.name, opts.origin, ttl, host_records, ts)
  for service in *opts.services or {}
    target = service.target or host
    instance = service.instance or host
    service_name = instance .. "." .. service.name
    type_name = service.name
    ptr_records = { rr_ptr ttl, service_name }
    type_value = value_set(type_name, opts.origin, ttl, ptr_records, opts.origin .. "|" .. instance, ts)
    add_set values, type_value
    values[key(service_name)] = value_rrset(service_name, opts.origin, ttl,
      { rr_srv(ttl, service.port, target), rr(16, ttl, crypto.hex_encode encode_txt(service.txt)) }, ts)
    meta_name = "_services._dns-sd._udp"
    meta_value = value_set(meta_name, opts.origin, ttl, { rr_ptr ttl, type_name }, opts.origin .. "|" .. type_name, ts)
    add_set values, meta_value
  values

merge_set = (old, new, now) ->
  result = {}
  sources = { old, new }
  for source in *sources
    source = source or {}
    entries = source.entries or {}
    for id, entry in pairs entries
      if entry.ts + entry.ttl >= now
        -- Pour un même identifiant (même nœud), garder l'entrée la PLUS
        -- RÉCENTE, pas la dernière rencontrée. Une copie ancienne relue dans
        -- la DHT écrasait sinon l'entrée fraîche publiée localement (ou par
        -- un pair) : l'agrégat PTR se dégradait entrée par entrée jusqu'à
        -- expirer, d'où l'oscillation puis la chute à 1 enregistrement.
        current = result[id]
        if not current or (entry.ts or 0) >= (current.ts or 0)
          result[id] = entry
  result

{ :key, :FORMAT_VERSION, :encode_aaaa, :encode_a, :encode_txt, :build, :merge_set }
