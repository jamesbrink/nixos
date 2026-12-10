# Quantierra lanes on hal9000

hal9000 is James's desktop and runs **no** Quantierra factory worker or GitHub Actions runner (2026-12-10). It
carries factory-worker-setup's NixOS module (`services.qre-adhoc`, `hosts/hal9000/factory-adhoc.nix`) like any ad hoc
host, configured with zero lanes, so the module is the one place lanes would come from.

What was removed on 2026-12-10 (all in git history before this change):

- the hand-wired GitHub runners `github-runner-{qre-rust,ci-light,factory-ci}-{1,2}`
  (`modules/services/qre-ci-runners.nix`);
- the factory workers `factory-runner-hal9000-{1,2}`, their image updaters and card-cache prune
  (`hosts/hal9000/factory-runner.nix`);
- desk mode (`factory-desk`: sync, hold, gh-drain and shutdown units, `/var/lib/factory-desk`), which only existed to
  switch those lanes off.

Left on the machine on purpose (not in Nix, nothing reads them now): the `storage-fast/qre-ci` dataset, the Podman store
in `/var/lib/factory-runner`, `/mnt/storage-ssd/factory-runner`, `/etc/github-runner`, `/etc/factory-runner`, and
`~/.config/qre-remote.env` (written by desk mode: remote Rust builds keep refusing, as the no-test-builds rule says).
The GitHub runner registrations and factory worker rows for hal9000 are not touched by this change.

To run lanes here again: set the lane counts in `factory-adhoc.nix` (or drop the override to take
`hosts/hal9000.json` from factory-worker-setup) and follow that repo's README, "NixOS hosts".
