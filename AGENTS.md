# dhtdns — directives pour les agents de code

Service DNS pair-à-pair sur Yggdrasil. DHT Kademlia, PSK de groupe, zone
`.y`. Code en **MoonScript** (compilé par `moonc`), unifié sur **Lua 5.5 +
dhtmod** (`.#default` = `.#static`, `.#static-aarch64`, `.#static-armv7` et
`.#cosmo`). Ce fichier contient des règles impératives, actionnables et
vérifiables : n'écris aucune règle sans preuve dans le dépôt.

## Projet

- Travailler dans `/home/jacques/programmes/net/dhtdns`.
- Garder le périmètre : ne modifier que les fichiers nécessaires à la demande
  en cours.
- Compiler avec `moonc`, viser le backend unique `dhtmod` sous Lua 5.5
  (`.#default`, `.#static`, `.#static-aarch64`, `.#static-armv7`, `.#cosmo`).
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
- **Ne jamais réassigner une variable de boucle `for`** : sous Lua 5.5 le
  compteur est constant dans le corps de la boucle, une affectation y est une
  erreur de compilation (`attempt to assign to const variable`). Utiliser une
  variable locale pour accumuler.
- **Toujours compiler réellement (`moonc -p FILE`) avant de conclure** qu'un
  fichier est bon : une erreur de syntaxe MoonScript ne se voit qu'à la
  compilation/exécution, pas à la relecture.

## Backend natif

- `lib/*.moon` chargent le module C `dhtmod` (Lua 5.5 : `.#default` et builds
  statiques zig / APE Cosmo) ; c'est le seul backend.
- Ajouter toute primitive native nouvelle dans `dhtmod`.
- Ne pas utiliser `jit.*` : indisponible sous Cosmo.
- `lib/socks5udp.moon` reste en **pur Lua** (sans primitive native). Son
  formatage d'adresse reste la forme canonique RFC 5952 (identique à
  `inet_ntop`) : la DHT compare les adresses en texte.

## Crypto

- BLAKE2b + XChaCha20-Poly1305 : `cosmo/dhtmod.c` sous Lua 5.5 (`.#default`,
  static zig et Cosmo).
- Garder le format filaire **byte-compatible** : ne pas changer le nonce
  (24 octets), l'`ad`, ni les primitives sans mettre à jour le KAT dans
  `--selftest`.

## Tests

- Garder `busted spec` vert : **246 tests** après toute modification (182
  historiques + 38 IPv4 : endpoints sans crochets, cadrage SOCKS5 ATYP=1,
  famille par groupe, mux multi-famille, `own_ipv4`, `address4`,
  publication de l'adresse locale ; les 3 plus récents couvrent le cache
  négatif : SERVFAIL de délai à TTL court qui n'empoisonne pas, NXDOMAIN
  enregistré rétroactivement après un délai, NXDOMAIN authentique toujours
  mémorisé ; les 4 derniers couvrent l'agrégation PTR : `dht\fetch` qui
  force une relecture réseau malgré un stockage local vivant (en interrogeant
  les k plus proches et en fusionnant toutes leurs réponses), fast-path qui
  force ce fetch pour un `set`, publication en lecture-modification-écriture
  qui relit le set par find_value et fusionne, et `merge_set` qui garde
  l'entrée la plus récente au lieu d'une copie ancienne). La
  suite tourne sous **Lua 5.5 + dhtmod** via `nix develop -c busted spec` : le
  devShell fournit `lua5_5.withPackages { busted, moonscript, luafilesystem }`,
  `dhtmod.so` (`packages.<sys>.dhtmod-lua`) est sur `LUA_CPATH`, et
  `cosmo/bit.lua` sert de module `bit` (absent de Lua 5.5).
- Conformité TOML : `cosmo/toml-test.sh` (toml-test 2.2.0 en `-toml=1.1`, la
  version implémentée par tinytoml) doit rester à **0 échec** — 212 valides et
  467 invalides, 2 cas ignorés documentés dans `cosmo/toml-test.skip` (limite
  de représentation : un tableau vide TOML est une table vide en Lua).
  `cosmo/toml-test-eof.sh` doit rester à **0 écart** : il retire les sauts de
  ligne finaux de chaque cas et vérifie que les valides rendent la même sortie
  et que les invalides restent rejetés.
- Couche Cosmo : `nix build .#cosmo` (build pur), puis `--selftest`
  (**20/20**), puis `cosmo/two-nodes.sh` (**PASS**). Les 3 checks IPv4
  ajoutés (socket `AF_INET` + `connect`/`getsockname` via
  `dhtmod.local_addr_for`, aller-retour `wrap`/`unwrap` ATYP=1) s'y
  ajoutent aux 17 historiques.
- Couche statique Lua 5.5/dhtmod : `nix build .#static` puis `--selftest`
  (**20/20**), puis `cosmo/two-nodes.sh <out>/bin/dhtdns` (**PASS**).
  `.#static-aarch64`, `.#static-armv7` et `.#static-armv7-kobo` passent le même
  `--selftest` via `qemu-aarch64` et `qemu-arm` (`nix-shell -p qemu`) ; pour
  kobo, épingler le CPU (`qemu-arm -cpu cortex-a8`), sinon la preuve ne vaut
  rien : le CPU par défaut de qemu accepte les instructions du cortex_a15 que
  le Cortex-A8 de la Kobo n'a pas.
- `cosmo/two-nodes-ipv4.sh <binaire>` — bout en bout **purement IPv4** : deux
  démons `address_family = "inet"` sur `127.0.0.1`, publication et résolution
  d'un `A` au travers de la DHT, aucun socket IPv6 ouvert. Doit afficher
  `two-nodes-ipv4: PASS`. Même script pour deux familles dans un seul
  processus : deux sockets (AF_INET + AF_INET6 en `IPV6_V6ONLY`) sur le même
  port, un groupe par famille.
- `cosmo/two-groups.sh <binaire>` — bout en bout à **trois** nœuds : A sert
  les groupes `x` (PSK1) et `z` (PSK2), B le seul groupe `x` (pair A), C le
  seul groupe `z` (pair A) ; A n'est donc joignable qu'en entrant. Doit
  afficher `two-groups: PASS`, pour le binaire statique comme pour l'APE
  Cosmo.
- Ne jamais annoncer un succès sans avoir exécuté la commande et vérifié sa
  sortie.

## Plusieurs groupes

- Un groupe = une zone + une PSK + ses pairs ; `[[groups]]` est **exclusif**
  de `[group]` et de `[dns] zone`, assertion à l'appui dans `lib/config.moon`
  (lignes 106-110). Zones deux à deux distinctes et non chevauchantes, PSK
  toutes différentes (lignes 174-177) ; `[group]` + `[dns] zone` reste la
  forme mono-groupe, qui remplit `groups[1]`.
- Une DHT par groupe sur **un socket par famille en usage** :
  `dht.new_mux` (`lib/dht.moon`) ouvre un `add_udp` par famille déclarée
  (`[[groups]] address_family`, hérité de `[node] address_family`) ; avec une
  seule famille — toutes les configurations d'aujourd'hui — il y a toujours
  exactement un socket, donc l'invariant reste vrai. Le dispatch d'un socket
  n'essaie que les nœuds de sa famille et le format filaire ne porte aucun
  identifiant de groupe : l'aiguillage se fait en **essayant chaque session
  dans l'ordre**, la mauvaise PSK échouant sur le MAC sans effet de bord. À
  deux familles sur le même port, le socket `AF_INET6` est créé en
  `IPV6_V6ONLY` (sinon `EADDRINUSE`). Ne pas introduire d'identifiant de
  groupe en clair dans la trame.
- DNS aiguillé par zone : `resolver.new_multi` (`lib/resolver.moon`) route la
  requête vers le premier résolveur dont la zone contient le nom. Les zones se
  comparent par `sub`/longueur (`zone_suffix` dans `lib/config.moon`, même
  principe dans `new_multi`), **jamais** par motif Lua : `-` est un caractère
  spécial et une zone peut en contenir.
- État : groupe 1 dans `state_dir` (`store.json`, `peers.json`), groupe `i > 1`
  dans `state_dir/groups/<zone>/` (`dhtdns.moon`, `start_group`) — les
  déploiements mono-groupe existants sont donc inchangés.
- Module NixOS : les groupes supplémentaires se déclarent via l'option
  `extraGroups` (`module.nix`), qui alimente `[[groups]]` et les assertions de
  zones/PSK distinctes. Tant que `extraGroups` est vide, la config générée
  reste **identique** à celle d'aujourd'hui (forme `[group]`, `dns.zone` non
  écrit, chemin de store inchangé).

## Liste de modules embarqués

- La liste `nom=chemin` des modules embarqués est unique : `modules.list` à la
  racine, lue par `cosmo/build.sh`, `cosmo/build-aarch64.sh` et `static.nix`.
  Ne pas la dupliquer dans ces trois fichiers. Les chemins sont relatifs à la
  racine et les `.moon` sont précompilés par `cosmo/embed.lua` (variable
  `MOONC`).
- `lib/tinytoml.lua` est **vendoré** (tinytoml 1.0.0, release du 2026-01-17,
  https://github.com/FourierTransformer/tinytoml/releases/tag/1.0.0, MIT —
  licence dans `lib/tinytoml.LICENSE`). Le fichier est embarqué tel quel, à
  l'en-tête d'origine près : **ne jamais le modifier à la main**, ni le
  régénérer depuis la source Teal sans refaire `lib/toml.moon` et les tests.
  `lib/toml.moon` n'est qu'une enveloppe (préfixe d'erreur `toml: `).

## Build Cosmo

- Garder le build pur et hors ligne depuis `cosmocc-4.0.2.zip` (fixed-output).
- Ne pas réintroduire de dépendance à `/opt/cosmo` ni l'option `--impure`.
- Après toute modification des sources dhtdns, exécuter
  `nix flake update dhtdns` dans `/etc/nixos` : l'input `path:` est épinglé par
  `narHash`, et sans repin l'ancien paquet est réutilisé silencieusement.

## Builds statiques (zig cc)

- `static.nix` construit le même binaire que l'APE Cosmo — Lua 5.5 +
  `cosmo/dhtmod.c` + `cosmo/lua_dhtdns.c` + sources embarquées — avec
  `zig cc -target <triplet>` : aucune dépendance à `pkgsCross` ni
  `pkgsStatic`, donc aucune dérivation `gcc`/`binutils`/`musl` croisée à
  construire.
- Triplets : `x86_64-linux-musl` (`.#static`), `aarch64-linux-musl`
  (`.#static-aarch64`), `arm-linux-musleabihf` avec `-mcpu=cortex_a15`
  (`.#static-armv7`, réglage OpenWrt ipq806x) et `-mcpu=cortex_a8`
  (`.#static-armv7-kobo`, Kobo Mini). `zigTarget`/`zigCpu` sont les
  paramètres de `static.nix`.
- Kobo Mini (Freescale i.MX50x, Cortex-A8) : son `/proc/cpuinfo` annonce
  `vfpv3` et **pas** `vfpv4`, et son noyau 2.6.35.3 n'a pas les instructions
  de division entière matérielle `SDIV`/`UDIV` du ARMv7VE. Le flavor
  `.#static-armv7` (`cortex_a15`) est donc un `SIGILL` sur cette machine
  (mesuré : `qemu-arm -cpu cortex-a8 result-a15/bin/dhtdns --selftest` sort
  en 132, `uncaught target signal 4 (Illegal instruction)`), alors que
  `.#static-armv7-kobo` y rend 20/20. Le `readelf -A` des deux le confirme :
  cortex_a15 donne `Tag_FP_arch: VFPv4` + `Tag_Advanced_SIMD_arch: NEONv1
  with Fused-MAC` + `Tag_DIV_use: Allowed in v7-A with integer division
  extension`, cortex_a8 donne `VFPv3` + `NEONv1` et **aucun** `Tag_DIV_use`.
  Ne jamais « simplifier » les deux flavors en un seul triplet : OpenWrt
  ipq806x a besoin de cortex_a15, la Kobo ne le supporte pas.
- **Kobo Mini, déploiement réel mesuré** (binaire `static-armv7-kobo`, noyau
  `2.6.35.3-850-gbc67621+`, `# CONFIG_IPV6 is not set`) :
  - L'interface **`lo` est DOWN** sur cette machine : `ifconfig lo` sort sans
    drapeau `UP`, `/proc/net/route` n'a pas d'entrée `127.0.0.0`, et
    `127.0.0.1` route par la passerelle (`ip route get 127.0.0.1` → `via
    <passerelle> dev eth0`). Conséquence : `bind 127.0.0.1` rend
    `EADDRNOTAVAIL`, donc le service DNS (`[dns] listen = "127.0.0.1"`)
    échoue tant qu'on ne fait pas `ifconfig lo up` — à faire avant le
    lancement (le plugin s'en charge). Le `--selftest` le signale par un
    `[SKIP] ... (interface lo non montée ? ifconfig lo up)` au lieu d'échouer.
  - Avec `lo` monté, `--selftest` rend **15 passed, 0 failed, 5 skipped** (les
    cinq skips sont les checks IPv6, légitimes : pas d'`AF_INET6` sur ce
    noyau).
  - Bout en bout en mode `address_family = "inet"` sur l'IP réelle
    (`10.35.8.123`) : deux démons se trouvent, `peers.json` contient
    `10.35.8.123:<port>`, `resolve kobo 1` rend `10.35.8.123`, et une vraie
    requête DNS `A` sur le listener (`nc -u -w3 127.0.0.1 <port dns>`, question
    `\x04kobo\x01y\x00` type 1) répond avec le rdata `0a 23 08 7b`.
  - `dhtmod.local_addr_for "inet", "127.0.0.1", port` rend alors l'adresse de
    `eth0` (pas `127.0.0.1`) : c'est le comportement attendu de la découverte
    d'adresse, le selftest ne vérifie donc que la **forme** `a.b.c.d:port`.
- `lua.a` est assemblé depuis `cosmo/third_party/lua` (mêmes fichiers que
  `cosmo/build-lua.sh`) par `zig ar`. Les outils hôte (interpréteur
  `pkgs.lua5_5` et `moonc` de `pkgs.lua5_5.pkgs.moonscript`, aussi bien pour
  `static.nix` que pour `cosmo.nix`) ne servent qu'au build, jamais liés :
  ils n'exécutent que `moonc -p` et `cosmo/embed.lua`, qui produisent du
  source Lua, donc la version de l'hôte ne change pas le binaire. Le Lua des
  tests (devShell, `dhtmod-lua.nix`) est `lua5_5`, comme le runtime embarqué.
- Les binaires sont strippés à la liaison (`-s` passé à `zig cc`) :
  `dontStrip` reste actif car le strip de stdenv ne connaît pas les cibles
  croisées. UPX (`upx --best --lzma`) n'est appliqué qu'à `.#static-armv7-upx` (flash
  du routeur OpenWrt), **jamais** à `static-aarch64` (Android) ni aux
  flavors serveurs, ni à `static-armv7-kobo` (Kobo).
- Mesuré (builds de cette étape, strippés) : x86_64 517 224 o, aarch64 520 992 o,
  armv7 (cortex_a15) 515 020 o, armv7+UPX 170 300 o, armv7 kobo (cortex_a8)
  513 884 o, chacun `--selftest` 20/20.

## APE et systemd

- Un APE ne s'exécute pas via `execve` direct par systemd sans `binfmt_misc`.
- `bin/dhtdns` est un wrapper qui passe par le loader Cosmo : ne pas le
  remplacer par un lien direct vers `dhtdns.com`.
- L'APE fat ne s'exécute pas depuis un store en lecture seule (auto-réécriture)
  : le copier hors du store, ou utiliser le loader.

## Lanceur natif (`cosmo/lua_dhtdns.c`)

- Les builds Lua 5.5/dhtmod (`.#default`/`static*`, `cosmo`) passent par
  `cosmo/lua_dhtdns.c` : sur son socket `AF_INET6` (famille par défaut),
  `dhtmod` mappe les littéraux IPv4 en adresse IPv4-mapped et leur
  `--selftest` binde et échange bien via `127.0.0.1` ; un groupe
  `address_family = "inet"` ouvre en plus un socket `AF_INET` (IPv4 natif).

## macOS (Darwin)

- Le support macOS de fait tient à **trois corrections `#if defined(__APPLE__)`**
  dans `cosmo/dhtmod.c`, le code Linux restant identique octet pour octet :
  `getentropy()` au lieu de `getrandom()` (limite de 256 octets par appel),
  `if_nametoindex()` pour `l_if_index` (pas de `/sys/class/net/...` ni
  d'`ioctl(SIOCGIFINDEX)`), et `IP_MULTICAST_IF` IPv4 avec l'adresse de
  l'interface (pas l'astuce `ip_mreqn` de Linux).
- `[node] address` y est **obligatoire** : `lib/net.moon` lit `/proc/net/if_inet6`
  pour `own_ipv6`, absent sur Darwin.
- La configuration macOS validée utilise `discovery = false` : la découverte
  locale (broadcast IPv4 / multicast) n'a pas été validée sur Darwin.
- Build Mach-O hors Nix : `zig cc -target x86_64-macos` (Lua 5.5 des sources
  `cosmo/third_party/lua`, `cosmo/lua_dhtdns.c`, `cosmo/dhtmod.c`, sources
  embarquées par `cosmo/embed.lua`), puis `--selftest` 20/20 sur la machine.

## Module NixOS

- Option `services.dhtdns.variant` : `cosmo` par défaut, `static` = musl.
- `package` est prioritaire sur `variant`.
- `variant = "static"` cible `pkgs.dhtdns-static` ; `pkgs.dhtdns` pointe
  désormais sur le même binaire statique (défaut du flake).

## Installation Windows

- L'installation Windows standard est un **service WinSW**, pas une tâche
  planifiée. `cosmo/install-windows.ps1` copie le wrapper en
  `<InstallDir>\dhtdns-service.exe`, écrit `<InstallDir>\dhtdns-service.xml`,
  puis appelle `install` puis `start` (ou `restart`), en vérifiant le code de
  sortie de chaque appel.
- `nix build .#winsw` produit `result/bin/winsw.exe` : WinSW **2.12.0**, bundle
  .NET x64 autonome, **18 243 033 octets**, sha256
  `05b82d46ad331cc16bdc00de5c6332c1ef818df8ceefcd49c726553209b3a0da`.
  `winsw.nix` est une dérivation fixed-output sur le modèle de `cosmocc.nix`
  (licence MIT, `LICENSE.txt` du tag `v2.12.0` amont). La sortie `winsw` n'est
  définie que sur `x86_64-linux`, comme `cosmocc` et les flavors statiques
  croisées.
- Règle WinSW : le XML de configuration doit s'appeler
  `<nom du binaire sans extension>.xml` et être dans le même répertoire que le
  binaire. C'est ce qui impose le nom `dhtdns-service.xml` ; renommer le
  wrapper impose de renommer le XML.
- Tous les chemins du XML dérivent de `-InstallDir` et sont échappés en XML
  (`SecurityElement]::Escape`). Vérifié par aller-retour `[xml]` avec un
  répertoire contenant `&`, `<`, `>` et `"` : `-InstallDir` accepte les espaces
  **et** un `&`. Ne jamais interpoler un chemin brut dans le XML.
- Ne plus créer de tâche planifiée ni de `run.cmd`. À l'installation, une tâche
  planifiée `dhtdns` héritée est arrêtée et supprimée
  (`Remove-LegacyScheduledTask`), sinon elle se dispute le port 5354 avec le
  service ; `run.cmd` s'il subsiste est signalé et jamais supprimé.
  `-Uninstall` nettoie les deux mécanismes et laisse le répertoire
  d'installation (clé de groupe et `node.id`).
- Isoler tout appel à un wrapper externe : abaisser `$ErrorActionPreference` le
  temps de l'appel natif dans la fonction, puis lire `$LASTEXITCODE` (voir
  `Invoke-ServiceWrapper`). Sous **Windows PowerShell 5.1**, `2>&1` sur une
  commande native qui écrit sur stderr produit un ErrorRecord qui, sous
  `$ErrorActionPreference = 'Stop'`, lève une exception terminante et rend
  `$LASTEXITCODE` illisible ; sous PowerShell 7 le même code ne lève rien.
  Mesuré sur 5.1.26100.9549 : un `& wrapper install 2>&1` sortant en 3 lève une
  exception terminante, le correctif rend `Code = 3` avec stderr lisible et la
  préférence du script inchangée. WinSW écrit `FATAL` et les traces d'exception
  sur stderr : sans cette précaution, tout message d'erreur lisible est
  inatteignable précisément quand `install` échoue. **Ne jamais présumer
  `$LASTEXITCODE` lisible parce que le code tourne sous pwsh 7.**
- Arrêt du service : `stop` est **asynchrone** chez WinSW, `stopwait` attend
  l'arrêt réel. Arrêter par `stopwait`, attendre le statut `Stopped` avec une
  borne, puis ne tuer que le démon `dhtdns.com` orphelin. Un `Stop-Process
  -Force` sur `dhtdns-service.exe` tue l'hôte du service hors du contrôle du
  SCM et peut laisser un service en `stop pending`, après quoi `uninstall` ou
  `start` échoue. Plus de `Start-Sleep` à l'aveugle.
- Ne pas casser : la PSK n'est ni affichée ni régénérée si le fichier existe,
  et `icacls` la restreint à SYSTEM plus administrateurs ; `-Force` reste le
  seul moyen de réécrire `config.toml` ; l'adresse Yggdrasil reste détectée par
  `Get-NetIPAddress` sur `-Interface` (filtre `200::/7`) avec son message
  d'erreur ; l'attente de disponibilité sur `127.0.0.1:53` reste à 20
  tentatives d'une seconde, `::ffff:127.0.0.1` accepté.
- Piège Nix : `nix build .#cosmo` puis `nix build .#winsw` **écrasent** le lien
  `result`. Employer des liens de sortie distincts pour obtenir les deux
  fichiers : `result-cosmo/bin/dhtdns.com` et `result-winsw/bin/winsw.exe`
  coexistent.

## Hors périmètre

- Ne pas toucher à `/opt/cosmo` (lecture seule).
- Ne pas committer la PSK ni `node.id`.
- Ne pas élargir un commit à du travail non lié.

## Commandes utiles

- `moonc -p` — précompiler un `.moon` vers stdout.
- `nix develop -c busted spec` — suite de tests Lua 5.5 + dhtmod (246).
- `nix build .#default` — binaire statique musl de l'architecture hôte
  (= `.#static` sur x86_64-linux), Lua 5.5 + dhtmod.
- `nix build .#cosmo` — APE x86_64 (build pur).
- `nix build .#winsw` — wrapper WinSW 2.12.0 pour `install-windows.ps1`
  (`result/bin/winsw.exe` ; sortie définie seulement sur `x86_64-linux`).
- `nix build .#static` — binaire statique musl x86_64 (Lua 5.5 + dhtmod).
- `nix build .#static-aarch64` — binaire statique musl aarch64 (Lua 5.5 +
  dhtmod ; sortie définie seulement sur `x86_64-linux`, cf. `flake.nix`).
- `nix build .#static-armv7` — binaire statique musl ARMv7 hard-float (Lua
  5.5 + dhtmod) via `zig cc` (sortie définie seulement sur `x86_64-linux`).
- `nix build .#static-armv7-upx` — même binaire compressé UPX (routeur
  OpenWrt ; sortie définie seulement sur `x86_64-linux`).
- `nix build .#static-armv7-kobo` — binaire statique musl ARMv7 hard-float
  `-mcpu=cortex_a8` pour la Kobo Mini (sortie définie seulement sur
  `x86_64-linux`). Vérifier avec
  `qemu-arm -cpu cortex-a8 <out>/bin/dhtdns --selftest` (20/20) : sans
  `-cpu cortex-a8`, qemu accepte les instructions VFPv4/`SDIV` que la Kobo
  n'a pas, et le test ne prouve rien.
- `cosmo/build.sh` — construire `dhtdns.com` hors Nix.
- `cosmo/two-nodes.sh` — test de bout en bout à deux nœuds.
- `cosmo/two-nodes-ipv4.sh <binaire>` — même test en purement IPv4
  (`address_family = "inet"`, pairs en quad pointé, résolution d'un `A`).
- `cosmo/toml-test.sh` — conformité TOML 1.1 (toml-test 2.2.0).
- `cosmo/toml-test-eof.sh` — conformité TOML après retrait des sauts de
  ligne finaux.
- `nix flake update dhtdns` — (exécuter dans `/etc/nixos`) repinner l'input
  après modification des sources.
