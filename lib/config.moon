toml = require "lib.toml"
crypto = require "lib.crypto"
fs = require "lib.fs"

valid_peer = (peer) ->
  return string.match(tostring(peer or ""), "^%[[^%]]+]:%d+$") ~= nil

defaults = ->
  node = { name: nil, state_dir: "/var/lib/dhtdns", id_file: "/var/lib/dhtdns/node.id", if_name: "tun0", listen: "::", port: 5354 }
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
  if not node.name or node.name == ""
    node.name = fs.hostname!
  host = parsed.host or {}
  services = parsed.services or {}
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
  assert type(dns.port) == "number" and dns.port == math.floor(dns.port) and dns.port > 0 and dns.port < 65536, "config: dns.port invalide"
  for service in *services
    assert type(service.name) == "string" and service.name ~= "", "config: service.name est requis"
    assert type(service.port) == "number" and service.port == math.floor(service.port) and service.port > 0 and service.port < 65536, "config: service.port invalide"
  for peer in *peers
    assert valid_peer(peer), "config: adresse peer invalide: " .. tostring(peer)
  psk_text = group.psk
  if not psk_text and group.psk_file
    pfile, perr = io.open group.psk_file, "rb"
    assert pfile, "config: impossible d'ouvrir psk_file: " .. tostring(perr)
    psk_text = pfile\read "*a"
    pfile\close!
  psk_bin = hex_psk psk_text
  assert psk_bin, "config: PSK hexadécimale de 32 octets requise"
  host_fqdn = name .. "." .. dns.zone
  { node: node, group: { psk: group.psk, psk_file: group.psk_file, peers: peers }, dns: dns, host: { name: name }, services: services, psk_bin: psk_bin, host_fqdn: host_fqdn }

{ :load, :defaults }
