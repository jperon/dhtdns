script = debug.getinfo 1, "S"
if script
  source = script.source\sub 2
  root = source\match "^(.*)/[^/]+$"
  if root and package.moonpath
    package.moonpath = root .. "/?.moon;" .. package.moonpath

crypto = require "lib.crypto"
config = require "lib.config"
wire = require "lib.wire"
store = require "lib.store"
dht = require "lib.dht"
transport = require "lib.transport"
records = require "lib.records"
resolver = require "lib.resolver"
net = require "lib.net"
dns = require "lib.dns"
fs = require "lib.fs"
ffi_ok = pcall require, "ffi"
dhtmod = require "dhtmod" unless ffi_ok
native = _G.DHTDNS_EMBEDDED_LIBC

arg = _G.arg or {}
is_main = arg[0] and arg[0]\match "dhtdns"

verbose = false
config_path = nil
command = "run"
name = nil
wanted_type = 28

types = { A: 1, PTR: 12, TXT: 16, AAAA: 28, SRV: 33 }
type_names = { ["1"]: "A", ["12"]: "PTR", ["16"]: "TXT", ["28"]: "AAAA", ["33"]: "SRV" }

parse_args = (argv = arg) ->
  i = 1
  command = "run"
  config_path = nil
  name = nil
  wanted_type = 28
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

publish = (node, store_obj, cfg, id) ->
  values = records.build {
    host: cfg.host.name
    zone: cfg.dns.zone
    address: cfg.node.address
    origin: id
    ttl: cfg.dns.ttl
    services: cfg.services
  }
  for key, value in pairs values
    value.ts = os.time!
    store_obj\put key, value
    node\put key, value, (count) ->
      io.stderr\write "publication " .. key .. " (" .. tostring(count) .. ")\n" if verbose
  values

print_type = (value, rtype) ->
  if value
    for record in *value.records or {}
      if record.type == rtype
        raw = crypto.hex_decode record.rdata
        if rtype == 28
          if dhtmod
            print dhtmod.inet_ntop(10, raw)
          else if native
            print native.inet_ntop(10, raw)
          else
            ffi = require "ffi"
            ffi.cdef [[int inet_ntop(int af, const char *src, char *dst, unsigned int size);]]
            buffer = ffi.new "char[64]"
            ffi.C.inet_ntop 10, raw, buffer, 64
            print ffi.string buffer
        else
          print crypto.hex_encode raw
  return

resolve = ->
  assert config_path, "dhtdns: --config FILE requis"
  cfg = config.load config_path
  loop = transport.new_loop!
  id = crypto.hex_encode crypto.random_bytes 20
  node = dht.new {
    loop: loop
    session: wire.new_session cfg.psk_bin
    id: id
    bind_ip: cfg.node.listen
    bind_port: 0
    verbose: verbose
  }
  done = false
  finish = ->
    unless done
      done = true
      loop\stop!
  loop\add_timer 10, finish
  node\bootstrap cfg.group.peers, ->
    node\get records.key(name), (value) ->
      if value
        print_type value, wanted_type
      else
        io.stderr\write "aucun enregistrement pour " .. name .. "\n"
      finish!
  loop\run!

-- Vérifie les primitives critiques (crypto, aléa, socket) sans configuration.
-- Utilisé pour valider un binaire APE : `dhtdns --selftest`.
selftest = ->
  passed, failed = 0, 0
  check = (label, condition, detail) ->
    if condition
      passed += 1
      io.write "  [ OK ] " .. label
    else
      failed += 1
      io.write "  [FAIL] " .. label
    io.write " — " .. detail if detail
    io.write "\n"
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

  first = crypto.random_bytes 32
  second = crypto.random_bytes 32
  check "getrandom(32) distincts", #first == 32 and first != second

  if dhtmod
    fd = dhtmod.socket_udp!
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
  else
    check "socket UDP + bind ::1", false, "dhtmod absent (binaire Cosmo requis)"

  io.write "selftest: " .. passed .. " passed, " .. failed .. " failed\n"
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
  cfg.node.address = cfg.node.address or net.own_yggdrasil_ipv6(cfg.node.if_name)
  assert cfg.node.address, "dhtdns: adresse locale introuvable sur " .. tostring(cfg.node.if_name)
  id = load_id cfg
  ensure_parent cfg.node.state_dir .. "/store.json"
  store_obj = store.new cfg.node.state_dir .. "/store.json"
  loop = transport.new_loop!
  node = dht.new {
    loop: loop
    session: wire.new_session cfg.psk_bin
    id: id
    bind_ip: cfg.node.listen
    bind_port: cfg.node.port
    verbose: verbose
  }
  publish node, store_obj, cfg, id
  r = resolver.new dht: node, store: store_obj, zone: cfg.dns.zone, ttl: cfg.dns.ttl
  dns_handle = nil
  dns_handle = loop\add_udp cfg.dns.listen, cfg.dns.port, (data, src) ->
    r\handle_async data, (response) ->
      loop\sendto dns_handle, response, src if response
  republish = nil
  republish = =>
    publish node, store_obj, cfg, id
    loop\add_timer cfg.dns.ttl / 2, republish
  loop\add_timer cfg.dns.ttl / 2, republish
  loop\add_timer 60, => node\tick!
  loop\add_timer 30, => store_obj\save!
  node\bootstrap cfg.group.peers
  loop\run!

main! if is_main
{ :main, :parse_args, :load_id }
