# GitHub Actions runners for quantierra/nyc-real-estate-rust's CI
# (that repo's .github/workflows/ci.yml and docs/ci.md): the `rust` job
# (`runs-on: qre-rust`) and the `static` job (`runs-on: ci-light`).
#
# qre-rust: two long-lived runners, so two pull requests build at once. Everything that
# lasts (sccache, CARGO_HOME, two build dirs keyed by the manifests, the trees
# that passed) lives on the storage-fast/qre-ci ZFS dataset at CACHE_DIR; the
# job only uses it when it is a mount point, and runs uncached otherwise.
#
# Registration reads TOKEN_FILE (root 0600, provisioned by hand like the
# other hand-placed files on this host; see docs/qre-ci-runners.md): a
# fine-grained PAT for the quantierra org with "Self-hosted runners:
# read/write" keeps re-registering on its own; a one-hour registration token
# (`gh api -X POST /orgs/quantierra/actions/runners/registration-token`)
# registers once, and the unit's state dir keeps the credentials until the
# file, the labels or the URL change.
#
# ci-light: two small long-lived runners for `static` (fmt, treefmt, budgets,
# arch-lint, the tooling tests: about a minute, no compile, no database), so
# static never waits for the AWS pool to scale up from zero (James,
# 2026-11-29: "every host should have a static runner as well"). They run as
# their own user, `github-runner-light`, with no access to the qre-rust
# cache (its green-tree markers let a push to main skip the rust job), and
# are capped at 4 CPUs and 8 GiB each so they never crowd the desktop. Their
# registration token is a separate file, lightTokenFile, so replacing it
# never re-registers the qre-rust runners.
#
# factory-ci: two runners for quantierra/omp-factory's own CI (its ci.yml
# jobs test, e2e and flake-check all say `runs-on: factory-ci`). Until
# 2026-12-07 that label had one runner (loader-dev's factory-1) plus the AWS
# pool's light lanes, so with the pool at zero its PR CI queued 20-37 min
# (James, 2026-12-07: "Every host should have this capability"). Own user
# `github-runner-factory`, own token file, 8 CPUs and 16 GiB each. e2e runs
# Chromium (Playwright, nixpkgs' build), which sandboxes itself with user
# namespaces and @mount syscalls: those units drop the module's seccomp
# filter and namespace restriction, as the AWS pool's and loader-dev's
# factory-ci lanes do (CI code is arbitrary code anyway; the user, the caps
# and the no-tailnet rule are the boundary). Unlike the pool, /proc stays
# invisible (ProtectProc): a job never sees the desktop's processes.
#
# Isolation follows quantierra/infra's loader-dev runners: a plain system
# user, no tailnet (the dev database lives there), no Docker, memory capped
# so one runaway link cannot take the box down, no tailnet DNS beyond
# MagicDNS itself.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  runners = [
    "qre-rust-1"
    "qre-rust-2"
  ];
  cacheDir = "/var/cache/github-runner/qre-rust";
  tokenFile = "/etc/github-runner/quantierra.token";
  lightRunners = [
    "ci-light-1"
    "ci-light-2"
  ];
  lightUser = "github-runner-light";
  lightWork = "/var/lib/github-runner-light-work";
  lightTokenFile = "/etc/github-runner/quantierra-ci-light.token";
  factoryRunners = [
    "factory-ci-1"
    "factory-ci-2"
  ];
  factoryUser = "github-runner-factory";
  factoryWork = "/var/lib/github-runner-factory-work";
  factoryTokenFile = "/etc/github-runner/quantierra-factory-ci.token";
  # The job runs inside `nix develop`, which brings its own toolchain;
  # these are for actions/checkout and the job script's plumbing.
  runnerPackages = with pkgs; [
    config.nix.package
    bash
    coreutils
    findutils
    gnugrep
    gnused
    gawk
    git
    gh
    python3
    jq
    curl
    gnutar
    gzip
    zstd
    xz
    unzip
    openssh
    util-linux
    rsync
  ];
  # No tailnet: the dev database and the other hosts live there. The box
  # resolves through systemd-resolved, which may forward to MagicDNS.
  noTailnet = {
    IPAddressAllow = [
      "100.100.100.100"
      "fd7a:115c:a1e0::53"
    ];
    IPAddressDeny = [
      "100.64.0.0/10"
      "fd7a:115c:a1e0::/48"
    ];
  };
in
{
  users.groups.github-runner = { };
  users.users.github-runner = {
    isSystemUser = true;
    group = "github-runner";
    home = "/var/lib/github-runner-home";
    createHome = true;
    description = "GitHub Actions runner (quantierra)";
  };
  users.groups.${lightUser} = { };
  users.users.${lightUser} = {
    isSystemUser = true;
    group = lightUser;
    home = "/var/lib/github-runner-light-home";
    createHome = true;
    description = "GitHub Actions ci-light runner (quantierra)";
  };
  users.groups.${factoryUser} = { };
  users.users.${factoryUser} = {
    isSystemUser = true;
    group = factoryUser;
    home = "/var/lib/github-runner-factory-home";
    createHome = true;
    description = "GitHub Actions factory-ci runner (quantierra/omp-factory)";
  };

  # Work dirs on disk, not in the unit's tmpfs RuntimeDirectory: a checkout
  # per job. The cache dataset is created by hand (`zfs create -o
  # mountpoint=${cacheDir} storage-fast/qre-ci`) and mounted by
  # zfs-mount.service; its root is chowned once, on the dataset.
  systemd.tmpfiles.rules = [
    "d /var/cache/github-runner 0755 root root -"
    "d /var/lib/github-runner-work 0750 github-runner github-runner -"
    "d /etc/github-runner 0700 root root -"
  ]
  ++ map (n: "d /var/lib/github-runner-work/${n} 0750 github-runner github-runner -") runners
  ++ [ "d ${lightWork} 0750 ${lightUser} ${lightUser} -" ]
  ++ map (n: "d ${lightWork}/${n} 0750 ${lightUser} ${lightUser} -") lightRunners
  ++ [ "d ${factoryWork} 0750 ${factoryUser} ${factoryUser} -" ]
  ++ map (n: "d ${factoryWork}/${n} 0750 ${factoryUser} ${factoryUser} -") factoryRunners;

  services.github-runners =
    lib.genAttrs runners (n: {
      enable = true;
      url = "https://github.com/quantierra";
      inherit tokenFile;
      name = "hal9000-${n}";
      extraLabels = [ "qre-rust" ];
      # Long-lived: the registration survives restarts with a registration
      # token; a PAT would allow `ephemeral = true` (a fresh runner per job).
      ephemeral = false;
      replace = true;
      user = "github-runner";
      group = "github-runner";
      workDir = "/var/lib/github-runner-work/${n}";
      extraPackages = runnerPackages;
      serviceOverrides = noTailnet // {
        # The persistent cache, outside the work dir.
        ReadWritePaths = [ cacheDir ];
        # As on loader-dev, where this job is proven: the real uid for the nix
        # daemon socket and the cache dataset's ownership.
        PrivateUsers = false;
        # A full workspace build at 32 jobs peaks well under this; the cap is
        # for a runaway, not the normal case. Two runners may both build.
        MemoryHigh = "28G";
        MemoryMax = "36G";
        # Jobs can leave processes behind; always come back, quickly.
        Restart = lib.mkForce "always";
        RestartSec = 5;
        TimeoutStopSec = 15;
        LimitCORE = 0;
      };
    })
    // lib.genAttrs lightRunners (n: {
      enable = true;
      url = "https://github.com/quantierra";
      tokenFile = lightTokenFile;
      name = "hal9000-${n}";
      extraLabels = [ "ci-light" ];
      ephemeral = false;
      replace = true;
      user = lightUser;
      group = lightUser;
      workDir = "${lightWork}/${n}";
      # static's tooling tests use pgrep (scripts/pgenv_test.py); the pool's
      # ci-light lanes carry procps and gnupg too (quantierra/infra
      # build-host-pool-ci.nix). Light only: the qre-rust units stay as they are.
      extraPackages = runnerPackages ++ [
        pkgs.procps
        pkgs.gnupg
      ];
      serviceOverrides = noTailnet // {
        # The nix daemon socket wants the real uid, as for qre-rust.
        PrivateUsers = false;
        # static is fmt and lint: a couple of cores for a minute. The caps keep
        # a burst of merge-train runs from crowding the desktop.
        CPUQuota = "400%";
        CPUWeight = 50;
        IOWeight = 50;
        MemoryHigh = "6G";
        MemoryMax = "8G";
        Restart = lib.mkForce "always";
        RestartSec = 5;
        TimeoutStopSec = 15;
        LimitCORE = 0;
      };
    })
    // lib.genAttrs factoryRunners (n: {
      enable = true;
      url = "https://github.com/quantierra";
      tokenFile = factoryTokenFile;
      name = "hal9000-${n}";
      extraLabels = [ "factory-ci" ];
      ephemeral = false;
      replace = true;
      user = factoryUser;
      group = factoryUser;
      workDir = "${factoryWork}/${n}";
      # .github/ci/sweep.sh and the suites use ps/pgrep; as the pool's factory-ci lanes
      extraPackages = runnerPackages ++ [
        pkgs.procps
        pkgs.gnupg
      ];
      serviceOverrides = noTailnet // {
        PrivateUsers = false;
        # Chromium (e2e) needs user namespaces and @mount syscalls (header above), but not other
        # users' processes: /proc shows only this user's (tested 2026-12-07: e2e specs green)
        ProtectProc = "invisible";
        SystemCallFilter = lib.mkForce [ ];
        RestrictNamespaces = false;
        # test runs 4 shards side by side and e2e three boards: 8 CPUs, 16 GiB
        CPUQuota = "800%";
        CPUWeight = 50;
        IOWeight = 50;
        MemoryHigh = "12G";
        MemoryMax = "16G";
        Restart = lib.mkForce "always";
        RestartSec = 5;
        TimeoutStopSec = 15;
        LimitCORE = 0;
      };
    });

  # Start after the cache dataset is mounted: the job keys everything on it
  # being a mount point, and a runner that came up before zfs-mount would
  # run its first job uncached.
  # (ci-light has no cache and needs no ordering beyond the module's own.)
  systemd.services = lib.listToAttrs (
    map (
      n:
      lib.nameValuePair "github-runner-${n}" {
        after = [
          "zfs-mount.service"
          "network-online.target"
        ];
        wants = [
          "zfs-mount.service"
          "network-online.target"
        ];
      }
    ) runners
  );
}
