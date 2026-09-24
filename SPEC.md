# dhtdns — spécification

Service DNS décentralisé pair-à-pair sur le réseau Yggdrasil, écrit en
MoonScript / LuaJIT / FFI. Une DHT (Kademlia) stocke les enregistrements
publiés par les membres ; une PSK partagée authentifie et chiffre tous les
échanges, réservant l'accès aux clients autorisés. Le service fournit
principalement des réponses `AAAA` (chaque membre déclare son nom d'hôte →
son adresse IPv6 Yggdrasil) ainsi que du *service discovery* façon DNS-SD
(`SRV` / `TXT` / `PTR`).

Objectif final : remplacer `four-word-dns` pour la résolution des noms du
réseau Yggdrasil (zone `.y`).

## 1. Contraintes et conventions

- Langage : **MoonScript** exécuté par **LuaJIT** via `moonj` (le module `ffi`
  n'existe pas dans `moon`/`moonc` Lua 5.2 standard).
- Aucun bloc délimité par `end` : MoonScript n'utilise que l'indentation.
  Ne jamais changer l'indentation d'une ligne sans qu'un `if`/`for`/`while`/
  `->`/`=>` l'ouvre juste au-dessus.
- Une branche réduite à `nil` s'écrit `nil` sur sa propre ligne indentée,
  jamais un corps vide.
- Toujours parenthéser les chaînes de conditions ambiguës, ex.
  `a\match "x" or b\match "y"` → `(a\match "x") or (b\match "y")`.
- Toute erreur de syntaxe ne se voit qu'à la compilation/exécution : après
  toute modification, exécuter réellement `moonj` (ou `moonc`) sur le fichier
  modifié avant de conclure.
- Commentaires concis en français, uniquement là où ils apportent une
  information non évidente.
- Bibliothèques disponibles : `ffi` (LuaJIT), `dkjson` (JSON), `lfs`.
  Pas de `luasocket`, pas de `copas`, pas de parseur TOML externe.
- Tous les modules vivent sous `lib/` et sont chargés par `require "lib.xxx"`.
  Le point d'entrée `dhtdns.moon` ajuste `package.moonpath` avec le
  répertoire réel du script (cf. `four-word-networking/moonscript/dns_server.moon`).

## 2. Arborescence

```
dhtdns/
  dhtdns.moon            # CLI + daemon
  config.example.toml
  lib/
    crypto.moon          # SHA-256, HMAC-SHA256, HKDF, flux, aléa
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
  default.nix            # dérivation Nix
  module.nix             # module NixOS services.dhtdns
  flake.nix              # packages.default + nixosModules.default
  README.md
```

## 3. Conventions de données

- **node_id** : 20 octets (160 bits) représentés en hexadécimal minuscule
  (40 caractères). Persistant dans `id_file` (généré aléatoirement au premier
  démarrage).
- **key DHT** : `SHA-256` (32 octets) du nom pleinement qualifié en
  minuscules, encodé hex (64 caractères). Ex. `sha256("peron.y")`.
- **adresse** : chaîne `"[<ipv6>]:<port>"` (IPv6 toujours entre crochets).
- **psk** : 32 octets, fourni en hex (64 caractères) ou lu depuis un fichier.

## 4. crypto.moon

Implémenté en FFI vers `libcrypto` (OpenSSL 3). Le module tente de charger la
bibliothèque dans cet ordre : variable d'environnement `DHTDNS_LIBCRYPTO`,
puis `crypto`, puis `libcrypto.so.3`. Fonctions C nécessaires (toutes stables
en OpenSSL 3) :

```c
const EVP_MD *EVP_sha256(void);
unsigned char *SHA256(const unsigned char *d, size_t n, unsigned char *md);
unsigned char *HMAC(const EVP_MD *evp_md, const void *key, int key_len,
                    const unsigned char *d, size_t n,
                    unsigned char *md, unsigned int *md_len);
int RAND_bytes(unsigned char *buf, int num);
```

Interface Lua :

```
sha256(s) -> string(32)
hmac_sha256(key, msg) -> string(32)
hkdf_sha256(ikm, salt, info, length) -> string   -- Extract+Expand RFC 5869
xor_bytes(a, b) -> string                        -- longueurs égales
keystream(enc_key, nonce, length) -> string      -- blocs HMAC-SHA256(enc_key, nonce||u32be(i))
constant_time_eq(a, b) -> bool
random_bytes(n) -> string
hex_encode(bin) -> string
hex_decode(hex) -> string
```

Vecteurs de test obligatoires (RFC) : SHA-256("abc") =
`ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad` ;
HMAC-SHA256 clé "key", msg "The quick brown fox jumps over the lazy dog" =
`f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8`.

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
5  : nonce aléatoire         (12 octets)
17 : ciphertext              (N octets)
17+N : tag                   (16 octets)
```

Dérivation des clés (RFC 5869 via `hkdf_sha256`) :
`enc_key = HKDF(psk, salt="DDNS", info="dhtdns/v1/enc", 32)` ;
`mac_key = HKDF(psk, salt="DDNS", info="dhtdns/v1/mac", 32)`.

Chiffrement : `ciphertext = plaintext XOR keystream(enc_key, nonce, #plaintext)`.
Tag : `HMAC-SHA256(mac_key, magic||version||nonce||ciphertext)[1..16]`.
Le déchiffrement vérifie le tag en temps constant avant toute utilisation.
Anti-rejeu : le payload JSON contient `ts` (secondes Unix) ; rejeter si
`|now - ts| > 300`, et mémoriser les nonces vus (LRU de 4096).

Interface :

```
session = wire.new_session(psk_bin)
session\seal(payload_table) -> frame_binary
session\open(frame_binary) -> payload_table, nil   -- ou nil, "raison"
```

Le payload JSON est produit/consommé par `dkjson`.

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

`value` est un objet JSON avec un champ `kind` :

- `kind = "rrset"` (propriétaire unique) :
  ```json
  {"kind":"rrset","name":"peron.y","origin":"<node_id>","seq":1,
   "ts":123456,"ttl":300,
   "records":[{"type":28,"ttl":300,"rdata":"<hex>"},
              {"type":33,"ttl":300,"rdata":"<hex>"}]}
  ```
  Remplacement : n'accepter une nouvelle valeur que si `seq` supérieur, ou
  même `origin` avec `ts` plus récent.
- `kind = "set"` (multi-publiants, ex. PTR DNS-SD) :
  ```json
  {"kind":"set","name":"_http._tcp.y",
   "entries":{"<node_id>":{"records":[...],"ts":123456,"ttl":300}}}
  ```
  Fusion : union des entrées ; une entrée expirée (`ts + ttl < now`) est
  retirée. Publication en lecture-modification-écriture (find_value → fusion
  → store).

`rdata` est le contenu binaire DNS encodé en hex :
- AAAA : 16 octets ;
- SRV : priorité(2) poids(2) port(2) + nom cible encodé wire ;
- TXT : une ou plusieurs chaînes précédées de leur longueur ;
- PTR : nom cible encodé wire.

## 9. records.moon — publication DNS-SD

`records.build(opts) -> { key -> value }`, où
`opts = { host, zone, address, origin, ttl, services }` construit toutes les
valeurs à publier :

- `AAAA` à `<host>.<zone>` (`rrset`) — adresse IPv6 Yggdrasil locale.
- Pour chaque service `_svc._tcp` (instance par défaut = `host`) :
  - PTR `_svc._tcp.<zone>` → `<instance>._svc._tcp.<zone>` (`set`) ;
  - SRV `<instance>._svc._tcp.<zone>` → cible `<target>.<zone>`:`port` (`rrset`) ;
  - TXT `<instance>._svc._tcp.<zone>` → paires `clé=valeur` (`rrset`) ;
  - PTR `_services._dns-sd._udp.<zone>` → `_svc._tcp.<zone>` (`set`).

Fonctions utilitaires : `encode_name`, `encode_txt`, `encode_srv`,
`encode_aaaa`, et la fusion `merge_set(old, new, now)`.

## 10. dns.moon — format DNS

```
parse_query(data) -> {id, flags, questions={{name,type,class}}} | nil, err
build_response(query, answers, rcode) -> binary
decode_name(data, offset) -> name, new_offset   -- gère les pointeurs 0xC0
encode_name(name) -> binary
```

Types gérés : `A`(1), `AAAA`(28), `SRV`(33), `TXT`(16), `PTR`(12).
`build_response` reprend l'ID et la question, pose `QR=1`, `RA=1`, et ajoute
les réponses fournies. TTL par défaut = config. Tests : requête AAAA simple,
requête avec pointeur de compression, réponse multi-réponses, nom inconnu.

## 11. net.moon

`own_yggdrasil_ipv6(if_name) -> ipv6 | nil` : lit `/proc/net/if_inet6`, garde
la ligne dont le nom d'interface == `if_name` (défaut `tun0`) et la portée
globale (`scope == 00`). Utilisé si `[node] address` n'est pas fourni.

## 12. transport.moon — boucle d'événements

Socket UDP IPv6 non bloquante via FFI (`socket`, `bind`, `recvfrom`, `sendto`,
`fcntl`, `setsockopt`) ; boucle `poll(2)` FFI.

```
loop = transport.new_loop()
loop\add_udp(addr, port, on_datagram) -> handle   -- bind + enregistrement
loop\sendto(handle, data, addr)                    -- addr "[ipv6]:port"
loop\add_timer(delay_s, callback) -> timer_id
loop\cancel_timer(timer_id)
loop\add_fd(fd, events, callback)                  -- pour le DNS TCP
loop\run()                                         -- boucle infinie
loop\stop()
```

`poll` est appelé avec un timeout = temps jusqu'au prochain timer (0 si
échéance passée, -1 si aucun timer). Les datagrammes reçus sont décodés et
transmis à `on_datagram(data, src_addr)`.

## 13. store.moon

`store = store.new(path)` ; `store\get(key) -> value|nil` (retire les entrées
expirées) ; `store\put(key, value)` ; `store\delete(key)` ;
`store\all() -> {key->value}` ; `store\save()` / `store\load()` (JSON via
`dkjson`). Persistance atomique (écriture `.tmp` puis `rename`).

## 14. dht.moon — Kademlia

- Table de routage : k-buckets par distance XOR sur 160 bits, `k = 8`,
  `alpha = 3`. Entrée `{id, addr, last_seen, failures}` ; un nœud qui échoue
  `failures >= 3` fois est retiré.
- RPC asynchrones : `ping(addr)`, `find_node(addr, target)`,
  `find_value(addr, key)`, `store(addr, key, value)` avec transaction id et
  timeout (2 s, 2 essais). API à callbacks.
- `dht\put(key, value, cb)` : `find_node` itératif sur `target = key[:40]`,
  puis `store` aux k plus proches.
- `dht\get(key, cb)` : `find_value` itératif, renvoie la première valeur
  valide trouvée, sinon `nil`.
- `dht\bootstrap()` : ping des peers configurés puis `find_node` sur son
  propre id.
- Entretien périodique : refresh des buckets (60 s), republication des
  valeurs locales (ttl/2), expiration.
- Toute réponse doit être authentifiée (déjà garanti par la trame) et
  provenir de l'adresse du nœud interrogé (transaction id associé).

## 15. resolver.moon

`resolver.handle(query) -> réponse DNS | nil` :

1. `dns.parse_query` ; ne traiter que les classes `IN`.
2. Retirer le suffixe de zone (ex. `.y`) pour obtenir le nom de clé
   (le nom complet sert au calcul de `key`).
3. Chercher dans le store local (cache des valeurs DHT).
4. Si absent, `dht\get` avec timeout global (~2 s), puis mettre en cache
   (entrée `rrset` ou `set`).
5. Sélectionner les enregistrements du type demandé ; renvoyer `NODATA` si
   le nom existe mais pas le type, `NXDOMAIN` sinon.
6. Pour les `set`, agréger toutes les entrées non expirées.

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
# address = "200:..."         # optionnel ; sinon détecté sur if_name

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
name = "peron"                 # FQDN = "<name>.<zone>"

[[services]]
name = "_http._tcp"
port = 8080
target = "peron"               # défaut : host.name
txt = { path = "/" }
```

`config.load(path) -> cfg` ; `cfg.zone`, `cfg.host_fqdn`, etc. Vérifier la
présence d'une PSK, la validité des adresses de peers, l'unicité des noms de
services.

## 17. dhtdns.moon — daemon et CLI

- `dhtdns.moon run --config FILE` : démarre le daemon.
  - charge la config et la PSK ;
  - charge/crée le node_id ;
  - crée le transport, le store, le DHT ;
  - publie les valeurs de `records.build` et les republie périodiquement ;
  - démarre le serveur DNS (UDP + TCP) sur `[dns]` ;
  - `dht\bootstrap()` puis boucle.
- `dhtdns.moon resolve NAME [TYPE] [--config FILE]` : résolution ponctuelle
  en ligne de commande (utile pour tester).
- `dhtdns.moon keygen` : affiche une PSK hex de 32 octets.
- `dhtdns.moon id [--config FILE]` : affiche le node_id.
- `-v/--verbose` : journalisation détaillée sur stderr.

## 18. Tests

Tests `busted` dans `spec/`, lançables via
`luajit $(which busted)` ou `busted` du profil LuaJIT. Couvrir au minimum :
crypto (vecteurs RFC), toml (cas valides + erreurs), dns (parse/build),
records (DNS-SD), wire (seal/open, rejet d'un tag altéré, anti-rejeu),
store (TTL, persistance), dht (table de routage, fusion de sets). Un test
d'intégration à deux nœuds sur `127.0.0.1` doit vérifier une résolution AAAA
bout en bout.

## 19. Packaging Nix

`default.nix` : dérivation appelable par `callPackage`, exposant
`bin/dhtdns`. S'appuie sur `luajitPackages.moonscript` (fournit `moonj`),
`dkjson`, `lfs` et `openssl` (pour `DHTDNS_LIBCRYPTO`). Le wrapper exporte
`DHTDNS_LIBCRYPTO=${openssl.out}/lib/libcrypto.so` et un `LUA_PATH` couvrant
les dépendances, puis exécute `moonj <src>/dhtdns.moon`.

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

`flake.nix` : `packages.${system}.default = callPackage ./default.nix {}` et
`nixosModules.default = import ./module.nix`.

## 20. Intégration dans /etc/nixos

- ajouter l'entrée de flake `dhtdns = { url = "path:/home/jacques/programmes/net/dhtdns"; }` ;
- overlay : `dhtdns = inputs.dhtdns.packages.${system}.default;` ;
- importer `inputs.dhtdns.nixosModules.default` et retirer
  `./network/dns_yggdrasil.nix` (four-word-dns désactivé, remplacé) ;
- configurer `services.dhtdns` avec les peers et services voulus.
