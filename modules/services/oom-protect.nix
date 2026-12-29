# Protect selected long-running processes (e.g., AI coding agents) from the
# Linux kernel OOM killer without letting their spawned child workloads
# (builds, tests, renders) inherit that protection.
#
# Sets /proc/<pid>/oom_score_adj to `scoreAdjust` (default -900) on processes
# matching `exePatterns` or `commPatterns`, and resets any non-matching user
# process (uid >= minResetUid) that inherited `scoreAdjust` back to 0.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.oom-protect;

  configFile = pkgs.writeText "oom-protect.json" (
    builtins.toJSON {
      score_adjust = cfg.scoreAdjust;
      interval_sec = cfg.intervalSec;
      min_reset_uid = cfg.minResetUid;
      exe_patterns = cfg.exePatterns;
      comm_patterns = cfg.commPatterns;
    }
  );

  oomProtectScript = pkgs.writeScript "oom-protect" ''
    #!${pkgs.python3}/bin/python3
    import fnmatch
    import json
    import os
    import signal
    import sys
    import time

    STOP = False


    def handle_signal(_signum: int, _frame: object) -> None:
        global STOP
        STOP = True


    def matches(value: str, patterns: list[str]) -> bool:
        return any(fnmatch.fnmatchcase(value, pat) for pat in patterns)


    def read_text(path: str) -> str:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            return f.read().strip()


    def write_oom_score_adj(pid: str, value: int) -> bool:
        try:
            with open(f"/proc/{pid}/oom_score_adj", "w", encoding="utf-8") as f:
                f.write(f"{value}\n")
            return True
        except PermissionError as err:
            print(
                f"permission denied writing /proc/{pid}/oom_score_adj={value}: {err}",
                file=sys.stderr,
                flush=True,
            )
            return False
        except OSError:
            return False


    def scan_once(
        score_adjust: int,
        min_reset_uid: int,
        exe_patterns: list[str],
        comm_patterns: list[str],
    ) -> None:
        try:
            entries = os.listdir("/proc")
        except OSError:
            return

        for pid in entries:
            if not pid.isdigit():
                continue
            proc_dir = f"/proc/{pid}"
            try:
                uid = os.stat(proc_dir).st_uid
                current = int(read_text(f"{proc_dir}/oom_score_adj"))
                comm = read_text(f"{proc_dir}/comm")
            except (OSError, ValueError):
                continue

            try:
                exe = os.readlink(f"{proc_dir}/exe")
                if exe.endswith(" (deleted)"):
                    exe = exe[: -len(" (deleted)")]
            except OSError:
                exe = ""

            is_protected = (exe and matches(exe, exe_patterns)) or (
                comm and matches(comm, comm_patterns)
            )

            if is_protected:
                if current != score_adjust and write_oom_score_adj(pid, score_adjust):
                    print(
                        f"protected pid={pid} comm={comm} exe={exe} "
                        f"oom_score_adj {current} -> {score_adjust}",
                        flush=True,
                    )
            elif uid >= min_reset_uid and current == score_adjust:
                if write_oom_score_adj(pid, 0):
                    print(
                        f"reset child pid={pid} comm={comm} exe={exe} "
                        f"oom_score_adj {current} -> 0",
                        flush=True,
                    )


    def main() -> int:
        if len(sys.argv) != 2:
            print("usage: oom-protect <config.json>", file=sys.stderr)
            return 2

        with open(sys.argv[1], "r", encoding="utf-8") as f:
            cfg = json.load(f)

        score_adjust = int(cfg["score_adjust"])
        interval_sec = max(1, int(cfg["interval_sec"]))
        min_reset_uid = int(cfg["min_reset_uid"])
        exe_patterns = list(cfg["exe_patterns"])
        comm_patterns = list(cfg["comm_patterns"])

        signal.signal(signal.SIGTERM, handle_signal)
        signal.signal(signal.SIGINT, handle_signal)

        print(
            f"oom-protect started: score_adjust={score_adjust} "
            f"interval={interval_sec}s exe_patterns={len(exe_patterns)} "
            f"comm_patterns={len(comm_patterns)}",
            flush=True,
        )

        while not STOP:
            scan_once(score_adjust, min_reset_uid, exe_patterns, comm_patterns)
            for _ in range(interval_sec * 2):
                if STOP:
                    break
                time.sleep(0.5)

        return 0


    if __name__ == "__main__":
        raise SystemExit(main())
  '';
in
{
  options.services.oom-protect = {
    enable = lib.mkEnableOption "per-process OOM killer protection daemon";

    scoreAdjust = lib.mkOption {
      type = lib.types.ints.between (-1000) 0;
      default = -900;
      description = ''
        Target /proc/<pid>/oom_score_adj for protected processes.
        -900 strongly protects processes while still allowing a last-resort
        kill if a protected process itself exhausts all memory; -1000 disables
        OOM killing unconditionally.
      '';
    };

    intervalSec = lib.mkOption {
      type = lib.types.ints.positive;
      default = 3;
      description = "Seconds between /proc scans.";
    };

    minResetUid = lib.mkOption {
      type = lib.types.ints.unsigned;
      default = 1000;
      description = ''
        Minimum UID for resetting inherited scoreAdjust values back to 0 on
        non-matching child processes. Keeps system daemons untouched.
      '';
    };

    exePatterns = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "/home/jamesbrink/.local/bin/agy"
        "/home/jamesbrink/.local/share/claude/versions/*"
      ];
      description = "fnmatch patterns matched against /proc/<pid>/exe.";
    };

    commPatterns = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "agy"
        "claude"
        "codex"
      ];
      description = "fnmatch patterns matched against /proc/<pid>/comm.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.services.oom-protect = {
      description = "Protect allowlisted processes from OOM killer";
      wantedBy = [ "multi-user.target" ];
      after = [ "local-fs.target" ];
      serviceConfig = {
        Type = "simple";
        ExecStart = "${oomProtectScript} ${configFile}";
        Restart = "always";
        RestartSec = 5;
        Nice = 10;
        OOMScoreAdjust = -1000;
        CapabilityBoundingSet = [
          "CAP_DAC_OVERRIDE"
          "CAP_DAC_READ_SEARCH"
          "CAP_SYS_PTRACE"
          "CAP_SYS_RESOURCE"
        ];
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectHome = "read-only";
        ProtectSystem = "strict";
      };
    };
  };
}
