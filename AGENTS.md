# dhtdns — directives pour les agents de code

Service DNS pair-à-pair sur Yggdrasil. DHT Kademlia, PSK de groupe, zone
`.y`. Code en **MoonScript** (compilé par `moonc`), cibles LuaJIT (Nix) et
Lua 5.4 (Cosmo). Ce fichier contient des règles impératives, actionnables et
vérifiables : n'écris aucune règle sans preuve dans le dépôt.

## Projet

- Travailler dans `/home/jacques/programmes/net/dhtdns`.
- Garder le périmètre : ne modifier que les fichiers nécessaires à la demande
  en cours.
- Compiler avec `moonc`, viser LuaJIT (Nix) et Lua 5.4 (Cosmo).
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

- `lib/*.moon` choisissent au chargement `ffi` (LuaJIT) ou le module C
  `dhtmod` (Cosmo / Lua 5.4).
- Ajouter toute primitive native nouvelle **dans les deux** backends, exposée
  sous le même nom.
- Ne pas utiliser `jit.*` : indisponible sous Cosmo.
- `lib/socks5udp.moon` reste en **pur Lua** (ni FFI ni primitive native) : il
  est partagé par les deux backends. Son formatage d'adresse reste la forme
  canonique RFC 5952 (identique à `inet_ntop`) : la DHT compare les adresses
  en texte.

## Crypto

- BLAKE2b + XChaCha20-Poly1305 : Monocypher côté LuaJIT, `cosmo/dhtmod.c`
  côté Cosmo.
- Garder le format filaire **byte-compatible** : ne pas changer le nonce
  (24 octets), l'`ad`, ni les primitives sans mettre à jour le KAT dans
  `--selftest`.

## Tests

- Garder `busted spec` vert : **117 tests** après toute modification.
- Couche Cosmo : `nix build .#cosmo` (build pur), puis `--selftest`
  (**17/17**), puis `cosmo/two-nodes.sh` (**PASS**).
- Ne jamais annoncer un succès sans avoir exécuté la commande et vérifié sa
  sortie.

## Build Cosmo

- Garder le build pur et hors ligne depuis `cosmocc-4.0.2.zip` (fixed-output).
- Ne pas réintroduire de dépendance à `/opt/cosmo` ni l'option `--impure`.
- Après toute modification des sources dhtdns, exécuter
  `nix flake update dhtdns` dans `/etc/nixos` : l'input `path:` est épinglé par
  `narHash`, et sans repin l'ancien paquet est réutilisé silencieusement.

## Build statique armv7 (zig cc)

- `static-armv7` ne passe pas par `pkgsCross.armv7l-hf-multiplatform` : son
  `pkgsStatic.stdenv.cc` est absent du binaire cache et se recompile depuis
  les sources (GCC + musl) à chaque mise à jour de nixpkgs. Il utilise `zig cc`
  (`-target arm-linux-musleabihf -mcpu=cortex_a15`, réglage OpenWrt ipq806x),
  `zig` et sa musl étant en cache.
- `static.nix` accepte `zigTarget`/`zigCpu` ; LuaJIT y est rebâti depuis
  `pkgs.luajit.src` (même version) avec `HOST_CC="zig cc -target x86-linux-musl"`
  (buildvm 32 bits), et un shim `__aeabi_l2d`→`__floatdidf` est ajouté à
  `libluajit.a` (compiler-rt ne fournit que les noms EABI). L'unwind externe
  est désactivé (`-DLUAJIT_NO_UNWIND`) faute de `__gnu_unwind_frame` dans
  libunwind/zig.

## APE et systemd

- Un APE ne s'exécute pas via `execve` direct par systemd sans `binfmt_misc`.
- `bin/dhtdns` est un wrapper qui passe par le loader Cosmo : ne pas le
  remplacer par un lien direct vers `dhtdns.com`.
- L'APE fat ne s'exécute pas depuis un store en lecture seule (auto-réécriture)
  : le copier hors du store, ou utiliser le loader.

## Lanceur statique

- `launcher.c` n'accepte que des adresses d'écoute **IPv6** :
  `parse_endpoint2` appelle `inet_pton(AF_INET6)`, donc
  `dns.listen = "127.0.0.1"` échoue avec « invalid IPv6 endpoint ». Écrire
  `::1`. (Le backend Cosmo accepte l'IPv4.)

## Module NixOS

- Option `services.dhtdns.variant` : `cosmo` par défaut, `static` = musl.
- `package` est prioritaire sur `variant`.
- `variant = "static"` cible `pkgs.dhtdns-static`, pas `pkgs.dhtdns`.

## Hors périmètre

- Ne pas toucher à `/opt/cosmo` (lecture seule).
- Ne pas committer la PSK ni `node.id`.
- Ne pas élargir un commit à du travail non lié.

## Commandes utiles

- `moonc -p` — précompiler un `.moon` vers stdout.
- `busted spec` — suite de tests Lua (117).
- `nix build .#cosmo` — APE x86_64 (build pur).
- `nix build .#static` — binaire statique musl x86_64.
- `nix build .#static-aarch64` — binaire statique musl aarch64 (sortie
  définie seulement sur `x86_64-linux`, cf. `flake.nix`).
- `nix build .#static-armv7` — binaire statique musl ARMv7 hard-float via
  `zig cc` (sortie définie seulement sur `x86_64-linux`).
- `cosmo/build.sh` — construire `dhtdns.com` hors Nix.
- `cosmo/two-nodes.sh` — test de bout en bout à deux nœuds.
- `nix flake update dhtdns` — (exécuter dans `/etc/nixos`) repinner l'input
  après modification des sources.
