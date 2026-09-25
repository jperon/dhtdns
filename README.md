# dhtdns

`dhtdns` est un service DNS pair-à-pair pour le réseau Yggdrasil. Les nœuds
échangent des enregistrements dans une DHT Kademlia et publient principalement
des adresses `AAAA`, ainsi que des services DNS-SD (`SRV`, `TXT`, `PTR`) dans la
zone `.y`.

## Installation

Avec Nix flakes :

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
          services = [ { name = "http"; port = 8080; } ];
        };
      })
    ];
  };
}
```

Le paquet peut aussi être construit hors de NixOS :

```console
$ nix build
$ ./result/bin/dhtdns keygen
```

Le binaire statique `x86_64-linux` embarque LuaJIT, Monocypher, les modules
Lua et les appels libc nécessaires :

```console
$ nix build .#static
$ ./result/bin/dhtdns keygen
```

## Binaire APE Cosmopolitan

`cosmo/build.sh` construit `dhtdns.com`, un unique fichier APE (MZ+ELF) qui
embarque Lua 5.4, le module natif `dhtmod` et les sources Lua/MoonScript
précompilées. Aucune dépendance dynamique, et **aucune bibliothèque crypto
externe** : BLAKE2b, ChaCha20, Poly1305 et XChaCha20-Poly1305 sont
implémentés dans `cosmo/dhtmod.c` (RFC 7693 et RFC 8439) :

```console
$ COSMO=/chemin/vers/cosmocc-4.0.2 cosmo/build.sh   # ou /opt/cosmo
$ ./dhtdns.com keygen            # 64 caractères hexadécimaux
$ ./dhtdns.com --selftest        # crypto (KAT Monocypher + RFC 8439), getrandom, socket ::1
$ cosmo/two-nodes.sh ./dhtdns.com  # deux daemons, résolution DHT via DNS UDP
```

La dérivation Nix équivalente est `cosmo.nix`, **pure et hors ligne** : la
toolchain vient de la release GitHub figée `cosmocc-4.0.2.zip` (hash SRI
`sha256-hbjDekBthi5latTsFL6fbOR0wbQ2uWFekaVSCKztP0Q=`), récupérée une fois
par `fetchurl` puis mise en cache dans le store :

```console
$ nix build .#cosmo              # sans --impure
$ ./result/bin/dhtdns.com --selftest
$ nix build .#cosmo --offline    # prouve l'absence d'accès réseau au build
```

Il n'y a plus de dépendance à `/opt/cosmo`, ni `--impure`. Le paquet
`cosmocc-2.2` de nixpkgs n'est **pas** utilisable : il produit un ELF statique
ordinaire, sans en-tête `MZ` d'APE.

### Provenance des sources Lua

La release cosmocc fournit `libcosmo.a` mais **pas** de `lua.a`. `lua.a` est
donc compilé par `cosmo/build-lua.sh` depuis les sources **Lua 5.4.3**
vendoriées dans `cosmo/third_party/lua/` (ensemble `CORE_O` + `LIB_O` de
`src/Makefile`, sans interpréteur ni bibliothèque de test). Provenance :
archive officielle `lua-5.4.3.tar.gz` de <https://www.lua.org/ftp/>,
SHA-256 SRI `sha256-+GEidhaeO/y8+48iYZW/xuRm/hMELxB2y96St+yWu/s=`. Les
sources modifiées par Cosmopolitan dans `/opt/cosmo/third_party/lua/` ne
sont volontairement pas utilisées : elles ciblent un autre commit de
Cosmopolitan et ne compilent pas contre les en-têtes de la release 4.0.2
(déclarations `ctype` manquantes).

## APE aarch64 et « fat » x86-64 + aarch64

Le même binaire peut être construit pour aarch64 (Apple Silicon, ARM64 Linux).
`cosmo/build-lua.sh` compile `lua.a` avec `aarch64-unknown-cosmo-cc`, puis
`cosmo/build-aarch64.sh` lie un ELF aarch64 et le transforme en APE avec
`apelink` (le `cosmocc` de la release est un compilateur « fat » : il fusionne
les deux architectures lui-même ; pour garder un artefact aarch64 seul, on
lie l'ELF brut et on greffe le loader avec `apelink`) :

```console
$ COSMO=/chemin/vers/cosmocc-4.0.2 cosmo/build-aarch64.sh   # -> dhtdns-aarch64.com
$ qemu-aarch64 "$COSMO/bin/ape-aarch64.elf" build/cosmo-aarch64/dhtdns-aarch64.elf --selftest
```

Pour un unique fichier exécutable sur les deux architectures, `apelink`
fusionne les deux ELF en une APE « fat » :

```console
$ COSMO=... cosmo/build-fat.sh    # -> dhtdns-fat.com (x86-64 + aarch64)
```

> **Attention** : une APE « fat » est un polyglotte shell qui se réécrit
> lui-même en ELF au premier lancement. Elle doit donc vivre dans un
> répertoire **inscriptible** : copiez-la hors du store Nix avant de
> l'exécuter, ou utilisez le loader `ape`. Les APE mono-architecture
> (`dhtdns.com`, `dhtdns-aarch64.com`) s'exécutent directement, y compris
> depuis le store.

Les dérivations Nix correspondantes sont `.#cosmo-aarch64` et `.#cosmo-fat` :

```console
$ nix build .#cosmo-aarch64      # APE aarch64 seul
$ nix build .#cosmo-fat          # APE fat x86-64 + aarch64
```

Pour tester l'APE aarch64 construit par Nix sous qemu, le loader
`ape-aarch64.elf` est lui aussi fourni par la dérivation `cosmocc` :

```console
$ aarch64=$(nix build .#cosmo-aarch64 --no-link --print-out-paths | tail -1)
$ cosmocc=$(nix build .#cosmocc --no-link --print-out-paths | tail -1)
$ qemu-aarch64 "$cosmocc/bin/ape-aarch64.elf" "$aarch64/bin/dhtdns-aarch64.com" --selftest
```

## Choix de l'implémentation (musl / Cosmopolitan)

Le service NixOS utilise par défaut l'APE Cosmopolitan x86_64
(`services.dhtdns.variant = "cosmo"`, paquet `pkgs.dhtdns-cosmo`). Pour
revenir au binaire statique musl :

```nix
services.dhtdns = {
  enable = true;
  variant = "static";              # binaire musl statique (pkgs.dhtdns-static)
  # package = pkgs.dhtdns-cosmo;   # APE x86_64 (défaut de variant = "cosmo")
  # package = pkgs.dhtdns;         # ancien paquet LuaJIT + Monocypher dynamique
};
```

Les paquets `pkgs.dhtdns` (LuaJIT + Monocypher dynamique, historique),
`pkgs.dhtdns-static`, `pkgs.dhtdns-cosmo`, `pkgs.dhtdns-cosmo-aarch64` et
`pkgs.dhtdns-cosmo-fat` sont fournis par `inputs.dhtdns.overlays.default`. Une
configuration sans cet overlay garde `pkgs.dhtdns` (le repli est automatique
si `pkgs.dhtdns-cosmo`/`pkgs.dhtdns-static` sont absents). L'option
`package` reste prioritaire sur `variant`.

## Configuration

Le module NixOS génère la configuration. Pour une installation manuelle, copiez
`config.example.toml` et adaptez notamment les chemins d'état :

```toml
# Identité locale et interface Yggdrasil
[node]
name = "ma-machine"
if_name = "tun0"
listen = "::"
port = 5354
state_dir = "/var/lib/dhtdns"
id_file = "/var/lib/dhtdns/node.id"

# Le fichier contient 32 octets hexadécimaux et ne doit jamais être versionné.
[group]
psk_file = "/var/lib/dhtdns/psk"
peers = [ "[fd00::42]:5354" ]

[dns]
listen = "::1"
port = 8053
zone = "y"
ttl = 300

services = [
  { name = "http", port = 8080, instance = "serveur-http" }
]
```

Générez une PSK avec `dhtdns keygen` et copiez la sortie dans le fichier
indiqué, avec les permissions `0600`.

## Utilisation

```console
$ dhtdns run --config config.toml
$ dhtdns resolve alice.y AAAA --config config.toml
$ dhtdns resolve _http._tcp.y PTR --config config.toml
$ dhtdns id --config config.toml
$ dhtdns keygen
```

Le démon publie périodiquement son hôte et ses services, maintient son magasin
local et répond aux requêtes DNS sur le socket configuré.

## Architecture

- `dhtdns.moon` : CLI, publication et boucle du daemon.
- `lib/crypto.moon` : BLAKE2b, XChaCha20-Poly1305 et Monocypher via FFI dynamique ou table C embarquée dans le binaire statique.
- `lib/wire.moon` : authentification, chiffrement et anti-rejeu.
- `lib/dht.moon` : table de routage et RPC Kademlia.
- `lib/store.moon` : stockage local avec TTL et persistance atomique.
- `lib/records.moon` : construction et fusion des enregistrements DNS-SD.
- `lib/dns.moon` : encodage et décodage DNS.
- `lib/transport.moon` : sockets UDP et boucle `poll(2)`.
- `lib/resolver.moon` : résolution locale, DHT et cache.

## Sécurité

La PSK de groupe n'est jamais placée dans le store Nix : le module utilise
`/var/lib/dhtdns/psk`. Chaque trame utilise XChaCha20-Poly1305 avec une clé
de session dérivée par BLAKE2b keyed. Les horodatages hors d'une fenêtre de
cinq minutes et les nonces déjà vus sont rejetés. Le fichier de PSK doit être
protégé par des permissions restrictives et la clé doit être partagée
uniquement entre les membres autorisés.

## Limites connues

La DHT dépend de la disponibilité des pairs et de la connectivité Yggdrasil.
Le format TOML supporté est volontairement minimal. Le service ne fournit pas
la réplication ni la signature DNSSEC, et le mécanisme anti-rejeu est mémoire
(LRU de 4096 nonces). La configuration et les ports doivent être cohérents avec
les règles de pare-feu et l'interface Yggdrasil choisis.
