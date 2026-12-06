script = debug.getinfo 1, "S"
if script
  source = script.source\sub 2
  root = source\match "^(.*)/[^/]+$"
  if root and package.moonpath
    package.moonpath = root .. "/?.moon;" .. package.moonpath

crypto = require "lib.crypto"
config = require "lib.config"
socks5udp = require "lib.socks5udp"
wire = require "lib.wire"
store = require "lib.store"
dht = require "lib.dht"
transport = require "lib.transport"
records = require "lib.records"
resolver = require "lib.resolver"
net = require "lib.net"
dns = require "lib.dns"
fs = require "lib.fs"
peers = require "lib.peers"
dhtmod = require "dhtmod"

arg = _G.arg or {}
is_main = arg[0] and arg[0]\match "dhtdns"

verbose = false
config_path = nil
command = "run"
name = nil
wanted_type = 28
-- Le type demandé compte double : implicite (défaut selon la famille du groupe)
-- ou explicite (ce que l'utilisateur a tapé, respecté tel quel). Variable de
-- portée module, comme `wanted_type` : `resolve` doit la lire.
type_explicit = false

types = { A: 1, PTR: 12, TXT: 16, AAAA: 28, SRV: 33 }
type_names = { ["1"]: "A", ["12"]: "PTR", ["16"]: "TXT", ["28"]: "AAAA", ["33"]: "SRV" }

parse_args = (argv = arg) ->
  i = 1
  command = "run"
  config_path = nil
  name = nil
  wanted_type = 28
  type_explicit = false
  verbose = false
  if argv[i] and (argv[i] == "--selftest" or argv[i] == "selftest")
    command = "selftest"
    i += 1
  else if argv[i] and (argv[i] == "run" or argv[i] == "resolve" or argv[i] == "id" or argv[i] == "keygen")
    command = argv[i]
    i += 1
  while i <= #argv
    value = argv[i]
    if value == "--config"
      config_path = argv[i + 1]
      i += 2
    else if value == "-v" or value == "--verbose"
      verbose = true
      i += 1
    else if command == "resolve" and not name
      name = value
      i += 1
    else if command == "resolve"
      wanted_type = types[value\upper!] or tonumber(value) or 28
      type_explicit = true
      i += 1
    else
      i += 1


ensure_parent = (path) ->
  parent = path\match "^(.*)/[^/]+$"
  assert fs.mkdir_p(parent), "impossible de créer le répertoire " .. parent if parent and parent ~= ""
  parent

load_id = (cfg) ->
  path = cfg.node.id_file
  file = io.open path, "rb"
  if file
    raw = file\read "*a" or ""
    value = string.lower (string.gsub raw, "%s", "")
    file\close!
    if #value == 40 and value\match "^[0-9a-f]+$"
      return value
  value = crypto.hex_encode crypto.random_bytes 20
  ensure_parent path
  file = assert io.open path, "wb"
  file\write value .. "\n"
  file\close!
  value

-- Service synthétique announcing ce nœud lui-même (RFC 6763) : l'instance est
-- le nom d'hôte, l'rdata TXT porte v=1 et l'identifiant du nœud. Le resolver
-- y ajoute `age=` (secondes depuis la dernière publication) à la volée.
self_service = (cfg, id) ->
  { name: "_dhtdns._udp", port: cfg.node.port, instance: cfg.host.name, target: cfg.host.name, txt: { v: "1", id: id } }

-- `state` (optionnel) reçoit le nombre de nœuds atteints par la dernière
-- publication : `state.reached`, remis à 0 au début de chaque cycle et
-- porté au maximum des `count` rapportés par les `put`.
publish = (node, store_obj, cfg, id, state, local_address, local_address4) ->
  services = { self_service cfg, id }
  for service in *cfg.services or {}
    table.insert services, service
  values = records.build {
    host: cfg.host.name
    address: local_address
    address4: local_address4
    origin: id
    ttl: cfg.dns.ttl
    services: services
    hosts: cfg.hosts
    ts: os.time!
  }
  state.reached = 0 if state
  put_value = (item_key, item) ->
    node\put item_key, item, (count) ->
      state.reached = math.max state.reached, count if state
      io.stderr\write "publication " .. item_key .. " (" .. tostring(count) .. ")\n" if verbose
  now = os.time!
  for key, value in pairs values
    item_key = key
    item = value
    -- Un `set` (PTR/SRV de service, `_services._dns-sd._udp`) agrège une
    -- entrée par nœud. Le store local peut déjà porter des entrées apprises
    -- par un lookup DHT, et le stockage du nœud peut en porter d'autres : les
    -- écraser par notre seule entrée ferait tomber la réponse DNS-SD à 1
    -- enregistrement à chaque republication, jusqu'au prochain
    -- rafraîchissement. On fusionne donc (expiration comprise) avant de
    -- publier, et la valeur fusionnée part aussi vers les pairs.
    if item.kind == "set"
      existing = store_obj.get item_key if store_obj
      merged = records.merge_set existing, item, now
      held = node.storage[item_key] if node.storage
      if held and held.kind == "set"
        merged = records.merge_set { entries: merged }, held, now
      item.entries = merged
    store_obj.put item_key, item if store_obj
    -- Publication en lecture-modification-écriture (SPEC.md §8) : un `set`
    -- est relu par find_value avant d'être republié. Sans ce lookup réseau,
    -- `dht\get` rend le stockage local vivant (notre propre entrée, fraîche
    -- à chaque cycle) et l'agrégat ne réapprend jamais les entrées des
    -- autres nœuds ; il décroît alors par expiration jusqu'à 1. Le callback
    -- refusionne le set distant avec la valeur locale et republie l'agrégat.
    if item.kind == "set" and node.fetch
      put_value item_key, item
      node\fetch item_key, (remote) ->
        current = store_obj.get item_key if store_obj
        reread = os.time!
        merged = records.merge_set current, item, reread
        if remote and remote.kind == "set"
          merged = records.merge_set { entries: merged }, remote, reread
        item.entries = merged
        store_obj.put item_key, item if store_obj
        put_value item_key, item
    else
      put_value item_key, item
  values

-- En v2, PTR et SRV ne portent plus de rdata : le nom cible est stocké
-- *relatif* et réécrit dans la zone locale au moment de l'affichage.
-- Rend la ligne affichée, qui sert de clé de dédoublonnage : c'est
-- l'équivalent du couple (type, rdata encodé) que le resolver dédoublonne
-- (RFC 2181 §5).
show_record = (record, rtype, zone) ->
  return unless record.type == rtype
  -- `line` est déclarée avant les branches : MoonScript la scopait dans
  -- chacune d'elles, et le `print` final n'en voyait aucune.
  line = nil
  if rtype == 12
    line = record.target .. "." .. zone
  else if rtype == 33
    line = record.target .. "." .. zone .. ":" .. tostring record.port
  else
    raw = crypto.hex_decode record.rdata
    if rtype == 28
      line = dhtmod.inet_ntop 10, raw
    else if rtype == 1
      -- Un A s'affiche en quad pointé, comme son AAAA en texte : sinon la
      -- sortie de `resolve` est l'hex brut du rdata (mesuré sur la Kobo).
      line = dhtmod.inet_ntop 2, raw
    else
      line = crypto.hex_encode raw
  print line
  line

-- Les enregistrements d'un `set` vivent dans `entries`, une liste par pair
-- d'origine : on ne retient que les entrées encore vivantes. Un `rrset` porte
-- ses enregistrements directement.
record_lists = (value) ->
  lists = {}
  if value.kind == "set"
    now = os.time!
    for _, entry in pairs value.entries or {}
      if entry.ts + entry.ttl >= now
        table.insert lists, entry.records or {}
  else
    table.insert lists, value.records or {}
  lists

print_type = (value, rtype, zone) ->
  return unless value
  seen = {}
  for list in *record_lists value
    for record in *list
      line = show_record record, rtype, zone
      if line and not seen[line]
        seen[line] = true
  return

-- Choix du groupe pour la commande `resolve` : celui dont la zone est un
-- suffixe du nom demandé (`name` se terminant par `"." .. zone`, l'apex `zone`
-- lui-même étant exclu). À défaut — nom hors zone — on retient le premier
-- groupe, le nom demandé est alors pris comme relatif.
pick_group = (cfg, wanted) ->
  for g in *cfg.groups
    zone = g.zone
    return g if #wanted > #zone + 1 and wanted\sub(-#zone - 1) == "." .. zone
  cfg.groups[1]

-- Répertoire d'état d'un groupe : le premier garde `state_dir` (déploiement
-- mono-groupe d'origine), les suivants sont dans `state_dir/groups/<zone>/`.
-- Partagé par `start_group` et `resolve`.
state_dir_for = (cfg, index) ->
  if index == 1
    cfg.node.state_dir
  else
    cfg.node.state_dir .. "/groups/" .. cfg.groups[index].zone

-- Adresses locales d'un groupe, selon sa famille : `address`/`address4` pour
-- le nom principal, rendues séparément (address, address4). Une valeur
-- explicite non vide de la config l'emporte ; sinon on découvre (socket
-- connecté vers un pair du groupe pour IPv4, /proc/net/if_inet6 pour IPv6).
-- La chaîne vide est traitée comme absente : `lib/config.moon` l'accepte
-- comme « non renseignée » (l.153 pour address4), mais elle est truthy en Lua.
local_addresses = (cfg, g) ->
  family = g.address_family or "inet6"
  if family == "inet"
    explicit = cfg.node.address4
    address4 = if explicit and explicit ~= "" then explicit else net.own_ipv4(g.peers)
    return nil, address4
  explicit = cfg.node.address
  address = if explicit and explicit ~= "" then explicit else net.own_ipv6(cfg.node.if_name)
  return address, nil

resolve = ->
  assert config_path, "dhtdns: --config FILE requis"
  cfg = config.load config_path
  g = pick_group cfg, name
  -- Défaut selon la famille du groupe, sauf si l'utilisateur a donné un type :
  -- un groupe « inet » ne publie que des A, lui demander un AAAA ne rend rien.
  unless type_explicit
    wanted_type = if (g.address_family or "inet6") == "inet" then 1 else 28
  loop = transport.new_loop!
  id = crypto.hex_encode crypto.random_bytes 20
  resolve_family = g.address_family or "inet6"
  resolve_bind = cfg.node.listen
  if resolve_family == "inet" and transport.family_of(resolve_bind) == "inet6"
    resolve_bind = "0.0.0.0"
  node = dht.new {
    loop: loop
    session: wire.new_session g.psk_bin
    id: id
    bind_ip: resolve_bind
    bind_port: 0
    family: resolve_family
    socks5_udp: g.socks5_udp
    verbose: verbose
  }
  done = false
  finish = ->
    unless done
      done = true
      loop\stop!
  loop\add_timer 10, finish
  -- La clé DHT porte le nom relatif : le nom demandé peut être donné avec ou
  -- sans la zone locale.
  zone_suffix = "." .. g.zone
  relative = if #name > #zone_suffix and name\sub(-#zone_suffix) == zone_suffix
    name\sub 1, #name - #zone_suffix
  else
    name
  node\set_configured g.peers
  -- Un groupe découvert automatiquement n'a AUCUN pair configuré : sans les
  -- contacts sauvegardés par le démon (peers.json), `resolve` ne joindrait
  -- personne et ne rendrait jamais rien.
  index = nil
  for i, gg in ipairs cfg.groups
    index = i if gg == g
  index = 1 unless index
  saved = peers.load state_dir_for(cfg, index) .. "/peers.json"
  bootstrap_addrs = dht.bootstrap_addrs g.peers, saved
  node\bootstrap bootstrap_addrs, ->
    node\get records.key(relative), (value) ->
      if value
        print_type value, wanted_type, g.zone
      else
        io.stderr\write "aucun enregistrement pour " .. name .. "\n"
      finish!
  loop\run!

-- Vérifie les primitives critiques (crypto, aléa, socket) sans configuration.
-- Utilisé pour valider un binaire APE : `dhtdns --selftest`.
selftest = ->
  passed, failed, skipped = 0, 0, 0
  check = (label, condition, detail) ->
    if condition
      passed += 1
      io.write "  [ OK ] " .. label
    else
      failed += 1
      io.write "  [FAIL] " .. label
    io.write " — " .. detail if detail
    io.write "\n"
  skip = (label, reason) ->
    skipped += 1
    io.write "  [SKIP] " .. label .. " — " .. tostring(reason) .. "\n"
  io.write "dhtdns --selftest\n"

  expected = "bddd813c634239723171ef3fee98579b94964e3bb1cb3e427262c8c068d52319"
  actual = crypto.hex_encode(crypto.blake2b("abc", 32))
  check "BLAKE2b-256(\"abc\")", actual == expected, actual

  key = crypto.blake2b("dhtdns/selftest", 32)
  nonce = crypto.random_bytes 24
  ad = "DDNS\1"
  plaintext = "the quick brown fox jumps over the lazy dog"
  ciphertext, mac = crypto.aead_lock key, nonce, ad, plaintext
  recovered = crypto.aead_unlock key, nonce, ad, ciphertext, mac
  check "AEAD lock/unlock round trip", recovered == plaintext

  bad_mac = string.rep("\0", 16)
  check "AEAD mac invalide rejeté", (crypto.aead_unlock(key, nonce, ad, ciphertext, bad_mac)) == nil

  -- KAT Monocypher crypto_aead_lock (XChaCha20-Poly1305, nonce 24 octets) :
  -- clé 00..1f, nonce 00..17, ad "DDNS\1", pt "the quick brown fox...".
  kat_key = crypto.hex_decode "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
  kat_nonce = crypto.hex_decode "000102030405060708090a0b0c0d0e0f1011121314151617"
  kat_ct, kat_mac = crypto.aead_lock kat_key, kat_nonce, ad, plaintext
  kat_ok = crypto.hex_encode(kat_ct) == "eaaa6a5fe1a7e4cd586444bca425c6c82d28508597a3709b0c3a50c058dfd52d36639688201d7044b1fac9" and
    crypto.hex_encode(kat_mac) == "da231e7daedc1402f31dab9b64060ff3"
  check "KAT XChaCha20-Poly1305 (Monocypher)", kat_ok, crypto.hex_encode(kat_ct) .. " / " .. crypto.hex_encode(kat_mac)

  first = crypto.random_bytes 32
  second = crypto.random_bytes 32
  check "getrandom(32) distincts", #first == 32 and first != second

  -- Vecteurs RFC 8439 validant ChaCha20 (bloc) et Poly1305 séparément.
  rfc_key = crypto.hex_decode "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"
  rfc_nonce = crypto.hex_decode "000000090000004a00000000"
  keystream = dhtmod.chacha20 rfc_key, 1, rfc_nonce, string.rep("\0", 64)
  check "ChaCha20 RFC 8439 §2.4.2", crypto.hex_encode(keystream) ==
    "10f1e7e4d13b5915500fdd1fa32071c4c7d1f4c733c068030422aa9ac3d46c4ed2826446079faa0914c2d705d98b02a2b5129cd1de164eb9cbd083e8a2503c4e"

  poly_key = crypto.hex_decode "85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b"
  poly_tag = dhtmod.poly1305 poly_key, "Cryptographic Forum Research Group"
  check "Poly1305 RFC 8439 §2.6.2", crypto.hex_encode(poly_tag) == "a8061dc1305136c6c22b8baf0c0127a9"

  -- AF_INET6 peut manquer du noyau (Kobo Mini 2.6.35, CONFIG_IPV6 non
  -- défini) : sans socket, les contrôles ::1 et :: sont sautés, pas plantés.
  fd, sock_err = dhtmod.socket_udp!
  if not fd
    skip "socket UDP + bind ::1", sock_err
    skip "adresse locale ::1", sock_err
    skip "UDP sendto/recvfrom ::1", sock_err
    skip "socket UDP + bind :: (adresse non spécifiée)", sock_err
    skip "adresse locale ::", sock_err
  else
    ok, bind_err = dhtmod.bind fd, "::1", 0
    check "socket UDP + bind ::1", ok == true, bind_err and tostring(bind_err)
    if ok
      address = dhtmod.local_addr fd
      check "adresse locale ::1", type(address) == "string" and address\match("^%[::1%]:%d+$") != nil, tostring address
      port = address and tonumber address\match ":(%d+)$"
      if port
        dhtmod.sendto fd, "selftest-udp", "::1", port
        ready = dhtmod.poll { fd }, 200
        received = nil
        if ready and #ready > 0
          received = dhtmod.recvfrom fd
        check "UDP sendto/recvfrom ::1", received == "selftest-udp", tostring received
      dhtmod.close fd

    fd6, sock6_err = dhtmod.socket_udp!
    if not fd6
      skip "socket UDP + bind :: (adresse non spécifiée)", sock6_err
      skip "adresse locale ::", sock6_err
    else
      ok6, bind_err6 = dhtmod.bind fd6, "::", 0
      check "socket UDP + bind :: (adresse non spécifiée)", ok6 == true, bind_err6 and tostring(bind_err6)
      if ok6
        address6 = dhtmod.local_addr fd6
        check "adresse locale ::", type(address6) == "string" and address6\match("^%[::%]:%d+$") != nil, tostring address6
        dhtmod.close fd6

  -- Le contrôle 127.0.0.1 doit prouver le chemin IPv4 : sans AF_INET6,
  -- ouvrir un vrai socket AF_INET (sinon « [::ffff:127.0.0.1]:port »).
  -- Piège MoonScript : `f! "inet"` compile en `f()("inet")`, pas `f("inet")`.
  -- Ici `socket_udp()` rendant nil sans IPv6, l'appel plantait sur la Kobo
  -- (« attempt to call a nil value ») ; `f "inet"` passe bien l'argument.
  fd4, err4 = if fd
    dhtmod.socket_udp!
  else
    dhtmod.socket_udp "inet"
  if not fd4
    skip "socket UDP + bind 127.0.0.1", err4
    skip "adresse locale 127.0.0.1", err4
    skip "UDP sendto/recvfrom 127.0.0.1", err4
  else
    ok4, bind_err4 = dhtmod.bind fd4, "127.0.0.1", 0
    bind_reason = bind_err4 and tostring(bind_err4) or "bind a échoué"
    if bind_reason\match "Address not available"
      -- Mesuré sur la Kobo Mini : l'interface `lo` y est DOWN
      -- (`ifconfig lo` sans drapeau UP, `/proc/net/route` sans 127.0.0.0), donc
      -- 127.0.0.1 route par la passerelle et le bind rend EADDRNOTAVAIL. Ce
      -- n'est pas un défaut du code : `ifconfig lo up` rétablit la situation.
      skip "socket UDP + bind 127.0.0.1", bind_reason .. " (interface lo non montée ? ifconfig lo up)"
    else
      check "socket UDP + bind 127.0.0.1", ok4 == true, bind_reason
      if ok4
        address4 = dhtmod.local_addr fd4
        check "adresse locale 127.0.0.1", type(address4) == "string" and (address4\match("^%[.+%]:%d+$") ~= nil or address4\match("^127%.0%.0%.1:%d+$") ~= nil), tostring address4
        port4 = address4 and tonumber address4\match ":(%d+)$"
        if port4
          dhtmod.sendto fd4, "selftest-udp4", "127.0.0.1", port4
          ready4 = dhtmod.poll { fd4 }, 200
          received4 = nil
          if ready4 and #ready4 > 0
            received4 = dhtmod.recvfrom fd4
          check "UDP sendto/recvfrom 127.0.0.1", received4 == "selftest-udp4", tostring received4
        dhtmod.close fd4

  -- Drapeaux de la réponse DNS : bit.bor doit être variadique, sinon le bit RA
  -- (0x0080) et le RCODE (3) sont perdus sous Cosmo (0x8400 au lieu de 0x8483).
  u16 = (n) -> string.char math.floor(n / 256) % 256, n % 256
  q = dns.parse_query u16(0x1234) .. u16(0x0100) .. u16(1) .. u16(0) .. u16(0) .. u16(0) ..
      dns.encode_name("x.y") .. u16(28) .. u16(1)
  response = dns.build_response(q, {}, 3)
  check "DNS rcode NXDOMAIN et drapeaux qr/aa/ra", (string.byte(response, 3) == 0x84 and string.byte(response, 4) == 0x83), string.format("%02x%02x", string.byte(response, 3), string.byte(response, 4))

  -- Troncature TC sans EDNS (RFC 1035 §4.2.1, RFC 2181 §9) : 40 AAAA ne
  -- tiennent pas dans 512 octets. Le bit TC (bit 9 du champ flags, 0x0200) est
  -- extrait par division ; les opérateurs bitwise natifs existent depuis
  -- Lua 5.3 et moonc 0.8.0 compile `&`/`|`, donc ce n'est pas une contrainte
  -- de langage.
  q_tc = dns.parse_query u16(0x1234) .. u16(0x0100) .. u16(1) .. u16(0) .. u16(0) .. u16(0) ..
    dns.encode_name("x.y") .. u16(28) .. u16(1)
  many = {}
  for i = 1, 40
    table.insert many, { name: "x.y", type: 28, class: 1, ttl: 300, rdata: crypto.hex_decode "20010db8000000000000000000000001" }
  tc_response = dns.build_response q_tc, many, 0
  tc_bit = math.floor(string.byte(tc_response, 3) / 2) % 2 == 1
  check "DNS troncature TC sans EDNS (<= 512 octets, bit TC)", #tc_response <= 512 and tc_bit, tostring(#tc_response) .. " octets, TC=" .. tostring(tc_bit)

  -- Découverte d'adresse par socket connecté (IPv4 pur, sans /proc) :
  -- connect + getsockname, aucun octet émis.
  la_text = dhtmod.local_addr_for "inet", "127.0.0.1", 5354
  -- Seule la forme est prouvée : sur une machine où `lo` est DOWN (mesuré sur
  -- la Kobo Mini), 127.0.0.1 route par la passerelle et la source locale est
  -- celle de eth0 (10.35.8.123:58477) — c'est le comportement attendu de la
  -- découverte d'adresse, pas un défaut.
  check "local_addr_for (inet, 127.0.0.1)", type(la_text) == "string" and la_text\match("^%d+%.%d+%.%d+%.%d+:%d+$") ~= nil, tostring la_text

  -- Aller-retour wrap/unwrap SOCKS5 en ATYP=1 (IPv4) : la forme standard
  -- pour un pair IPv4, reçue proprement par unwrap (ATYP inconnu = rejet).
  wrapped4 = socks5udp.wrap "127.0.0.1:5354", "selftest-socks5-v4"
  check "SOCKS5 ATYP=1 : en-tête 00 00 00 01 + 4 octets + port", type(wrapped4) == "string" and #wrapped4 == 10 + 18 and string.byte(wrapped4, 4) == 1, tostring(#wrapped4)
  unwrapped4, udp_endpoint = socks5udp.unwrap wrapped4
  check "SOCKS5 ATYP=1 : unwrap rend données et endpoint", unwrapped4 == "selftest-socks5-v4" and udp_endpoint == "127.0.0.1:5354", tostring(udp_endpoint)

  message = "selftest: " .. passed .. " passed, " .. failed .. " failed"
  message ..= ", " .. skipped .. " skipped" if skipped > 0
  io.write message .. "\n"
  failed == 0

main = ->
  parse_args!
  if command == "selftest"
    os.exit(selftest! and 0 or 1)
  if command == "keygen"
    print crypto.hex_encode crypto.random_bytes 32
    return
  if command == "id"
    assert config_path, "dhtdns: --config FILE requis"
    cfg = config.load config_path
    print load_id cfg
    return
  if command == "resolve"
    resolve!
    return
  assert config_path, "dhtdns: --config FILE requis"
  cfg = config.load config_path
  id = load_id cfg
  loop = transport.new_loop!
  -- Un socket par famille en usage (une seule famille dans les configurations
  -- historiques : l'invariant « un socket » reste vrai). `families` suit
  -- l'ordre des groupes ; chaque nœud publiant son adresse depuis le handle
  -- de sa famille, `mux.handle` (première famille) n'est qu'informatif.
  families = {}
  seen_families = {}
  for g in *cfg.groups
    family = g.address_family or "inet6"
    if not seen_families[family]
      seen_families[family] = true
      families[#families + 1] = family
  -- Aucun groupe inet6 : pas de socket inet6 — une configuration purement
  -- IPv4 n'ouvre qu'un socket AF_INET.
  mux = dht.new_mux {
    loop: loop
    bind_ip: cfg.node.listen
    bind_port: cfg.node.port
    families: families
    socks5_udp: cfg.node.socks5_udp
    verbose: verbose
  }
  -- Un contexte DHT par groupe : nœud, entrepôt, table de routage et résolveur
  -- sont indépendants, seul `publish` est commun (mêmes enregistrements publiés
  -- dans chaque groupe). Le premier groupe garde les chemins d'existants
  -- (state_dir/store.json) : c'est le déploiement mono-groupe d'origine.
  start_group = (g, index) ->
    state_dir = if index == 1
      cfg.node.state_dir
    else
      cfg.node.state_dir .. "/groups/" .. g.zone
    ensure_parent state_dir .. "/store.json"
    store_obj = store.new state_dir .. "/store.json"
    store_ok, store_err = pcall store_obj.load
    io.stderr\write "dhtdns: store.json ignoré : " .. tostring(store_err) .. "\n" unless store_ok
    -- Adresse locale propre au groupe : un groupe « inet » publie un A, un
    -- groupe « inet6 » publie son AAAA. Explicite dans la config, sinon
    -- découverte par socket connecté vers un pair du groupe (astuce du
    -- socket connecté : `getsockname` révèle l'adresse source locale, sans
    -- envoyer un octet).
    family = g.address_family or "inet6"
    local_address, local_address4 = local_addresses cfg, g
    if family == "inet"
      assert local_address4, "dhtdns: adresse IPv4 locale introuvable (config node.address4 ou peers joignables)"
    else
      assert local_address, "dhtdns: adresse locale introuvable sur " .. tostring(cfg.node.if_name)
    -- Table explicite : sans accolades, `family`/`socks5_udp` se rattachent
    -- à l'appel `wire.new_session` et le nœud retombe sur la famille par
    -- défaut « inet6 » (piège des tables implicites, AGENTS.md).
    node = mux\add {
      id: id
      session: wire.new_session g.psk_bin
      family: family
      socks5_udp: g.socks5_udp
    }
    -- Découverte automatique des pairs sur le réseau local (broadcast IPv4 /
    -- multicast IPv6 link-local). Activée par défaut ; désactivable via
    -- [node] discovery = false.
    -- Interface du réseau local : distincte de l'interface Yggdrasil
    -- (`node.if_name`, souvent tun0) — la découverte ne doit surtout pas
    -- sortir sur le réseau global. Vide = chaîne vide = non renseignée.
    discovery_if = nil
    if cfg.node.discovery_if and cfg.node.discovery_if ~= ""
      discovery_if = tostring(cfg.node.discovery_if)
    discovery = nil
    if cfg.node.discovery ~= false
      discovery = require("lib.discovery").new {
        node: node
        loop: loop
        handle: mux.handles[family]
        family: family
        if_name: discovery_if
        if_index: 0
        verbose: verbose
      }
      node.discovery_handler = (payload, src) ->
        if payload.t == "discover"
          return discovery\on_discover payload, src
        if payload.t == "discover_reply"
          return discovery\on_discover_reply payload, src
        false
      if discovery\start!
        io.stderr\write "découverte locale active (famille " .. family .. ")\n" if verbose
        discovery\start_timer cfg.node.discovery_interval or 60
    -- État de publication : `reached` = nœuds atteints par la dernière
    -- publication. Un pair-contact appris par un `ping` entrant ne prouve pas
    -- que notre dernière publication est partie : on s'en sert pour republicier.
    publish_state = { reached: 0 }
    do_publish = ->
      publish node, store_obj, cfg, id, publish_state, local_address, local_address4
    node\set_configured g.peers
    peers_path = state_dir .. "/peers.json"
    -- Même garde `dirty` que store.json : `save_state` ne réécrit peers.json
    -- que lorsque la table de routage a réellement changé depuis le dernier
    -- chargement ou la dernière sauvegarde.
    peers_file = peers.new peers_path
    saved = peers_file.load!
    bootstrap_addrs = dht.bootstrap_addrs g.peers, saved
    do_publish!
    r = resolver.new dht: node, store: store_obj, zone: g.zone, ttl: cfg.dns.ttl, loop: loop
    republish = nil
    republish = =>
      do_publish!
      loop\add_timer cfg.dns.ttl / 2, republish
    loop\add_timer cfg.dns.ttl / 2, republish
    -- tick périodique : purge les contacts morts et l'entrepôt, et rattrape la
    -- publication. `loop\add_timer` n'est pas récursif, d'où la ré-armée
    -- explicite, comme `republish`.
    --   - aucun contact : le réseau n'était pas prêt au démarrage, on relance le
    --     bootstrap (portable, VM) ;
    --   - table clairsemée (moins de `node.k` contacts) : on rejoue le bootstrap
    --     large, contacts appris compris ;
    --   - table pleine : une fois sur cinq, on rejoue le bootstrap des SEULS
    --     pairs de la configuration, pour les recontacter et les ré-épingler —
    --     sans quoi ils seraient évincés par les contacts appris et le groupe
    --     se scinderait en deux DHT disjoints ;
    --   - contacts mais dernière publication à 0 nœud atteint (le seul contact
    --     peut venir d'un `ping` entrant, et notre `put` n'est parti nulle
    --     part) : on republie sur-le-champ, quand ce tick ne relance rien.
    tick = nil
    tick_count = 0
    tick = =>
      node\tick!
      node\refresh!
      tick_count += 1
      -- Adresse locale découverte : elle peut changer sans redémarrage (bail
      -- DHCP, interface), alors que la valeur de la config, elle, ne change
      -- pas. On la recalcule donc à chaque tick et, si elle a changé, on met à
      -- jour les variables lues par `do_publish` (closure) et on republie
      -- tout de suite : l'ancienne adresse disparaît au lieu d'être republiée
      -- éternellement avec un `ts` neuf. Une découverte qui rend nil (pas de
      -- pair joignable) ne doit rien changer.
      explicit = if family == "inet" then cfg.node.address4 else cfg.node.address
      unless explicit and explicit ~= ""
        new_address, new_address4 = local_addresses cfg, g
        old = if family == "inet" then local_address4 else local_address
        new = if family == "inet" then new_address4 else new_address
        if new and new ~= old
          local_address, local_address4 = new_address, new_address4
          io.stderr\write "adresse locale changée : " .. tostring(old) .. " -> " .. new .. "\n"
          do_publish!
      -- Comptage direct des contacts (évite l'appel à stats())
      contact_count = 0
      for _, bucket in pairs node.buckets
        contact_count += #bucket
      if #bootstrap_addrs > 0 and contact_count < node.k
        node\bootstrap bootstrap_addrs, -> do_publish!
      else if #g.peers > 0 and tick_count % 5 == 0
        node\bootstrap g.peers, ->
      else if publish_state.reached == 0
        do_publish!
      loop\add_timer 60, tick
    loop\add_timer 60, tick
    -- Sauvegarde périodique de l'état : entrepôt puis table de routage. Ré-armée
    -- explicitement, `loop:add_timer` n'étant pas récursif. On n'écrit peers.json
    -- que si la table de routage est non vide : une liste vide ne doit pas
    -- écraser une bonne liste lorsque le réseau est tombé.
    save_state = nil
    save_state = =>
      store_obj.save!
      contacts = node\contacts!
      if #contacts > 0
        peers_file.update contacts
        ok, err = pcall peers_file.save
        io.stderr\write "dhtdns: peers.json non sauvegardé : " .. tostring(err) .. "\n" unless ok
      loop\add_timer 30, save_state
    loop\add_timer 30, save_state
    -- Republier dès la fin du bootstrap : la publication initiale ci-dessus
    -- n'atteint personne, la table de routage étant vide avant le bootstrap.
    node\bootstrap bootstrap_addrs, -> do_publish!
    io.stderr\write "groupe " .. g.zone .. " : " .. #(g.peers or {}) .. " pair(s) configuré(s)\n" if verbose
    r
  resolvers = {}
  for i, g in ipairs cfg.groups
    table.insert resolvers, start_group g, i
  multi = resolver.new_multi resolvers
  dns_handle = nil
  dns_family = cfg.dns.address_family or transport.family_of(cfg.dns.listen)
  dns_listen = cfg.dns.listen
  if dns_family == "inet" and transport.family_of(dns_listen) == "inet6"
    dns_listen = "0.0.0.0"
  dns_handle = loop\add_udp dns_listen, cfg.dns.port, ((data, src) ->
    multi\handle_async data, (response) ->
      loop\sendto dns_handle, response, src if response
  ), dns_family
  loop\run!

main! if is_main
{ :main, :parse_args, :load_id, :pick_group, :publish, :selftest, :show_record, :local_addresses }
