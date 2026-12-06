crypto = require "lib.crypto"
dns = require "lib.dns"
records = require "lib.records"

u16 = (n) -> string.char math.floor(n / 256) % 256, n % 256

new = (opts) ->
  zone = opts.zone or "y"
  ttl = opts.ttl or 300
  -- Cache négatif à TTL court : un nom absent refaisait un lookup DHT complet
  -- à chaque requête (2 s de latence serveur). On mémorise le RCODE d'échec
  -- pendant `negative_ttl` secondes (10 s par défaut : assez pour absorber
  -- une rafale de requêtes, assez court pour qu'une publication arrive
  -- vite). `negative_max` borne la table (LRU simple, 256 clés).
  negative_ttl = opts.negative_ttl or 10
  -- Un SERVFAIL de délai (2 s) ne prouve pas l'absence du nom : c'est une
  -- indisponibilité transitoire. On ne le mémorise que très brièvement
  -- (`servfail_ttl`, 2 s) pour couper une rafale de clients identiques ; un
  -- lookup qui aboutit ensuite sans valeur écrase cette trace par un
  -- NXDOMAIN de `negative_ttl`. `0` désactive cette mémorisation.
  servfail_ttl = opts.servfail_ttl or 2
  negative_max = opts.negative_max or 256
  -- `-` est un quantiseur paresseux en motif Lua : une zone comme `ma-zone`
  -- doit être échappée, sinon `%.ma-zone$` ne correspond jamais.
  zone_pattern = "%." .. (zone\gsub("%-", "%%-")) .. "$"
  r = {}
  r.zone = zone
  negative = {}
  negative_order = {}
  -- Horodatage du dernier lookup réseau forcé par clé (`dht\fetch`), pour ne
  -- pas refaire un find_value à chaque requête DNS sur un `set`.
  refreshed = {}
  set_refresh = math.max 30, ttl / 4
  negative_drop = (key) ->
    entry = negative[key]
    return unless entry
    negative[key] = nil
    for i, other in ipairs negative_order
      if other == key
        table.remove negative_order, i
        break
  negative_touch = (key) ->
    for i, other in ipairs negative_order
      if other == key
        table.remove negative_order, i
        break
    negative_order[#negative_order + 1] = key
  negative_put = (key, rcode, ttl) ->
    ttl = negative_ttl if ttl == nil
    return if ttl <= 0
    negative_drop key
    negative[key] = { rcode: rcode, expires: os.time! + ttl }
    negative_order[#negative_order + 1] = key
    while #negative_order > negative_max
      oldest = table.remove negative_order, 1
      negative[oldest] = nil
  negative_get = (key) ->
    entry = negative[key]
    return nil unless entry
    if entry.expires <= os.time!
      negative_drop key
      return nil
    negative_touch key
    entry.rcode
  cache = (key, value) ->
    if opts.store and value
      -- Un `set` (PTR/SRV de service) agrège une entrée par nœud. Une réponse
      -- DHT peut venir d'un réplica au set incomplet : l'écraser ferait
      -- osciller la liste des PTR d'une requête à l'autre. On fusionne donc
      -- avec les entrées déjà en cache (expiration comprise), sans modifier
      -- la valeur détenue par le nœud DHT.
      existing = opts.store.get key
      if existing and existing.kind == "set" and value.kind == "set"
        copy = {}
        for field, field_value in pairs value
          copy[field] = field_value
        copy.entries = records.merge_set existing, value, os.time!
        value = copy
      opts.store.put key, value
      negative_drop key
  -- Toute mutation de l'entrepôt (publication locale comprise) invalide le
  -- cache négatif de cette clé.
  if opts.store and opts.store.subscribe
    opts.store.subscribe (key) -> negative_drop key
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
    return dns.build_response(query, {}, 0), 0 if #found == 0
    dns.build_response(query, found, 0), 0
  r.cache = cache
  r.invalidate = (key) -> negative_drop key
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
      -- Fast-path store frais : si le store persistant porte encore une valeur
      -- valide (ts + ttl), on répond tout de suite, puis on rafraîchit en
      -- tâche de fond via le DHT sans bloquer le client. Auparavant le DHT
      -- passait toujours en premier et le store ne servait qu'après 2 s,
      -- même pour une valeur fraîche.
      cached = opts.store.get key if opts.store
      if cached
        response, rcode = resolve relative, cached, query, os.time!
        cb response, rcode
        -- Une valeur en cache ne doit pas se figer sur la valeur locale :
        -- `dht\get` rend son stockage local tant qu'il est vivant, donc ne
        -- réapprend jamais ce que les autres nœuds ont publié depuis. Pour un
        -- `set` (PTR/SRV), la republication suivante repartirait du set
        -- incomplet ; pour un `rrset` (adresse d'un nœud qui a changé d'IP), le
        -- résolveur garderait l'ancienne adresse jusqu'à expiration du TTL. On
        -- force donc un find_value (`dht\fetch`) pour toute valeur en cache,
        -- au plus une fois par quart de TTL pour ne pas transformer chaque
        -- requête en lookup réseau. `fetch` fusionne les sets et retient le
        -- rrset le plus récent (lib/dht.moon, `accept_value`). À défaut de
        -- `fetch`, on garde l'ancien rafraîchissement best-effort.
        if opts.dht.fetch
          now = os.time!
          if not refreshed[key] or refreshed[key] + set_refresh <= now
            refreshed[key] = now
            opts.dht\fetch key, (remote) -> cache key, remote if remote
        else
          opts.dht\get key, (remote) -> cache key, remote if remote
        return
      -- Négatif mémorisé : NXDOMAIN ou SERVFAIL récent, sans nouvelle
      -- interrogation réseau.
      negative_rcode = negative_get key if opts.store
      if negative_rcode
        return cb dns.build_response(query, {}, negative_rcode), negative_rcode
      -- Fraîcheur : à défaut de store frais, le DHT d'abord. `dht\get` sert
      -- son stockage local quand la valeur est encore vivante, sinon il fait
      -- un lookup réseau (coalescé si un lookup est déjà en vol) ; le store
      -- persistant reste un repli pour une valeur arrivée entre-temps.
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
      cancel_lookup = nil
      deliver = (response, rcode) ->
        return if settled
        settled = true
        loop\cancel_timer timer if loop and timer
        if cancel_lookup
          cancel_lookup!
          cancel_lookup = nil
        cb response, rcode
      if loop
        timer = loop\add_timer opts.timeout or 2, ->
          return if settled
          fallback = opts.store and opts.store.get key
          if fallback
            response, rcode = resolve relative, fallback, query, os.time!
            deliver response, rcode
          else
            negative_put key, 2, servfail_ttl
            -- On garde l'abonnement au lookup en vol (pas de `cancel_lookup`)
            -- pour que son issue tardive corrige le cache négatif : la requête
            -- courante reste en SERVFAIL, les suivantes verront NXDOMAIN.
            -- L'abonnement reste borné par le délai global de 10 s de
            -- `dht.get`, qui vide `pending_get`.
            cancel_lookup = nil
            deliver dns.build_response(query, {}, 2), 2
      cancel_lookup = opts.dht\get key, (remote) ->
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
        -- Issue authentique du lookup : absence du nom. On écrit le
        -- NXDOMAIN même si un SERVFAIL de délai a déjà été livré au client
        -- (on ne rattrape pas cette requête, mais les suivantes verront 3).
        negative_put key, 3
        deliver dns.build_response(query, {}, 3), 3
      return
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
