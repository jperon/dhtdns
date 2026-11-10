records = require "lib.records"
socks5udp = require "lib.socks5udp"
transport = require "lib.transport"

response_types =
  pong: true
  nodes: true
  value: true
  stored: true
  discover_reply: true

valid_id = (id) ->
  type(id) == "string" and #id == 40 and (id\match "^[0-9a-f]+$") ~= nil

xor_byte = (a, b) ->
  value = 0
  place = 1
  for _ = 1, 8
    value += place if a % 2 ~= b % 2
    a = math.floor a / 2
    b = math.floor b / 2
    place *= 2
  value

distance = (a, b) ->
  assert valid_id(a), "identifiant invalide"
  assert valid_id(b), "identifiant invalide"
  bytes = {}
  for i = 1, 20
    offset = (i - 1) * 2
    x = tonumber a\sub(offset + 1, offset + 2), 16
    y = tonumber b\sub(offset + 1, offset + 2), 16
    bytes[i] = string.format "%02x", xor_byte(x, y)
  table.concat bytes

xor_closer = (target, x, y) ->
  assert valid_id(target), "identifiant invalide"
  assert valid_id(x), "identifiant invalide"
  assert valid_id(y), "identifiant invalide"
  distance(target, x) < distance(target, y)

common_prefix = (a, b) ->
  assert valid_id(a), "identifiant invalide"
  assert valid_id(b), "identifiant invalide"
  count = 0
  for i = 1, 40
    break unless a\sub(i, i) == b\sub(i, i)
    count += 1
  count

-- Identifiant aléatoire tombant dans le bucket `index` de `self_id` : les
-- `index` premiers chiffres hexa sont ceux de `self_id`, le suivant est tiré
-- parmi les 15 valeurs DIFFÉRENTES de celle de `self_id` (c'est ce caractère
-- qui définit le bucket), le reste est aléatoire. `common_prefix` du résultat
-- vaut donc exactement `index`. `index` 40 est impossible (ce serait nous-mêmes)
-- : d'où la borne à 39.
random_id_in_bucket = (self_id, index) ->
  assert valid_id(self_id), "identifiant invalide"
  assert index >= 0 and index <= 39, "indice de bucket hors limites"
  digits = "0123456789abcdef"
  pick = ->
    position = math.random 1, 16
    digits\sub(position, position)
  tail = {}
  for _ = index + 2, 40
    tail[#tail + 1] = pick!
  own = self_id\sub(index + 1, index + 1)
  other = nil
  while not other
    candidate = pick!
    other = candidate if candidate ~= own
  (self_id\sub(1, index)) .. other .. table.concat(tail)

closest_contacts = (contacts, key_hex, count) ->
  target = key_hex\sub 1, 40
  ordered = {}
  for _, contact in ipairs contacts
    if valid_id contact.id
      ordered[#ordered + 1] = contact
  -- Mémoïse la distance par identifiant : le tri comparait deux fois chaque
  -- paire (`distance` est un XOR sur 20 octets) et chaque comparaison
  -- recalculait donc les mêmes valeurs.
  distances = {}
  distance_of = (contact) ->
    cached = distances[contact.id]
    unless cached
      cached = distance target, contact.id
      distances[contact.id] = cached
    cached
  table.sort ordered, (x, y) -> distance_of(x) < distance_of(y)
  result = {}
  for i = 1, math.min(count, #ordered)
    result[i] = { id: ordered[i].id, addr: ordered[i].addr }
  result

value_expired = (value, now) ->
  return true unless type(value) == "table"
  if value.kind == "set"
    alive = false
    for _, entry in pairs value.entries or {}
      if type(entry) == "table" and type(entry.ts) == "number" and type(entry.ttl) == "number"
        alive = true if entry.ts + entry.ttl >= now
    return not alive
  if type(value.ts) == "number" and type(value.ttl) == "number"
    return value.ts + value.ttl < now
  false

accept_value = (old, new, now) ->
  return nil unless type(new) == "table"
  return new unless type(old) == "table"
  return new if value_expired old, now
  return new if old.kind ~= new.kind
  if new.kind == "set"
    merged = {}
    for field, value in pairs new
      merged[field] = value
    merged.entries = records.merge_set old, new, now
    return merged
  return new if (new.seq or 0) > (old.seq or 0)
  return new if new.origin == old.origin and (new.ts or 0) >= (old.ts or 0)
  nil

-- Adresse de la passerelle SOCKS5 normalisée en forme canonique (RFC 5952
-- pour l'IPv6, quad pointé sans crochets pour l'IPv4 — les DHT comparent les
-- adresses en texte) ; nil si absente, valeur telle quelle si non reconnue.
normalize_socks5 = (value) ->
  return nil if value == nil or value == ""
  ip, port = socks5udp.split_endpoint value
  return value unless ip and port
  raw = socks5udp.parse_ipv6 ip
  if raw
    return "[" .. socks5udp.format_ipv6(raw) .. "]:" .. tostring(port)
  raw = socks5udp.parse_ipv4 ip
  if raw
    return socks5udp.format_ipv4(raw) .. ":" .. tostring(port)
  value

new = (opts) ->
  assert opts.loop and opts.session, "loop et session requis"
  assert valid_id opts.id, "identifiant invalide"
  node =
    id: opts.id
    k: opts.k or 8
    alpha: opts.alpha or 3
    verbose: opts.verbose or false
    buckets: {}
    storage: {}
    transactions: {}
    -- Lookups `get` en vol, par clé : les demandes suivantes s'y abonnent au
    -- lieu de relancer un lookup réseau. Vidé à la livraison comme au délai
    -- global de `lookup` (10 s).
    pending_get: {}
    next_tx: 0
    closed: false
    configured: {}
    pinned: {}
    probing: {}
    -- Dernier rafraîchissement d'un bucket (indice -> os.time) et délai au-delà
    -- duquel un bucket muet est resondé par `node\refresh`.
    touched: {}
    refresh_interval: opts.refresh_interval or 900
  for i = 0, 160
    node.buckets[i] = {}

  node.log = (message) ->
    io.stderr\write "dht: " .. message .. "\n" if node.verbose

  -- Adresses de la configuration : leur réponse de `ping` épingle le contact.
  node.set_configured = (addrs) =>
    for _, addr in ipairs(addrs or {})
      node.configured[addr] = true if type(addr) == "string" and addr ~= ""
    true

  -- `node.buckets` est indexé de 0 à 160 (`ipairs` commencerait à 1 et
  -- sauterait le bucket 0, soit la majorité des pairs) : on parcourt donc
  -- explicitement les 161 index.
  node.note_failure = (id) =>
    for index = 0, 160
      bucket = node.buckets[index]
      for _, contact in ipairs bucket
        if contact.id == id or contact.addr == id
          contact.failures += 1
          return true
    false

  node.note_success = (id) =>
    for index = 0, 160
      bucket = node.buckets[index]
      for _, contact in ipairs bucket
        if contact.id == id
          contact.failures = 0
          contact.last_seen = os.time!
          node.touched[index] = os.time!
          return true
    false

  node.add_contact = (id, addr) =>
    return false unless valid_id(id) and type(addr) == "string"
    if id == node.id
      return false
    index = common_prefix node.id, id
    for slot = 0, 160
      bucket = node.buckets[slot]
      for position, contact in ipairs bucket
        if contact.id == id
          contact.addr = addr
          contact.last_seen = os.time!
          contact.pinned = true if node.pinned[id]
          node.touched[index] = os.time!
          return true
    -- Un id épinglé (pair de la configuration) entre toujours, même quand le
    -- bucket est plein : c'est lui qui évite la scission du groupe en deux
    -- DHT disjoints. Le bucket peut alors dépasser `node.k`.
    pinned = node.pinned[id] == true
    bucket = node.buckets[index]
    if #bucket < node.k or pinned
      table.insert bucket, { id: id, addr: addr, failures: 0, last_seen: os.time!, tx: nil, pinned: pinned }
      node.touched[index] = os.time!
      return true
    for position, contact in ipairs bucket
      if contact.failures >= 3 and not contact.pinned
        bucket[position] = { id: id, addr: addr, failures: 0, last_seen: os.time!, tx: nil, pinned: pinned }
        node.touched[index] = os.time!
        return true
    -- Bucket plein, aucun remplaçable : on ne se remplace pas encore au
    -- hasard. Un contact qui ne répond plus resterait sinon là jusqu'à ce
    -- qu'on lui écrive. On sonde donc le plus ancien (Kademlia « ping before
    -- evict ») et, s'il est muet, on prend sa place pour le nouveau venu.
    return false if node.probing[index]
    oldest = nil
    for _, contact in ipairs bucket
      continue if contact.pinned
      if not oldest or contact.last_seen < oldest.last_seen
        oldest = contact
    -- Tous les contacts du bucket sont épinglés : on ne sonde personne.
    return false unless oldest
    node.probing[index] = true
    node\ping oldest.addr, (response) ->
      node.probing[index] = nil
      -- Réponse : `note_success` a rafraîchi `last_seen` de `oldest` (via
      -- `finish_transaction`), le nouveau venu est abandonné.
      unless response
        slot = node.buckets[index]
        for position, contact in ipairs slot
          if contact == oldest
            known = false
            for _, other in ipairs slot
              known = true if other ~= contact and other.id == id
            if known
              table.remove slot, position
            else
              slot[position] = { id: id, addr: addr, failures: 0, last_seen: os.time!, tx: nil }
              node.touched[index] = os.time!
            return
    false

  node.closest = (key_hex, count) =>
    -- Les contacts en échec sont écartés, épinglés ou non : un pair épinglé
    -- mort resterait sinon interrogé à chaque lookup.
    contacts = {}
    for _, bucket in pairs node.buckets
      for _, contact in ipairs bucket
        continue if contact.failures >= 3
        contacts[#contacts + 1] = contact
    closest_contacts contacts, key_hex, count

  node.tick = =>
    for index, bucket in pairs node.buckets
      kept = {}
      for _, contact in ipairs bucket
        -- Un contact épinglé n'est jamais retiré, même mort : le tick le
        -- garderait utile pour éviter la scission du groupe.
        table.insert kept, contact if contact.failures < 3 or contact.pinned
      node.buckets[index] = kept
    now = os.time!
    for key, value in pairs node.storage
      node.storage[key] = nil if value_expired value, now
    true

  -- Rafraîchissement des buckets inactifs (Kademlia « bucket refresh ») : un
  -- bucket sans trafic depuis `node.refresh_interval` est resondé par un
  -- `node\lookup` sur un identifiant tiré au hasard dans sa plage, ce qui
  -- découvre de nouveaux pairs de cette région de l'espace d'id. Seuls les
  -- buckets 0 à 39 portent des contacts (40 = soi-même), et on ne rafraîchit
  -- que jusqu'au premier bucket vide au-delà du plus profond, pour étendre la
  -- connaissance au-delà du bucket le plus profond.
  node.refresh = (now) =>
    now = os.time! unless type(now) == "number"
    deepest = -1
    for index = 0, 39
      deepest = index if #node.buckets[index] > 0
    return 0 if deepest < 0
    launched = 0
    for index = 0, math.min(deepest + 1, 39)
      continue if (node.touched[index] or 0) + node.refresh_interval > now
      -- `touched` est posé AVANT le lookup : un lookup qui ne trouve personne
      -- ne doit pas être relancé au tick suivant.
      node.touched[index] = now
      node\lookup random_id_in_bucket(node.id, index), false, ->
      launched += 1
    launched

  -- Contacts persistables : on écarte ceux qui ont échoué trois fois.
  node.contacts = =>
    contacts = {}
    for index = 0, 160
      bucket = node.buckets[index]
      for _, contact in ipairs bucket
        continue if contact.failures >= 3
        contacts[#contacts + 1] = { id: contact.id, addr: contact.addr }
    contacts

  node.stats = =>
    count = 0
    for _, bucket in pairs node.buckets
      count += #bucket
    { contacts: count, buckets: 161 }

  node.find_contact = (addr) =>
    for _, bucket in pairs node.buckets
      for _, contact in ipairs bucket
        return contact if contact.addr == addr
    nil

  -- En mode passerelle SOCKS5, tout part encapsulé vers une adresse locale
  -- unique ; c'est elle qui émet sur le maillage et renvoie les réponses.
  node.send_message = (addr, message) =>
    message.id = node.id
    message.v = 1
    frame = node.session\seal message
    if node.socks5_udp
      wrapped, err = socks5udp.wrap addr, frame
      unless wrapped
        node.log "encapsulation impossible: " .. tostring(err)
        return
      return node.loop\sendto node.handle, wrapped, node.socks5_udp
    node.loop\sendto node.handle, frame, addr

  node.finish_transaction = (tx, err, response) =>
    transaction = node.transactions[tx]
    return unless transaction
    node.transactions[tx] = nil
    node.loop\cancel_timer transaction.timer if transaction.timer
    if err
      node\note_failure transaction.addr
      transaction.cb nil, err
    else
      node\note_success response.id
      transaction.cb response

  node.request = (addr, response_type, message, cb) =>
    node.next_tx += 1
    tx = node.next_tx
    message.n = tx
    contact = node\find_contact addr
    transaction =
      addr: addr
      expected_id: contact and contact.id or nil
      cb: cb
      response_type: response_type
      attempts: 0
      timer: nil
    node.transactions[tx] = transaction
    transaction.send = =>
      local ok, err, sent
      transaction.attempts += 1
      sent = {}
      for key, value in pairs message
        sent[key] = value
      ok, err = pcall -> node\send_message addr, sent
      unless ok
        node\finish_transaction tx, err or "envoi impossible"
        return
      transaction.timer = node.loop\add_timer 2, =>
        if transaction.attempts < 2
          transaction\send!
        else
          node\finish_transaction tx, "timeout"
    transaction\send!

  node.ping = (addr, cb) =>
    node\request addr, "pong", { t: "ping" }, cb

  node.find_node = (addr, target, cb) =>
    node\request addr, "nodes", { t: "find_node", target: target }, cb

  node.find_value = (addr, key, cb) =>
    node\request addr, "value", { t: "find_value", key: key }, cb

  node.store = (addr, key, value, cb) =>
    node\request addr, "stored", { t: "store", key: key, value: value }, cb

  node.lookup = (key, value_request, cb) =>
    target = key\sub 1, 40
    candidates = node\closest target, node.k
    queried = { [node.id]: true }
    active = 0
    done = false
    finished = false
    timer = nil
    finish = (value) ->
      unless finished
        finished = true
        node.loop\cancel_timer timer if timer
        cb value
    add_candidate = (contact) ->
      return false unless (valid_id contact.id) and (type(contact.addr) == "string")
      return false if contact.id == node.id or queried[contact.id]
      if node\add_contact contact.id, contact.addr
        candidates[#candidates + 1] = contact
        return true
      false
    schedule = ->
      return if finished
      if active >= node.alpha
        return
      if #candidates == 0
        finish nil if active == 0
        return
      contact = table.remove candidates, 1
      unless contact
        finish nil
        return
      queried[contact.id] = true
      active += 1
      handler = (response) ->
        active -= 1
        if not finished
          if response
            if value_request and response.value ~= nil and not value_expired(response.value, os.time!)
              finish response.value
            else
              for _, found in ipairs(response.nodes or {}) do
                add_candidate found
              schedule!
          else
            schedule!
      if value_request
        node\find_value contact.addr, key, handler
      else
        node\find_node contact.addr, target, handler
    timer = node.loop\add_timer 10, => finish nil
    schedule!

  node.put = (key, value, cb) =>
    accepted = accept_value node.storage[key], value, os.time!
    node.storage[key] = accepted if accepted ~= nil
    node\lookup key, false, ->
      targets = node\closest key, node.k
      remaining = #targets
      stored = 0
      if remaining == 0
        cb 0
        return
      for _, contact in ipairs targets
        node\store contact.addr, key, value, (response) ->
          stored += 1 if response and response.t == "stored"
          remaining -= 1
          if remaining == 0
            cb stored

  -- Lookup réseau d'une clé (find_value itératif), coalescé par clé : les
  -- demandes suivantes s'abonnent au lookup en vol au lieu d'en relancer un.
  -- Rend un désabonnement : le timer de 2 s du résolveur peut retirer son
  -- attente sans interrompre le lookup des autres abonnés. La table reste
  -- en place tant que le lookup est en vol, et le délai global de 10 s la vide.
  start_lookup = (key, cb) ->
    cancel = ->
      waiters = node.pending_get[key]
      return unless waiters
      for i, waiter in ipairs waiters
        if waiter == cb
          table.remove waiters, i
          break
    waiters = node.pending_get[key]
    if waiters
      waiters[#waiters + 1] = cb
      return cancel
    waiters = { cb }
    node.pending_get[key] = waiters
    node\lookup key, true, (value) ->
      -- Nettoyage AVANT d'appeler les abonnés : un callback qui relance
      -- `node\get` sur la même clé doit repartir d'un lookup neuf.
      node.pending_get[key] = nil
      if value == nil
        for waiter in *waiters
          waiter nil
      else
        accepted = accept_value node.storage[key], value, os.time!
        node.storage[key] = accepted if accepted ~= nil
        result = accepted or value
        for waiter in *waiters
          waiter result
    cancel

  node.get = (key, cb) =>
    local_value = node.storage[key]
    if local_value ~= nil and not value_expired(local_value, os.time!)
      cb local_value
      return
    node.storage[key] = nil if local_value ~= nil
    start_lookup key, cb

  -- `fetch` : lecture réseau forcée d'un `set`. `get` rend son stockage local
  -- tant que la valeur est vivante, donc il ne réapprend jamais les entrées
  -- des autres nœuds. La publication d'un `set` est une
  -- lecture-modification-écriture (SPEC.md §8) : elle doit relire l'agrégat
  -- par find_value avant de fusionner. Un lookup itératif rend la PREMIÈRE
  -- valeur trouvée, qui peut être une copie partielle ou ancienne ; on
  -- interroge donc les k plus proches et on fusionne TOUTES leurs réponses,
  -- l'entrée la plus récente l'emportant (records.merge_set). Si le réseau ne
  -- rend rien, on retombe sur la valeur locale encore vivante.
  fetch_all = (key, cb) ->
    contacts = node\closest key\sub(1, 40), node.k
    merged = nil
    remaining = #contacts
    finished = false
    timer = nil
    finish = ->
      return if finished
      finished = true
      node.loop\cancel_timer timer if timer
      cb merged
    if remaining == 0
      cb nil
      return
    timer = node.loop\add_timer 10, -> finish!
    for contact in *contacts
      node\find_value contact.addr, key, (response) ->
        if response and response.value ~= nil and not value_expired(response.value, os.time!)
          merged = accept_value merged, response.value, os.time!
        remaining -= 1
        finish! if remaining == 0
    true

  node.fetch = (key, cb) =>
    -- Rend un désabonnement, comme `start_lookup`.
    cancel = ->
      waiters = node.pending_get[key]
      return unless waiters
      for i, waiter in ipairs waiters
        if waiter == cb
          table.remove waiters, i
          break
    waiters = node.pending_get[key]
    if waiters
      waiters[#waiters + 1] = cb
      return cancel
    waiters = { cb }
    node.pending_get[key] = waiters
    fetch_all key, (value) ->
      node.pending_get[key] = nil
      held = node.storage[key]
      held = nil if held ~= nil and value_expired(held, os.time!)
      accepted = held
      if value ~= nil
        accepted = accept_value held, value, os.time!
      node.storage[key] = accepted if accepted ~= nil
      for waiter in *waiters
        waiter accepted
    cancel

  -- Ouverture seule : rend le payload, ou nil et la raison. Sans effet de bord
  -- en cas d'échec (le nonce n'est mémorisé qu'après vérification du MAC), ce
  -- qui permet à un multiplexeur d'essayer chaque session de groupe.
  node.open_frame = (frame) =>
    node.session\open frame

  node.on_payload = (payload, src) =>
    if (response_types[payload.t]) and (payload.n)
      transaction = node.transactions[payload.n]
      return false unless transaction
      return false unless transaction.response_type == payload.t
      if transaction.expected_id
        return false unless payload.id == transaction.expected_id
      else
        return false unless transaction.addr == src
      -- Le contact est ajouté AVANT `finish_transaction` : un callback de
      -- transaction émet souvent une requête (`dhtdns resolve` fait
      -- `dht\get` depuis le callback de son `bootstrap`), et cette requête
      -- part de `node\closest`, c'est-à-dire de la table de routage. Dans
      -- l'autre ordre, elle partirait d'une table vide et n'atteindrait
      -- personne.
      if valid_id payload.id
        node\add_contact payload.id, src
      node\finish_transaction payload.n, nil, payload
      return true

    -- Découverte locale : les messages `discover` et `discover_reply` sont
    -- gérés par le module discovery, pas par le dispatch DHT standard.
    if payload.t == "discover" or payload.t == "discover_reply"
      if node.discovery_handler
        return node.discovery_handler payload, src
      return false

    if valid_id payload.id
      node\add_contact payload.id, src
    reply = nil
    if payload.t == "ping"
      reply = { t: "pong" }
    else if payload.t == "find_node" and valid_id payload.target
      reply = { t: "nodes", target: payload.target, nodes: node\closest(payload.target, node.k) }
    else if payload.t == "find_value" and type(payload.key) == "string"
      held = node.storage[payload.key]
      held = nil if held ~= nil and value_expired(held, os.time!)
      reply = { t: "value", key: payload.key, value: held, nodes: node\closest(payload.key, node.k) }
    else if payload.t == "store" and type(payload.key) == "string" and payload.value ~= nil
      accepted = accept_value node.storage[payload.key], payload.value, os.time!
      node.storage[payload.key] = accepted if accepted ~= nil
      reply = { t: "stored", key: payload.key }
    if reply and payload.n
      reply.n = payload.n
      node\send_message src, reply
    true

  node.on_datagram = (frame, src) =>
    payload, reason = node\open_frame frame
    if not payload
      node.log "trame ignorée: " .. tostring(reason)
      return false
    node\on_payload payload, src

  node.bootstrap = (peers, cb) =>
    cb = cb or ->
    return cb 0 unless #peers > 0
    remaining = #peers
    done = false
    watchdog = nil
    finish = ->
      unless done
        done = true
        node.loop\cancel_timer watchdog if watchdog
        cb remaining
    for _, addr in ipairs peers
      -- Le callback d'une requête reçoit (response, err) : le `find_node`
      -- part donc sur SUCCÈS du ping, et c'est l'échec qui ne fait que
      -- décrémenter. L'inverse n'atteignait que les pairs muets.
      node\ping addr, (response, err) ->
        if err or not response
          remaining -= 1
          finish! if remaining == 0
          return
        -- Adresse de la configuration : on épingle l'id appris dans la
        -- réponse (la forme texte peut différer de celle de `src`).
        if node.configured[addr] and valid_id response.id
          node.pinned[response.id] = true
          -- `on_datagram` a pu appeler `add_contact` AVANT l'épinglage, sur un
          -- bucket déjà plein : le pair configuré n'était alors pas entré.
          -- On repasse donc par `add_contact`, qui pose `pinned` sur un
          -- doublon et insère toujours un id épinglé.
          node\add_contact response.id, addr
        node\find_node addr, node.id, (nodes_response) ->
          if nodes_response
            for _, entry in ipairs(nodes_response.nodes or {})
              node\add_contact entry.id, entry.addr
          remaining -= 1
          finish! if remaining == 0
    watchdog = node.loop\add_timer 5, -> finish!

  node.loop = opts.loop
  node.session = opts.session
  node.family = opts.family or "inet6"
  node.socks5_udp = normalize_socks5 opts.socks5_udp
  if opts.handle
    -- Socket partagé avec d'autres groupes (multiplexeur) : ce n'est pas à ce
    -- nœud de la recevoir, le multiplexeur aiguille la trame vers le bon.
    node.handle = opts.handle
  else
    dispatch = (frame, src) ->
      if node.socks5_udp
        return unless src == node.socks5_udp
        data, endpoint = socks5udp.unwrap frame
        return unless data
        node\on_datagram data, endpoint
      else
        node\on_datagram frame, src
    -- La famille du socket est celle du nœud : sans elle, un `bind_ip` en
    -- quad pointé (« 127.0.0.1 ») déduirait `inet` et couperait les pairs
    -- IPv6, là où l'historique bindait l'adresse en mapped sur un socket
    -- AF_INET6. Le bind C traduit déjà « :: » en « 0.0.0.0 » sur un socket
    -- AF_INET, l'inverse (« 127.0.0.1 » sur AF_INET6) restant mapped.
    node.handle = node.loop\add_udp(opts.bind_ip, opts.bind_port, dispatch, opts.family)
  node.addr = node.handle\local_addr()
  node

-- Multiplexeur : un socket UDP par famille en usage (une PSK par groupe),
-- les pairs des autres groupes ne connaissant que ce port. Le format filaire
-- ne porte aucun identifiant de groupe : on essaie donc chaque session dans
-- l'ordre, et une session à la mauvaise PSK échoue sur le MAC sans aucun effet
-- de bord (`wire.open` ne mémorise le nonce qu'après le MAC). Avec une seule
-- famille — toutes les configurations d'aujourd'hui — il y a toujours
-- exactement un socket, donc l'invariant historique reste vrai.
-- `opts.families` (optionnel, défaut `{ "inet6" }`) liste les familles en
-- jeu ; à deux familles sur le même port, le socket IPv6 est créé en
-- IPV6_V6ONLY pour que les deux binds cohabitent (sinon EADDRINUSE).
new_mux = (opts) ->
  assert opts.loop, "loop requis"
  families = opts.families or { "inet6" }
  assert type(families) == "table" and #families > 0, "mux: familles requises"
  multi = #families > 1
  for f in *families
    assert f == "inet6" or f == "inet", "mux: famille inconnue: " .. tostring(f)
  mux =
    nodes: {}
    families: families
    verbose: opts.verbose or false
  mux.socks5_udp = normalize_socks5 opts.socks5_udp

  -- Adresse à binder pour une famille quand `listen` n'est pas de sa famille
  -- (« :: » sur un socket inet devient « 0.0.0.0 », et réciproquement).
  bind_for_family = (family, listen) ->
    return listen if transport.family_of(listen) == family
    if family == "inet"
      "0.0.0.0"
    else
      "::"

  -- Une closure par famille : le socket n'essaie que les nœuds de sa famille
  -- (lus dans `mux.nodes` au moment de l'appel, donc les ajouts postérieurs
  -- sont vus).
  handles = {}
  for f in *families
    dispatch = (frame, src) ->
      data = frame
      endpoint = src
      if mux.socks5_udp
        return unless src == mux.socks5_udp
        data, endpoint = socks5udp.unwrap frame
        return unless data
      for _, node in ipairs mux.nodes
        continue unless node.family == f
        payload = node\open_frame data
        if payload
          node\on_payload payload, endpoint
          return true
      if mux.verbose
        io.stderr\write "dht: trame ignorée (famille " .. f .. ")\n"
      false
    bind_ip = bind_for_family f, opts.bind_ip
    bind_opts = { v6only: true } if multi
    handles[f] = opts.loop\add_udp bind_ip, opts.bind_port, dispatch, f, bind_opts
  mux.handles = handles
  -- Compatibilité : `mux.handle` reste le handle de la première famille
  -- (historiquement l'unique socket IPv6).
  mux.handle = handles[families[1]]
  mux.addr = mux.handle\local_addr!

  -- Appelée en méthode (`mux:add{...}`) : le nœud est donc le second argument.
  mux.add = (node_opts) =>
    family = (node_opts or {}).family or "inet6"
    assert handles[family], "mux: famille sans socket: " .. tostring(family)
    copied = {}
    for key, value in pairs node_opts or {}
      copied[key] = value
    copied.loop = opts.loop
    copied.handle = handles[family]
    copied.family = family
    copied.socks5_udp = opts.socks5_udp
    copied.verbose = opts.verbose if copied.verbose == nil
    node = new copied
    mux.nodes[#mux.nodes + 1] = node
    node

  mux

-- Adresses à contacter au bootstrap : toutes les adresses de la config, dans
-- l'ordre et jamais retirées, puis les contacts appris et relus de peers.json
-- qui n'y figurent pas déjà. `saved` peut être nil.
bootstrap_addrs = (configured, saved) ->
  addrs = {}
  seen = {}
  for _, addr in ipairs(configured or {})
    continue unless type(addr) == "string" and addr ~= ""
    continue if seen[addr]
    seen[addr] = true
    addrs[#addrs + 1] = addr
  for _, contact in ipairs(saved or {})
    continue unless type(contact) == "table"
    addr = contact.addr
    continue unless type(addr) == "string" and addr ~= ""
    continue if seen[addr]
    seen[addr] = true
    addrs[#addrs + 1] = addr
  addrs

{ :new, :new_mux, :distance, :xor_closer, :closest_contacts, :common_prefix, :random_id_in_bucket, :value_expired, :accept_value, :bootstrap_addrs }
