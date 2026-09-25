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
embarque Lua 5.4, mbedtls, le module natif `dhtmod` et les sources
Lua/MoonScript précompilées. Aucune dépendance dynamique :

```console
$ cosmo/build.sh                 # utilise /opt/cosmo par défaut
$ ./dhtdns.com keygen            # 64 caractères hexadécimaux
$ ./dhtdns.com --selftest        # crypto, getrandom, socket ::1
$ cosmo/two-nodes.sh             # deux daemons, résolution DHT via DNS UDP
```

La dérivation Nix équivalente est `cosmo.nix` :

```console
$ nix build .#cosmo --impure     # /opt/cosmo en entrée absolue
$ ./result/bin/dhtdns.com --selftest
```

`cosmo.nix` accepte un argument `cosmo` (chemin d'un checkout Cosmopolitan ou
dérivation exposant la même arborescence). La première version dépend donc de
`/opt/cosmo`, ce qui impose `--impure` en évaluation flake. Le paquet
`cosmocc-2.2` de nixpkgs n'est **pas** utilisable : il encapsule GCC 9.2.0 et
produit un ELF statique ordinaire, sans en-tête `MZ` d'APE ; le cosmocc
officiel (GCC 11.2.0) le produit.

## APE aarch64 et « fat » x86-64 + aarch64

Le même binaire peut être construit pour aarch64 (Apple Silicon, ARM64 Linux).
Cosmopolitan ne fournit pas de `lua.a` aarch64 : `cosmo/build-lua-aarch64.sh`
le compile depuis `third_party/lua/` avec `aarch64-unknown-cosmo-cc`, puis
`cosmo/build-aarch64.sh` lie un ELF aarch64 et le transforme en APE avec
`apelink` (le chemin `cosmocc` ne produit qu'un ELF brut pour cette
architecture) :

```console
$ cosmo/build-aarch64.sh          # -> dhtdns-aarch64.com (APE MZ)
$ qemu-aarch64 build/cosmo-aarch64/dhtdns-aarch64.elf --selftest
```

Pour un unique fichier exécutable sur les deux architectures, `apelink`
fusionne les deux ELF en une APE « fat » :

```console
$ cosmo/build-fat.sh              # -> dhtdns-fat.com (x86-64 + aarch64)
```

La dérivation Nix aarch64 correspondante est `cosmo.nix` avec
`arch = "aarch64"`, exposée comme `.#cosmo-aarch64` :

```console
$ nix build .#cosmo-aarch64 --impure
```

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
