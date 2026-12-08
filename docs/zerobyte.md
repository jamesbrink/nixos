# Zerobyte backups (hal9000)

`services.zerobyte` comes from the nixpkgs module (migrated from the zerobyte-nix flake for 26.11). It runs as root with the web UI at `http://hal9000:4096`.

## Capabilities

The nixpkgs unit limits capabilities to `CAP_SYS_ADMIN`, which takes away root's ability to read other users' private files. Restic then logs `permission denied` and silently skips them, and the run ends as `warning`. `hosts/hal9000/default.nix` adds `CAP_DAC_READ_SEARCH` (backups) and `CAP_DAC_OVERRIDE` (restores) to `AmbientCapabilities` and `CapabilityBoundingSet`. Check with `grep CapEff /proc/$(systemctl show -p MainPID --value zerobyte)/status`, which should be `0x200006`.

## Where things live

- Repository: `/mnt/storage20tb/zerobyte/2-eog`, on the 20TB USB drive. This is the only copy. There is no off-site mirror.
- Password: `/var/lib/zerobyte/data/restic.pass`, which is also the app secret.
- Schedules, retention and excludes are stored in zerobyte's database, `/var/lib/zerobyte/data/zerobyte.db` (`backup_schedules_table`), **not in Nix**. Change them in the UI.

| Schedule | Path | When | Retention | Excludes |
| --- | --- | --- | --- | --- |
| JamesBrink | `/home/jamesbrink` | daily 13:00 | 7 daily, 4 weekly, 12 monthly, 3 yearly | AI model dirs (`AI/models`, `AI/InvokeAI/models`, `AI/mold/{models,cache,h3-runtime}`, `sd-webui/models`), venvs and pip trees, `~/.cache`, Trash, Steam, `~/.gvfs` |
| hal9000-var | `/var` | Mon 00:00 | 8 weekly, 6 monthly | `/var/lib/strata`, `/var/cache`, `/var/lib/rancher/k3s/agent/containerd` |

Retention runs `restic forget --prune` after each backup. Re-downloadable data (models, caches, container images) stays out of backups. If a new large model store appears, add it to the schedule's excludes.

## Manual restic access

```bash
sudo -i
export RESTIC_REPOSITORY=/mnt/storage20tb/zerobyte/2-eog RESTIC_PASSWORD_FILE=/var/lib/zerobyte/data/restic.pass
nix shell nixpkgs#restic -c restic snapshots --compact
nix shell nixpkgs#restic -c restic ls latest /path
```

Use `--no-lock` for read-only checks while zerobyte is running. Stop zerobyte before `rewrite` or `prune`. On 2026-12-07, `restic rewrite --forget --exclude-file …` followed by `prune` removed the excluded paths from old snapshots and shrank the repository from 5.2T to 1.1T.
