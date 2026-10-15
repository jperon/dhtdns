{ config, lib, pkgs, ... }:

let
  cfg = config.services.dhtdns;
  pskPath = "/var/lib/dhtdns/psk";
  # Groupe principal + groupes supplémentaires : c'est cette liste qui alimente
  # les assertions (zones et fichiers de PSK distincts). Le groupe principal
  # reste décrit par `zone` / `pskFile` / `peers`.
  allGroups = [ { zone = cfg.zone; pskFile = cfg.pskFile; } ]
    ++ map (g: { zone = g.zone; pskFile = g.pskFile; }) cfg.extraGroups;
  # Une zone identique rendrait l'aiguillage DNS ambigu, et deux groupes
  # partageant le même fichier de PSK appartiendraient de fait au même
  # groupe (`lib/config.moon` refuse les deux).
  distinct = (xs: builtins.length (lib.unique xs) == builtins.length xs);
  # Avec `[[groups]]`, la zone est portée par le groupe : `dns.zone` est alors
  # exclusif de cette forme et n'est donc pas écrit.
  multi = cfg.extraGroups != [ ];
  # Une entrée de `[[groups]]`.
  groupEntry = (g: { zone = g.zone; psk_file = g.pskFile; peers = g.peers; address_family = g.addressFamily; });
  # Forme historique : un seul groupe, décrit par `[group]` + `[dns] zone`.
  # Rien n'est ajouté ni retiré tant qu'aucun groupe supplémentaire n'est
  # déclaré : la config générée reste identique (même chemin de store).
  # Forme `[[groups]]` : une zone et une PSK par groupe, le groupe principal en
  # premier.
  groupAttrs =
    if multi then
      { groups = map groupEntry ([ { zone = cfg.zone; pskFile = cfg.pskFile; peers = cfg.peers; addressFamily = "inet6"; } ]
          ++ cfg.extraGroups); }
    else
      { group = { peers = cfg.peers; psk_file = cfg.pskFile; }; };
  # La clé `hosts` est absente si la liste est vide : `pkgs.formats.toml`
  # émettrait sinon `hosts = [ ]`, ce qui changerait la config générée par les
  # configurations existantes.
  configAttrs =
    {
        node = {
        name = cfg.nodeName;
        if_name = cfg.ifName;
        listen = cfg.listen;
        port = cfg.port;
        state_dir = "/var/lib/dhtdns";
        id_file = "/var/lib/dhtdns/node.id";
        discovery = cfg.discovery;
        discovery_interval = cfg.discoveryInterval;
        discovery_if = lib.optionalString (cfg.discoveryInterface != "") cfg.discoveryInterface;
      } // lib.optionalAttrs (cfg.address4 != "") { address4 = cfg.address4; };
      dns = { listen = cfg.dnsListen; port = cfg.dnsPort; ttl = cfg.ttl; }
        // lib.optionalAttrs (!multi) { zone = cfg.zone; };
      host = { name = cfg.hostName; };
      services = lib.filter (s: s.name != "") (lib.map (s: lib.optionalAttrs (s.target != "") { target = s.target; }
        // lib.optionalAttrs (s.instance != "") { instance = s.instance; }
        // { name = s.name; port = s.port; txt = s.txt; }) cfg.services);
    }
    // lib.optionalAttrs (cfg.hosts != [ ]) {
      hosts = lib.map (h: { name = h.name; }
        // lib.optionalAttrs (h.address != "") { address = h.address; }
        // lib.optionalAttrs (h.address4 != "") { address4 = h.address4; }) cfg.hosts;
    }
    // groupAttrs;
  configFile = (pkgs.formats.toml { }).generate "dhtdns-config.toml" configAttrs;
  # Toutes les zones servies : le groupe principal, puis chaque groupe
  # supplémentaire. Chacune doit être routée (~zone) vers le résolveur local.
  dhtdnsZones = [ cfg.zone ] ++ map (g: g.zone) cfg.extraGroups;
  # Argument de `resolvectl domain` : « ~y ~p » (le ~ marque un domaine de
  # routage : prioritaire sur les autres, et jamais propagé en recherche).
  dhtdnsDomainArgs = lib.concatMapStringsSep " " (z: "~${z}") dhtdnsZones;
  # Argument du serveur pour `resolvectl dns` : crochets si IPv6, pas sinon.
  dhtdnsDnsServerArg =
    if lib.hasInfix ":" cfg.dnsListen
    then "[${cfg.dnsListen}]:${toString cfg.dnsPort}"
    else "${cfg.dnsListen}:${toString cfg.dnsPort}";

  # Seules les clés déclarées SOUS /tmp ont besoin d'être montées dans le
  # /tmp privé du service : une clé correctement rangée dans /var/lib/dhtdns
  # est déjà visible, et aucun bind mount n'est nécessaire. Le bind n'est posé
  # que là où il sert, car systemd exige que la source existe (« Failed to set
  # up mount namespacing » sur un chemin absent, qui rend le service
  # indémarrable sans rien expliquer).
  tmpPskPaths = lib.filter (p: lib.hasPrefix "/tmp/" p)
    ([ cfg.pskFile ] ++ map (g: g.pskFile) cfg.extraGroups);
in {
  options.services.dhtdns = {
    enable = lib.mkEnableOption "dhtdns";
    variant = lib.mkOption {
      type = lib.types.enum [ "cosmo" "static" ];
      default = "cosmo";
      description = ''
        Implémentation lancée par le service : `"cosmo"` (APE Cosmopolitan
        x86_64 auto-contenu, `pkgs.dhtdns-cosmo`) ou `"static"` (binaire
        musl auto-contenu, `pkgs.dhtdns-static`). Sans effet si `package`
        est fixé explicitement.
      '';
    };
    package = lib.mkOption {
      type = lib.types.package;
      default =
        if cfg.variant == "cosmo"
        then (pkgs.dhtdns-cosmo or pkgs.dhtdns)
        else (pkgs.dhtdns-static or pkgs.dhtdns);
      defaultText = lib.literalExpression ''
        if variant == "cosmo" then pkgs.dhtdns-cosmo else pkgs.dhtdns-static
      '';
      example = lib.literalExpression "pkgs.dhtdns-cosmo";
      description = ''
        Paquet dhtdns à utiliser. `pkgs.dhtdns-cosmo` (APE Cosmopolitan
        x86_64), `pkgs.dhtdns-static` (musl statique) et `pkgs.dhtdns`
        (statique musl de l'hôte) sont fournis par
        l'overlay du flake dhtdns. `pkgs.dhtdns-cosmo` et
        `pkgs.dhtdns-static` retombent sur `pkgs.dhtdns` si l'overlay ne les
        expose pas.
      '';
    };
    nodeName = lib.mkOption { type = lib.types.str; default = config.networking.hostName; };
    hostName = lib.mkOption {
      type = lib.types.str;
      # Le nom publié doit être un label simple : la clé DHT porte le nom
      # relatif. `networking.hostName` est souvent un FQDN (`a.b`), on n'en
      # retient que le premier label — comme le fait `lib/config.moon` pour
      # le nom par défaut. Un `hostName` explicite reste, lui, refusé s'il
      # contient un point (voir l'assertion en fin de module).
      default = builtins.head (lib.splitString "." cfg.nodeName);
      defaultText = "lib.head (lib.splitString \".\" services.dhtdns.nodeName)";
      description = "Nom d'hôte publié : label simple sans point (FQDN = hostName.zone).";
    };
    ifName = lib.mkOption { type = lib.types.str; default = "tun0"; };
    listen = lib.mkOption { type = lib.types.str; default = "::"; };
    port = lib.mkOption { type = lib.types.port; default = 5354; };
    # Adresse IPv4 locale d'un groupe `inet` : sans elle, le démon cherche son
    # adresse par socket connecté vers un pair du groupe, ce qui échoue quand
    # le groupe n'en a aucun (typiquement un groupe de découverte locale).
    address4 = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Adresse IPv4 locale (quad pointé), utilisée par les groupes address_family = \"inet\".";
    };
    discoveryInterface = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Interface du réseau local utilisée par la découverte automatique (différente de ifName, souvent tun0/Yggdrasil).";
    };
    peers = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ ]; };
    extraGroups = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule { options = {
        zone = lib.mkOption { type = lib.types.str; };
        pskFile = lib.mkOption { type = lib.types.str; };
        peers = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ ]; };
        addressFamily = lib.mkOption {
          type = lib.types.enum [ "inet6" "inet" ];
          default = "inet6";
          description = "Address family for this group: inet6 (default) or inet (IPv4-only network).";
        };
      }; });
      default = [ ];
      example = lib.literalExpression ''[ { zone = "famille"; pskFile = "/var/lib/dhtdns/psk-famille"; peers = [ "[fd00::42]:5354" ]; } ]'';
      description = ''
        Groupes supplémentaires auxquels ce nœud appartient, en plus du groupe
        principal (qui reste décrit par `zone`, `pskFile` et `peers`). Dès que
        cette liste est non vide, la configuration générée prend la forme
        `[[groups]]` : le groupe principal y est repris en premier, et ni
        `[group]` ni `[dns] zone` ne sont écrits. Tous les groupes partagent le
        même port et le même service DNS local, qui sert toutes les zones.

        Comme un groupe qu'on rejoint possède déjà sa clé, aucune PSK n'est
        générée au démarrage pour un groupe supplémentaire : `pskFile` doit
        désigner un fichier contenant une PSK hexadécimale de 32 octets,
        lisible par l'utilisateur `dhtdns` (propriétaire `root:dhtdns`, mode
        0640). Deux groupes — principal compris — ne peuvent avoir ni la même
        zone ni le même `pskFile`.
      '';
    };
    pskFile = lib.mkOption { type = lib.types.str; default = pskPath; };
    zone = lib.mkOption { type = lib.types.str; default = "y"; };
    ttl = lib.mkOption { type = lib.types.ints.positive; default = 300; };
    dnsListen = lib.mkOption { type = lib.types.str; default = "::1"; };
    dnsPort = lib.mkOption { type = lib.types.port; default = 8053; };
    services = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule { options = {
        name = lib.mkOption { type = lib.types.str; };
        port = lib.mkOption { type = lib.types.port; };
        target = lib.mkOption { type = lib.types.str; default = ""; };
        txt = lib.mkOption { type = lib.types.attrsOf lib.types.str; default = { }; };
        instance = lib.mkOption { type = lib.types.str; default = ""; };
      }; });
      default = [ ];
    };
    hosts = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule { options = {
        name = lib.mkOption { type = lib.types.str; };
        address = lib.mkOption { type = lib.types.str; default = ""; };
        address4 = lib.mkOption { type = lib.types.str; default = ""; };
      }; });
      default = [ ];
      example = lib.literalExpression ''[ { name = "imprimante"; address = "200:1234::1"; address4 = "192.168.1.20"; } ]'';
      description = ''
        Noms publiés pour des machines SANS dhtdns (imprimante, NAS…), dans
        la zone locale. `name` est un label simple sans point, distinct de
        `hostName` ; au moins une de `address` (IPv6, AAAA) ou `address4`
        (IPv4, A) est requise. Le nom appartient au premier membre vivant qui
        le publie (SPEC.md §8) et disparaît au plus tard `ttl` secondes après
        l'arrêt de ce membre : publishez-le depuis un membre toujours allumé.
      '';
    };
    openFirewall = lib.mkEnableOption "open dhtdns UDP ports" // { default = false; };
    discovery = lib.mkEnableOption "automatic LAN peer discovery (IPv4 broadcast / IPv6 link-local multicast)" // { default = true; };
    discoveryInterval = lib.mkOption {
      type = lib.types.ints.positive;
      default = 60;
      description = "Interval between two discovery broadcasts (seconds).";
    };
  };

  config = lib.mkIf cfg.enable {
    users.users.dhtdns = {
      isSystemUser = true;
      group = "dhtdns";
      home = "/var/lib/dhtdns";
      shell = pkgs.bash;
    };
    users.groups.dhtdns = { };

    environment.systemPackages = [ cfg.package ];
    networking.firewall.allowedUDPPorts = lib.mkIf cfg.openFirewall [ cfg.port cfg.dnsPort ];

    # Régime des clés de groupe, identique pour toutes : propriétaire
    # `root:dhtdns`, mode 0640. Le démon tourne en `dhtdns` (User=), il lui
    # faut donc lire la clé sans être propriétaire ; un fichier en 0600
    # `jacques:users` — cas d'une clé laissée dans /tmp pendant un test — est
    # illisible et fait boucler le service sur « Permission denied ».
    # Seule la clé du groupe principal est GÉNÉRÉE si absente : celle d'un
    # groupe supplémentaire est fournie par l'opérateur (elle est partagée
    # avec les autres membres du groupe), on se contente de la sécuriser.
    systemd.services.dhtdns-key = {
      description = "Generate dhtdns PSK if missing";
      before = [ "dhtdns.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = pkgs.writeShellScript "dhtdns-key" ''
          set -eu
          install -d -m 0750 -o dhtdns -g dhtdns /var/lib/dhtdns
          if [ ! -s ${cfg.pskFile} ]; then
            ${cfg.package}/bin/dhtdns keygen > ${cfg.pskFile}
            chmod 0640 ${cfg.pskFile}
            chown root:dhtdns ${cfg.pskFile}
          fi
          ${lib.concatMapStrings (g: ''
            if [ -e ${g.pskFile} ]; then
              # Clé fournie par l'opérateur : on la sécurise sans jamais la
              # régénérer (elle est partagée avec les autres membres).
              chown root:dhtdns ${g.pskFile}
              chmod 0640 ${g.pskFile}
            else
              echo "dhtdns-key: ${g.pskFile} absent (groupe ${g.zone})" >&2
            fi
          '') cfg.extraGroups}
        '';
      };
      path = [ pkgs.coreutils ];
    };

    systemd.services.dhtdns = {
      description = "dhtdns peer-to-peer DNS service";
      wantedBy = [ "multi-user.target" ];
      # Incident 2026-09-26 : un `nixos-rebuild switch` a redémarré
      # yggdrasil.service et dhtdns dans la même seconde ; tun0 n'avait pas
      # encore son adresse (« adresse locale introuvable sur tun0 ») et le
      # service est resté `failed`, sans plus de résolution `.y`. On ordonne
      # donc dhtdns après yggdrasil (sans l'imposer dans `wants` : le module
      # ne doit pas activer Yggdrasil) et on relance en cas d'échec, sans
      # limite de rafale, jusqu'à ce que l'interface soit prête.
      after = [ "network-online.target" "dhtdns-key.service" "yggdrasil.service" ];
      wants = [ "network-online.target" "dhtdns-key.service" ];
      startLimitIntervalSec = 0;
      serviceConfig = {
        Type = "simple";
        Restart = "on-failure";
        RestartSec = 5;
        ExecStart = "${cfg.package}/bin/dhtdns run --config ${configFile}";
        StateDirectory = "dhtdns";
        User = "dhtdns";
        Group = "dhtdns";
        UMask = "0077";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        BindPaths = tmpPskPaths;
        # Contrôle explicite des clés AVANT le démon : sans lui, une clé
        # manquante se traduit par une erreur de montage ou une boucle de
        # redémarrage, jamais par un message qui dit laquelle manque.
        ExecStartPre = pkgs.writeShellScript "dhtdns-check-keys" ''
          set -eu
          missing=""
          for f in ${lib.escapeShellArg cfg.pskFile} ${lib.concatMapStringsSep " " (g: lib.escapeShellArg g.pskFile) cfg.extraGroups}; do
            if [ ! -s "$f" ]; then
              missing="$missing $f"
            fi
          done
          if [ -n "$missing" ]; then
            echo "dhtdns: clé(s) de groupe absente(s) :$missing" >&2
            echo "dhtdns: une PSK hexadécimale de 32 octets est requise par groupe." >&2
            echo "dhtdns: installez-la par ex. :" >&2
            echo "  sudo install -o root -g dhtdns -m 0640 <fichier> <chemin>" >&2
            exit 1
          fi
        '';
      };
    };

    systemd.services.dhtdns-route = {
      description = "Route the dhtdns zone through systemd-resolved";
      wantedBy = [ "multi-user.target" ];
      after = [ "systemd-resolved.service" "yggdrasil.service" ];
      wants = [ "yggdrasil.service" ];
      bindsTo = [ "yggdrasil.service" ];
      partOf = [ "yggdrasil.service" ];
      # Même incident 2026-09-26 : yggdrasil.service est déjà « active » quand
      # resolvectl échoue sur une interface tun0 inexistante
      # (« Failed to resolve interface "tun0" »), donc `after` ne suffit pas.
      # On relance le oneshot en cas d'échec, sans limite de rafale.
      startLimitIntervalSec = 0;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        Restart = "on-failure";
        RestartSec = 2;
        ExecStart = [
          # Serveur : crochets UNIQUEMENT pour une adresse IPv6. Sans elles,
          # `::1:8053` est lu comme une adresse IPv6 (dernier groupe 0x8053),
          # pas comme un port ; AVEC elles, `[127.0.0.1]:8053` est refusé.
          "${pkgs.systemd}/bin/resolvectl dns ${cfg.ifName} ${dhtdnsDnsServerArg}"

          # TOUTES les zones servies, groupe principal compris : le résolveur
          # local les sert toutes (`resolver.new_multi`, une seule écoute DNS),
          # une seule paire DNS/domaines suffit. Sans les zones des groupes
          # supplémentaires — un groupe local, par exemple — leurs noms
          # (`peron.p`) ne seraient routés nulle part et « ping » répondrait
          # « Nom ou service inconnu » alors que le service DNS répond bien.
          "${pkgs.systemd}/bin/resolvectl domain ${cfg.ifName} ${dhtdnsDomainArgs}"
        ];
        ExecStop = "${pkgs.systemd}/bin/resolvectl revert ${cfg.ifName}";
      };
    };

    # Rattacher dhtdns-route au cycle de vie de yggdrasil. Définition liste
    # simple : sous le type listOf, elle se concatène avec le `wants` posé par
    # la config (ex. vpn_yggdrasil.nix), sans mkForce ni auto-référence.
    # NB : l'ancienne forme « lib.mkForce (config...or []) ++ [...] » était
    # invalide (++ sur le wrapper override, et auto-référence récursive).
    systemd.services.yggdrasil.wants = [ "dhtdns-route.service" ];

    # Format v2 : la clé DHT porte le nom relatif, donc un nom d'hôte contenant
    # un point serait ambigu. On refuse ici plutôt que de laisser le démon
    # échouer au chargement de sa configuration. L'assertion ne porte que sur
    # la valeur effective : par défaut `hostName` est déjà réduit à son
    # premier label, donc seul un `hostName` explicite peut la déclencher.
    # NB : dans l'attribut `config` explicite, comme ici, `assertions` doit
    # être déclaré à l'intérieur — en dehors, le système de modules le
    # refuse (« unsupported attribute `assertions` »).
    assertions = [
      {
        assertion = !(lib.hasInfix "." cfg.hostName);
        message = "services.dhtdns.hostName doit être un label simple sans point, obtenu \"${cfg.hostName}\".";
      }
      {
        assertion = lib.all (h: !(lib.hasInfix "." h.name)) cfg.hosts;
        message = "chaque services.dhtdns.hosts.name doit être un label simple sans point.";
      }
      {
        assertion = lib.all (h: !(h.name == cfg.hostName)) cfg.hosts;
        message = "services.dhtdns.hosts.name ne peut pas être égal à services.dhtdns.hostName.";
      }
      {
        assertion = lib.all (h: h.address != "" || h.address4 != "") cfg.hosts;
        message = "chaque entrée services.dhtdns.hosts requiert address (IPv6) ou address4 (IPv4).";
      }
      {
        assertion = distinct (map (g: g.zone) allGroups);
        message = "chaque zone de services.dhtdns (zone, extraGroups[].zone) doit être distincte : deux groupes de même zone rendent l'aiguillage DNS ambigu.";
      }
      {
        assertion = distinct (map (g: g.pskFile) allGroups);
        message = "chaque services.dhtdns.pskFile (extraGroups[].pskFile compris) doit être distinct : deux groupes partageant la même PSK appartiendraient au même groupe.";
      }
    ];
  };
}