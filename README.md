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
