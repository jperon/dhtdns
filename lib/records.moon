ffi_ok, ffi = pcall require, "ffi"
dhtmod = require "dhtmod" unless ffi_ok
native = _G.DHTDNS_EMBEDDED_LIBC
crypto = require "lib.crypto"
dns = require "lib.dns"
if ffi_ok
  ffi.cdef [[ int inet_pton(int af, const char *src, void *dst); ]]

u16 = (n) -> string.char math.floor(n / 256) % 256, n % 256
u32 = (n) -> string.char math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256

key = (name) -> crypto.hex_encode crypto.blake2b (string.lower name)
encode_aaaa = (address) ->
  if dhtmod
    out = dhtmod.inet_pton 10, address
    assert out, "adresse IPv6 invalide"
    return out
  if native
    out = native.inet_pton 10, address
    assert out, "adresse IPv6 invalide"
    return out
  out = ffi.new "unsigned char[16]"
  assert ffi.C.inet_pton(10, address, out) == 1, "adresse IPv6 invalide"
  ffi.string out, 16
encode_srv = (port, target) -> u16(0) .. u16(0) .. u16(port) .. dns.encode_name target
encode_txt = (txt) ->
  out = {}
  for key, value in pairs txt or {}
    item = key .. "=" .. tostring(value)
    table.insert out, string.char #item
    table.insert out, item
  table.concat out
encode_ptr = (name) -> dns.encode_name name

value_rrset = (name, origin, ttl, records, ts) ->
  value = {}
  value["kind"] = "rrset"
  value["name"] = name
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

build = (opts) ->
  host = opts.host
  zone = opts.zone
  fqdn = host .. "." .. zone
  ttl = opts.ttl or 300
  ts = opts.ts or os.time!
  values = {}
  values[key(fqdn)] = value_rrset(fqdn, opts.origin, ttl, { rr(28, ttl, crypto.hex_encode encode_aaaa(opts.address)) }, ts)
  for service in *opts.services or {}
    target = service.target or host
    instance = service.instance or host
    service_name = instance .. "." .. service.name .. "." .. zone
    type_name = service.name .. "." .. zone
    target_fqdn = target .. "." .. zone
    ptr_records = { rr(12, ttl, crypto.hex_encode encode_ptr(service_name)) }
    type_value = value_set(type_name, opts.origin, ttl, ptr_records, opts.origin .. "|" .. instance, ts)
    add_set values, type_value
    values[key(service_name)] = value_rrset(service_name, opts.origin, ttl, { rr(33, ttl, crypto.hex_encode encode_srv(service.port, target_fqdn)), rr(16, ttl, crypto.hex_encode encode_txt(service.txt)) }, ts)
    service_type = service.name .. "." .. zone
    meta_name = "_services._dns-sd._udp." .. zone
    meta_value = value_set(meta_name, opts.origin, ttl, { rr(12, ttl, crypto.hex_encode encode_ptr(service_type)) }, opts.origin .. "|" .. service_type, ts)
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
        result[id] = entry
  result

{ :key, :encode_aaaa, :encode_srv, :encode_txt, :encode_ptr, :build, :merge_set }
