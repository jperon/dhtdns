{ config, lib, pkgs, ... }:

let
  cfg = config.services.dhtdns;
  pskPath = "/var/lib/dhtdns/psk";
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
      };
      group = { peers = cfg.peers; psk_file = cfg.pskFile; };
      dns = { listen = cfg.dnsListen; port = cfg.dnsPort; zone = cfg.zone; ttl = cfg.ttl; };
      host = { name = cfg.hostName; };
      services = lib.filter (s: s.name != "") (lib.map (s: lib.optionalAttrs (s.target != "") { target = s.target; }
        // lib.optionalAttrs (s.instance != "") { instance = s.instance; }
        // { name = s.name; port = s.port; txt = s.txt; }) cfg.services);
    }
    // lib.optionalAttrs (cfg.hosts != [ ]) {
      hosts = lib.map (h: { name = h.name; }
        // lib.optionalAttrs (h.address != "") { address = h.address; }
        // lib.optionalAttrs (h.address4 != "") { address4 = h.address4; }) cfg.hosts;
    };
  configFile = (pkgs.formats.toml { }).generate "dhtdns-config.toml" configAttrs;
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
        (historique, LuaJIT + Monocypher dynamique) sont fournis par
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
    peers = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ ]; };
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
          # IPv6 entre crochets : sans elles, `::1:8053` est lu comme une
          # adresse IPv6 (dernier groupe 0x8053), pas comme un port.
          "${pkgs.systemd}/bin/resolvectl dns ${cfg.ifName} [${cfg.dnsListen}]:${toString cfg.dnsPort}"
          "${pkgs.systemd}/bin/resolvectl domain ${cfg.ifName} ~${cfg.zone}"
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
    ];
  };
}