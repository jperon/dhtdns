# dhtdns

Service DNS décentralisé pair-à-pair sur le réseau **Yggdrasil**, écrit en
MoonScript / LuaJIT / FFI. Une DHT (Kademlia) stocke les enregistrements
publiés par les membres ; une PSK partagée authentifie et chiffre tous les
échanges. Le service répond en `AAAA` (nom d'hôte → IPv6 Yggdrasil) et fait
du service discovery façon DNS-SD (`SRV` / `TXT` / `PTR`), zone `.y`.

Voir [SPEC.md](SPEC.md) pour la spécification complète.

## Architecture

```
dhtdns.moon            CLI + daemon
lib/crypto.moon         SHA-256, HMAC-SHA256, HKDF (FFI libcrypto)
lib/toml.moon           parseur TOML minimal
lib/wire.moon           trames PSK (auth + chiffrement)
lib/records.moon        modèle d'enregistrements + DNS-SD
lib/dns.moon            format DNS (parse/build, compression)
lib/net.moon            adresse Yggdrasil locale
lib/transport.moon      socket UDP non bloquante + boucle poll(2)
lib/store.moon          magasin local clé→valeur, TTL, persistance
lib/dht.moon            nœud Kademlia
lib/resolver.moon       collage store + DHT + cache → réponses DNS
lib/config.moon         chargement/validation de la config TOML
spec/                   tests busted
```

## Utilisation

```sh
dhtdns.moon run --config config.toml       # démarre le daemon
dhtdns.moon resolve NAME [TYPE] --config FILE  # résolution ponctuelle
dhtdns.moon keygen                          # PSK hex de 32 octets
dhtdns.moon id --config FILE                # affiche le node_id
```

Copier `config.example.toml` et renseigner la PSK (`psk` ou `psk_file`,
32 octets en hexadécimal) ainsi que les `peers`.

## Tests

```sh
busted spec/          # ou : luajit $(which busted)
moonc -p lib/crypto.moon   # vérifie la compilation MoonScript
moonj -e '...'             # exécution LuaJIT directe
```

## Packaging Nix

`default.nix` (`packages.${system}.default`) construit `bin/dhtdns` ;
`module.nix` fournit le module NixOS `services.dhtdns`
(voir [SPEC.md](SPEC.md) §19-20).