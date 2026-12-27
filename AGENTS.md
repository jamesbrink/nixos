# AGENTS.md

Guidance for AI coding agents (Claude Code, Codex, Copilot) working in this repository. `CLAUDE.md` is a symlink to this file.

## Build, Test, and Deploy Commands

Enter the dev shell first: `nix develop` (or `direnv allow`) — sets `NIXPKGS_ALLOW_UNFREE=1` and exposes all helpers.

| Command                   | Purpose                                             |
| ------------------------- | --------------------------------------------------- |
| `format`                  | Run treefmt (nixfmt + prettier + ruff + shellcheck) |
| `check`                   | Run `nix flake check --impure`                      |
| `build <host>`            | Build host (auto-detects NixOS vs Darwin)           |
| `deploy <host>`           | Production deployment                               |
| `deploy-test <host>`      | Dry-run deployment (no activation)                  |
| `deploy-local <host>`     | Build locally, push to remote (for low-RAM targets) |
| `deploy-all`              | Parallel deploy to all hosts with summary report    |
| `health-check <host>`     | Post-deploy service verification                    |
| `show-generations <host>` | List rollback points                                |
| `rollback <host>`         | Revert to previous generation                       |
| `show-hosts`              | List all available host names                       |

All devshell commands (including the ones below) require `--impure` under the hood since `NIXPKGS_ALLOW_UNFREE=1` is set. When running raw `nix build` or `nix flake check` outside the devshell, pass `--impure`.

**Secrets management:**

- `secrets-edit <path>` — edit/create encrypted secret (auto-adds to secrets.nix)
- `secrets-rekey` — re-encrypt all secrets with current recipients
- `secrets-verify` — check all secrets decrypt correctly
- `scan-gitleaks` or `scan-secrets --all` — scan for leaked credentials before push

**Kubernetes (Rancher + monitoring):**

- `deploy-k8s rancher` — bootstrap/refresh Rancher + Grafana proxy

## Architecture Overview

### External Flake Wiring Pattern

When adding an external flake to a host, three things must be wired in `flake.nix`:

1. Add the flake input (e.g., `invokeai.url = "github:jamesbrink/InvokeAI/feature/nix-flake"`)
2. Add `<flake>.nixosModules.default` (or `darwinModules.default`) to the host's `modules` list
3. Add `<flake>.overlays.default` to the host's `nixpkgs.overlays` list

Then configure the service in the host's `default.nix`. See hal9000 (comfyui, invokeai, ai-toolkit, mold) and bender (invokeai) as reference.

### Key Patterns

**Host files** should only stitch profiles and host-specific overrides. Business logic belongs in modules or `scripts/`.

**Profiles** aggregate modules into roles: `server` (NixOS servers), `desktop` (NixOS with GUI), `darwin` (full macOS workstation), `darwin-slim` (headless macOS), `n100` (mini-PC cluster nodes), `keychron` (keyboard config). Darwin hosts use `home-manager-unstable` (follows `nixos-unstable`); NixOS hosts use stable `home-manager` (follows `nixpkgs`).

**specialArgs** passed to every host include `inputs`, `agenix`, `secretsPath`, and `hotkeysBundle`. Some hosts also get `self`, `claude-desktop`, `unstablePkgs`, and external flake inputs (e.g., `comfyui-nix`, `mold`). These are defined per-host in `flake.nix` and available in any imported module.

**Overlays** (`overlays/`) provide `unstablePkgs` and custom derivations (PixInsight, gogcli). Access via `pkgs.unstablePkgs.<package>`.

**Secrets** live in `secrets/` as `.age` files encrypted via agenix. Recipients are tracked in `secrets/secrets.nix`. Hosts decrypt using their SSH host key (`/etc/ssh/ssh_host_ed25519_key`).

**Network Infrastructure** is managed via the `mikrotik-terraform/` submodule (private repo with secrets). It configures the MikroTik CRS310-8G+2S+ router:

- Network: `10.70.100.0/24` with domain `home.urandom.io`
- DHCP static leases, DNS records, WireGuard VPNs, PXE boot
- Commands: `cd mikrotik-terraform && nix develop`, then `tf-plan` / `tf-apply`
- See `mikrotik-terraform/README.md` for full documentation

**Theme system** (`scripts/themectl/`) is a Python CLI used on Darwin and on the legacy Hyprland session (alienware); hal9000 disables it in favour of Omarchy's theming. It:

- Reads theme metadata from `modules/themes/lib.nix` and color definitions in `modules/themes/colors/`
- Syncs wallpapers from `external/omarchy/` submodule
- Rewrites configs for Alacritty, Ghostty, VSCode, Neovim, tmux, btop
- Drives yabai BSP/native mode toggle on macOS

### Desktop: Omarchy via nixarchy (hal9000)

hal9000 (NixOS 26.11) autologins into the "Omarchy" session from the `nixarchy` flake input (Omarchy v4, pinned to a nixarchy release tag, Quickshell shell), configured in `profiles/desktop/nixarchy.nix`. Overrides there: keep SDDM, pin `boot.kernelPackages = pkgs.linuxPackages` (nixarchy defaults to latest), keep nixpkgs Hyprland, disable `services.nixi`, and turn off the legacy shell from `modules/home-manager/hyprland` (Waybar, Mako, hypridle, swayosd, themectl, tray autostarts). That module still loads for tmux/terminals and for alienware's legacy session. Wi-Fi uses `modules/wifi-networkmanager.nix` (NetworkManager + iwd, wireless only; wired and `br0` stay on networkd).

- The video screensaver runs as Omarchy's screensaver: the profile overrides `omarchy-launch-screensaver` to exec `hypr-launch-screensaver`, and mpv uses Omarchy's window class `org.omarchy.screensaver`.
- Omarchy-owned, mutable user files (not in git): `~/.config/hypr/*.lua` (e.g. `monitors.lua` pins DP-1 at 7680x2160@120) and `~/.config/omarchy/shell.toml` (`[font] base-size = 24` doubles the bar/menus).
- Live debugging: copy `PATH`, `OMARCHY_PATH`, `WAYLAND_DISPLAY` and `HYPRLAND_INSTANCE_SIGNATURE` from the running `quickshell` process, then drive panels with `omarchy-shell <target> <method>`. `hyprctl dispatch` takes Lua (`hl.dsp.*`) in this session.
- Hyprland 0.53+ config (legacy session) uses `match:` window rules and `layoutmsg` for `togglesplit`/`splitratio`; HM `configType = "hyprlang"` is pinned because HM 26.05+ defaults to Lua.

### TailRemote (hal9000)

`services.tailremote` (`modules/services/tailremote.nix`, package in `pkgs/tailremote.nix`) shares the Omarchy desktop with any browser on the tailnet at `https://hal9000.tail3acca.ts.net:7443`. The user unit `tailremote-host` captures the session and listens on loopback 7442; the system unit `tailremote-serve` publishes it with `tailscale serve`. TailRemote has no login of its own, so `allowedLogins` (a local patch) limits it to James's Tailscale account; other accounts and tagged devices get a 403. Upstream has no Nix package and its updater does nothing on NixOS, so upgrade by bumping `version` and `hash`. Check it with `tailremote status` and `journalctl --user -u tailremote-host`.

### Zerobyte backups (hal9000)

`services.zerobyte` uses the nixpkgs module, running as root with `CAP_DAC_READ_SEARCH` and `CAP_DAC_OVERRIDE` added back (without them restic silently skips other users' private files). The only repository is `/mnt/storage20tb/zerobyte/2-eog` on the USB drive. Schedules, retention and excludes (models, caches and venvs are excluded) live in zerobyte's sqlite DB, not Nix. See [docs/zerobyte.md](docs/zerobyte.md).

### Manual (non-Nix) installs

The Antigravity CLI (`agy`), the Rex server on hal9000, Rex for Mac, omp and Claude Code are installed with vendor installers into `~/.local/bin` (or `/Applications`), not Nix. Rebuilds don't touch them. Install, login and upgrade steps are in [docs/manual-installs.md](docs/manual-installs.md).

### Container pruning

`modules/container-prune.nix` (`local.containerPrune.enable`, on hal9000, alienware and the n100s) runs weekly `system prune --all --filter until=336h` for Docker, system Podman, and each user's rootless Podman store (a `systemd.user` timer). Running containers, their images and volumes are kept; tune with `local.containerPrune.olderThanDays`.

### Memory guard (halcyon)

`services.memory-guard` (`modules/darwin/memory-guard.nix`, `pkgs/memory-guard`) is a root launchd daemon that pauses, then kills, allowlisted jobs (Rust builds and Downrange) before macOS runs out of memory and reboots. If a build on halcyon stops or dies with signal 9, check `/var/log/memory-guard.log` first. See [docs/memory-guard.md](docs/memory-guard.md).

### PostgreSQL 17 (hal9000)

Plain upstream `services.postgresql` for misc dev work: port 5432, trust auth from localhost/LAN/Tailscale, data on the `storage-fast/postgresql` ZFS dataset at `/var/lib/postgresql`. Connect with `psql -h hal9000` (superuser `jamesbrink` or `postgres`).

### LLM serving (hal9000)

`services.llama-swap` on port 8080 is the OpenAI-compatible endpoint (`http://hal9000:8080/v1`): it launches a `llama-server` per requested model and unloads after `ttl`. GGUFs live on the `storage-fast/llm` dataset (`/storage-fast/llm/models`, recordsize=1M). Ternary Bonsai 2 models need the PrismML llama.cpp fork (`overlays/llama-cpp-prism.nix`, input `llama-cpp-prism`, built for sm_89 only); stock GGUFs can use `pkgs.llama-cpp`. Models (no aliases): `bonsai-2-27b` (PQ2_0 + MTP bundle, 320K q4_0 KV pool shared by 8 slots, 262K per conversation) and `qwen3.8-27b` (UD-Q4_K_M + MTP draft, 128K q4_0 KV pool shared by 2 slots via `qwen38ContextTokens`; 64K uses q8_0). Only one fits the 4090 at a time, so switching models reloads and drops prompt caches. Both use MTP speculative decoding (`--spec-type draft-mtp`). Experimental `bonsai-2-27b-crack` uses the same Bonsai settings, including MTP, through a locally grafted CRACK + Bonsai MTP-head file; see [docs/bonsai2-hal9000-crack.md](docs/bonsai2-hal9000-crack.md). The `qwen3.8-flash-next-*` models on this endpoint run on Strata instead of llama.cpp; see the Strata section below. `qwen4-35b-a3b` (Unsloth UD-IQ4_XS in `/storage-fast/llm/models/Qwen4-35B-A3B`, MTP depth 2, vision, 256K q8_0 KV pool shared by 2 slots) runs on mainline llama.cpp (`overlays/llama-cpp-mainline.nix`, input `llama-cpp-mainline`, sm_89), which the PrismML fork predates; `-lm mmap --lazy-mode on` reads its 11.5 GB n-gram table from disk on demand and `--fit` offloads experts to host RAM, so its throughput on the 4090 is unmeasured until its first run. Add a model by adding an entry under `services.llama-swap.settings.models`. Measured sizing notes live in the comment above the service in `hosts/hal9000/default.nix`.

Hal9000 explicitly sets `services.llama-swap.listenAddress = "0.0.0.0"` with `openFirewall = true` for LAN/Tailscale clients. Upstream defaults to `localhost`; opening the firewall alone does not make the listener reachable. If remote models disappear, compare `curl http://hal9000:8080/v1/models` with the loopback URL on Hal9000 before changing client model configuration. This endpoint has no API authentication; keep it on trusted networks, not the public internet.

### DiffusionGemma (hal9000)

`services.diffusiongemma` (`modules/services/diffusiongemma`) adds `diffusiongemma-26b-a4b-it` to the llama-swap endpoint: Google's block-diffusion Gemma 4 (25.2B total, 3.8B active) from the unsloth Q4_K_M GGUF (16.8 GB) in `/storage-fast/llm/models/diffusiongemma-26B-A4B-it`. The runtime is llama.cpp's open PR #24423 (`overlays/llama-cpp-diffusiongemma.nix`, input `llama-cpp-diffusiongemma`, pinned to the PR head); vLLM, the only runtime with its own server, needs 24 GB free even for NVFP4. The PR's engine (`llama-diffusion-gemma-visual-server`) only speaks a stdin/stdout line protocol, so `server.py` in the module serves `/v1/chat/completions` in front of it and parses Gemma's thinking and tool-call markers. Text arrives one 256-token block at a time, text only, one request at a time. The engine sizes its context to the VRAM free at load (65536 at most; `contextTokens` pins it) and logs it as `context: MAXTOK=`; `/v1/models` reports it as `context_window`. Thinking is off unless a request sets `chat_template_kwargs.enable_thinking` or `reasoning_effort`. `python scripts/test-diffusiongemma-server.py` tests the front end against a fake engine, without a GPU.

### Bonsai 2 serving (bender)

`services.bonsai2` exposes `http://bender:8080/v1` with model ID `bonsai-2-27b`. It uses the PrismML llama.cpp fork's Metal backend, official PQ2_0 weights and Q8_0 vision projector, one 32K Q8-KV slot, and a ten-minute `llama-swap` idle unload. The shared overlay remains CUDA sm_89-only on Linux and selects native Metal on aarch64-darwin. See [docs/bonsai2-bender.md](docs/bonsai2-bender.md) for hardware sizing, pinned model provenance, tuning, security, and smoke commands.

### Strata models (hal9000)

`services.strata` (`modules/services/strata`) serves three quantizations of the original Qwen3.8-Flash-Next (180B total, 6B active) through the shared llama-swap `:8080/v1` endpoint: `qwen3.8-flash-next-q2_0` (port 18083, the hal9000 OMP default), `qwen3.8-flash-next-iq3_xxs` (18081) and `qwen3.8-flash-next-ud-q4_k_xl` (18082), plus OrcaRouter's uncensored fine-tune `qwen3.8-flash-next-orca-ud-q4_k_xl` (18085, NeosQ's quant with the same UD-Q4_K_XL tensor layout and settings, as plato runs it). Pinned files live in `modules/services/strata/catalog.nix`; the host picks entries and ports under `services.strata.models` and sets the shared tuning and guards (bounded mmap, 24 GiB expert budget, 36 GiB MemAvailable and 18 GiB free-VRAM admission, 2304 MiB VRAM reserve). `contextTokens = 262144` (256K, int8 KV) is the one context switch for all of them. Data is under `/var/lib/strata` (owner `strata`); `sudo -u strata strata-provision --provision [ID]` downloads, verifies and packs; `strata-monitor` follows whichever Strata model is loaded (never use llama-swap's `/upstream/<id>/` path, which loads the model). Strata is pinned to release v0.2.28 (source build, `pkgs/strata.nix`). `routeTailSkip = 0` turns off the engine's route tail skip (`STRATA_ROUTE_TAIL_SKIP`), so every routed expert is computed. Only one model is resident at a time. See [docs/strata.md](docs/strata.md); the retired Orca fine-tunes and the benchmark evidence behind the shared tuning are in [docs/strata-orca.md](docs/strata-orca.md).

### OMP client config (halcyon + hal9000 + bender)

Live config lives in the private `jamesbrink/omp-config` repo, checked out at `~/Projects/jamesbrink/omp-config`. `modules/home-manager/omp-config.nix` links `~/.omp/agent` files to that checkout, so edits need no deploy; sync with `git pull` on every host. halcyon and bender run omp as the standalone binary at `~/.bun/bin/omp` (bender's Nix bun is too old for the bun package); bender's `config.bender.yml` mirrors hal9000's roles. The model roles are `@bonsai`, `@crack`, `@qwen38`, `@flash-q2`, `@flash-iq3` and `@flash-q4`, and on hal9000 `default` plus the helper roles (`smol`, `slow`, `plan`, `vision`, `commit`) all point at `@flash-q2` so side tasks never make llama-swap swap models; `contextWindow` there must match the server context set in `hosts/hal9000`. Disable OMP's implicit `llama.cpp` provider (`disabledProviders`): it bypasses `models.yml`, including Bonsai's `replayReasoningContent: false`. Strata models need sampling in `compat.extraBody` because Strata decodes greedily otherwise. Compaction skips `snapcompact` (`methodOrder: [remote, handoff, shake, soft]`), and Bonsai compacts at 50%. `tool-loop-stop.ts` aborts a run after 8 identical consecutive tool calls because OMP's own guard only injects a message.

## Coding Standards

**Nix**: Two-space indentation, sorted attribute sets, formatted by `nixfmt`. Prefer upstream modules before writing custom logic.

**Bash**: `#!/usr/bin/env bash` with `set -euo pipefail`. Checked by `shellcheck` (with `-x -e SC1091,SC2029`).

**Python** (`scripts/themectl/`): Type hints everywhere, Ruff for lint/format, BasedPyright for type checking, pytest for tests. Keep files under 800 lines.

**Commits**: Conventional Commits scoped to paths (e.g., `feat(hosts/halcyon): enable yabai toggle`).

## Pre-Push Checklist

1. `format` — run treefmt
2. `nix flake check --impure` — validate all hosts build
3. `deploy-test <host>` — for each affected host
4. `scan-gitleaks` or `scan-secrets --all` — no leaked credentials
5. Stage relevant files before `deploy` to avoid "missing file" failures on remote builds

## Submodules

| Path                  | Purpose                                   | Contains Secrets      |
| --------------------- | ----------------------------------------- | --------------------- |
| `secrets/`            | Agenix-encrypted secrets (.age files)     | Yes                   |
| `mikrotik-terraform/` | MikroTik router IaC (DHCP, DNS, VPN, PXE) | Yes (tfvars, tfstate) |
| `external/omarchy/`   | Upstream Omarchy v4 (reference, themectl) | No                    |

**Keeping submodules in sync:** Private submodules (`secrets/`, `mikrotik-terraform/`) must be pushed before the main repo. This is enforced by:

1. Git config `push.recurseSubmodules = on-demand` — auto-pushes submodules
2. Pre-push hook — blocks push if submodules have unpushed commits

To install hooks after cloning: `./scripts/git-hooks/install-hooks.sh`

## GitHub Actions

If a workflow run stays `queued` after fixing runner labels, force-cancel it with:

```bash
gh api --method POST -H "Accept: application/vnd.github+json" \
  -H "X-GitHub-Api-Version: 2022-11-28" \
  /repos/<owner>/<repo>/actions/runs/<run_id>/force-cancel
```

Confirm with `gh run view <run_id> -R <owner>/<repo> --json status,conclusion`; delete with `gh api --method DELETE /repos/<owner>/<repo>/actions/runs/<run_id>` only if the force step fails. See `docs/github-actions.md` for full notes (applied to runs 19433417619 and 19432457397).

## Package Lookups

Use the `mcp__nixos__nix` MCP tool as the **first choice** for checking package availability, versions, and options across channels. It supports `search`, `info`, `options`, and `flake-inputs` actions against nixos, home-manager, darwin, and other sources. Fall back to `nix eval` or `nix search` only when the MCP tool doesn't cover the query.

## Reference Docs

- `VISION.md` — fleet goals and guardrails
- `DESIGN.md` — repository layout and ownership boundaries
- `TECH_STACK.md` — supported platforms, languages, tooling
- `STANDARDS.md` — testing, documentation, language-specific requirements
- `HOTKEYS.md` — keybinding reference (Yabai, Hyprland, tmux, Neovim)
- `SECRETS.md` — secrets lifecycle and Kubernetes integration
- `mikrotik-terraform/README.md` — network infrastructure management

## Repository Guidelines

### Project Structure

`flake.nix` pins nixpkgs, agenix, and Darwin revisions, exports dev shells, and composes hosts under `hosts/<hostname>/`. Shared logic lives in `modules/darwin`, `modules/services`, `modules/home-manager`, and `profiles/`. Place package overrides in `pkgs/` and `overlays/`, user tweaks in `users/`, helper scripts in `scripts/`, and encrypted credentials in `secrets/` with recipients tracked in `SECRETS.md`. Review `VISION.md`, `DESIGN.md`, `TECH_STACK.md`, and `STANDARDS.md` before editing fleet-wide modules.

### Naming and Shell Scripts

treefmt enforces two-space indentation and sorted attribute sets in `*.nix`, while structured data runs through `prettier`. All files, modules, hosts, and profiles use lowercase hyphenated names (e.g., `hosts/halcyon`, `ghostty-terminfo.nix`). Bash helpers start with `#!/usr/bin/env bash`, set `-euo pipefail`, avoid ad-hoc shells when a declarative module suffices, and must pass `shellcheck scripts/*.sh`.

### Testing

Minimum verification is `nix flake check --impure` plus `deploy-test <host>` for each impacted machine. After activation, run `scripts/health-check.sh <host>` to confirm services and `scripts/show-generations.sh <host>` to confirm rollback points. Secrets-heavy changes require `scripts/secrets-verify.sh` and `scripts/scan-gitleaks.sh` or `scripts/scan-secrets.sh --all`. Name tests after the host or module they verify (e.g., `deploy-test halcyon`).

### Security

Encrypt sensitive data with `scripts/secrets-edit.sh <path>` and rotate recipients via `scripts/secrets-rekey.sh`. Keep secrets confined to `secrets/`, never commit plaintext, and scan before pushing using `scripts/scan-gitleaks.sh` or `scripts/scan-secrets.sh --all`. Pair risky rollouts with `scripts/health-check.sh`, `scripts/show-generations.sh`, and `scripts/rollback.sh` to validate and recover quickly.

### Rancher Monitoring Deployment

- Run `./scripts/deploy-k8s.py rancher` to bootstrap or refresh Rancher + monitoring. The script copies `k8s/rancher/grafana-nginx.conf` into the `grafana-nginx-proxy-config` ConfigMap and restarts Grafana so the Rancher UI proxy keeps working.
- If you prefer the generic helper (`./scripts/deploy-k8s.py helm rancher-monitoring rancher-charts/rancher-monitoring -n cattle-monitoring-system -f k8s/rancher/monitoring-values.yaml`), the script now performs the same config sync automatically after Helm finishes.
- Always verify via Rancher → Cluster → Monitoring plus direct <https://grafana.home.urandom.io> to ensure both access paths load without 404s.
