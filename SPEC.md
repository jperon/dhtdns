# dhtdns — spécification

Service DNS décentralisé pair-à-pair sur le réseau Yggdrasil, écrit en
MoonScript, exécuté en Lua 5.5 avec le module C `dhtmod`. Une DHT (Kademlia)
stocke les enregistrements
publiés par les membres ; une PSK partagée authentifie et chiffre tous les
échanges, réservant l'accès aux clients autorisés. Le service fournit
principalement des réponses `AAAA` (chaque membre déclare son nom d'hôte →
son adresse IPv6 Yggdrasil) ainsi que du *service discovery* façon DNS-SD
(`SRV` / `TXT` / `PTR`).

Objectif final : remplacer `four-word-dns` pour la résolution des noms du
réseau Yggdrasil (zone `.y`).

## 1. Contraintes et conventions

- Langage : **MoonScript** compilé par `moonc`, exécuté par **Lua 5.5** avec
  le module C `dhtmod` (défini par `cosmo/dhtmod.c`).
- Aucun bloc délimité par `end` : MoonScript n'utilise que l'indentation.
  Ne jamais changer l'indentation d'une ligne sans qu'un `if`/`for`/`while`/
  `->`/`=>` l'ouvre juste au-dessus.
- Une branche réduite à `nil` s'écrit `nil` sur sa propre ligne indentée,
  jamais un corps vide.
- Toujours parenthéser les chaînes de conditions ambiguës, ex.
  `a\match "x" or b\match "y"` → `(a\match "x") or (b\match "y")`.
- Toute erreur de syntaxe ne se voit qu'à la compilation/exécution : après
  toute modification, exécuter réellement `moonc -p` sur le fichier modifié
  avant de conclure.
- Commentaires concis en français, uniquement là où ils apportent une
  information non évidente.
- Bibliothèques disponibles : `lib/json.lua` (JSON), `lfs`. Pas de
  `luasocket`, pas de `copas`, pas de parseur TOML externe.
- Tous les modules vivent sous `lib/` et sont chargés par `require "lib.xxx"`.
  Le point d'entrée `dhtdns.moon` ajuste `package.moonpath` avec le
  répertoire réel du script (cf. `four-word-networking/moonscript/dns_server.moon`).

## 2. Arborescence

```
dhtdns/
  dhtdns.moon            # CLI + daemon
  config.example.toml
  lib/
    crypto.moon          # BLAKE2b, ChaCha20-Poly1305 (Monocypher), aléa
    toml.moon            # parseur TOML minimal
    wire.moon            # trames PSK (auth + chiffrement) + messages JSON
    records.moon         # modèle d'enregistrements + DNS-SD
    dns.moon             # format DNS (parse/build, compression de noms)
    net.moon             # adresse Yggdrasil locale (getifaddrs / proc)
    transport.moon       # socket UDP non bloquante + boucle d'événements (poll)
    store.moon           # magasin local clé→valeur, TTL, persistance
    dht.moon             # nœud Kademlia (table de routage, RPC, lookup)
    resolver.moon        # collage store + DHT + cache → réponses DNS
    config.moon          # chargement/validation de la config TOML
  spec/                  # tests busted
  static.nix             # binaire statique (musl, zig cc)
  module.nix             # module NixOS services.dhtdns
  flake.nix              # packages (zig / APE Cosmo) + nixosModules.default
  README.md
```

## 3. Conventions de données

- **node_id** : 20 octets (160 bits) représentés en hexadécimal minuscule
  (40 caractères). Persistant dans `id_file` (généré aléatoirement au premier
  démarrage).
- **clé DHT (format v2)** : `BLAKE2b-256` (32 octets) de `"v2:" .. nom relatif
  en minuscules`, encodé hex (64 caractères). Le nom **relatif** est le nom
  *sans* la zone locale : `peron`, `_dhtdns._udp`, `peron._dhtdns._udp`,
  `_services._dns-sd._udp`. Ex. `blake2b("v2:peron")`. La zone n'entre pas
  dans la clé : c'est un choix local de chaque membre, deux membres de zones
  différentes publient donc sous la même clé et se résolvent mutuellement.
  Le préfixe `v2:` ne sert qu'à séparer ce format du précédent, qui
  hachait le nom pleinement qualifié : les deux formats sont incompatibles.
- **adresse** : chaîne `"[<ipv6>]:<port>"` (IPv6 toujours entre crochets) ou
  `"<ipv4>:<port>"` (quad pointé, sans crochets). Les deux formes sont
  non ambiguës : les crochets sont réservés à l'IPv6.
- **psk** : 32 octets, fourni en hex (64 caractères) ou lu depuis un fichier.

## 4. crypto.moon

Implémenté en FFI vers **Monocypher** (`libmonocypher`, une bibliothèque
cryptographique minimaliste, sans dépendance, conçue pour l'embarqué et le
liaison statique). Le module charge la lib dans cet ordre : variable
d'environnement `DHTDNS_LIBMONOCYPHER`, puis `monocypher`, puis
`libmonocypher.so`. Pas d'OpenSSL, pas de SHA-256/HMAC maison : l'AEAD
ChaCha20-Poly1305 remplace le chiffrement XOR et le tag HMAC, et BLAKE2b
remplace SHA-256.

Fonctions C utilisées (`monocypher.h`) :

```c
void crypto_blake2b(uint8_t *hash, size_t hash_size,
                    const uint8_t *message, size_t message_size);
void crypto_blake2b_keyed(uint8_t *hash, size_t hash_size,
                          const uint8_t *key, size_t key_size,
                          const uint8_t *message, size_t message_size);
void crypto_blake2b_init(crypto_blake2b_ctx *ctx, size_t hash_size);
void crypto_blake2b_keyed_init(crypto_blake2b_ctx *ctx, size_t hash_size,
                               const uint8_t *key, size_t key_size);
void crypto_blake2b_update(crypto_blake2b_ctx *ctx,
                           const uint8_t *message, size_t message_size);
void crypto_blake2b_final(crypto_blake2b_ctx *ctx, uint8_t *hash);

void crypto_aead_lock(uint8_t *cipher_text, uint8_t mac[16],
                      const uint8_t key[32], const uint8_t nonce[24],
                      const uint8_t *ad, size_t ad_size,
                      const uint8_t *plain_text, size_t text_size);
int  crypto_aead_unlock(uint8_t *plain_text, const uint8_t mac[16],
                        const uint8_t key[32], const uint8_t nonce[24],
                        const uint8_t *ad, size_t ad_size,
                        const uint8_t *cipher_text, size_t text_size);

int  crypto_verify16(const uint8_t a[16], const uint8_t b[16]);
int  crypto_verify32(const uint8_t a[32], const uint8_t b[32]);
void crypto_wipe(void *secret, size_t size);
```

Interface Lua :

```
blake2b(s, out_len = 32) -> string(out_len)
blake2b_keyed(key, s, out_len = 32) -> string(out_len)   -- MAC (style HMAC)
aead_lock(key, nonce, ad, plaintext) -> ciphertext, mac16
aead_unlock(key, nonce, ad, ciphertext, mac16) -> plaintext | nil
constant_time_eq(a, b) -> bool          -- via crypto_verify*
random_bytes(n) -> string               -- getrandom(2) / /dev/urandom via FFI
hex_encode(bin) -> string
hex_decode(hex) -> string
```

NB : Monocypher ne fournit pas de RNG. `random_bytes` utilise l'appel système
`getrandom(2)` (repli lecture de `/dev/urandom`), sans libcrypto.

Vecteurs de test obligatoires :
- BLAKE2b-512("abc") =
  `ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12bb6fdbffa2d1`
  `7d87c5392aab792dc252d5de4533cc9518d38aa8dbf1925ab92386edd4009923` ;
- BLAKE2b-256("") =
  `0e5751c026e543b2e8ab2eb06099daa1d1e5df47778f7787faab45cdf12fe3a8` ;
- AEAD ChaCha20-Poly1305 : aller-retour `crypto_aead_lock`/`unlock` d'un
  message avec AD, et rejet si le mac ou l'AD est altéré.

## 5. toml.moon

`parse(text) -> table` — sous-ensemble TOML suffisant pour la config :

- commentaires `#`, lignes vides ;
- `[a.b]` tables, `[[a.b]]` tableaux de tables ;
- `clé = valeur` : chaîne basique `"..."` (échappements `\n \t \" \\`), chaîne
  littérale `'...'`, entier, flottant, booléen, tableau `[...]`, table inline
  `{ k = v, ... }`, clés pointées `a.b = v`.

Erreur claire (`error "toml: ligne N: ..."`) sur entrée invalide. Tests :
config complète, tableaux de tables, tables inline, chaînes échappées,
erreurs.

## 6. wire.moon — trame PSK

Toute datagramme DHT est une trame binaire :

```
0  : magic "DDNS"            (4 octets)
4  : version 0x01            (1 octet)
5  : nonce aléatoire         (24 octets)   -- nonce XChaCha20 (crypto_aead_init_x)
29 : ciphertext              (N octets)
29+N : mac                   (16 octets)   -- Poly1305
```

Chiffrement authentifié : `crypto_aead_lock` (XChaCha20-Poly1305) avec
`ad = magic||version` et le nonce de 24 octets ; `crypto_aead_unlock` renvoie
une erreur si le mac ou l'AD est altéré (vérification en temps constant
interne). Cela remplace le XOR et le tag HMAC maison : confidentialité
authentifiée, nonce long (pas de réutilisation risquée).

Clé de session : `session_key = blake2b_keyed(psk, "dhtdns/v1/session", 32)`
(style KDF keyed-BLAKE2b).

Anti-rejeu : le payload JSON contient `ts` (secondes Unix) ; rejeter si
`|now - ts| > 300`, et mémoriser les nonces vus (LRU de 4096).

Interface :

```
session = wire.new_session(psk_bin)
session\seal(payload_table) -> frame_binary
session\open(frame_binary) -> payload_table, nil   -- ou nil, "raison"
```

Le payload JSON est produit/consommé par `lib/json.lua`.

## 7. Messages DHT (JSON interne)

Champs communs : `v` (1), `id` (node_id hex de l'émetteur), `ts` (entier).

- `{"t":"ping"}` → `{"t":"pong","id":...}`
- `{"t":"find_node","target":"<40hex>"}` →
  `{"t":"nodes","target":...,"nodes":[{"id":..,"addr":..},...]}` (≤ k plus proches)
- `{"t":"find_value","key":"<64hex>"}` →
  `{"t":"value","key":...,"value":<objet|null>,"nodes":[...]}` (nodes = repli)
- `{"t":"store","key":"<64hex>","value":<objet>}` → `{"t":"stored","key":...}`

Tout message invalide, mal authentifié ou expiré est ignoré silencieusement
(mais journalisé si verbose).

## 8. Valeurs stockées

Format **v2**, incompatible avec les versions antérieures : tous les membres
d'un groupe doivent être mis à jour ensemble, sans transition. Toute valeur
porte un champ `v` valant `2`, et un champ `kind`.

Tous les noms sont **relatifs** (sans zone) : `name` ci-dessous est le nom
relatif, tel qu'il sert de clé DHT (§3).

- `kind = "rrset"` (propriétaire unique) :
  ```json
  {"kind":"rrset","name":"peron","v":2,"origin":"<node_id>","seq":1,
   "ts":123456,"ttl":300,
   "records":[{"type":28,"ttl":300,"rdata":"<hex>"},
              {"type":33,"ttl":300,"priority":0,"weight":0,
               "port":5354,"target":"peron"}]}
  ```
  Remplacement : n'accepter une nouvelle valeur que si `seq` supérieur, ou
  même `origin` avec `ts` plus récent.
- `kind = "set"` (multi-publiants, ex. PTR DNS-SD) :
  ```json
  {"kind":"set","name":"_http._tcp","v":2,
   "entries":{"<node_id>":{"records":[...],"ts":123456,"ttl":300}}}
  ```
  Fusion : union des entrées ; une entrée expirée (`ts + ttl < now`) est
  retirée. Publication en lecture-modification-écriture (find_value → fusion
  → store).

### AAAA (28), A (1), TXT (16)

`rdata` est le contenu binaire DNS encodé en hex :

- AAAA : 16 octets ;
- A : 4 octets ;
- TXT : une ou plusieurs chaînes précédées de leur longueur.

### PTR (12) et SRV (33), structurés

PTR et SRV ne portent **pas** de `rdata` : la cible est stockée en clair,
sous sa forme **relative**, et c'est le résolveur qui l'encode dans sa zone
locale (§15). Un rdata binaire figerait la zone de l'auteur et ferait échouer
la résolution croisée entre zones différentes.

- PTR : `{"type":12,"ttl":300,"target":"<cible relative>"}` ;
- SRV : `{"type":33,"ttl":300,"priority":0,"weight":0,"port":5354,
  "target":"<cible relative>"}`.

## 9. records.moon — publication DNS-SD

`records.build(opts) -> { key -> value }`, où
`opts = { host, address, origin, ttl, services, hosts, ts }` construit toutes
les valeurs à publier. **Aucun champ `zone`** : les noms produits sont relatifs
(§8).

- `AAAA` à `<host>` (`rrset`) — adresse IPv6 Yggdrasil locale.
- Pour chaque entrée de `opts.hosts` (nom d'une machine sans dhtdns,
  §16) : un `rrset` à `<name>`, sous la clé `key(<name>)`, avec le même
  `origin`, `ttl` et `ts` que le reste. Il porte l'`AAAA` de `address` (28)
  et/ou l'`A` de `address4` (1), selon les champs présents ; un nom sans IPv6
  n'a qu'un `A`, et réciproquement. Un service peut cibler ce nom
  (`target`/`instance`).
- Pour chaque service `_svc._tcp` (instance par défaut = `host`) :
  - PTR `_svc._tcp` → `<instance>._svc._tcp` (`set`) ;
  - SRV `<instance>._svc._tcp` → cible `<target>`:`port` (`rrset`) ;
  - TXT `<instance>._svc._tcp` → paires `clé=valeur` (`rrset`) ;
  - PTR `_services._dns-sd._udp` → `_svc._tcp` (`set`).

Fonctions utilitaires : `encode_txt`, `encode_aaaa`, `encode_a`, et la fusion
`merge_set(old, new, now)`. `encode_a` est du **pur Lua** — découpe sur les
points, `string.char` — sans primitive native, à l'inverse d'`encode_aaaa`
qui passe par `inet_pton`. La machine décrite peut être hors Yggdrasil :
l'encodage n'a rien à voir avec le réseau. L'encodage wire des noms n'est
plus de son ressort : c'est le rôle du résolveur (§15).

### Service `_dhtdns._udp`

Chaque nœud publie en plus, sans configuration, un service synthétique
`_dhtdns._udp` dont l'instance et la cible sont le nom d'hôte du nœud :

- PTR `_dhtdns._udp` → `<host>._dhtdns._udp` (`set`) ;
- SRV `<host>._dhtdns._udp` → `<host>`:`node.port` (`rrset`) ;
- TXT `<host>._dhtdns._udp` → `v=1` et `id=<node_id>` (`rrset`) ;
- PTR `_services._dns-sd._udp` → `_dhtdns._udp` (`set`).

Interroger `_dhtdns._udp.<zone>` en PTR donne donc la liste des nœuds connus,
et le TXT de chaque instance porte son identité. Le mot-clé `age` est ajouté
par le resolver (§15), pas par `records.build` : `records.build` ne produit
que `v` et `id`.

## 10. dns.moon — format DNS

```
parse_query(data) -> {id, flags, questions={{name,type,class}}, edns={size,version,do}?} | nil, err
build_response(query, answers, rcode) -> binary
decode_name(data, offset) -> name, new_offset   -- gère les pointeurs 0xC0
encode_name(name) -> binary
```

Types gérés : `A`(1), `AAAA`(28), `SRV`(33), `TXT`(16), `PTR`(12).
`build_response` reprend l'ID et la question, pose `QR=1`, `RA=1`, et ajoute
les réponses fournies. TTL par défaut = config. Tests : requête AAAA simple,
requête avec pointeur de compression, réponse multi-réponses, nom inconnu.

## 10 bis. EDNS(0) et troncature

- `parse_query` saute les sections réponse et autorité (ANCOUNT, NSCOUNT), puis
  lit la section additionnelle. Un RR de type 41 (OPT) donne
  `edns = {size = CLASS, version = octet 2 du TTL, do = bit 0x8000 du TTL}` —
  le TTL d'un OPT est `ext-rcode(8) | version(8) | flags(16)` (RFC 6891
  §6.1.2). Plusieurs OPT : message rejeté. Sans OPT, `edns` est absent.
- `build_response` ajoute un OPT (nom racine, type 41, class 1232, rdlength 0)
  et `ARCOUNT = 1` si la requête en porte un ; sinon `ARCOUNT = 0`. Un
  `rcode > 15` est coupé : `rcode % 16` dans l'en-tête, `rcode / 16` dans
  l'ext-rcode de l'OPT.
- Taille : `512` octets sans EDNS, sinon `max(512, min(taille annoncée, 1232))`.
  Au-delà, des RR entiers sont retirés depuis la fin, `ANCOUNT` est ajusté et
  le bit `TC` (0x0200) est posé (RFC 1035 §4.2.1, RFC 2181 §9).
- Version EDNS inconnue : le resolver répond `RCODE 16` (BADVERS, RFC 6891
  §6.1.3), porté par l'ext-rcode de l'OPT, avant tout test de zone.
- dhtdns ne sert qu'en UDP : pas de repli TCP, `TC` n'est jamais suivi d'une
  reprise en TCP.

## 11. net.moon

`own_ipv6(if_name) -> ipv6 | nil` : lit `/proc/net/if_inet6`, garde
la ligne dont le nom d'interface == `if_name` (défaut `tun0`) et la portée
globale (`scope == 00`). Utilisé si `[node] address` n'est pas fourni.

`own_ipv4(peers) -> "a.b.c.d" | nil` : miroir pour l'IPv4, sans `/proc`
(aucun équivalent portable) : pour chaque peer configuré de la forme
`"ipv4:port"`, un socket `inet` **connecté** révèle l'adresse source locale
(`connect` + `getsockname`, sans envoyer un octet) ; le premier connect réussi
gagne, et seule l'adresse est rendue (sans port). `format_ipv4(raw) -> "a.b.c.d"` :
forme canonique RFC 5952 (quad pointé) depuis 4 octets.

## 12. transport.moon — boucle d'événements

Socket UDP non bloquante via FFI (`socket`, `bind`, `recvfrom`, `sendto`,
`fcntl`, `setsockopt`) ; boucle `poll(2)` FFI. Un socket par famille
(`inet6` ou `inet`) : la famille est déduite du littéral d'adresse
(`transport.family_of`) ou passée explicitement.

```
loop = transport.new_loop()
loop:add_udp(addr, port, on_datagram, family?, opts?) -> handle
loop\sendto(handle, data, addr)                    -- addr = endpoint §3
loop\add_timer(delay_s, callback) -> timer_id
loop\cancel_timer(timer_id)
loop\add_fd(fd, events, callback)                  -- pour le DNS TCP
loop\run()                                         -- boucle infinie
loop\stop()
```

`poll` est appelé avec un timeout = temps jusqu'au prochain timer (0 si
échéance passée, -1 si aucun timer). Les datagrammes reçus sont décodés et
transmis à `on_datagram(data, src_addr)`.

`transport.parse_addr(endpoint) -> { ip, port, family } | nil` analyse les deux
 formes d'endpoint (§3). `opts.v6only` impose un socket `AF_INET6` strictement
IPv6 (`IPV6_V6ONLY`), indispensable quand deux sockets de familles différentes
partagent le même port : sans lui, le `AF_INET6` avec `V6ONLY=0` capterait
aussi le trafic IPv4-mappé et le bind IPv4 échouerait en `EADDRINUSE`.
`dhtmod.local_addr_for(family, ip, port)` renvoie l'adresse source locale
(`connect` + `getsockname`) d'une famille donnée — la primitive derrière
`own_ipv4`.

## 12 bis. socks5udp.moon — encapsulation SOCKS5 UDP

En pur Lua (sans primitive native), partagée par tous les builds. Le
datagramme est précédé d'un en-tête RFC 1928 §7 :

- pair IPv6 : `00 00 00 04` + 16 octets + port (2 octets) — 22 octets,
  format historique, inchangé ;
- pair IPv4 : `00 00 00 01` + 4 octets + port (2 octets) — 10 octets,
  forme standard SOCKS-5 pour IPv4.

`unwrap` accepte les deux ATYP ; un ATYP inconnu (3 = domaine) est rejeté
proprement (`nil`), comme le ferait un pair ancien ne connaissant que ATYP=4.
`split_endpoint` analyse les deux formes d'endpoint (§3) ; `wrap`/`unwrap`
restent des fonctions pures, testables sans réseau.

## 13. store.moon

`store = store.new(path)` ; `store\get(key) -> value|nil` (retire les entrées
expirées) ; `store\put(key, value)` ; `store\delete(key)` ;
`store\all() -> {key->value}` ; `store\save()` / `store\load()` (JSON via
`lib/json.lua`). Persistance atomique (écriture `.tmp` puis `rename`).

## 14. dht.moon — Kademlia

- Table de routage : k-buckets indexés de 0 à 160, `k = 8`, `alpha = 3`. Un
  contact va dans le bucket `common_prefix(node.id, id)`, qui compte les
  chiffres HEXA communs en tête (0 à 40) et non des bits sur 160 : seuls les
  buckets 0 à 39 portent donc des contacts. Entrée
  `{id, addr, last_seen, failures, pinned}` ; un contact à `failures >= 3` est
  retiré par `tick`, sauf s'il est épinglé.
- Bucket plein : avant d'accepter un nouveau venu, on sonde le plus ancien
  contact non épinglé (`ping`, `probing[index]` pendant la sonde) ; seule une
  absence de réponse ouvre la place, sinon le nouveau venu est abandonné.
- Pairs de la configuration : `set_configured` marque leurs adresses, le `pong`
  apprend leur id et `pinned[id] = true`. Un id épinglé entre toujours, même
  dans un bucket plein, et n'est jamais retiré par `tick` — c'est ce qui évite
  que le groupe se scinde en deux DHT disjoints. Le tick recontacte les SEULS
  pairs configurés un tick sur cinq, pour les re-épingler.
- RPC asynchrones : `ping(addr)`, `find_node(addr, target)`,
  `find_value(addr, key)`, `store(addr, key, value)` avec transaction id et
  timeout (2 s, 2 essais). API à callbacks.
- `dht\put(key, value, cb)` : `find_node` itératif sur `target = key[:40]`,
  puis `store` aux k plus proches.
- `dht\get(key, cb)` : `find_value` itératif, renvoie la première valeur
  valide trouvée, sinon `nil`.
- `dht\bootstrap(peers, cb)` : `ping` de chaque pair, puis, pour ceux qui
  répondent, `find_node` sur son propre id.
- Entretien périodique (tick de 60 s) : purge des contacts en échec et
  expiration du store, `refresh` des buckets muets depuis
  `refresh_interval` (900 s) par `lookup` d'un id aléatoire de ce bucket
  (`random_id_in_bucket`), republication des valeurs locales (ttl/2),
  rebootstrap large (configuration + `peers.json`) si la table compte moins de
  `k` contacts.
- Persistance : `lib/peers.moon` écrit la table de routage dans
  `state_dir/peers.json` toutes les 30 s **si elle a changé** (même garde
  `dirty` que `store.json` : ajout, retrait, éviction ou expiration) ; une
  liste vide n'écrase pas une bonne liste.
- Toute réponse doit être authentifiée (déjà garanti par la trame) et
  provenir de l'adresse du nœud interrogé (transaction id associé).
- Multiplexeur `dht.new_mux` : **un socket par famille en usage** (une seule
  famille — toutes les configurations historiques — donne toujours exactement
  un socket, l'invariant documenté reste vrai). Le format filaire ne porte
  aucun identifiant de groupe : le dispatch d'un socket n'essaie que les nœuds
  de sa famille, chaque session à la mauvaise PSK échouant sur le MAC sans
  effet de bord. À deux familles sur le même port, le socket `AF_INET6` est
  créé en `IPV6_V6ONLY` (§12). `mux.add(node_opts)` prend un `family`
  (défaut `inet6`) ; `mux.handle` reste le handle de la première famille
  (compatibilité).

## 15. resolver.moon

`resolver.handle(query) -> réponse DNS | nil` :

1. `dns.parse_query` ; ne traiter que les classes `IN`.
2. Refuser tout nom qui n'est pas dans la zone locale (`name == zone` ou
   `name` finissant par `.<zone>`) — SERVFAIL, sauf l'apex qui est traité
   ci-dessous.
3. Ramener le nom demandé à sa forme **relative** : `peron.x` → `peron`.
   Cette forme est la clé DHT (§3) et le nom stocké dans les valeurs (§8).
   L'apex `zone` seul n'a pas de forme relative et vaut `NXDOMAIN`.
4. Chercher dans le store local (cache des valeurs DHT).
5. Si absent, `dht\get` avec timeout global (~2 s), puis mettre en cache
   (entrée `rrset` ou `set`).
6. Sélectionner les enregistrements du type demandé ; renvoyer `NODATA` si
   le nom existe mais pas le type, `NXDOMAIN` sinon.
7. Construire la réponse : le **nom de réponse est réécrit dans la zone
   locale**, `relative .. "." .. zone` — c'est-à-dire le nom demandé, tel que
   la zone locale le voit. PTR et SRV, stockés en forme structurée (§8),
   sont encodés ici sur la cible réécrite : PTR →
   `dns.encode_name(target .. "." .. zone)`, SRV →
   `u16(priority) .. u16(weight) .. u16(port) .. dns.encode_name(target .. "." .. zone)`.
   Les autres types reprennent `hex_decode(rdata)`.
8. Pour les `set`, agréger toutes les entrées non expirées, sans doublon :
   un couple (type, rdata encodé) présent dans plusieurs entrées n'est renvoyé
   qu'une fois, avec le TTL restant le plus grand (RFC 2181 §5).

`handle_async(data, cb)` suit le même chemin, mais **interroge le DHT en
premier** dès qu'un `dht` est fourni : le store persistant n'est qu'un repli.
`dht\get` sert son propre stockage local tant que la valeur est vivante, et
déclenche un lookup réseau au-delà. Sans cet ordre, `age` et les listes PTR
resteraient figés jusqu'à l'expiration de l'entrée en cache. Sans `dht`
(tests, `handle` synchrone), le store seul est utilisé.

### Délai global de résolution

Le lookup DHT est borné par un timer de 10 s, avec des requêtes de 2 s et
deux essais : il peut durer ~8-10 s quand un pair est injoignable, bien
au-delà du délai des clients (glibc 5 s, kdig 3 s). Le resolver arme donc un
délai global, `opts.timeout` secondes (2 par défaut), **uniquement si un
`loop` lui est fourni** (`dhtdns.moon` passe le sien ; les tests et
`handle` synchrone n'en ont pas et gardent le comportement sans délai).

Premier arrivé gagne :

- le DHT répond avant le délai → réponse normale, le timer est annulé
  (`loop\cancel_timer`) ;
- le délai atteint avant la réponse DHT → repli sur `store.get` si la valeur
  est encore vivante (réponse `NOERROR`), sinon **`SERVFAIL`** (RCODE 2) :
  le client passe au serveur suivant sans attendre. `NXDOMAIN` (RCODE 3) n'est
  renvoyé que lorsque le lookup a effectivement conclu à l'absence ;
- le résultat DHT tardif est ignoré pour cette requête, mais la valeur reste
  mise en cache : elle servira aux requêtes suivantes.

### TTL restant

Le TTL d'une réponse est le TTL restant, pas le TTL nominal :
`max(0, min(record.ttl, expire - now))`, où `expire = ts + ttl` de l'`rrset`
ou de l'entrée de `set` (RFC 1035 §2.3 : un TTL servi depuis un cache
décroît avec le temps).

### TXT `age` (RFC 6763 §6)

Pour un enregistrement `TXT` (type 16) appartenant à un `rrset` dont le nom
**relatif** se termine par `._dhtdns._udp`, le resolver ajoute à la fin du rdata
une chaîne de caractères supplémentaire `age=<N>` (octet de longueur puis
texte), avec `N = max(0, now - ts)` en secondes, `ts` étant l'horodatage de
la dernière publication vue par le nœud interrogé. Aucun autre TXT n'est
touché. La clé `age` n'est pas capitalisée : RFC 6763 §6 ne normalise que
le nommage des clés connues, et une clé supplémentaire reste libre. La casse
est Significant, comme pour `v` et `id`.

## 16. config.moon

Charge le TOML, applique les valeurs par défaut, valide :

```toml
[node]
name = "peron"                 # défaut : hostname système
state_dir = "/var/lib/dhtdns"
id_file = "/var/lib/dhtdns/node.id"
if_name = "tun0"
listen = "::"
port = 5354
address_family = "inet6"       # "inet6" (défaut) | "inet"
# address = "200:..."         # optionnel ; sinon détecté sur if_name
# address4 = "192.168.1.20"   # optionnel (inet) ; sinon découverte par
                              # socket connecté vers un peer du groupe
# socks5_udp = "127.0.0.1:1080" # optionnel ; doit être de la famille du groupe

[group]
psk_file = "/var/lib/dhtdns/psk"
# psk = "<64 hex>"            # alternative à psk_file
peers = []

[dns]
listen = "127.0.0.1"
port = 8053
zone = "y"
ttl = 300

[host]
name = "peron"                 # label simple, sans point ; FQDN = "<name>.<zone>"

[[hosts]]
name = "imprimante"            # label simple, sans point, ≠ host.name
address = "200:1234::1"        # IPv6 -> AAAA ; au moins une adresse requise
address4 = "192.168.1.20"      # IPv4 -> A

[[services]]
name = "_http._tcp"
port = 8080
target = "peron"               # défaut : host.name
txt = { path = "/" }
```

`config.load(path) -> cfg` ; `cfg.zone`, `cfg.host_fqdn`, `cfg.hosts`, etc.
Vérifier la présence d'une PSK, la validité des adresses de peers,
l'unicité des noms de services.

**Famille d'adresses par groupe.** `[node] address_family` vaut `"inet6"`
(défaut) ou `"inet"` ; `[[groups]] address_family` est optionnel et hérite de
` `[node]`. Un endpoint a une famille : les `peers` d'un groupe et sa
`socks5_udp` doivent être de la famille du groupe (erreur explicite sinon).
L'adresse locale est propre au groupe — un groupe `inet` publie un `A`, un
groupe `inet6` publie son `AAAA` — et sert à un réseau ou une machine
**purement IPv4** : le démon ouvre un socket `AF_INET`, joindre ses pairs en
IPv4, fait tourner la DHT, publie et résout (dont des `A`) et sert la zone en
DNS, sans perdre la moindre fonctionnalité IPv6 (une seule famille = un
socket, comme historiquement). Le service DNS hérite de `[node]` quand celui-ci
est explicite, sinon sa famille est déduite de `dns.listen`. L'adresse locale
IPv4 se découvre par socket connecté vers un pair configuré (§11), ou se
déclare par `[node] address4`.

### `[[groups]]` — plusieurs groupes

Un nœud peut appartenir à plusieurs groupes. La forme `[[groups]]` décrit un
groupe par entrée (`zone`, `psk` **ou** `psk_file`, `peers` facultatif) :

```toml
[[groups]]
zone = "y"
psk_file = "/var/lib/dhtdns/psk"
peers = [ "[fd00::42]:5354" ]

[[groups]]
zone = "famille"
psk_file = "/var/lib/dhtdns/psk-famille"
```

Règles, appliquées au chargement :

- les deux formes sont **exclusives** : `[group]` (`psk`, `psk_file` ou
  `peers`) et `[dns] zone` sont refusés en présence de `[[groups]]`. `[dns]`
  reste valide sans `zone` (`listen`, `port`, `ttl`) ;
- `zone` est requise et valide : des labels `[a-z0-9-]+` séparés par des points,
  sans point initial ni final, en minuscules — `.y`, `y.`, `a..b` sont
  refusés ;
- une PSK est requise par groupe : `psk` est prioritaire sur `psk_file`, dont le
  fichier doit s'ouvrir ; dans tous les cas c'est une PSK hexadécimale de
  32 octets ;
- chaque adresse de `peers` est validée comme pour `[group] peers` ;
- `[[groups]]` ne peut pas être vide ;
- deux zones ne peuvent être ni identiques ni se chevaucher (`a.y` et `y` : le
  routage DNS serait ambigu) ;
- deux groupes ne peuvent pas partager la même PSK.

Le résultat ajoute `cfg.groups`, une entrée par groupe (`zone`, `psk`,
`psk_file`, `peers`, `psk_bin`). `cfg.group`, `cfg.dns.zone`, `cfg.psk_bin` et
`cfg.host_fqdn` décrivent toujours le premier groupe : un démon qui n'utilise
que ces champs continue de fonctionner tel quel.

`host.name` doit être un **label simple**, sans point : la clé DHT porte le
nom relatif (§3), donc `"a.b"` serait ambigu — `a.b` dans la zone `x`, ou
`a` sous `b.x`. Un `host.name` explicite contenant un point est refusé au
chargement, avec un message nommant la valeur obtenue.

Quand `[host] name` est absent ou vide, le nom vient de `node.name`, lui-même
par défaut le hostname système — qui est souvent un FQDN
(`jprn.example.org`). Ce nom **par défaut** n'est pas une erreur de
configuration : il est réduit à son premier label (`jprn`). Seul le nom
*publié* est concerné : `node.name` conserve sa valeur complète.

### `[[hosts]]` — des noms pour des machines sans dhtdns

`[[hosts]]` associe un nom relatif de la zone à l'adresse d'une machine qui
**n'exécute pas dhtdns** (imprimante, NAS, enceinte…). C'est utile quand la
machine n'a pas d'adresse Yggdrasil, ou qu'on ne veut pas y installer le
démon : le membre qui déclare l'entrée publie l'enregistrement pour elle.

Règles de validation, appliquées au chargement :

- `name` est requis : un label simple, sans point, comme `host.name` (la clé
  DHT porte le nom relatif, §3) ;
- `name` doit être différent de `host.name` ;
- au moins une de `address` (IPv6) ou `address4` (IPv4) est requise ;
- `address4` est une IPv4 pointée : 4 groupes séparés par 3 points, chacun un
  entier 0-255. Formes refusées : `1.2.3`, `1.2.3.4.5`, `1..2.3`,
  `1.2.3.4.`, `a.b.c.d`.

**Propriété et durée de vie.** Un nom est un `rrset`, donc à propriétaire
unique (§8) : le premier membre vivant qui le publie le garde, et un autre
membre qui publie le même nom ne le prend pas. Le nom disparaît au plus tard
`ttl` secondes après l'arrêt du membre qui le publie. Un nom publié par un
membre qu'on éteint (portable, machine de bureau) n'est donc pas fiable : pour
un nom d'imprimante, choisir un membre toujours allumé.

## 17. dhtdns.moon — daemon et CLI

- `dhtdns.moon run --config FILE` : démarre le daemon.
  - charge la config et la PSK ;
  - charge/crée le node_id ;
  - crée le transport, le store, le DHT ;
  - publie les valeurs de `records.build` et les republie périodiquement ;
  - démarre le serveur DNS (UDP + TCP) sur `[dns]` ;
  - `dht\bootstrap()` puis boucle.

Avec plusieurs groupes (§16), le démon tient une DHT par groupe sur un socket
partagé : une trame reçue est aiguillée par essai de chaque PSK (le format
filaire est inchangé), le DNS aiguille la requête par zone, et l'état du groupe
`i > 1` est écrit dans `state_dir/groups/<zone>/`.
- `dhtdns.moon resolve NAME [TYPE] [--config FILE]` : résolution ponctuelle
  en ligne de commande (utile pour tester).
- `dhtdns.moon keygen` : affiche une PSK hex de 32 octets.
- `dhtdns.moon id [--config FILE]` : affiche le node_id.
- `-v/--verbose` : journalisation détaillée sur stderr.

## 18. Tests

Tests `busted` dans `spec/`, lançables via
`nix develop -c busted spec` (Lua 5.5 + dhtmod). Couvrir au minimum :
crypto (vecteurs RFC), toml (cas valides + erreurs), dns (parse/build),
records (DNS-SD), wire (seal/open, rejet d'un tag altéré, anti-rejeu),
store (TTL, persistance), dht (table de routage, fusion de sets). Un test
d'intégration à deux nœuds sur `127.0.0.1` doit vérifier une résolution AAAA
bout en bout.

## 19. Packaging Nix

`static.nix` : dérivation appelable par `callPackage`, exposant `bin/dhtdns`.
Construit un binaire statique musl (`zig cc -target <triplet>`) liant Lua 5.5
et `cosmo/dhtmod.c`, avec les modules précompilés listés dans `modules.list`.

`module.nix` : module NixOS `services.dhtdns` :

- options : `enable`, `package` (défaut `pkgs.dhtdns`), `nodeName`,
  `peers`, `pskFile`, `zone`, `dnsPort`, `services` (liste de services à
  publier) ;
- génère la config TOML via `pkgs.formats.toml`, en veillant à ne jamais
  écrire la PSK dans le store ;
- service systemd durci, `StateDirectory = "dhtdns"`, génération de la PSK
  au premier démarrage si absente (fichier 0600) ;
- route le domaine de routage `~<zone>` de `tun0` vers `127.0.0.1:<dnsPort>`
  via `resolvectl` (reprend le rôle de `resolved-yggdrasil-dns`) ;
- `wants`/`after` sur `yggdrasil.service`.

`flake.nix` : `packages.${system}.default` est le binaire statique zig et
`nixosModules.default = import ./module.nix`.

## 20. Intégration dans /etc/nixos

- ajouter l'entrée de flake `dhtdns = { url = "path:/home/jacques/programmes/net/dhtdns"; }` ;
- overlay : `dhtdns = inputs.dhtdns.packages.${system}.default;` ;
- importer `inputs.dhtdns.nixosModules.default` et retirer
  `./network/dns_yggdrasil.nix` (four-word-dns désactivé, remplacé) ;
- configurer `services.dhtdns` avec les peers et services voulus.

## 21. Binaire statique (packages.static)

Cible `packages.${system}.static` (x86_64-linux uniquement pour l'instant) :
un exécutable ELF **entièrement statique** (musl), sans dépendance à Nix ni à
des bibliothèques partagées au moment de l'exécution.

Principe :
- les `.moon` de `modules.list` sont **précompilés en `.lua`** à la
  construction (`moonc`), puis transformés en sources C embarquées par
  `cosmo/embed.lua` ;
- `static.nix` assemble Lua 5.5 (depuis `cosmo/third_party/lua`) et
  `cosmo/dhtmod.c` avec `zig cc -target <triplet>` ; le lanceur natif
  `cosmo/lua_dhtdns.c` expose `dhtdns.main()` ;
- Le RNG utilise `getrandom(2)` : aucune dépendance externe.

Contraintes :
- ne doit PAS embarquer OpenSSL : le remplacement Monocypher (section 4)
  rend le binaire nettement plus petit et supprime toute la chaîne OpenSSL ;
- vérifier `file`/`ldd` : le binaire doit être « statically linked » ;
- vérifier qu'il fonctionne sur une machine sans Nix : `keygen` et une
  résolution locale (deux nœuds sur `::1`) doivent passer.
- `flake.nix` : `packages.${system}.static` (uniquement si
  `system == "x86_64-linux"`), et `default` est ce binaire statique.

## 22. Découverte locale des pairs

`lib/discovery.moon` permet à un nœud de trouver ses pairs **sur le réseau
local** sans configuration de `peers`, en IPv4 comme en IPv6 — et uniquement
sur le réseau local.

### Canal

Le canal de découverte est **le socket DHT lui-même** (celui du multiplexeur,
`mux.handles[family]`) : pas de port supplémentaire, pas de format nouveau.
Les trames restent des trames PSK (§6), donc seuls les membres du groupe
peuvent les déchiffrer. Deux messages sont ajoutés au format interne (§7) :

- `{"t":"discover","id":"<40hex>"}` — émis en diffusion vers le réseau local ;
- `{"t":"discover_reply","id":"<40hex>","addr":"<endpoint>"}` — réponse
  unicast à l'émetteur de `discover`.

Le dispatcher de `lib/dht.moon` (`on_payload`) route ces deux types vers
`node.discovery_handler`, posé par `dhtdns.moon`. Un `discover` non
authentifié échoue sur le MAC (§7) et est ignoré sans effet de bord.

### Portée strictement locale

- **IPv4** : diffusion `255.255.255.255` sur le port DHT, `SO_BROADCAST` posé
  une fois par socket. Le noyau ne route jamais une adresse de diffusion
  limitée au-delà du segment.
- **IPv6** : groupe multicast **link-local** `ff02::5354`, `IPV6_JOIN_GROUP`,
  `IPV6_MULTICAST_TTL/HOPS = 1`, et une **portée** (`sin6_scope_id`) égale à
  l'index de l'interface du réseau local. Sans cette portée, `sendto` rend
  `ENOKEY` sur Linux ; `dhtmod.if_index("eth0")` (ioctl `SIOCGIFINDEX`,
  portable musl/glibc/Cosmo) la fournit.
- Le groupe IPv6 et le groupe IPv4 d'une même configuration utilisent chacun
  leur socket : la découverte suit la famille du groupe (`address_family`).

### Interface du réseau local

La découverte ne doit JAMAIS sortir sur le réseau global : c'est pourquoi
l'interface est indépendante de `[node] if_name` (souvent `tun0`, Yggdrasil).
`[node] discovery_if = "eth0"` désigne l'interface LAN (vide = chaîne vide =
non renseignée). Un groupe `inet6` dont `discovery_if` ne résout aucune
interface est **désactivé** (message en `verbose`) au lieu de faire échouer
`sendto` : mieux vaut pas de découverte IPv6 que le démon tué.

### Pairs découverts, non épinglés

Un pair appris par découverte entre dans la table de routage par
`add_contact`, **sans** `pinned` : l'épinglage reste réservé aux pairs de la
configuration (§14), afin que le groupe ne tienne pas debout uniquement grâce
à la diffusion. Les pairs issus de la découverte sont SAUVEGARDÉS dans
`peers.json` par le mécanisme existant (contacts non vides) et rejoués au
bootstrap suivant : le lien survit au redémarrage.

Anti-doublon : un LRU de 256 identifiants vus, par instance de découverte,
évite de retraiter la même annonce ; un `discover_reply` n'est accepté que si
l'adresse annoncée EST la source de la trame (anti-usurpation).

### Clé du groupe

La clé d'un groupe de découverte locale est une clé de **production**, pas une
clé de test : elle vit avec les autres dans `/var/lib/dhtdns/`
(`psk`, `psk-p`, …), propriétaire `root:dhtdns`, mode `0640`. Elle est
partagée avec les autres membres du groupe et doit donc être fournie par
l'opérateur — le module ne génère QUE la clé du groupe principal, jamais celle
d'un groupe supplémentaire, deux nœuds devant tomber d'accord sur la même.

Deux pièges, mesurés :

- **`/tmp` est volatil** : la clé y disparaît au redémarrage, et le groupe
  local ne se reforme pas. Chemin persistant obligatoire.
- **les permissions** : le démon tourne en `User = dhtdns`. Une clé en `0600
  jacques:users` (oubli d'un `keygen > fichier` en session utilisateur) est
  illisible, et le service boucle sur `config: impossible d'ouvrir psk_file:
  Permission denied`. `dhtdns-key.service` sécurise désormais chaque
  `psk_file` déclaré (`chown root:dhtdns`, `chmod 0640`) et signale ceux qui
  manquent au lieu de les inventer.

### Choix de la zone

Une zone d'un groupe secondaire (réseau local, famille…) se nomme de
préférence par **une lettre**, comme `y` : un label court, non réservé, sans
rapport avec un TLD standard. `local` est à ÉVITER : c'est le domaine
spécial de mDNS/Bonjour (RFC 6762), donc un nom de conflit certain avec la
résolution locale du système, et une confusion garantie pour l'utilisateur.

### Paramètres

```toml
[node]
discovery = true           # découverte locale (défaut : true)
discovery_interval = 60    # secondes entre deux diffusions
discovery_if = "eth0"      # interface du réseau local (vide = non renseignée)
```

`discovery = false` désactive la découverte pour tous les groupes du nœud.

### Options de socket exposées par `dhtmod`

`set_broadcast`, `join_multicast4`, `join_multicast6`, `set_multicast_ttl`,
`set_multicast_if`, `if_index`, toutes reflétées dans `lib/transport.moon`
(`loop\enable_broadcast`, `loop\join_multicast4/6`,
`loop\set_multicast_ttl/if`, `loop.if_index`). Les options multicast sont
idempotentes **par socket** : plusieurs groupes partageant le handle d'une
famille ne rejouent pas la jointure (`EADDRINUSE` sinon) — une garde par
descripteur dans `lib/discovery.moon`.
