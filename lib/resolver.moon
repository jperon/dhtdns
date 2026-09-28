crypto = require "lib.crypto"
dns = require "lib.dns"
records = require "lib.records"

u16 = (n) -> string.char math.floor(n / 256) % 256, n % 256

new = (opts) ->
  zone = opts.zone or "y"
  ttl = opts.ttl or 300
  -- `-` est un quantiseur paresseux en motif Lua : une zone comme `ma-zone`
  -- doit être échappée, sinon `%.ma-zone$` ne correspond jamais.
  zone_pattern = "%." .. (zone\gsub("%-", "%%-")) .. "$"
  r = {}
  r.zone = zone
  cache = (key, value) -> opts.store.put(key, value) if opts.store and value
  -- Format v2 : la zone est un choix local. Le nom demandé est ramené à sa
  -- partie relative (SPEC.md §15) ; c'est cette forme qui sert de clé DHT et
  -- qui est stockée dans les valeurs. Le nom de réponse est au contraire
  -- réécrit dans la zone locale, puisque c'est elle que sert le résolveur.
  relative_name = (name) ->
    return nil if name == zone
    suffix = "." .. zone
    return nil unless #name > #suffix and name\sub(-#suffix) == suffix
    name\sub 1, #name - #suffix
  -- Suffixe relatif des instances de service annonçant un nœud dhtdns : le
  -- resolver y ajoute un mot-clé TXT `age` (secondes depuis la dernière
  -- publication).
  self_suffix = "._dhtdns._udp"
  age_rdata = (rdata, now, ts) ->
    item = "age=" .. tostring math.max 0, math.floor(now - ts)
    rdata .. string.char(#item) .. item
  -- PTR et SRV sont stockés en v2 sous forme structurée (cible relative) :
  -- l'encodage wire se fait ici, dans la zone locale du résolveur.
  rdata_of = (record, wanted) ->
    if wanted == 12 and record.target
      return dns.encode_name record.target .. "." .. zone
    if wanted == 33 and record.target
      return u16(record.priority or 0) .. u16(record.weight or 0) .. u16(record.port) .. dns.encode_name(record.target .. "." .. zone)
    return crypto.hex_decode record.rdata
  extract = (relative, value, wanted, now) ->
    return {} unless value
    found = {}
    answer_name = relative .. "." .. zone
    if value.kind == "rrset"
      -- ttl restant : max(0, min(ttl, expire - now))
      remaining = math.max 0, math.min ttl, (value.ts or now) + (value.ttl or ttl) - now
      is_self = #value.name > #self_suffix and value.name\sub(-#self_suffix) == self_suffix
      for record in *value.records or {}
        if record.type == wanted and (not record.ttl or value.ts + record.ttl >= now)
          rdata = rdata_of record, wanted
          rdata = age_rdata(rdata, now, value.ts or now) if is_self and wanted == 16
          table.insert found, { name: answer_name, type: wanted, class: 1, ttl: math.floor(math.min(record.ttl or ttl, remaining)), rdata: rdata }
    elseif value.kind == "set"
      -- Un RRset ne contient pas de doublons (RFC 2181 §5) : chaque pair
      -- d'origine peut porter le même enregistrement, on n'en garde que le
      -- TTL le plus grand.
      seen = {}
      for _, entry in pairs value.entries or {}
        if entry.ts + entry.ttl >= now
          remaining = math.max 0, math.min ttl, entry.ts + entry.ttl - now
          for record in *entry.records or {}
            if record.type == wanted
              rdata = rdata_of record, wanted
              previous = seen[rdata]
              ttl_remaining = math.floor math.min(record.ttl or ttl, remaining)
              if previous
                previous.ttl = math.max previous.ttl, ttl_remaining
              else
                found[#found + 1] = { name: answer_name, type: wanted, class: 1, ttl: ttl_remaining, rdata: rdata }
                seen[rdata] = found[#found]
    found
  resolve = (relative, value, query, now) ->
    return dns.build_response(query, {}, 3), 3 unless value
    found = extract relative, value, query.questions[1].type, now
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
    relative = relative_name question.name
    -- L'apex de la zone n'a pas de forme relative : rien à publier.
    return cb(dns.build_response(query, {}, 3), 3) unless relative
    key = records.key relative
    if opts.dht
      -- Fraîcheur : le DHT d'abord. `dht\get` sert son stockage local quand la
      -- valeur est encore vivante, sinon il fait un lookup réseau ; le store
      -- persistant n'est qu'un repli (il peut dater).
      -- Délai global : le lookup DHT peut durer bien plus longtemps que le
      -- délai des clients (timer 10 s dans dht.moon, requêtes 2 s x 2
      -- essais). On rend la main au client au bout de `opts.timeout` secondes
      -- (2 par défaut, SPEC.md §15) : repli sur le store si la valeur est
      -- vivante, sinon SERVFAIL (RFC 1035 §4.1.1 RCODE 2) pour que le
      -- client passe au serveur suivant sans attendre. Le résultat DHT tardif
      -- est ignoré pour cette requête, mais reste mis en cache.
      loop = opts.loop
      timer = nil
      settled = false
      deliver = (response, rcode) ->
        return if settled
        settled = true
        loop\cancel_timer timer if loop and timer
        cb response, rcode
      if loop
        timer = loop\add_timer opts.timeout or 2, ->
          return if settled
          fallback = opts.store and opts.store.get key
          if fallback
            response, rcode = resolve relative, fallback, query, os.time!
            deliver response, rcode
          else
            deliver dns.build_response(query, {}, 2), 2
      return opts.dht\get key, (remote) ->
        if remote
          cache key, remote
          response, rcode = resolve relative, remote, query, os.time!
          deliver response, rcode
          return
        if opts.store
          cached = opts.store.get key
          if cached
            response, rcode = resolve relative, cached, query, os.time!
            deliver response, rcode
            return
        deliver dns.build_response(query, {}, 3), 3
    value = opts.store.get(key) if opts.store
    if value
      response, rcode = resolve relative, value, query, os.time!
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
    relative = relative_name question.name
    return dns.build_response(query, {}, 3), 3 unless relative
    value = nil
    if opts.store
      value = opts.store.get(records.key(relative))
    if not value
      return dns.build_response(query, {}, 3), 3
    found = extract relative, value, question.type, os.time!
    if #found == 0
      return dns.build_response(query, {}, 0), 0
    return dns.build_response(query, found, 0), 0
  r

-- Aiguilleur multi-zones : un nœud peut servir plusieurs groupes, chacun avec
-- son résolveur et sa zone locale. La requête est routée vers le premier
-- résolveur dont la zone contient le nom demandé ; à défaut (nom hors zone,
-- requête illisible) le premier résolveur répond REFUSED, comme aujourd'hui.
-- La comparaison se fait par `sub` et longueur, jamais par motif : une zone
-- peut contenir `-`, caractère spécial des motifs Lua.
new_multi = (resolvers) ->
  choose = (data) ->
    query, err = dns.parse_query data
    return resolvers[1] if err or not query or not query.questions[1]
    name = query.questions[1].name
    -- Comparaison par suffixe entier (`name` finit par `"." .. zone`), pas par
    -- motif : le point final impose que la zone commence à un début de label,
    -- donc `a.phone` n'est pas dans la zone `one`.
    for r in *resolvers
      zone = r.zone
      return r if name == zone or name == "." .. zone or name\sub(-#zone - 1) == "." .. zone
    resolvers[1]
  m = {}
  m.handle_async = (data, cb) => (choose data)\handle_async data, cb
  m.handle = (data) => (choose data)\handle data
  m.resolvers = resolvers
  m

{ :new, :new_multi }
