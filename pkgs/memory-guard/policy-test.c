// Replays memory timelines through the guard's policy and checks the Cargo path
// matcher, without touching a process.
#define MEMORY_GUARD_TEST
#include "memory-guard.c"

static int failures;

static void check(bool ok, const char *what) {
  printf("%s: %s\n", ok ? "ok" : "FAIL", what);
  if (!ok) failures++;
}

struct result {
  double paused, killed, resumed; // first time of each, -1 if never
  int kills;
};

// Feeds "timeline" (sorted by time) at the daemon's two samples a second.
static struct result replay(const struct sample *timeline, int n, double until) {
  struct policy p;
  policy_init(&p);
  struct result r = {-1, -1, -1, 0};
  int held = 0;
  double since = 0; // when the first of the held jobs was stopped
  for (double t = timeline[0].at; t <= until; t += 0.5) {
    struct sample s = timeline[0];
    for (int i = 0; i < n && timeline[i].at <= t; i++) s = timeline[i];
    s.at = t;
    enum action act = policy_step(&p, s, held, held ? t - since : 0);
    if ((act == PAUSE || act == KILL) && !held) since = t;
    switch (act) {
    case PAUSE: held = 3; if (r.paused < 0) r.paused = t; break;
    case KILL: held = 2; r.kills++; if (r.killed < 0) r.killed = t; break;
    case RESUME: held--; p.last_resume = t; if (r.resumed < 0) r.resumed = t; break;
    case NOTHING: break;
    }
  }
  return r;
}

#define REPLAY(until, ...)                                                                        \
  replay((const struct sample[]){__VA_ARGS__},                                                    \
         sizeof((const struct sample[]){__VA_ARGS__}) / sizeof(struct sample), until)

// halcyon, 2026-12-26 16:24:40 as t=100. Swap is what the kernel log gives: the
// highest swapfile, one GiB each, which is an upper bound on swap in use. The
// level and pressure were not recorded, so the crash is replayed both with a
// guess that ends at the 27% worked out from the panic report, and with neither
// giving any warning at all.
#define CRASH(level, pressure)                                                                     \
  {100, 60, 1, 9, 60}, {103.9, 60, 1, 10, 59}, {106.1, 60, 1, 11, 58}, {107.2, 60, 1, 12, 57},     \
      {108.2, 60, 1, 13, 56}, {109.7, 60, 1, 14, 55}, {110.4, 60, 1, 15, 54},                      \
      {111.4, 60, 1, 16, 53}, {112.5, 60, 1, 17, 52}, {113.6, level, pressure, 18, 51},            \
      {114.8, level, pressure, 19, 50}, {115.9, level, pressure, 20, 49},                          \
      {116.8, level, pressure, 21, 48}, {118.0, level, pressure, 22, 47},                          \
      {120.0, level, pressure, 23, 46}, {121.7, level, pressure, 24, 45},                          \
      {124.0, level, pressure, 25, 44}, {126.6, level, pressure, 26, 43},                          \
      {129.2, level, pressure, 27, 42}, {139.1, level, pressure, 28, 41}

int main(void) {
  struct result r = REPLAY(139, CRASH(27, 4));
  check(r.paused > 0 && r.paused <= 110, "crash, guessed pressure: pauses within ten seconds");
  check(r.killed > 0 && r.killed <= 119, "crash, guessed pressure: kills if pausing is not enough");
  r = REPLAY(139, CRASH(60, 1));
  check(r.paused > 0 && r.paused <= 110, "crash, no pressure reported: pauses within ten seconds");
  check(r.killed > 0 && r.killed <= 125, "crash, no pressure reported: still kills");

  // Swap in use is less than the files allocated for it. Try smaller shares.
  for (int share = 6; share <= 8; share += 2) {
    struct sample scaled[] = {CRASH(60, 1)};
    int n = sizeof scaled / sizeof *scaled;
    for (int i = 0; i < n; i++) scaled[i].swap *= share / 10.0;
    r = replay(scaled, n, 139);
    check(r.paused > 0 && r.paused <= 114, "crash, less swap in use than allocated: still pauses in time");
  }

  // The same day at 15:28: up to 14 GiB in 13 seconds, then it recovered.
  r = REPLAY(200, {100, 60, 1, 3, 60}, {101, 60, 1, 4, 60}, {102.4, 60, 1, 5, 60},
             {104.6, 60, 1, 6, 60}, {105.7, 60, 1, 7, 60}, {106.5, 60, 1, 8, 60},
             {107.9, 60, 1, 9, 60}, {108.9, 60, 1, 10, 60}, {110.4, 60, 1, 11, 60},
             {111.6, 60, 1, 12, 60}, {112.8, 60, 1, 13, 60}, {114.2, 60, 1, 14, 60});
  check(r.paused > 0 && r.killed < 0 && r.resumed > 0, "15:28 spike to 14 GiB: paused and resumed, no kill");
  // The same spike straight after a smaller one, so just after a resume.
  r = REPLAY(200, {50, 60, 1, 0, 60}, {55, 60, 1, 4, 60}, {90, 60, 1, 3, 60}, {101, 60, 1, 4, 60},
             {102.4, 60, 1, 5, 60}, {104.6, 60, 1, 6, 60}, {105.7, 60, 1, 7, 60},
             {106.5, 60, 1, 8, 60}, {107.9, 60, 1, 9, 60}, {108.9, 60, 1, 10, 60},
             {110.4, 60, 1, 11, 60}, {111.6, 60, 1, 12, 60}, {112.8, 60, 1, 13, 60},
             {114.2, 60, 1, 14, 60});
  check(r.resumed == 70 && r.killed < 0, "15:28 spike just after a resume: no kill");

  // And at 16:07: 12 to 19 GiB over a minute.
  r = REPLAY(300, {100, 60, 1, 12, 60}, {112, 60, 1, 13, 60}, {113.6, 60, 1, 14, 60},
             {115.8, 60, 1, 15, 60}, {117.2, 60, 1, 16, 60}, {133.6, 60, 1, 17, 60},
             {177, 60, 1, 18, 60}, {177.8, 60, 1, 19, 60});
  check(r.killed < 0, "16:07 climb to 19 GiB: no kill");

  r = REPLAY(700, {100, 60, 2, 9, 60}, {200, 45, 2, 11, 58}, {400, 40, 2, 14, 55});
  check(r.paused < 0 && r.killed < 0, "a heavy build that swaps slowly is left alone");
  r = REPLAY(700, {100, 50, 2, 30, 40});
  check(r.paused < 0 && r.killed < 0, "a lot of old, idle swap is left alone");
  r = REPLAY(700, {100, 70, 1, 0, 5});
  check(r.paused < 0 && r.killed < 0, "a full disk alone is left alone");
  r = REPLAY(700, {100, 29, 1, 0, 80});
  check(r.paused < 0 && r.killed < 0, "a steady 29% without pressure is left alone");
  r = REPLAY(700, {100, 29, 2, 0, 80});
  check(r.paused < 0 && r.killed < 0, "a steady 29% with a warning is left alone");
  r = REPLAY(200, {100, 70, 1, 0, 80}, {105, 70, 1, 4, 80}, {140, 70, 1, 8, 80});
  check(r.paused == 105 && r.killed < 0, "two bursts that each stop are not killed");
  r = REPLAY(700, {100, 60, 1, 0, 80}, {105, 28, 2, 5, 80});
  check(r.killed < 0 && r.resumed >= 400 && r.resumed <= 430, "jobs are held while memory stays tight, but not forever");
  // Another workload swaps a burst in and out every four minutes.
  struct sample bursts[60];
  for (int i = 0; i < 30; i++) {
    bursts[2 * i] = (struct sample){100 + 240 * i, 29, 2, 6, 80};
    bursts[2 * i + 1] = (struct sample){130 + 240 * i, 29, 2, 2, 80};
  }
  bursts[0].swap = 2;
  r = replay(bursts, 60, 3700);
  check(r.paused > 0 && r.resumed > 0 && r.resumed - r.paused <= 330 && r.killed < 0,
        "repeated bursts cannot hold a job forever");
  r = REPLAY(200, {100, 60, 1, 0, 60}, {110, 20, 4, 0, 60}, {111, 60, 1, 0, 60});
  check(r.paused < 0 && r.killed < 0, "a one-second blip is ignored");

  r = REPLAY(200, {100, 60, 1, 2, 60}, {105, 50, 2, 7, 55});
  check(r.paused == 105 && r.killed < 0, "a spike that stops growing is paused, not killed");
  check(r.resumed >= 120 && r.resumed <= 125, "and resumed once growth has been quiet");
  r = REPLAY(140, {100, 60, 1, 2, 60}, {105, 40, 4, 2, 60});
  check(r.paused == 107 && r.killed == 120, "critical pressure that pausing does not fix is killed after the grace");
  check(r.kills <= 7, "kills are spaced out so memory can come back");
  r = REPLAY(110, {100, 60, 1, 2, 60}, {105, 25, 4, 2, 60});
  check(r.killed == 107, "critical pressure with almost no memory left kills at once");
  r = REPLAY(200, {100, 60, 1, 2, 60}, {105, 50, 2, 7, 55}, {130, 40, 4, 12, 50});
  check(r.killed == 133, "critical pressure straight after a resume kills after a short grace");

  r = REPLAY(200, {50, 60, 1, 0, 60}, {55, 60, 1, 4, 60}, {90, 60, 1, 3, 60}, {105, 60, 1, 7, 60},
             {108, 60, 4, 7, 60}, {108.5, 60, 1, 7, 60});
  check(r.resumed == 70 && r.killed < 0, "a pressure blip during a second burst does not kill");

  struct policy p;
  policy_init(&p);
  policy_step(&p, (struct sample){100, 25, 4, 0, 60}, 0, 0);
  check(policy_step(&p, (struct sample){130, 25, 4, 0, 60}, 0, 0) == NOTHING, "time without samples does not count as sustained");

  // Two readings every twenty seconds never add up to five seconds of calm.
  policy_init(&p);
  enum action act = NOTHING;
  for (double t = 100; t < 500 && act != RESUME; t += 20) {
    policy_step(&p, (struct sample){t, 70, 1, 0, 60}, 1, t - 100);
    act = policy_step(&p, (struct sample){t + 0.5, 70, 1, 0, 60}, 1, t - 100);
  }
  check(act == RESUME, "patchy readings cannot hold a job forever");

  check(in_cargo_target("/x/target/debug/app"), "target: a debug binary");
  check(in_cargo_target("/x/target/release/deps/app-0123456789abcdef"), "target: a test binary");
  check(in_cargo_target("/x/target/aarch64-apple-darwin/release/app"), "target: with a triple");
  check(in_cargo_target("/x/target/debug/build/ring-0123/build-script-build"), "target: a build script");
  check(!in_cargo_target("/opt/service/target/archive/old/tree/deps/worker"), "target: an unrelated target folder");
  check(!in_cargo_target("/x/target/release/App.app/Contents/MacOS/App"), "target: a bundled app");
  name_globs[name_count++] = "rustc";
  check(matches("/a/b/rustc") && !matches("/a/rustc/other") && !matches("/a/rust-analyzer"), "names match the executable alone");
  return failures != 0;
}
