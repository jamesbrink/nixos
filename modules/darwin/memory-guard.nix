# Stops, then kills, runaway build jobs before macOS runs out of memory.
# See docs/memory-guard.md.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.memory-guard;
  package = pkgs.callPackage ../../pkgs/memory-guard { };
  flags =
    flag:
    lib.concatMap (glob: [
      flag
      glob
    ]);
  allowlist =
    flags "--name" (cfg.names ++ cfg.extraNames)
    ++ flags "--path" cfg.extraPaths
    ++ flags "--uid" (map toString cfg.uids)
    ++ lib.optional cfg.cargoTargets "--cargo-targets";
  # Status, start, stop and log, with zsh completion.
  memguard = pkgs.runCommand "memguard" { nativeBuildInputs = [ pkgs.installShellFiles ]; } ''
    install -Dm755 ${
      pkgs.replaceVars ../../pkgs/memory-guard/memguard.sh {
        inherit (pkgs) bash;
        list = lib.escapeShellArgs ([ (lib.getExe package) ] ++ allowlist ++ [ "--list" ]);
      }
    } $out/bin/memguard
    installShellCompletion --zsh --name _memguard ${../../pkgs/memory-guard/_memguard}
  '';
in
{
  options.services.memory-guard = {
    enable = lib.mkEnableOption "the memory guard, which stops and kills allowlisted jobs when memory runs out";

    names = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "cargo"
        "cargo-*"
        "clippy-driver"
        "rust-lld"
        "rustc"
        "rustdoc"
      ];
      description = "Globs matched against a process's executable name.";
    };

    cargoTargets = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Whether binaries built by Cargo, run from its `target/` folder, are on the list.";
    };

    uids = lib.mkOption {
      type = lib.types.nonEmptyListOf lib.types.ints.positive;
      example = [ 501 ];
      description = "Users whose processes may be touched. Everyone else's are left alone.";
    };

    extraNames = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Executable name globs to add to the Rust defaults.";
    };

    extraPaths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Globs matched against the full executable path; `*` also matches `/`.";
    };

    extraFlags = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "--kill-swap"
        "30"
      ];
      description = "Threshold overrides, or `--dry-run` to only log. The defaults suit a 48 GB Mac.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ memguard ];

    launchd.daemons.memory-guard = {
      command = lib.escapeShellArgs (
        [
          (lib.getExe package)
          "--shared"
          "/memory-guard"
        ]
        ++ allowlist
        ++ cfg.extraFlags
      );
      serviceConfig = {
        KeepAlive = true;
        ProcessType = "Interactive";
        RunAtLoad = true;
        StandardErrorPath = "/var/log/memory-guard.log";
        ThrottleInterval = 5;
      };
    };
  };
}
