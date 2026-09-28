# dhtdns — directives pour les agents de code

Service DNS pair-à-pair sur Yggdrasil. DHT Kademlia, PSK de groupe, zone
`.y`. Code en **MoonScript** (compilé par `moonc`), unifié sur **Lua 5.4 +
dhtmod** (`.#default` = `.#static`, `.#static-aarch64`, `.#static-armv7` et
`.#cosmo`). Ce fichier contient des règles impératives, actionnables et
vérifiables : n'écris aucune règle sans preuve dans le dépôt.

## Projet

- Travailler dans `/home/jacques/programmes/net/dhtdns`.
- Garder le périmètre : ne modifier que les fichiers nécessaires à la demande
  en cours.
- Compiler avec `moonc`, viser le backend `dhtmod` sous Lua 5.4 (`.#default`,
  `.#static`, `.#static-aarch64`, `.#static-armv7`, `.#cosmo`). Le backend
  `ffi`/LuaJIT n'est plus utilisé par aucun build ; il ne subsiste que des
  branches mortes dans `lib/*.moon`, en cours de suppression.
- Ne pas inventer de fait : si une information n'est pas vérifiable dans le
  dépôt, ne pas coder et le signaler.

## Pièges MoonScript

Règles absolues :

- **Jamais écrire le mot-clé `end`** : c'est une erreur de syntaxe. MoonScript
  délimite ses blocs uniquement par l'indentation.
- **Ne jamais changer l'indentation d'une ligne** sans qu'un `if` / `for` /
  `while` / `->` / `=>` juste au-dessus l'ouvre.
- **Ne jamais couper une table implicite sur deux niveaux d'indentation** :

  ```
  f a: 1,
    b: 2
  ```

  compile en `f({a=1}, {b=2})` — deux arguments, au lieu d'un seul. Écrire une
  table explicite `{ ... }` sur une seule indentation. Un tel découpage fait
  perdre silencieusement des champs d'un appel `records.build` : `origin`,
  `ttl`, `services`.
- **Parenthéser les appels à littéraux de chaîne** : `f "x", "y"` ne passe
  qu'UN argument ; écrire `f("x", "y")`.
- **Toujours compiler réellement (`moonc -p FILE`) avant de conclure** qu'un
  fichier est bon : une erreur de syntaxe MoonScript ne se voit qu'à la
  compilation/exécution, pas à la relecture.

## Deux backends natifs

- `lib/*.moon` choisissent au chargement `ffi` (backend historique LuaJIT,
  plus utilisé par aucun build) ou le module C `dhtmod` (Lua 5.4 : `.#default`
  et builds statiques zig / APE Cosmo).
- Ajouter toute primitive native nouvelle dans le backend `dhtmod` sous le
  même nom que la primitive ffi équivalente.
- Ne pas utiliser `jit.*` : indisponible sous Cosmo.
- `lib/socks5udp.moon` reste en **pur Lua** (ni FFI ni primitive native) : il
  est partagé par les deux backends. Son formatage d'adresse reste la forme
  canonique RFC 5952 (identique à `inet_ntop`) : la DHT compare les adresses
  en texte.

## Crypto

- BLAKE2b + XChaCha20-Poly1305 : Monocypher côté ffi (backend historique),
  `cosmo/dhtmod.c` côté Lua 5.4 (Lua 5.4 : `.#default`, static zig et Cosmo).
- Garder le format filaire **byte-compatible** : ne pas changer le nonce
  (24 octets), l'`ad`, ni les primitives sans mettre à jour le KAT dans
  `--selftest`.

## Tests

- Garder `busted spec` vert : **121 tests** après toute modification. La
  suite tourne sous **Lua 5.4 + dhtmod** via `nix develop -c busted spec` : le
  devShell fournit `lua5_4.withPackages { busted, moonscript, luafilesystem }`,
  `dhtmod.so` (`packages.<sys>.dhtmod-lua`) est sur `LUA_CPATH`, et
  `cosmo/bit.lua` sert de module `bit` (natif sous LuaJIT, absent de Lua 5.4).
  `require "ffi"` y échoue volontairement : `lib/*.moon` charge donc le
  backend `dhtmod`.
- Couche Cosmo : `nix build .#cosmo` (build pur), puis `--selftest`
  (**17/17**), puis `cosmo/two-nodes.sh` (**PASS**).
- Couche statique Lua 5.4/dhtmod : `nix build .#static` puis `--selftest`
  (**17/17**), puis `cosmo/two-nodes.sh <out>/bin/dhtdns` (**PASS**).
  `.#static-aarch64` et `.#static-armv7` passent le même `--selftest` via
  `qemu-aarch64` et `qemu-arm` (`nix-shell -p qemu`).
- Ne jamais annoncer un succès sans avoir exécuté la commande et vérifié sa
  sortie.

## Liste de modules embarqués

- La liste `nom=chemin` des modules embarqués est unique : `modules.list` à la
  racine, lue par `cosmo/build.sh`, `cosmo/build-aarch64.sh` et `static.nix`.
  Ne pas la dupliquer dans ces trois fichiers. Les chemins sont relatifs à la
  racine et les `.moon` sont précompilés par `cosmo/embed.lua` (variable
  `MOONC`).

## Build Cosmo

- Garder le build pur et hors ligne depuis `cosmocc-4.0.2.zip` (fixed-output).
- Ne pas réintroduire de dépendance à `/opt/cosmo` ni l'option `--impure`.
- Après toute modification des sources dhtdns, exécuter
  `nix flake update dhtdns` dans `/etc/nixos` : l'input `path:` est épinglé par
  `narHash`, et sans repin l'ancien paquet est réutilisé silencieusement.

## Builds statiques (zig cc)

- `static.nix` construit le même binaire que l'APE Cosmo — Lua 5.4 +
  `cosmo/dhtmod.c` + `cosmo/lua_dhtdns.c` + sources embarquées — avec
  `zig cc -target <triplet>` : aucune dépendance à LuaJIT, Monocypher,
  `pkgsCross` ni `pkgsStatic`, donc aucune dérivation `gcc`/`binutils`/`musl`
  croisée à construire.
- Triplets : `x86_64-linux-musl` (`.#static`), `aarch64-linux-musl`
  (`.#static-aarch64`), `arm-linux-musleabihf` avec `-mcpu=cortex_a15`
  (`.#static-armv7`, réglage OpenWrt ipq806x). `zigTarget`/`zigCpu` sont les
  paramètres de `static.nix`.
- `lua.a` est assemblé depuis `cosmo/third_party/lua` (mêmes fichiers que
  `cosmo/build-lua.sh`) par `zig ar`. Les outils hôte (interpréteur
  `pkgs.lua5_4` et `moonc` de `pkgs.lua5_4.pkgs.moonscript`) ne servent qu'au
  build, jamais liés.
- Mesuré (builds de cette étape) : x86_64 3 122 560 o, aarch64 3 253 096 o,
  armv7 2 846 860 o, chacun `--selftest` 17/17.

## APE et systemd

- Un APE ne s'exécute pas via `execve` direct par systemd sans `binfmt_misc`.
- `bin/dhtdns` est un wrapper qui passe par le loader Cosmo : ne pas le
  remplacer par un lien direct vers `dhtdns.com`.
- L'APE fat ne s'exécute pas depuis un store en lecture seule (auto-réécriture)
  : le copier hors du store, ou utiliser le loader.

## Lanceur LuaJIT (`launcher.c`, en cours de suppression)

- `.#default` n'est plus bâti sur `launcher.c` : le paquet historique
  LuaJIT/Monocypher a été supprimé, le fichier n'est plus référencé par aucun
  build et sera retiré au nettoyage suivant.
- Les builds Lua 5.4/dhtmod (`.#default`/`static*`, `cosmo`) passent par
  `cosmo/lua_dhtdns.c` : `dhtmod` mappe les littéraux IPv4 sur un socket
  `AF_INET6`, et leur `--selftest` binde et échange bien via `127.0.0.1`.

## Module NixOS

- Option `services.dhtdns.variant` : `cosmo` par défaut, `static` = musl.
- `package` est prioritaire sur `variant`.
- `variant = "static"` cible `pkgs.dhtdns-static` ; `pkgs.dhtdns` pointe
  désormais sur le même binaire statique (défaut du flake).

## Hors périmètre

- Ne pas toucher à `/opt/cosmo` (lecture seule).
- Ne pas committer la PSK ni `node.id`.
- Ne pas élargir un commit à du travail non lié.

## Commandes utiles

- `moonc -p` — précompiler un `.moon` vers stdout.
- `nix develop -c busted spec` — suite de tests Lua 5.4 + dhtmod (121).
- `nix build .#default` — binaire statique musl de l'architecture hôte
  (= `.#static` sur x86_64-linux), Lua 5.4 + dhtmod.
- `nix build .#cosmo` — APE x86_64 (build pur).
- `nix build .#static` — binaire statique musl x86_64 (Lua 5.4 + dhtmod).
- `nix build .#static-aarch64` — binaire statique musl aarch64 (Lua 5.4 +
  dhtmod ; sortie définie seulement sur `x86_64-linux`, cf. `flake.nix`).
- `nix build .#static-armv7` — binaire statique musl ARMv7 hard-float (Lua
  5.4 + dhtmod) via `zig cc` (sortie définie seulement sur `x86_64-linux`).
- `cosmo/build.sh` — construire `dhtdns.com` hors Nix.
- `cosmo/two-nodes.sh` — test de bout en bout à deux nœuds.
- `nix flake update dhtdns` — (exécuter dans `/etc/nixos`) repinner l'input
  après modification des sources.
