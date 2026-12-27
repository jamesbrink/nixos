# Memory guard (halcyon)

macOS has no cgroups and no general out-of-memory killer. When many processes together outgrow RAM and swap, the kernel stalls and the watchdog reboots the machine. That happened on 2026-12-26: 18 Downrange processes wanted about 87 GB on a 48 GB Mac, and swap grew by about 1 GB a second until it froze.

`services.memory-guard` (`modules/darwin/memory-guard.nix`, C source in `pkgs/memory-guard`) runs as a root launchd daemon and checks memory twice a second. It only touches processes that are on its allowlist, belong to a listed user (`uids`) and use at least 0.5 GB.

| State    | Trigger                                                                                                                                                                        | Action                                            |
| -------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------- |
| Danger   | Swap in use grew 4 GB in 10 s, or the kernel reported critical pressure for 2 s                                                                                                | Pause (`SIGSTOP`) every listed job                |
| Critical | Critical pressure for 2 s with 30% or less of RAM available; or swap grew 1 GB in 3 s while past 22 GB or with under 10 GB of disk left; or 15 s of unbroken critical pressure | Kill the largest listed job, one every 3 s        |
| Calm     | 5 s without either                                                                                                                                                             | Resume paused jobs, smallest first, one every 5 s |

"Available" is `kern.memorystatus_level`: RAM that is neither wired nor held by the compressor. It is around 80% on a normal day, and the panic report's page counts work out to about 27% when halcyon froze. If trouble returns within a minute of a resume, the 15 s become 3 s. While 30% or less is available and the kernel still warns, paused jobs wait. No job waits much longer than five minutes unless the danger itself lasts that long.

## The allowlist

The defaults cover Rust: `cargo`, `cargo-*`, `rustc`, `rustdoc`, `rust-lld`, `clippy-driver`, and binaries Cargo built, run from `target/debug` or `target/release` (tests, examples and build scripts too). Hosts add more with `extraNames` and `extraPaths`; halcyon adds the Downrange binaries. Something long-lived started from `target/release` is on the list too. `rust-analyzer` is not, and neither are Nix builds, which run as other users.

## Checking on it

```bash
memguard           # is it running, how memory is, what it watches, what it did last
memguard log       # follow the log: every pause, kill and resume, and the readings behind it
memguard stop      # until `memguard start` or a reboot
memguard start
memguard restart
```

A paused job shows state `T` in `ps`. In an interactive shell it looks suspended, and it carries on in the background once resumed. The guard resumes only what it paused itself. It resumes everything when it stops, and keeps its list in shared memory so that a restart after a crash can do the same.

To watch without acting, set `services.memory-guard.extraFlags = [ "--dry-run" ]`. The log then says what it would have done.

## Limits

It reacts after the fact, so a fast enough spike can still win, and it cannot help when the memory belongs to something that is not on the list. The thresholds come from one crash and a day of swap history, not from long observation. They are flags (`services.memory-guard.extraFlags`). `policy-test.c` replays a reconstruction of the crash on every build: its swap timing is from the kernel log, its pressure readings are guesses.
