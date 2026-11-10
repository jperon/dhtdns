-- Découverte automatique des pairs sur le réseau local (IPv4 broadcast /
-- IPv6 multicast link-local). La portée est strictement locale : TTL/hops = 1
-- et groupes link-local (ff02::) empêchent tout routage au-delà du segment.
--
-- Le canal de découverte est le même socket DHT : les trames sont chiffrées
-- avec la PSK du groupe, donc seuls les membres du groupe peuvent les déchiffrer.
-- Un message `discover` est envoyé en broadcast/multicast ; un pair qui le reçoit
-- répond par un `discover_reply` unicast avec son adresse locale.

transport = require "lib.transport"

-- Un node_id est 40 caractères hexadécimaux minuscules (SPEC.md §3).
valid_id = (id) ->
  type(id) == "string" and #id == 40 and (id\match "^[0-9a-f]+$") ~= nil

-- Groupes multicast utilisés (link-local, non routables)
DISCOVERY_GROUP4 = "239.255.53.54"   -- IPv4 multicast administratif
DISCOVERY_GROUP6 = "ff02::5354"     -- IPv6 link-local multicast

-- Adresse de broadcast IPv4 (limitée au segment local)
DISCOVERY_BROADCAST4 = "255.255.255.255"

-- Les options de socket (SO_BROADCAST, jointure multicast, TTL) sont à poser
-- UNE fois par socket. Plusieurs groupes partagent le handle d'une même
-- famille (multiplexeur `dht.new_mux`) : sans cette garde, le second groupe
-- ré-essaierait la jointure et rendrait EADDRINUSE.
prepared_fds = {}

-- Analyse un endpoint de découverte : rend { ip, port, family } ou nil.
parse_discovery_addr = (addr) ->
  transport.parse_addr addr

-- Vérifie qu'une adresse est valide pour la découverte (famille connue).
valid_discovery_addr = (addr) ->
  parsed = transport.parse_addr addr
  parsed ~= nil

-- Crée un émetteur/récepteur de découverte pour un nœud DHT donné.
-- opts = { node, loop, handle, family, if_name, if_index, verbose }
-- - node   : le nœud DHT (lib/dht.moon)
-- - loop   : la boucle d'événements (lib/transport.moon)
-- - handle : le handle UDP du nœud (partagé avec le multiplexeur)
-- - family : "inet" ou "inet6"
-- - if_name : nom de l'interface du réseau local (ex. "eth0") ; son numéro
--   sert de portée (scope_id) aux adresse link-local multicast ff02::
-- - if_index : numéro d'interface déjà connu (prioritaire sur if_name)
-- - verbose : booléen
new = (opts) ->
  assert opts.node, "discovery: node requis"
  assert opts.loop, "discovery: loop requis"
  assert opts.handle, "discovery: handle requis"
  assert opts.family == "inet" or opts.family == "inet6", "discovery: famille inconnue"

  node = opts.node
  loop = opts.loop
  handle = opts.handle
  family = opts.family
  verbose = opts.verbose or false
  -- Numéro d'interface : explicite, sinon résolu depuis le nom (0 si absent).
  if_index = opts.if_index or 0
  if if_index == 0 and opts.if_name
    if_index = loop.if_index tostring(opts.if_name)

  state =
    node: node
    loop: loop
    handle: handle
    family: family
    if_index: if_index
    verbose: verbose
    -- Un groupe IPv6 sans interface résolue ne peut pas émettre en
    -- link-local (ff02:: exige un scope_id) : on désactive la découverte de ce
    -- groupe plutôt que de faire échouer `sendto` (assert) et le démon.
    enabled: not (family == "inet6" and if_index == 0)
    timer_id: nil
    seen: {}          -- LRU anti-doublon : { [id] = true }
    seen_order: {}    -- liste ordonnée pour éviction LRU
    seen_count: 0
    max_seen: 256
    -- Port DHT lu sur le handle local (bind réel du socket partagé).
    port: 0

  api = {}

  -- Vrai si la découverte peut réellement émettre (IPv4, ou IPv6 avec
  -- interface résolue) : un groupe inet6 sans portée est désactivé.
  api.enabled = -> state.enabled

  -- Joint le groupe multicast / active le broadcast (UNE fois par handle) et
  -- lit le port réellement bindé. Les options de socket sont à poser une
  -- seule fois par handle : plusieurs groupes partagent le socket d'une même
  -- famille (multiplexeur), et ré-essayer la jointure rendrait EADDRINUSE.
  api.start = =>
    unless state.enabled
      io.stderr\write "discovery: groupe désactivé (famille " .. family .. ", aucune interface résolue)\n"
      return false
    fd = handle.fd
    local_endpoint = handle.local_addr!
    parsed = transport.parse_addr local_endpoint
    state.port = parsed.port if parsed and parsed.port
    -- Les options de socket (SO_BROADCAST, jointure multicast, TTL) sont à
    -- poser UNE fois par handle : plusieurs groupes partagent le socket d'une
    -- même famille (multiplexeur), et ré-essayer la jointure rendrait
    -- EADDRINUSE. En revanche CHAQUE groupe doit armer son propre timer
    -- d'émission : sortir ici laisserait le second groupe muet, et personne
    -- ne découvrirait personne.
    unless prepared_fds[fd]
      if family == "inet"
        ok, err = loop\enable_broadcast handle
        if verbose
          io.stderr\write "discovery: SO_BROADCAST " .. tostring(ok) .. " " .. tostring(err) .. "\n"
        -- Pour IPv4, diffusion 255.255.255.255 (portée locale) : le noyau ne
        -- route jamais une diffusion au-delà du segment, et elle ne demande
        -- pas d'index d'interface.
      else
        ok, err = loop\join_multicast6 handle, DISCOVERY_GROUP6, if_index
        if verbose
          io.stderr\write "discovery: join " .. DISCOVERY_GROUP6 .. " " .. tostring(ok) .. " " .. tostring(err) .. "\n"
        ok, err = loop\set_multicast_ttl handle, 1
        if verbose
          io.stderr\write "discovery: ttl=1 " .. tostring(ok) .. " " .. tostring(err) .. "\n"
        ok, err = loop\set_multicast_if handle, if_index
        if verbose
          io.stderr\write "discovery: if=" .. tostring(if_index) .. " " .. tostring(ok) .. " " .. tostring(err) .. "\n"
      prepared_fds[fd] = true
    true
    true

  -- Envoie une trame de découverte (broadcast ou multicast).
  api.send_discover = =>
    return false unless state.enabled
    payload = { t: "discover", id: node.id }
    frame = node.session\seal payload
    port = state.port or 5354
    if family == "inet"
      -- Broadcast IPv4 vers le port DHT
      target = DISCOVERY_BROADCAST4 .. ":" .. tostring(port)
      -- `loop\sendto` lève une erreur en cas d'échec (assert) : on encadre
      -- l'envoi pour qu'un réseau local momentanément indisponible ne tue pas
      -- le démon.
      ok, err = pcall (-> loop\sendto handle, frame, target), nil
      if verbose
        io.stderr\write "discovery: broadcast -> " .. target .. " " .. (ok and "ok" or tostring(err)) .. "\n"
      ok
    else
      -- Multicast IPv6 link-local vers le port DHT ; la portée (scope_id) est
      -- l'interface du réseau local (ff02:: n'est pas routable sans elle).
      target = "[" .. DISCOVERY_GROUP6 .. "]:" .. tostring(port)
      ok, err = pcall (-> loop\sendto handle, frame, target, if_index), nil
      if verbose
        io.stderr\write "discovery: multicast -> " .. target .. " if=" .. tostring(if_index) .. " " .. (ok and "ok" or tostring(err)) .. "\n"
      ok

  -- Répond à une demande de découverte (unicast vers l'expéditeur).
  api.send_reply = (src) =>
    payload = { t: "discover_reply", id: node.id, addr: node.addr }
    frame = node.session\seal payload
    -- Réponse unicast : un échec d'envoi ne doit pas tuer le démon.
    ok, err = pcall (-> loop\sendto handle, frame, src), nil
    if verbose
      io.stderr\write "discovery: reply -> " .. src .. " " .. (ok and "ok" or tostring(err)) .. "\n"
    ok

  -- Traite un message de découverte reçu (déjà authentifié par la PSK).
  -- Méthode : appelée `discovery\on_discover` depuis le dispatch de la DHT.
  api.on_discover = (payload, src) =>
    return false unless valid_discovery_addr src
    return false unless valid_id payload.id
    return false if payload.id == node.id
    -- Anti-doublon : on n'ignore que si le pair est déjà dans la table de
    -- routage. S'il en a été retiré (échecs répétés, eviction du bucket), on
    -- le réaccepte pour lui permettre de réintégrer le groupe après une
    -- absence — sinon un pair local revenu d'inactivité resterait bloqué par
    -- le `seen` permanent.
    already_present = false
    for index = 0, 160
      for _, contact in ipairs (node.buckets[index] or {})
        if contact.id == payload.id
          already_present = true
          break
      break if already_present
    return false if already_present and state.seen[payload.id]
    -- Anti-doublon LRU (memoire des annonces déjà traitées).
    unless state.seen[payload.id]
      state.seen[payload.id] = true
      state.seen_order[#state.seen_order + 1] = payload.id
      state.seen_count += 1
      if state.seen_count > state.max_seen
        oldest = table.remove state.seen_order, 1
        state.seen[oldest] = nil
        state.seen_count -= 1
    -- Ajoute le pair à la table de routage (sans épinglage)
    added = node\add_contact payload.id, src
    -- Répond pour que l'expéditeur nous ajoute aussi (même si le bucket était
    -- plein : le pair a été traité, pas dupliqué).
    api\send_reply src
    added

  -- Traite une réponse de découverte (unicast).
  api.on_discover_reply = (payload, src) =>
    return false unless valid_discovery_addr src
    return false unless valid_id payload.id
    return false if payload.id == node.id
    -- Vérifie que l'adresse annoncée correspond à la source (anti-usurpation)
    return false unless payload.addr == src
    already_present = false
    for index = 0, 160
      for _, contact in ipairs (node.buckets[index] or {})
        if contact.id == payload.id
          already_present = true
          break
      break if already_present
    return false if already_present and state.seen[payload.id]
    unless state.seen[payload.id]
      state.seen[payload.id] = true
      state.seen_order[#state.seen_order + 1] = payload.id
      state.seen_count += 1
      if state.seen_count > state.max_seen
        oldest = table.remove state.seen_order, 1
        state.seen[oldest] = nil
        state.seen_count -= 1
    -- Ajoute le pair à la table de routage (sans épinglage)
    added = node\add_contact payload.id, src
    added

  -- Démarre le job périodique d'envoi (toutes les `interval` secondes).
  -- `loop.add_timer` n'est pas récursif : on réarme explicitement.
  api.start_timer = (interval) =>
    api.stop_timer!
    interval = interval or 60
    send_and_rearm = ->
      api.send_discover!
      state.timer_id = loop\add_timer interval, send_and_rearm
    state.timer_id = loop\add_timer interval, send_and_rearm

  -- Arrête le job périodique.
  api.stop_timer = =>
    if state.timer_id
      loop\cancel_timer state.timer_id
      state.timer_id = nil

  return api

-- Interface publique : seules `new`, les constantes et les utilitaires de
-- validation d'adresse sont exportés.
{
  :new
  :parse_discovery_addr
  :valid_discovery_addr
  DISCOVERY_GROUP4: DISCOVERY_GROUP4
  DISCOVERY_GROUP6: DISCOVERY_GROUP6
  DISCOVERY_BROADCAST4: DISCOVERY_BROADCAST4
}
