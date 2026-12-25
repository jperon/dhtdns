# dhtdns

`dhtdns` est un service DNS pair-à-pair pour le réseau Yggdrasil. Les nœuds
échangent leurs enregistrements dans une DHT Kademlia et publient des adresses
`AAAA`, ainsi que des services DNS-SD (`SRV`, `TXT`, `PTR`).

La zone servie (`zone`, `y` par défaut) est un **choix local de chaque
membre** : elle n'entre pas dans la clé DHT. Deux membres de zones différentes
se résolvent donc mutuellement — le nœud en zone `x` interroge `tb.x`, et le
nœud en zone `y` interroge `ta.y`, alors que les deux nœuds ont publié le
même couple nom/adresse. Le format de publication est incompatible avec les
versions antérieures : tous les membres d'un groupe doivent être mis à jour
ensemble.

## Fonctionnement en bref

Un démon publie périodiquement le nom de son hôte et ses services, tient à jour
un magasin local avec expiration, et répond aux requêtes DNS reçues sur le
socket configuré. La résolution d'un nom interroge la DHT par l'intermédiaire
des pairs connus, puis met le résultat en cache. Les nœuds d'un même groupe
partagent une clé secrète commune, qui protège les échanges sur le réseau.

## Installation

### NixOS

Le flake fournit un module NixOS et un overlay qui publie chaque variante dans
`pkgs.dhtdns*`. Exemple :

```nix
{
  inputs.dhtdns.url = "github:exemple/dhtdns";
  # ...
  nixosConfigurations.serveuse = nixpkgs.lib.nixosSystem {
    modules = [
      inputs.dhtdns.nixosModules.default
      ({ ... }: {
        services.dhtdns = {
          enable = true;
          nodeName = "ma-machine";
          ifName = "tun0";
          peers = [ "[fd00::42]:5354" ];
          services = [ { name = "_http._tcp"; port = 8080; } ];
          # Groupes supplémentaires : une zone et une PSK par groupe. Le
          # groupe principal reste décrit par `zone` / `pskFile` / `peers`.
          extraGroups = [
            {
              zone = "famille";
              pskFile = "/var/lib/dhtdns/psk-famille";
              peers = [ "[fd00::43]:5354" ];
            }
          ];
        };
      })
    ];
  };
}
```

Le module écrit le fichier de configuration, crée l'utilisateur système
`dhtdns`, et lance le démon après `network-online.target`. Une unité
complémentaire fait pointer la zone `~y` vers le démon sur l'interface
Yggdrasil ; elle est liée au cycle de vie de `yggdrasil.service`.

L'option `variant` choisit l'implémentation lancée par le service :

- `"cosmo"` (valeur par défaut) : APE Cosmopolitan x86_64 auto-contenu, paquet
  `pkgs.dhtdns-cosmo`.
- `"static"` : binaire musl statique, paquet `pkgs.dhtdns-static`.

L'option `package` est prioritaire sur `variant`. Si l'overlay du flake n'est
pas appliqué, le module retombe automatiquement sur `pkgs.dhtdns`.

La clé de groupe est générée automatiquement dans `/var/lib/dhtdns/psk` si le
fichier est absent ou vide.

Options principales :

| Option | Défaut | Rôle |
| --- | --- | --- |
| `enable` | `false` | Active le service. |
| `variant` | `"cosmo"` | Implémentation lancée : `"cosmo"` ou `"static"`. |
| `package` | selon `variant` | Paquet utilisé ; prioritaire sur `variant`. |
| `nodeName` | `networking.hostName` | Nom du nœud. |
| `hostName` | `nodeName` | Nom d'hôte publié ; le FQDN vaut `hostName.zone`. |
| `ifName` | `"tun0"` | Interface Yggdrasil utilisée. |
| `listen` | `"::"` | Adresse d'écoute du nœud. |
| `port` | `5354` | Port UDP du nœud. |
| `peers` | `[ ]` | Pairs contactés au démarrage, au format `"[adresse]:port"`. |
| `pskFile` | `/var/lib/dhtdns/psk` | Fichier contenant la clé de groupe. |
| `zone` | `"y"` | Zone DNS servie localement : choix de ce membre. |
| `ttl` | `300` | Durée de vie des enregistrements, en secondes. |
| `dnsListen` | `"::1"` | Adresse d'écoute du résolveur DNS. |
| `dnsPort` | `8053` | Port du résolveur DNS. |
| `services` | `[ ]` | Services publiés : `name`, `port`, et au choix `target`, `instance`, `txt`. |
| `openFirewall` | `false` | Ouvre les deux ports UDP dans le pare-feu. |

### Hors NixOS

Le paquet par défaut (`nix build`) est un binaire statique musl de
l'architecture hôte : Lua 5.5 + dhtmod, sans dépendance dynamique.

```console
$ nix build
$ ./result/bin/dhtdns keygen
```

Sur x86_64-linux, `nix build .#static` produit le même binaire explicitement :

```console
$ nix build .#static
$ ./result/bin/dhtdns keygen
```

Dans les deux cas, l'exécutable est `./result/bin/dhtdns`. Il reste à écrire un
fichier de configuration (voir la section suivante) et à lancer le démon.

### Windows

Sous Windows, dhtdns tourne comme un APE Cosmopolitan : un seul exécutable,
sans dépendance. Le démon est installé comme un vrai service Windows grâce à
**WinSW** ([winsw/winsw](https://github.com/winsw/winsw)), le wrapper qui le
lance sous le Gestionnaire de services.

Deux prérequis : Yggdrasil installé et actif (le service `Yggdrasil` doit
exposer une adresse en `200::/7`), et une invite PowerShell ouverte en
administrateur.

L'APE et le wrapper se construisent sur une machine Nix, chacun avec son propre
lien de sortie : deux `nix build` successifs écraseraient le lien `result`.

```console
$ nix build .#cosmo --out-link result-cosmo
$ nix build .#winsw --out-link result-winsw
```

`result-winsw/bin/winsw.exe` est le WinSW 2.12.0 x64 autonome, au sha256
`05b82d46ad331cc16bdc00de5c6332c1ef818df8ceefcd49c726553209b3a0da`. Il faut
ensuite copier sur la machine Windows **trois** fichiers :

| Sur la machine Nix | Sur le poste Windows |
| --- | --- |
| `result-cosmo/bin/dhtdns.com` | `dhtdns.com` |
| `cosmo/install-windows.ps1` | `install-windows.ps1` |
| `result-winsw/bin/winsw.exe` | `winsw.exe` |

Le script cherche `dhtdns-service.exe`, puis `winsw.exe`, à côté de lui, et
l'installe dans le répertoire d'installation sous le nom
`dhtdns-service.exe`. `-WinswFile` permet de pointer un autre chemin.

Le script installe tout, en une commande :

```powershell
powershell -ExecutionPolicy Bypass -File C:\tmp\install-windows.ps1 -Name peron-win -Peers "[200:81c7:7b37:a83a:da61:ba72:d4e6:cfe7]:5354,[200:c610:61ee:5828:c9ff:9c2b:3181:e9ce]:5354" -PskFile C:\tmp\psk
```

Plusieurs pairs se passent séparés par des virgules dans une seule chaîne :
`powershell -File` ne transmet pas de tableau. `-InstallDir` accepte un
chemin contenant des espaces, par exemple `-InstallDir "C:\dhtdns test"`. Les
chemins sont échappés en XML, donc un `&` passe aussi.

Sans `-PskFile` ni `-Psk`, le script réutilise la clé de groupe déjà présente
dans le répertoire d'installation, ou en génère une et prévient qu'elle est
nouvelle : il faut alors la copier sur les autres nœuds du groupe. La clé
n'est jamais affichée. Quand le script écrit le fichier `psk`, il en restreint
les permissions à SYSTEM et aux administrateurs. Un `config.toml` existant est
conservé tel quel, sauf `-Force`.

Voici ce que le script installe :

- le service Windows `dhtdns` : démarrage automatique **retardé**, dépend du
  service `Yggdrasil`, relance 5 s après un échec, compteur d'échecs remis à
  zéro toutes les heures ;
- une règle de pare-feu ouvrant l'UDP 5354 en entrée ;
- une règle NRPT pointant la zone `.y` vers `127.0.0.1` ;
- le résolveur DNS local, à l'écoute sur `127.0.0.1:53`.

Le port 53, et non 8053 : le client DNS de Windows (NRPT) n'interroge que le
port 53.

L'adresse Yggdrasil est écrite explicitement dans `config.toml`. La détection
automatique n'existe que sous Linux : elle lit `/proc/net/if_inet6`, absent sous
Windows. Le script la récupère avec `Get-NetIPAddress` et échoue clairement si
aucune adresse en `200::/7` n'est trouvée.

Le service est écrit par WinSW dans `C:\dhtdns\dhtdns-service.xml`, à côté du
wrapper `dhtdns-service.exe` — WinSW exige que le XML porte exactement le nom
du binaire sans extension. Tous les chemins y dérivent de `-InstallDir`.

Exploitation :

```powershell
Get-Service dhtdns
C:\dhtdns\dhtdns-service.exe status
C:\dhtdns\dhtdns-service.exe restart
C:\dhtdns\dhtdns-service.exe stop
C:\dhtdns\dhtdns-service.exe start
```

Les journaux ne sont plus à côté du binaire : WinSW les écrit dans
`C:\dhtdns\logs`, préfixés par le nom du wrapper.

| Fichier | Contenu |
| --- | --- |
| `logs\dhtdns-service.out.log` | Sortie standard du démon |
| `logs\dhtdns-service.err.log` | Sortie d'erreur du démon |
| `logs\dhtdns-service.wrapper.log` | Journal du wrapper WinSW |

Les journaux sont tournés par taille (`sizeThreshold` 10240, `keepFiles` 5).

#### Migration depuis la tâche planifiée

Les versions antérieures installaient une tâche planifiée `dhtdns` qui
lançait `run.cmd`, lequel relançait le démon toutes les 5 s. Les deux
mécanismes se disputeraient le port 5354. À l'installation, le script arrête
et supprime cette tâche, et le dit. `run.cmd` n'est plus exécuté par rien :
le script ne le supprime pas, il signale son chemin et laisse la décision à
l'utilisateur.

Pour retirer l'installation :

```powershell
powershell -ExecutionPolicy Bypass -File install-windows.ps1 -Uninstall
```

`-Uninstall` désenregistre le service, supprime la tâche planifiée `dhtdns`
s'il en reste une, la règle de pare-feu et la règle NRPT. Le répertoire
d'installation n'est pas supprimé : la clé de groupe et `node.id` y restent.

### Android

La cible `nix build .#static-aarch64` croise depuis `x86_64-linux` un binaire
statique musl aarch64 ; la sortie n'est définie que sur ce système (cf.
`flake.nix`).

Sous Android, dhtdns tourne dans l'application
`~/programmes/android/yggdrasil-ng-android`, qui l'empaquette sous le nom
`libdhtdns.so` et écrit le `config.toml` à chaque démarrage. L'application y
passe `node.address` explicitement : la lecture de `/proc/net/if_inet6` est
interdite aux applications. En mode proxy SOCKS, elle écrit aussi
`socks5_udp` (voir plus bas) et fixe `listen = "::1"`.

## Configuration

Hors du module NixOS, la configuration est un fichier TOML. Copiez
`config.example.toml` et adaptez-le :

```toml
# Identité locale et interface Yggdrasil
[node]
name = "ma-machine"              # défaut : nom d'hôte système
state_dir = "/var/lib/dhtdns"
id_file = "/var/lib/dhtdns/node.id"
if_name = "tun0"
listen = "::"
port = 5354
# address = "200:..."            # optionnel ; sinon détecté sur if_name

# Clé de groupe et pairs de démarrage
[group]
psk_file = "/var/lib/dhtdns/psk"
peers = [ "[fd00::42]:5354" ]

# Service DNS local
[dns]
listen = "127.0.0.1"
port = 8053
zone = "y"
ttl = 300

# Nom d'hôte publié ; label simple sans point, FQDN = "<name>.<zone>"
[host]
name = "ma-machine"

# Services DNS-SD publiés
[[services]]
name = "_http._tcp"              # libellé DNS-SD
port = 8080
target = "ma-machine"            # défaut : host.name
txt = { path = "/" }             # enregistrements TXT du service

# Noms publiés pour des machines SANS dhtdns (imprimante, NAS…)
[[hosts]]
name = "imprimante"              # label simple sans point, ≠ host.name
address = "200:1234::1"          # IPv6 -> AAAA
address4 = "192.168.1.20"        # IPv4 -> A ; au moins une adresse requise
```

Quelques précisions :

- `node.address` est facultatif. S'il est absent, l'adresse est détectée sur
  l'interface `if_name`.
- `group.psk` permet de donner la clé directement dans le fichier, comme
  alternative à `group.psk_file`.
- Une adresse IPv6 s'écrit entre crochets dans `peers` : `"[fd00::42]:5354"` ;
  une adresse IPv4 s'écrit en quad pointé, sans crochets :
  `"192.168.1.20:5354"`. Un groupe `address_family = "inet"` ne accepte que
  cette seconde forme (voir `config.example.toml`).
- Le `name` d'un service est le libellé DNS-SD tel qu'il sera publié, par
  exemple `_http._tcp` pour un enregistrement interrogeable en
  `_http._tcp.y`.
- `node.id` contient l'identifiant du nœud (40 caractères hexadécimaux). Le
  fichier est créé s'il est absent.
- Les adresses d'écoute littérales IPv4 (`dns.listen = "127.0.0.1"`) sont
  acceptées : `dhtmod` les mappe sur un socket `AF_INET6`.

### Plusieurs groupes

Un nœud peut appartenir à plusieurs groupes : chaque groupe a sa propre zone et
sa propre PSK, déclarés dans une entrée `[[groups]]` (une zone, un `psk` ou un
`psk_file`, des `peers`). Cette forme remplace `[group]` et `[dns] zone`, qui
sont exclusifs d'elle. Tous les groupes partagent le même port et le même
service DNS local, qui sert alors **toutes** les zones : une requête pour
`ma-machine.famille` comme pour `ma-machine.y`. L'état du premier groupe reste
dans `state_dir` ; celui des suivants est dans `state_dir/groups/<zone>/`.

```toml
[[groups]]
zone = "y"
psk_file = "/var/lib/dhtdns/psk"
peers = [ "[fd00::42]:5354" ]

[[groups]]
zone = "famille"
psk_file = "/var/lib/dhtdns/psk-famille"
peers = [ "[fd00::43]:5354" ]
```

Avec le module NixOS, le groupe principal reste décrit par `zone`, `pskFile` et
`peers`, et les groupes supplémentaires par `extraGroups` ; la config générée
prend alors la forme `[[groups]]`.

### Découverte locale des pairs

Un nœud peut trouver ses pairs **sur le réseau local**, sans qu'aucun pair ne
soit configuré : c'est `discovery`, activé par défaut.

```toml
[node]
discovery = true           # découverte locale (défaut : true)
discovery_interval = 60    # secondes entre deux diffusions
discovery_if = "eth0"      # interface du réseau local (vide = non renseignée)
```

Le canal de découverte est le socket DHT lui-même, avec la PSK du groupe :
seuls les membres du groupe déchiffrent les annonces. La portée reste
strictement locale :

- **IPv4** : diffusion `255.255.255.255` sur le port DHT (`SO_BROADCAST`),
  que le noyau ne route pas au-delà du segment ;
- **IPv6** : groupe multicast link-local `ff02::5354`, TTL/hop-limit 1, avec
  la portée (`scope_id`) de l'interface LAN.

`discovery_if` désigne l'interface du réseau local, distincte de `if_name`
(souvent `tun0`/Yggdrasil) : la découverte ne doit pas sortir sur le réseau
global. Un groupe `inet6` dont l'interface ne résout pas est désactivé
(message en `-v`), plutôt que de faire échouer le démon.

Les pairs découverts sont ajoutés à la table de routage **sans être
épinglés** (l'épinglage reste réservé aux pairs configurés) et sont
sauvegardés dans `peers.json`, donc la liaison survit au redémarrage. Un
`discover_reply` n'est accepté que si l'adresse annoncée est bien la source
de la trame.

Une zone de groupe secondaire se nomme de préférence par une lettre (`y`, `p`) :
`local` est à éviter, c'est le domaine spécial de mDNS (RFC 6762).

### Passerelle SOCKS5 UDP

`node.socks5_udp = "[ipv6]:port"` ou `"ipv4:port"` (validé dans
`lib/config.moon`, utilisé
dans `lib/dht.moon`) fait envoyer toute la sortie de la DHT, encapsulée au
format datagramme SOCKS5 (RFC 1928 §7), à cette passerelle locale ; la socket
DHT n'accepte alors que les datagrammes venant de cette passerelle.

Usage : Android en mode proxy SOCKS — l'application Yggdrasil fournit la
passerelle (par exemple `[::1]:5355`), et dhtdns écoute de son côté sur
`listen = "::1"`.

```toml
[node]
# socks5_udp = "[::1]:5355"
```

### Publier une machine sans dhtdns

Une section `[[hosts]]` associe un nom de la zone à l'adresse d'une machine
qui n'exécute pas dhtdns — une imprimante, un NAS. Le membre qui la déclare
publie l'enregistrement à sa place ; un `[[services]]` peut viser ce nom :

```toml
[[hosts]]
name = "imprimante"
address = "200:1234::1"          # IPv6 -> AAAA
address4 = "192.168.1.20"        # IPv4 -> A

[[services]]
name = "_ipp._tcp"
port = 631
instance = "imprimante"
target = "imprimante"
```

`name` est un label simple sans point, différent de `host.name`, et au moins
une des deux adresses est requise. `address4` s'écrit en IPv4 pointée
(`192.168.1.20`).

Deux règles à connaître :

- **Un nom, un propriétaire.** Un nom est un enregistrement à propriétaire
  unique : le premier membre vivant qui le publie le garde. Un autre membre
  qui publie le même nom ne le prend pas.
- **Le nom suit le membre qui le publie.** Il disparaît au plus tard `ttl`
  secondes après l'arrêt de ce membre. Publiez donc un nom d'imprimante
  depuis un membre toujours allumé, pas depuis un portable qu'on éteint.

Sous NixOS, l'option `services.dhtdns.hosts` prend la même forme :

```nix
services.dhtdns.hosts = [
  { name = "imprimante"; address = "200:1234::1"; address4 = "192.168.1.20"; }
];
```

### Clé de groupe (PSK)

- La clé de groupe est une chaîne de 64 caractères hexadécimaux, soit 32
  octets. `dhtdns keygen` la produit.
- Écrivez la sortie dans le fichier désigné par `psk_file`, avec des
  permissions restrictives (`0600`).
- Tous les nœuds d'un groupe doivent partager la même clé.
- Ne versionnez jamais la clé, ni le fichier `node.id`.

## Utilisation

```console
$ dhtdns keygen
$ dhtdns id --config config.toml
$ dhtdns run --config config.toml
$ dhtdns resolve alice.y AAAA --config config.toml
$ dhtdns resolve _http._tcp.y PTR --config config.toml
```

`keygen` affiche une clé de groupe. `id` affiche l'identifiant du nœud.
`run` lance le démon. `resolve` interroge la DHT pour un nom et un type
d'enregistrement, et affiche le résultat. Le résolveur accepte `A`, `AAAA`,
`PTR`, `TXT` et `SRV`.

Lister les nœuds connus reste du DNS-SD (RFC 6763) :

```console
$ kdig @::1 -p 8053 PTR _dhtdns._udp.y
$ kdig @::1 -p 8053 TXT alice._dhtdns._udp.y
$ kdig @::1 -p 8053 PTR _services._dns-sd._udp.y
```

La première requête liste les instances annoncées, donc les nœuds. La
seconde donne pour un nœud sa version (`v`), son identifiant (`id`) et son
`age` : le nombre de secondes écoulées depuis sa dernière publication. Un
nœud en ligne republie toutes les `ttl/2` secondes, donc son `age` reste
inférieur ou égal à `ttl/2`. Un nœud éteint cesse d'être republished : il
disparaît de la liste après `ttl`. La troisième requête liste les types de
services annoncés dans la zone.

Le démon :

- publie ses enregistrements dans la DHT, puis les republie à intervalle
  régulier ;
- conserve un magasin local (`state_dir/store.json`), sauvegardé
  périodiquement, avec expiration selon `ttl` ;
- conserve sa table de routage dans `state_dir/peers.json`, réécrite
  seulement lorsqu'elle change : elle est ainsi réutilisée d'un démarrage à
  l'autre ;
- répond aux requêtes DNS sur `[dns] listen` et `[dns] port` ;
- s'annonce lui-même sous `_dhtdns._udp` (nom d'hôte en instance) ;
- contacte les `peers` de la configuration au démarrage, puis les recontacte
  régulièrement ; ces pairs sont épinglés et ne sont jamais évincés de la
  table de routage.

## Cibles / paquets

| Cible | Description |
| --- | --- |
| `.#static` | Binaire statique `x86_64-linux` : Lua 5.5 + dhtmod embarqués. |
| `.#static-aarch64` | Binaire statique musl aarch64, croisé depuis `x86_64-linux` (sortie définie seulement sur ce système). |
| `.#static-armv7-kobo` | Binaire statique musl ARMv7 hard-float `-mcpu=cortex_a8` (VFPv3, pas de `SDIV`/`UDIV`) pour la Kobo Mini (Freescale i.MX50x, Cortex-A8), croisé depuis `x86_64-linux. Le flavor `.#static-armv7` (`cortex_a15`, OpenWrt ipq806x) est en `SIGILL` sur cette machine. |
| `.#cosmo` | APE x86-64 : un seul fichier exécutable sur Linux, macOS et Windows, Lua 5.5 et crypto embarquées. |
| `.#cosmo-aarch64` | APE mono-architecture pour ARM64 (Apple Silicon, ARM64 Linux). |
| `.#cosmo-fat` | APE « fat » : un unique fichier exécutable à la fois sur x86-64 et aarch64. |

```console
$ nix build .#static
$ nix build .#static-aarch64
$ nix build .#cosmo
$ nix build .#cosmo-aarch64
$ nix build .#cosmo-fat
```

Chaque paquet expose `bin/dhtdns` comme point d'entrée. Les paquets APE
installent en plus le fichier autonome (`dhtdns.com`, `dhtdns-aarch64.com`,
`dhtdns-fat.com`).

L'APE « fat » se réécrit au premier lancement : elle doit donc vivre dans un
répertoire inscriptible. Copiez le fichier hors du store Nix avant de
l'exécuter.

## Architecture

- `dhtdns.moon` : ligne de commande, publication périodique et boucle du démon.
- `lib/config.moon` : lecture du fichier TOML et valeurs par défaut.
- `lib/toml.moon` : analyseur TOML minimal.
- `lib/crypto.moon` : BLAKE2b et XChaCha20-Poly1305, via le module C `dhtmod`.
- `lib/wire.moon` : authentification, chiffrement et anti-rejeu des trames.
- `lib/dht.moon` : table de routage et RPC Kademlia.
- `lib/store.moon` : stockage local avec TTL et persistance atomique.
- `lib/records.moon` : construction et fusion des enregistrements DNS-SD.
- `lib/dns.moon` : encodage et décodage DNS.
- `lib/transport.moon` : sockets UDP et boucle `poll(2)`.
- `lib/socks5udp.moon` : encapsulation des datagrammes DHT au format SOCKS5
  (RFC 1928 §7), en pur Lua partagé par les deux backends.
- `lib/resolver.moon` : résolution locale, DHT et cache.
- `lib/net.moon` : formatage et conversion des adresses IPv6, et découverte
  de l'adresse IPv4 locale par socket connecté.
- `lib/fs.moon` : accès au système de fichiers et nom d'hôte.

## Sécurité

La clé de groupe n'est jamais placée dans le store Nix : le module utilise
`/var/lib/dhtdns/psk`. Chaque trame est protégée par XChaCha20-Poly1305, avec
une clé de session dérivée par BLAKE2b keyed. Les horodatages hors d'une fenêtre
de cinq minutes sont rejetés, de même que les nonces déjà vus. Le fichier de
clé doit rester protégé par des permissions restrictives, et la clé ne doit
être partagée qu'entre les membres du groupe.

## Limites connues

La DHT dépend de la disponibilité des pairs et de la connectivité Yggdrasil :
sans pair joignable, la résolution ne peut pas aboutir. Le format TOML supporté
est volontairement minimal. Le service ne fournit ni réplication ni signature
DNSSEC. Le mécanisme anti-rejeu est conservé en mémoire (LRU de 4096 nonces),
donc il est perdu au redémarrage. La configuration et les ports doivent être
cohérents avec les règles de pare-feu et l'interface Yggdrasil choisis.

## Licence

MIT (voir `LICENSE`). Le code tiers embarqué est aussi sous MIT :
Lua 5.5 (`cosmo/third_party/lua/`) et tinytoml
(`lib/tinytoml.LICENSE`).
