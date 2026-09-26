crypto = require "lib.crypto"
dns = require "lib.dns"
records = require "lib.records"

new = (opts) ->
  zone = opts.zone or "y"
  ttl = opts.ttl or 300
  zone_pattern = "%." .. zone .. "$"
  defaults = opts.defaults or {}
  r = {}
  r.zone = zone
  cache = (key, value) -> opts.store.put(key, value) if opts.store and value
  extract = (value, wanted, now) ->
    return {} unless value
    found = {}
    if value.kind == "rrset"
      for record in *value.records or {}
        if record.type == wanted and (not record.ttl or value.ts + record.ttl >= now)
          table.insert found, { name: value.name, type: wanted, class: 1, ttl: record.ttl or ttl, rdata: crypto.hex_decode record.rdata }
    elseif value.kind == "set"
      for _, entry in pairs value.entries or {}
        if entry.ts + entry.ttl >= now
          for record in *entry.records or {}
            if record.type == wanted
              table.insert found, { name: value.name, type: wanted, class: 1, ttl: record.ttl or ttl, rdata: crypto.hex_decode record.rdata }
    found
  resolve = (value, query, now) ->
    return dns.build_response(query, {}, 3), 3 unless value
    found = extract value, query.questions[1].type, now
    return dns.build_response query, {}, 0 if #found == 0
    dns.build_response query, found, 0
  r.cache = cache
  r.handle_async = (data, cb) =>
    query, err = dns.parse_query data
    return cb nil, err if err or not query or not query.questions[1]
    question = query.questions[1]
    -- BADVERS (RFC 6891 §6.1.3) : le RCODE 16 n'a que 4 bits dans l'en-tête,
    -- le reste est porté par l'ext-rcode de l'OPT renvoyé.
    if query.edns and query.edns.version ~= 0
      return cb(dns.build_response(query, {}, 16), 16)
    return cb(dns.build_response(query, {}, 5), 5) if question.class ~= 1
    return cb(dns.build_response(query, {}, 5), 5) unless question.name == @zone or question.name\match(zone_pattern)
    name = question.name
    key = records.key name
    value = opts.store.get(key) if opts.store
    if value
      response, rcode = resolve value, query, os.time!
      return cb response, rcode
    return cb(dns.build_response(query, {}, 3), 3) unless opts.dht
    opts.dht\get key, (remote) ->
      if remote
        cache key, remote
        response, rcode = resolve remote, query, os.time!
        return cb response, rcode
      cb dns.build_response(query, {}, 3), 3
  r.handle = (data) =>
    query, err = dns.parse_query data
    return nil, err if err or not query or not query.questions[1]
    question = query.questions[1]
    -- BADVERS (RFC 6891 §6.1.3) : le RCODE 16 n'a que 4 bits dans l'en-tête,
    -- le reste est porté par l'ext-rcode de l'OPT renvoyé.
    if query.edns and query.edns.version ~= 0
      return dns.build_response(query, {}, 16), 16
    return dns.build_response(query, {}, 5), 5 if question.class ~= 1
    return dns.build_response(query, {}, 5), 5 unless question.name\match(zone_pattern)
    value = nil
    if opts.store
      value = opts.store.get(records.key(question.name))
    if not value
      return dns.build_response(query, {}, 3), 3
    found = extract value, question.type, os.time!
    if #found == 0
      return dns.build_response(query, {}, 0), 0
    return dns.build_response(query, found, 0), 0
  r

{ :new }
