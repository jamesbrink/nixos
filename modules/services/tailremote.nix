# TailRemote: this machine's Wayland desktop in any browser on the tailnet.
#
# Two units, so the host never needs Tailscale operator rights:
# - tailremote-host.service (user): captures the desktop session and serves the
#   web UI on loopback. The name is fixed: `tailremote start|stop` and the Hub
#   UI drive it through systemctl.
# - tailremote-serve.service (system): publishes that port on the tailnet with
#   `tailscale serve` (HTTPS, certificate from Tailscale).
#
# TailRemote has no login or approval prompt of its own: a viewer that gets in
# controls the desktop as `user`. `allowedLogins` limits that to named Tailscale
# accounts (our patch; upstream admits the whole tailnet). Media is peer-to-peer
# WebRTC over ephemeral UDP, so the firewall must let that in on the Tailscale
# interface.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.tailremote;
  tailscale = config.services.tailscale.package;
in
{
  options.services.tailremote = {
    enable = lib.mkEnableOption "the TailRemote browser remote desktop host";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ../../pkgs/tailremote.nix { inherit tailscale; };
      defaultText = lib.literalExpression "pkgs.callPackage ../../pkgs/tailremote.nix { inherit tailscale; }";
      description = "TailRemote package to run.";
    };

    user = lib.mkOption {
      type = lib.types.str;
      example = "jamesbrink";
      description = "User whose graphical session is shared.";
    };

    allowedLogins = lib.mkOption {
      type = lib.types.nullOr (lib.types.nonEmptyListOf (lib.types.strMatching "[^[:space:]]+"));
      example = [ "alice@example.com" ];
      description = ''
        Tailscale logins that may view and control the desktop. Tagged devices
        have no login and are refused. null admits every device on the tailnet
        that can reach httpsPort. Deliberately has no default.
      '';
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 7442;
      description = "Loopback HTTP port of the host. The `tailremote` CLI and Hub UI expect the default.";
    };

    httpsPort = lib.mkOption {
      type = lib.types.port;
      default = 7443;
      description = "Tailnet HTTPS port viewers open: https://<machine>.<tailnet>.ts.net:<httpsPort>.";
    };

    remoteUnlock = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Let a viewer unlock a locked session by entering the user's password (checked through PAM).";
    };

    extraArgs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "--headless" ];
      description = "Additional arguments for `tailremote up`.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = config.services.tailscale.enable;
        message = "services.tailremote publishes the desktop with `tailscale serve`; enable services.tailscale.";
      }
      {
        assertion = cfg.port != cfg.httpsPort;
        message = "services.tailremote: port and httpsPort must differ.";
      }
    ];

    environment.systemPackages = [ cfg.package ];

    # The host offers remote unlock only when this PAM service exists.
    security.pam.services.tailremote = lib.mkIf cfg.remoteUnlock { };

    systemd.user.services.tailremote-host = {
      description = "TailRemote desktop host";
      documentation = [ "https://github.com/LewisOrton/tailremote" ];
      after = [
        "graphical-session.target"
        "pipewire.service"
        "wireplumber.service"
      ];
      partOf = [ "graphical-session.target" ];
      wantedBy = [ "graphical-session.target" ];
      unitConfig = {
        ConditionEnvironment = "WAYLAND_DISPLAY";
        ConditionUser = cfg.user;
      };
      environment = lib.optionalAttrs (cfg.allowedLogins != null) {
        TAILREMOTE_ALLOWED_LOGINS = lib.concatStringsSep " " cfg.allowedLogins;
      };
      path = [
        config.systemd.package
      ]
      ++ lib.optional config.programs.hyprland.enable config.programs.hyprland.package;
      # Sandboxing options would imply NoNewPrivileges for a user unit, which
      # breaks the setuid password check behind remote unlock.
      serviceConfig = {
        ExecStart = lib.escapeShellArgs (
          [
            (lib.getExe cfg.package)
            "up"
            "--port"
            (toString cfg.port)
            "--https-port"
            (toString cfg.httpsPort)
            "--web-dir"
            "${cfg.package}/share/tailremote/web"
            "--no-serve"
          ]
          ++ cfg.extraArgs
        );
        Restart = "on-failure";
        RestartSec = 3;
        TimeoutStopSec = 5;
      };
    };

    systemd.services.tailremote-serve = {
      description = "Publish TailRemote on the tailnet";
      after = [
        "tailscaled.service"
        "tailscaled-autoconnect.service"
      ];
      wants = [ "tailscaled.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${lib.getExe' tailscale "tailscale"} serve --bg --https=${toString cfg.httpsPort} http://127.0.0.1:${toString cfg.port}";
        ExecStop = "-${lib.getExe' tailscale "tailscale"} serve --https=${toString cfg.httpsPort} off";
        # Fails until the node is logged in; without HTTPS certificates enabled
        # on the tailnet it waits for consent instead, hence the timeout.
        Restart = "on-failure";
        RestartSec = 10;
        TimeoutStartSec = 30;
      };
    };
  };
}
