toml = require "lib.toml"
crypto = require "lib.crypto"
fs = require "lib.fs"
transport = require "lib.transport"

-- Un endpoint est "[<ipv6>]:<port>" (crochets réservés à l'IPv6) ou
-- "<ipv4>:<port>" (quad pointé, sans crochets).
local valid_ipv4

valid_peer = (peer) ->
  text = tostring(peer or "")
  return true if text\match "^%[[^%]]+]:%d+$"
  ip = text\match "^(%d+%.%d+%.%d+%.%d+):%d+$"
  return false unless ip
  valid_ipv4(ip)

valid_family = (family) ->
  family == "inet6" or family == "inet"

defaults = ->
  node = { name: nil, state_dir: "/var/lib/dhtdns", id_file: "/var/lib/dhtdns/node.id", if_name: "tun0", listen: "::", port: 5354, address_family: "inet6", discovery: true, discovery_interval: 60 }
  dns = { listen: "127.0.0.1", port: 8053, zone: "y", ttl: 300 }
  { node: node, group: { peers: {} }, dns: dns }

copy = (value) ->
  if type(value) == "table"
    out = {}
    for k, v in pairs value
      out[k] = copy v
    out
  else value

hex_psk = (text) ->
  text = string.gsub(tostring(text or ""), "%s", "")
  return nil unless #text == 64
  return nil unless string.match(text, "^[0-9a-fA-F]+$")
  crypto.hex_decode string.lower(text)

-- Zone locale d'un groupe : labels `[a-z0-9-]+` séparés par des points, sans
-- point initial ni final, en minuscules. Une zone est un suffixe de label
-- d'une autre (`a.y` et `y`) rend l'aiguillage ambigu : c'est contrôlé à part.
valid_zone = (zone) ->
  return false unless type(zone) == "string" and zone ~= ""
  -- Découpe sur les points comme `valid_ipv4` : au moins un label, pas de
  -- point initial ni final (« .y », « y. », « a..b » sont refusés), et chaque
  -- label uniquement en `[a-z0-9-]`.
  if string.match(zone, "^%.") or string.match(zone, "%.$")
    return false
  return false if string.match(zone, "%.%.")
  pieces = {}
  for piece in string.gmatch zone, "[^%.]+"
    table.insert pieces, piece
  return false if #pieces == 0
  for piece in *pieces
    return false unless string.match(piece, "^[a-z0-9-]+$")
  true

-- `true` si `a` est la zone `b` ou un suffixe de label de `b`. Comparaison par
-- longueur donc sans motif : un `-` dans une zone ferait un motif involontaire.
zone_suffix = (a, b) ->
  return true if a == b
  -- suffixe de LABEL : les derniers labels de `b` valent `a`, le point de
  -- séparation compris (« y » est un suffixe de labels de « a.y »).
  return true if #b > #a and string.sub(b, #b - #a, #b) == "." .. a
  false

-- `psk` est prioritaire sur `psk_file` ; `label` sert au message d'erreur
-- (`groups[2]`), la forme historique `[group]` n'en a pas.
read_psk = (entry, label) ->
  psk_text = entry.psk
  if not psk_text and entry.psk_file
    pfile, perr = io.open entry.psk_file, "rb"
    assert pfile, "config: impossible d'ouvrir psk_file: " .. tostring(perr)
    psk_text = pfile\read "*a"
    pfile\close!
  psk_bin = hex_psk psk_text
  if label
    assert psk_bin, "config: " .. label .. " : PSK hexadécimale de 32 octets requise"
  else
    assert psk_bin, "config: PSK hexadécimale de 32 octets requise"
  psk_bin

-- `[[hosts]]` : adresse IPv4 pointée — exactement 3 points, 4 groupes, chacun
-- un entier 0-255. L'encodage en octets se fait en pur Lua dans
-- `lib/records.moon` (encode_a), sans primitive native.
valid_ipv4 = (text) ->
  return false unless type(text) == "string"
  -- Découpe stricte : 4 groupes, sans point initial ni final (« 1..2.3 »,
  -- « 1.2.3.4. », « .1.2.3 » sont refusés).
  if string.match(text, "^%.") or string.match(text, "%.$")
    return false
  pieces = {}
  for piece in string.gmatch text, "[^%.]+"
    table.insert pieces, piece
  return false unless #pieces == 4
  for i = 1, 4
    piece = pieces[i]
    return false unless string.match(piece, "^%d+$") and tonumber(piece) <= 255
  true

load = (path) ->
  file, err = io.open path, "rb"
  assert file, "config: impossible d'ouvrir " .. tostring(path) .. ": " .. tostring(err)
  text = file\read "*a"
  file\close!
  parse_ok, parsed = pcall toml, text
  assert parse_ok, "config: " .. tostring(parsed)
  base = defaults!
  node = base.node
  for k, v in pairs parsed.node or {}
    node[k] = v
  group = parsed.group or {}
  peers = group.peers or {}
  dns = base.dns
  for k, v in pairs parsed.dns or {}
    dns[k] = v
  -- Famille du service DNS : explicite, sinon héritée de [node] quand elle est
  -- elle-même explicite, sinon déduite de `dns.listen` (« 127.0.0.1 » -> inet).
  node_family_explicit = parsed.node ~= nil and parsed.node.address_family ~= nil
  if dns.address_family == nil
    if node_family_explicit
      dns.address_family = node.address_family
    else
      dns.address_family = transport.family_of(dns.listen)
  assert valid_family(dns.address_family), "config: dns.address_family doit valoir \"inet6\" ou \"inet\", reçu \"" .. tostring(dns.address_family) .. "\""
  raw_groups = parsed.groups
  if raw_groups
    assert not (group.psk or group.psk_file or group.peers), "config: [group] et [[groups]] sont exclusifs"
    -- `dns.zone` n'est pas un défaut mais une valeur lue : l'ignorer
    -- silencieusement masquerait une configuration contradictoire.
    assert parsed.dns == nil or parsed.dns.zone == nil, "config: [dns] zone et [[groups]] sont exclusifs"
  if not node.name or node.name == ""
    node.name = fs.hostname!
  host = parsed.host or {}
  services = parsed.services or {}
  hosts = parsed.hosts or {}
  -- Format v2 : la zone est un choix local de chaque membre, et la clé DHT
  -- porte le nom *relatif*. Un nom contenant un point produirait une clé
  -- ambiguë (`a.b` -> `a.b` relatif dans la zone `x`, `a` sous `b.x`).
  -- Un `host.name` explicite contenant un point est donc refusé. Un nom
  -- *par défaut*, lui, vient de `node.name` — ou du hostname système, qui est
  -- souvent un FQDN (`jprn.example.org`) : on n'en retient que le premier
  -- label, ce n'est pas une erreur de configuration.
  -- Un nom par défaut est réduit à son premier label ; un `host.name`
  -- explicite contenant un point est refusé.
  name = host.name
  if not name or name == ""
    name = (node.name or "")\match "^[^%.]+"
  assert type(name) == "string" and not string.match(name, "[%.]"), "config: host.name doit être un label simple sans point, obtenu \"" .. tostring(name) .. "\""
  assert type(name) == "string" and name ~= "", "config: host.name est requis"
  assert type(node.port) == "number" and node.port == math.floor(node.port) and node.port > 0 and node.port < 65536, "config: node.port invalide"
  assert valid_family(node.address_family), "config: node.address_family doit valoir \"inet6\" ou \"inet\", reçu \"" .. tostring(node.address_family) .. "\""
  if node.address4 ~= nil and node.address4 ~= ""
    assert valid_ipv4(node.address4), "config: node.address4 IPv4 invalide: " .. tostring(node.address4)
  if node.socks5_udp ~= nil and node.socks5_udp ~= ""
    assert valid_peer(node.socks5_udp), "config: socks5_udp invalide: " .. tostring(node.socks5_udp)
  assert type(dns.port) == "number" and dns.port == math.floor(dns.port) and dns.port > 0 and dns.port < 65536, "config: dns.port invalide"
  for service in *services
    assert type(service.name) == "string" and service.name ~= "", "config: service.name est requis"
    assert type(service.port) == "number" and service.port == math.floor(service.port) and service.port > 0 and service.port < 65536, "config: service.port invalide"
  -- `[[hosts]]` : noms relatifs publiés pour des machines SANS dhtdns
  -- (une imprimante, un NAS…). Mêmes règles de nom que `host.name` : label
  -- simple sans point, puisque la clé DHT porte le nom relatif.
  for entry in *hosts
    hname = entry.name
    assert type(hname) == "string" and hname ~= "", "config: hosts.name est requis"
    assert not string.match(hname, "[%.]"), "config: hosts.name doit être un label simple sans point, obtenu \"" .. tostring(hname) .. "\""
    assert hname ~= name, "config: hosts.name ne peut pas être égal à host.name (" .. tostring(hname) .. ")"
    address = entry.address
    address4 = entry.address4
    has6 = address ~= nil and address ~= ""
    has4 = address4 ~= nil and address4 ~= ""
    assert has6 or has4, "config: hosts[" .. hname .. "] requiert address (IPv6) ou address4 (IPv4)"
    if has4
      assert valid_ipv4(address4), "config: hosts[" .. hname .. "].address4 IPv4 invalide: " .. tostring(address4)
  -- Groupes. Deux formes exclusives : la forme historique `[group]` + `[dns]
  -- zone` (un seul groupe) et `[[groups]]` (une zone et une PSK par groupe).
  -- `group`/`dns.zone`/`psk_bin`/`host_fqdn` décrivent toujours `groups[1]`,
  -- donc le démon continue de fonctionner tel quel.
  groups = {}
  -- Famille de chaque groupe : explicite, sinon héritée de [node] (défaut
  -- "inet6"). Un endpoint a une famille : un groupe « inet » ne peut pas
  -- avoir de pairs IPv6 ni de passerelle SOCKS5 IPv6.
  group_family = (entry) ->
    family = (entry or {}).address_family or node.address_family
    assert valid_family(family), "config: address_family doit valoir \"inet6\" ou \"inet\", reçu \"" .. tostring(family) .. "\""
    family
  socks5_family = (value, family, label) ->
    ip = tostring(value or "")\match "^(%d+%.%d+%.%d+%.%d+):%d+$"
    value_family = if ip then "inet" else "inet6"
    assert value_family == family, "config: " .. label .. " : endpoint " .. tostring(value) .. " de famille " .. value_family .. " pour un groupe " .. family
    value_family
  if raw_groups
    for i, entry in ipairs raw_groups
      gzone = entry.zone
      assert valid_zone(gzone), "config: groups[" .. i .. "].zone invalide: " .. tostring(gzone)
      gfamily = group_family entry
      gpeers = entry.peers or {}
      for gpeer in *gpeers
        assert valid_peer(gpeer), "config: adresse peer invalide: " .. tostring(gpeer)
        gip = tostring(gpeer)\match("^%[([^%]]+)%]:%d+$") or tostring(gpeer)\match("^(%d+%.%d+%.%d+%.%d+):%d+$")
        gpeer_family = if gip and not gip\find(":", 1) then "inet" else "inet6"
        assert gpeer_family == gfamily, "config: groups[" .. i .. "] : peer " .. tostring(gpeer) .. " de famille " .. gpeer_family .. " pour un groupe " .. gfamily
      gsocks = entry.socks5_udp or node.socks5_udp
      if gsocks ~= nil and gsocks ~= ""
        assert valid_peer(gsocks), "config: socks5_udp invalide: " .. tostring(gsocks)
        socks5_family gsocks, gfamily, "groups[" .. i .. "].socks5_udp"
      gbin = read_psk entry, "groups[" .. i .. "]"
      groups[#groups + 1] = { zone: gzone, psk: entry.psk, psk_file: entry.psk_file, peers: gpeers, psk_bin: gbin, address_family: gfamily, socks5_udp: gsocks }
  else
    for peer in *peers
      assert valid_peer(peer), "config: adresse peer invalide: " .. tostring(peer)
      peer_family = if tostring(peer)\match "^%d+%.%d+%.%d+%.%d+:%d+$" then "inet" else "inet6"
      assert peer_family == node.address_family, "config: peer " .. tostring(peer) .. " de famille " .. peer_family .. " pour un groupe " .. node.address_family
    if node.socks5_udp ~= nil and node.socks5_udp ~= ""
      socks5_family node.socks5_udp, node.address_family, "socks5_udp"
    groups[1] = { zone: dns.zone, psk: group.psk, psk_file: group.psk_file, peers: peers, psk_bin: (read_psk group), address_family: node.address_family, socks5_udp: node.socks5_udp }
  assert #groups > 0, "config: [[groups]] est vide"
  -- Une zone identique, ou dont l'une est un suffixe de label de l'autre
  -- (`a.y` et `y`), rendrait l'aiguillage ambigu ; deux groupes partageant la
  -- même PSK appartiendraient de fait au même groupe.
  for i = 1, #groups
    for j = i + 1, #groups
      assert not (zone_suffix(groups[i].zone, groups[j].zone) or zone_suffix(groups[j].zone, groups[i].zone)), "config: groups[" .. i .. "].zone \"" .. groups[i].zone .. "\" et groups[" .. j .. "].zone \"" .. groups[j].zone .. "\" se chevauchent"
      assert groups[i].psk_bin ~= groups[j].psk_bin, "config: groups[" .. i .. "] et groups[" .. j .. "] ont la même PSK"
  first = groups[1]
  dns.zone = first.zone
  psk_bin = first.psk_bin
  host_fqdn = name .. "." .. first.zone
  { node: node, group: { psk: first.psk, psk_file: first.psk_file, peers: first.peers }, dns: dns, host: { name: name }, services: services, hosts: hosts, psk_bin: psk_bin, host_fqdn: host_fqdn, groups: groups }

{ :load, :defaults }
