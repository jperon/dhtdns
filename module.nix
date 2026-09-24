{ config, lib, pkgs, ... }:

let
  cfg = config.services.dhtdns;
  pskPath = "/var/lib/dhtdns/psk";
  configFile = pkgs.formats.toml { }.generate "dhtdns-config.toml" {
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
    services = cfg.services;
  };
  unit = "dhtdns.service";
in {
  options.services.dhtdns = {
    enable = lib.mkEnableOption "dhtdns";
    package = lib.mkOption { type = lib.types.package; default = pkgs.dhtdns; };
    nodeName = lib.mkOption { type = lib.types.str; };
    ifName = lib.mkOption { type = lib.types.str; default = "tun0"; };
    listen = lib.mkOption { type = lib.types.str; default = "::"; };
    port = lib.mkOption { type = lib.types.port; default = 5354; };
    peers = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ ]; };
    pskFile = lib.mkOption { type = lib.types.str; default = pskPath; };
    zone = lib.mkOption { type = lib.types.str; default = "y"; };
    ttl = lib.mkOption { type = lib.types.positiveInt; default = 300; };
    dnsListen = lib.mkOption { type = lib.types.str; default = "::1"; };
    dnsPort = lib.mkOption { type = lib.types.port; default = 8053; };
    services = lib.mkOption { type = lib.types.listOf (lib.types.submodule { options = {
      name = lib.mkOption { type = lib.types.str; };
      port = lib.mkOption { type = lib.types.port; };
      target = lib.mkOption { type = lib.types.str; default = ""; };
      txt = lib.mkOption { type = lib.types.attrsOf lib.types.str; default = { }; };
      instance = lib.mkOption { type = lib.types.str; default = ""; };
    }; }); default = [ ]; };
    openFirewall = lib.mkEnableOption "open dhtdns UDP ports" // { default = false; };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ cfg.package ];
    networking.firewall.allowedUDPPorts = lib.mkIf cfg.openFirewall [ cfg.port cfg.dnsPort ];
    systemd.services.dhtdns = {
      description = "dhtdns peer-to-peer DNS service";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        Type = "simple";
        ExecStart = "${cfg.package}/bin/dhtdns run --config ${configFile}";
        StateDirectory = "dhtdns";
        DynamicUser = true;
        UMask = "0077";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
      };
      preStart = ''
        install -d -m 0700 /var/lib/dhtdns
        if [ ! -s ${cfg.pskFile} ]; then
          ${cfg.package}/bin/dhtdns keygen > ${cfg.pskFile}
          chmod 0600 ${cfg.pskFile}
        fi
      '';
    };
    systemd.services.dhtdns-route = {
      description = "Route the dhtdns zone through systemd-resolved";
      wantedBy = [ "multi-user.target" ];
      after = [ "systemd-resolved.service" "yggdrasil.service" ];
      wants = [ "yggdrasil.service" ];
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
      serviceConfig.ExecStart = "${pkgs.resolvectl}/bin/resolvectl dns ${cfg.ifName} ${cfg.dnsListen}:${cfg.dnsPort} --domain=~${cfg.zone}";
    };
  };
}
