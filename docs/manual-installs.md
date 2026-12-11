# Manual (non-Nix) installs

Some tools are installed with their vendor's installer instead of Nix, on purpose: they ship self-updating binaries, release faster than nixpkgs, or James prefers the vendor build. None of them are in this repo's Nix config, so a rebuild neither installs nor removes them. Re-run the commands below on a fresh machine.

All of them live in `~/.local/bin`, which is on `PATH` for interactive and SSH shells. On NixOS, the glibc binaries run through nix-ld (`/lib64/ld-linux-x86-64.so.2`).

| Tool                    | Hosts            | Installed with                                                               | Location                               | Updates                        |
| ----------------------- | ---------------- | ---------------------------------------------------------------------------- | -------------------------------------- | ------------------------------ |
| Antigravity CLI (`agy`) | halcyon, hal9000 | `curl -fsSL https://antigravity.google/cli/install.sh \| bash`               | `~/.local/bin/agy`                     | Self-updates in the background |
| Rex server/CLI (`rex`)  | hal9000, plato   | `curl -fsSL https://pkgs.superlogical.com/rex/install.sh \| sh -s -- --user` | `~/.local/bin/rex` (+ `rex-open` link) | Re-run the same command        |
| Rex for Mac             | halcyon          | `https://blob.superlogical.com/download/rex-app/stable/latest.dmg`           | `/Applications/Rex.app`                | In-app                         |
| omp                     | halcyon, bender  | bun (`~/.bun/bin/omp`)                                                       | see AGENTS.md "OMP client config"      | `omp update`                   |
| Claude Code             | all              | native installer                                                             | `~/.local/bin/claude`                  | Self-updates                   |

Read a vendor script before piping it to a shell. The usual way is to download it, look it over, then copy it to the host and run it there.

## Antigravity CLI

- The installer's shell-profile step fails on NixOS (`/nix/store` is read-only). That is harmless, because `~/.local/bin` is already on `PATH`.
- Each host needs its own Google login. Run `agy` once in a real terminal (`ssh -t hal9000 agy`) and finish the browser sign-in. Until then, omp doesn't list the `antigravity-cli/*` models.
- omp uses a short system prompt for these models (`systemPromptTemplates` in `config.halcyon.yml` and `config.hal9000.yml` in the omp-config repo) to work around agy retrying on omp's default prompt (OMP #20585).

## Rex (hal9000 and plato as remote hosts)

The `--user` install also runs `rex server install`. That writes the user units `~/.config/systemd/user/rex.{service,socket}` and enables `rex.socket`. Lingering is on for `jamesbrink`, so the server starts at boot and survives logout.

- From the Mac: in Rex, use Add Remote Host… with `ssh://jamesbrink@hal9000` (or `@plato`), or run `rex hosts add hal9000 ssh://jamesbrink@hal9000`. Rex runs the system `ssh`, so it uses `~/.ssh/config` and your keys.
- Check: `rex hosts check` on the Mac, and `rex server status` on hal9000.
- Upgrade: re-run the install command. A server started by the socket picks up the new version once it goes idle. To switch now, run `rex server stop`, which ends all sessions.
- The Mac CLI ships inside the app at `/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex`. Ignore the older copy under `~/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current`.
- Tailscale access on hal9000 (for iPhone / direct tailnet clients alongside SSH):
  - Runs an embedded `tsnet` node named `hal9000-rex` on the `quantierra.com` tailnet (`https://hal9000-rex.tail3acca.ts.net`), authenticated by Tailscale identity (owner-only by default — `--tailscale-allow-tailnet-members` is left off). The existing `ssh://jamesbrink@hal9000` Unix-socket listener keeps working unchanged.
  - Persisted via `~/.config/systemd/user/rex.service.d/tailscale.conf` (adding `--tailscale --tailscale-hostname hal9000-rex` to `ExecStart` with `After=rex.socket` / `Wants=rex.socket`) and `systemctl --user enable rex.service` so the tailnet node comes up automatically on boot without waiting for an SSH/local connection. The enrolled `tsnet` identity is stored under `~/.local/state/rex/tsnet/`.
  - First-time enrollment on a fresh machine (without restarting an active server): `rex server tailscale on --hostname hal9000-rex`, open the sign-in URL from `rex server status`, then run `rex server tailscale pair` to show the QR code for Rex on iPhone.
