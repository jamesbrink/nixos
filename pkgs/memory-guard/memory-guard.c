// memory-guard: keep runaway build jobs from taking macOS down with them.
//
// macOS has no cgroups and no general out-of-memory killer. When many processes
// together outgrow RAM and swap, the kernel stalls until the watchdog reboots
// the machine. This daemon samples memory twice a second. When it runs short it
// stops (SIGSTOP) every process on an allowlist, then kills the largest ones
// only if that was not enough, and resumes the rest once memory recovers.
//
// The sampling loop never writes files or spawns anything: other threads log,
// notify and measure the disk. Finding processes does ask the kernel for their
// paths, which it normally answers from memory. Processes are identified and signalled by audit token, which
// a recycled pid or an exec invalidates.

#include <bsm/libbsm.h>
#include <errno.h>
#include <fcntl.h>
#include <fnmatch.h>
#include <getopt.h>
#include <libproc.h>
#include <mach-o/getsect.h>
#include <mach-o/ldsyms.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/thread_policy.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/mount.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define GIB (1024.0 * 1024.0 * 1024.0)
#define MAX_GLOBS 64
#define MAX_PIDS 16384
#define MAX_JOBS 1024
#define HISTORY 64

// ---------------------------------------------------------------- policy

struct config {
  double pause_growth;  // GiB of swap added within growth_window
  double growth_window; // seconds
  double low_level;     // kern.memorystatus_level, percent
  double kill_swap;     // GiB of swap in use while it is still growing
  double min_disk;      // GiB free on the swap volume while swap is growing
  double grace;         // seconds of unbroken critical pressure before killing
  double min_size;      // GiB; smaller processes are left alone
};

static struct config cfg = {
    .pause_growth = 4,
    .growth_window = 10,
    .low_level = 30,
    .kill_swap = 22,
    .min_disk = 10,
    .grace = 15,
    .min_size = 0.5,
};

#define KILL_WINDOW 3.0    // seconds over which "still growing" is judged
#define KILL_GROWTH 1.0    // GiB within KILL_WINDOW
#define KILL_SPACING 3.0   // let a killed process's memory come back
#define SUSTAIN 2.0        // seconds a level must hold, to ignore blips
#define CALM 5.0           // seconds of calm before resuming, and between resumes
#define RELAPSE 60.0       // trouble this soon after a resume shortens the grace
#define SHORT_GRACE 3.0    // the grace used instead
#define MAX_HOLD 300.0     // no job waits longer than this for a perfect moment
#define GAP 3.0            // a longer hole between samples restarts the timers

struct sample {
  double at;    // seconds
  double level; // percent of RAM neither wired nor held by the compressor
  int pressure; // 1 normal, 2 warning, 4 critical
  double swap;  // GiB used
  double disk;  // GiB free on the swap volume
};

enum verdict { OK, DANGER, CRITICAL };
enum action { NOTHING, PAUSE, KILL, RESUME };

struct policy {
  struct sample history[HISTORY];
  int count, next;
  double low_since, very_low_since; // critical pressure, and with a low level; -1 when not
  double danger_since, calm_since;  // -1 when not in that state
  double last_kill, last_resume;    // -1 when never
  double last_sample;               // -1 before the first
  bool relapsed;
};

static void policy_init(struct policy *p) {
  memset(p, 0, sizeof *p);
  p->low_since = p->very_low_since = p->danger_since = p->calm_since = -1;
  p->last_kill = p->last_resume = p->last_sample = -1;
}

// Swap added since the lowest point within the last "window" seconds.
static double growth(const struct policy *p, const struct sample *now, double window) {
  double low = now->swap;
  for (int i = 0; i < p->count; i++)
    if (now->at - p->history[i].at <= window && p->history[i].swap < low)
      low = p->history[i].swap;
  return now->swap - low;
}

// Still swapping fast right now, rather than at some point in the last while.
static bool growing(const struct policy *p, const struct sample *s) {
  return growth(p, s, KILL_WINDOW) >= KILL_GROWTH;
}

// A low level is not trouble by itself: wired memory can hold it down for hours.
// Only critical pressure or fast-growing swap is.
static enum verdict judge(struct policy *p, const struct sample *s) {
  bool low = s->pressure >= 4;
  bool very_low = low && s->level <= cfg.low_level;
  if (!low) p->low_since = -1;
  else if (p->low_since < 0) p->low_since = s->at;
  if (!very_low) p->very_low_since = -1;
  else if (p->very_low_since < 0) p->very_low_since = s->at;

  if (very_low && s->at - p->very_low_since >= SUSTAIN) return CRITICAL;
  if (growing(p, s) && (s->swap >= cfg.kill_swap || s->disk < cfg.min_disk)) return CRITICAL;
  if (low && s->at - p->low_since >= SUSTAIN) return DANGER;
  if (growth(p, s, cfg.growth_window) >= cfg.pause_growth) return DANGER;
  return OK;
}

// "paused" is how many processes the guard holds stopped, and "longest" for how
// many seconds it has held the first of them. The caller sets last_resume when a
// resume succeeds.
static enum action policy_step(struct policy *p, struct sample s, int paused, double longest) {
  // Nothing is known about the time between distant samples, so it must not
  // count towards how long a state has lasted.
  if (p->last_sample >= 0 && s.at - p->last_sample > GAP)
    p->low_since = p->very_low_since = p->danger_since = p->calm_since = -1;
  p->last_sample = s.at;

  enum verdict v = judge(p, &s);
  p->history[p->next] = s;
  p->next = (p->next + 1) % HISTORY;
  if (p->count < HISTORY) p->count++;

  if (v == OK) {
    p->danger_since = -1;
    if (p->calm_since < 0) p->calm_since = s.at;
    if (paused == 0) return NOTHING;
    if (p->last_resume >= 0 && s.at - p->last_resume < CALM) return NOTHING;
    if (longest >= MAX_HOLD) return RESUME;
    bool tight = s.pressure >= 2 && s.level <= cfg.low_level;
    return tight || s.at - p->calm_since < CALM ? NOTHING : RESUME;
  }

  p->calm_since = -1;
  if (p->danger_since < 0) {
    p->danger_since = s.at;
    p->relapsed = p->last_resume >= 0 && s.at - p->last_resume < RELAPSE;
  }
  // Growing swap alone pauses. Killing also takes critical pressure that
  // has lasted, or swap at its limit, which judge() calls critical.
  double grace = p->relapsed && cfg.grace > SHORT_GRACE ? SHORT_GRACE : cfg.grace;
  bool unrelenting = p->low_since >= 0 && s.at - p->low_since >= grace;
  if (v != CRITICAL && !unrelenting) return PAUSE;
  if (p->last_kill >= 0 && s.at - p->last_kill < KILL_SPACING) return PAUSE;
  p->last_kill = s.at;
  return KILL;
}

// --------------------------------------------------------------- allowlist

static const char *name_globs[MAX_GLOBS], *path_globs[MAX_GLOBS];
static int name_count, path_count;
static bool cargo_targets;

// True for what cargo builds: target/[TRIPLE/]{debug,release}/ followed by the
// binary itself, or by one in deps/, examples/ or build/CRATE/.
static bool in_cargo_target(const char *path) {
  static const char *const layouts[] = {"*", "deps/*", "examples/*", "build/*/*"};
  static const char *const roots[] = {"debug/", "release/", "*-*-*/debug/", "*-*-*/release/"};
  for (const char *t = strstr(path, "/target/"); t; t = strstr(t + 1, "/target/")) {
    const char *rest = t + strlen("/target/");
    for (size_t r = 0; r < sizeof roots / sizeof *roots; r++)
      for (size_t l = 0; l < sizeof layouts / sizeof *layouts; l++) {
        char glob[64];
        snprintf(glob, sizeof glob, "%s%s", roots[r], layouts[l]);
        if (fnmatch(glob, rest, FNM_PATHNAME) == 0) return true;
      }
  }
  return false;
}

static bool matches(const char *path) {
  const char *base = strrchr(path, '/');
  base = base ? base + 1 : path;
  for (int i = 0; i < name_count; i++)
    if (fnmatch(name_globs[i], base, 0) == 0) return true;
  for (int i = 0; i < path_count; i++)
    if (fnmatch(path_globs[i], path, 0) == 0) return true;
  return cargo_targets && in_cargo_target(path);
}

#ifndef MEMORY_GUARD_TEST

// --------------------------------------------------------------- processes

struct job {
  pid_t pid;
  audit_token_t token;
  double size;  // GiB of physical footprint, compressed and swapped included
  bool stopped; // already stopped, by us or by someone else
  double since; // uptime when this guard stopped it
  char name[64];
};

static pid_t pids[MAX_PIDS];
static struct job jobs[MAX_JOBS];
static struct job dying[MAX_JOBS]; // killed, but not gone yet
static int job_count, dying_count;
static uid_t uids[MAX_GLOBS];
static int uid_count;
static bool dry_run;

// Jobs this guard has stopped. In shared memory, which outlives the process but
// not a reboot, so a guard that dies can be replaced by one that resumes them.
// A slot is filled in before its job is stopped and never moves, so dying at any
// point loses nothing.
#define HELD_VERSION 0x6d670002
struct slot {
  _Atomic uint32_t live;
  struct job job;
};
struct held {
  uint32_t version;
  struct slot slots[MAX_JOBS];
};
static struct held private_held;
static struct held *held = &private_held;

static bool token_of(pid_t pid, audit_token_t *token) {
  mach_port_t name = MACH_PORT_NULL;
  if (task_name_for_pid(mach_task_self(), pid, &name) != KERN_SUCCESS) return false;
  mach_msg_type_number_t n = TASK_AUDIT_TOKEN_COUNT;
  kern_return_t kr = task_info(name, TASK_AUDIT_TOKEN, (task_info_t)token, &n);
  mach_port_deallocate(mach_task_self(), name);
  return kr == KERN_SUCCESS && audit_token_to_pid(*token) == pid;
}

static bool same(const struct job *a, const struct job *b) {
  return memcmp(&a->token, &b->token, sizeof a->token) == 0;
}

static int find(const struct job *list, int count, const struct job *j) {
  for (int i = 0; i < count; i++)
    if (same(&list[i], j)) return i;
  return -1;
}

// Only when that exact process no longer exists.
static bool gone(const struct job *j) {
  audit_token_t now;
  if (token_of(j->pid, &now)) return memcmp(&now, &j->token, sizeof now) != 0;
  return kill(j->pid, 0) != 0 && errno == ESRCH;
}

// 0, or an errno. ESRCH means that exact process is gone.
static int signal_job(const struct job *j, int sig) {
  audit_token_t token = j->token;
  if (dry_run) return gone(j) ? ESRCH : 0;
  return proc_signal_with_audittoken(&token, sig);
}

static struct slot *held_find(const struct job *j) {
  for (int i = 0; i < MAX_JOBS; i++)
    if (held->slots[i].live && same(&held->slots[i].job, j)) return &held->slots[i];
  return NULL;
}

static int held_count(void) {
  int n = 0;
  for (int i = 0; i < MAX_JOBS; i++) n += held->slots[i].live != 0;
  return n;
}

static double held_longest(double now) {
  double longest = 0;
  for (int i = 0; i < MAX_JOBS; i++)
    if (held->slots[i].live && now - held->slots[i].job.since > longest)
      longest = now - held->slots[i].job.since;
  return longest;
}

static double size_of(pid_t pid) {
  struct rusage_info_v4 ru;
  if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&ru) != 0) return -1;
  return ru.ri_phys_footprint / GIB;
}

static int by_size(const void *a, const void *b) {
  double x = ((const struct job *)a)->size, y = ((const struct job *)b)->size;
  return (x < y) - (x > y);
}

static bool watched_uid(uid_t uid) {
  for (int i = 0; i < uid_count; i++)
    if (uids[i] == uid) return true;
  return false;
}

// Fills jobs[] with allowlisted processes of at least min_size, largest first,
// leaving out those already killed.
static void scan(double min_size) {
  static char path[PROC_PIDPATHINFO_MAXSIZE];
  job_count = 0;
  int n = proc_listallpids(pids, sizeof pids);
  for (int i = 0; i < n && job_count < MAX_JOBS; i++) {
    if (pids[i] <= 1 || pids[i] == getpid()) continue;
    struct job *j = &jobs[job_count];
    // The token comes first: the path is then read through it, so the two can
    // only describe the same process.
    if (!token_of(pids[i], &j->token) || !watched_uid(audit_token_to_ruid(j->token))) continue;
    if (proc_pidpath_audittoken(&j->token, path, sizeof path) <= 0 || !matches(path)) continue;
    if ((j->size = size_of(pids[i])) < min_size) continue;
    struct proc_bsdinfo info;
    if (proc_pidinfo(pids[i], PROC_PIDTBSDINFO, 0, &info, sizeof info) != sizeof info) continue;
    if (find(dying, dying_count, j) >= 0) continue;
    j->pid = pids[i];
    j->stopped = info.pbi_status == SSTOP;
    const char *base = strrchr(path, '/');
    strlcpy(j->name, base ? base + 1 : path, sizeof j->name);
    job_count++;
  }
  qsort(jobs, job_count, sizeof jobs[0], by_size);
}

// --------------------------------------- worker threads: log, disk, notifications

struct line {
  char text[256];
  bool notify;
};

static pthread_mutex_t shared = PTHREAD_MUTEX_INITIALIZER;
static struct line lines[256];
static unsigned line_head, line_tail;
static pthread_mutex_t notice_lock = PTHREAD_MUTEX_INITIALIZER;
static char notice[256];
static bool notifications = true;
static const char *shared_name;
static _Atomic double disk_free;           // GiB on the swap volume
static _Atomic double disk_read_at = -1e9; // uptime of that reading

static double uptime(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }

// Drops the line rather than wait: the guard must never block on its log.
__attribute__((format(printf, 2, 3))) static void say(bool notify, const char *fmt, ...) {
  if (pthread_mutex_trylock(&shared) != 0) return;
  if (line_head - line_tail < 256) {
    struct line *l = &lines[line_head++ % 256];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(l->text, sizeof l->text, fmt, ap);
    va_end(ap);
    l->notify = notify;
  }
  pthread_mutex_unlock(&shared);
}

static void *log_thread(void *unused) {
  (void)unused;
  for (;;) {
    struct line l;
    bool have = false;
    pthread_mutex_lock(&shared);
    if (line_tail != line_head) {
      l = lines[line_tail++ % 256];
      have = true;
    }
    pthread_mutex_unlock(&shared);
    if (!have) {
      usleep(100 * 1000);
      continue;
    }
    char stamp[32];
    time_t now = time(NULL);
    struct tm tm;
    strftime(stamp, sizeof stamp, "%Y-%m-%d %H:%M:%S", localtime_r(&now, &tm));
    fprintf(stderr, "%s %s%s\n", stamp, dry_run ? "[dry run] " : "", l.text);
    if (l.notify) {
      pthread_mutex_lock(&notice_lock);
      strlcpy(notice, l.text, sizeof notice);
      pthread_mutex_unlock(&notice_lock);
    }
  }
  return NULL;
}

// On its own because statfs can hang with the disk.
static void *disk_thread(void *unused) {
  (void)unused;
  for (;; sleep(2)) {
    struct statfs fs;
    if (statfs("/System/Volumes/VM", &fs) != 0) continue;
    atomic_store(&disk_free, (double)fs.f_bavail * fs.f_bsize / GIB);
    atomic_store(&disk_read_at, uptime());
  }
  return NULL;
}

extern char **environ;

// Shown in the console user's session. The text is an argument, never script.
static void notify_user(char *text) {
  struct stat st;
  if (stat("/dev/console", &st) != 0 || st.st_uid == 0) return;
  char uid[16], user[24];
  snprintf(uid, sizeof uid, "%u", st.st_uid);
  snprintf(user, sizeof user, "#%u", st.st_uid);
  char *argv[] = {"/bin/launchctl", "asuser", uid, "/usr/bin/sudo", "-n", "-u", user,
                  "/usr/bin/osascript", "-e", "on run argv", "-e",
                  "display notification (item 1 of argv) with title \"Memory guard\"",
                  "-e", "end run", text, NULL};
  pid_t pid;
  if (posix_spawn(&pid, argv[0], NULL, NULL, argv, environ) != 0) return;
  for (int i = 0; i < 100; i++, usleep(100 * 1000))
    if (waitpid(pid, NULL, WNOHANG) != 0) return;
  kill(pid, SIGKILL);
  waitpid(pid, NULL, 0);
}

// Only the latest message is shown if several arrive together.
static void *notify_thread(void *unused) {
  (void)unused;
  for (;; usleep(500 * 1000)) {
    char text[sizeof notice];
    pthread_mutex_lock(&notice_lock);
    strlcpy(text, notice, sizeof text);
    notice[0] = 0;
    pthread_mutex_unlock(&notice_lock);
    if (text[0] && notifications) notify_user(text);
  }
  return NULL;
}

// ----------------------------------------------------------------- actions

// Uses the shared list, and takes over what a previous guard left in it. The
// jobs may be running after all; SIGCONT does those no harm.
static bool open_held(void) {
  if (!shared_name) return true;
  struct stat st;
  int fd = shm_open(shared_name, O_RDWR | O_CREAT, 0600);
  if (fd >= 0 && fstat(fd, &st) == 0 && st.st_size > 0 && st.st_size < (off_t)sizeof *held) {
    close(fd); // an older layout, which cannot be resized
    shm_unlink(shared_name);
    fd = shm_open(shared_name, O_RDWR | O_CREAT, 0600);
  }
  if (fd < 0 || fstat(fd, &st) != 0 || st.st_uid != geteuid()) return false;
  if (st.st_size == 0 && ftruncate(fd, sizeof *held) != 0) return false;
  void *map = mmap(NULL, sizeof *held, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  close(fd);
  if (map == MAP_FAILED) return false;
  held = map;
  mlock(held, sizeof *held);
  if (held->version != HELD_VERSION)
    for (int i = 0; i < MAX_JOBS; i++) held->slots[i].live = 0;
  held->version = HELD_VERSION;
  if (held_count()) say(false, "Took over %d job(s) paused by the previous guard", held_count());
  return true;
}

static void prune(void) {
  for (int i = 0; i < MAX_JOBS; i++)
    if (held->slots[i].live && gone(&held->slots[i].job)) held->slots[i].live = 0;
  for (int i = dying_count - 1; i >= 0; i--)
    if (gone(&dying[i])) dying[i] = dying[--dying_count];
}

// Stops everything on the list. A process someone else stopped is not ours to
// resume later, so it is not recorded.
static void pause_all(const struct sample *s) {
  int stopped = 0, next = 0;
  double total = 0;
  for (int i = 0; i < job_count; i++) {
    if (jobs[i].stopped || held_find(&jobs[i])) continue;
    while (next < MAX_JOBS && held->slots[next].live) next++;
    if (next == MAX_JOBS) break;
    struct slot *slot = &held->slots[next];
    slot->job = jobs[i];
    slot->job.since = s->at;
    slot->live = 1;
    if (signal_job(&jobs[i], SIGSTOP) != 0) {
      slot->live = 0;
      continue;
    }
    stopped++;
    total += jobs[i].size;
  }
  if (stopped)
    say(true, "Paused %d job(s) using %.1f GB: memory is running out (%.0f%% left, %.1f GB swap)",
        stopped, total, s->level, s->swap);
}

// A killed process can take a while to go. It is remembered so that the next
// kill goes to another one.
static void kill_largest(const struct sample *s) {
  for (int i = 0; i < job_count && dying_count < MAX_JOBS; i++) {
    if (signal_job(&jobs[i], SIGKILL) != 0) continue;
    struct slot *slot = held_find(&jobs[i]);
    if (slot) slot->live = 0;
    dying[dying_count++] = jobs[i];
    say(true, "Killing %s (pid %d, %.1f GB) to save the system (%.0f%% left, %.1f GB swap)",
        jobs[i].name, jobs[i].pid, jobs[i].size, s->level, s->swap);
    return;
  }
}

// Resumes one job: the one held longest if that is too long, else the smallest.
// One that cannot be signalled is passed over and stays on the list; one that has
// gone is struck off. True if a job was resumed.
static bool resume_one(double now) {
  static bool tried[MAX_JOBS];
  memset(tried, 0, sizeof tried);
  for (;;) {
    int best = -1;
    bool best_late = false;
    for (int i = 0; i < MAX_JOBS; i++) {
      if (!held->slots[i].live || tried[i]) continue;
      const struct job *j = &held->slots[i].job, *b = best < 0 ? NULL : &held->slots[best].job;
      bool late = now - j->since >= MAX_HOLD;
      if (!b || (late && (!best_late || j->since < b->since)) ||
          (!late && !best_late && j->size < b->size)) {
        best = i;
        best_late = late;
      }
    }
    if (best < 0) return false;
    struct job *j = &held->slots[best].job;
    int err = signal_job(j, SIGCONT);
    if (err == 0) say(false, "Resumed %s (pid %d, %.1f GB)", j->name, j->pid, j->size);
    if (err == 0 || err == ESRCH) held->slots[best].live = 0;
    if (err == 0) return true;
    tried[best] = true;
  }
}

// ---------------------------------------------------------------- sampling

static int assumed_pressure; // for tests; 0 reads the real one

static bool take_sample(struct sample *s) {
  int level, pressure;
  struct xsw_usage swap;
  size_t n = sizeof level;
  if (sysctlbyname("kern.memorystatus_level", &level, &n, NULL, 0) != 0) return false;
  n = sizeof pressure;
  if (sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &n, NULL, 0) != 0) return false;
  n = sizeof swap;
  if (sysctlbyname("vm.swapusage", &swap, &n, NULL, 0) != 0) return false;
  s->at = uptime();
  s->level = level;
  s->pressure = assumed_pressure ? assumed_pressure : pressure;
  s->swap = swap.xsu_used / GIB;
  // An old reading says nothing, so it cannot count against anyone.
  s->disk = s->at - atomic_load(&disk_read_at) < 10 ? atomic_load(&disk_free) : 1e9;
  return true;
}

static volatile sig_atomic_t stopping;
static void on_signal(int sig) {
  (void)sig;
  stopping = 1;
}

// Stay runnable and resident when nothing else is. All of it is best effort.
static void harden(void) {
  setpriority(PRIO_PROCESS, 0, -20);
  unsigned long size;
  uint8_t *text = getsegmentdata(&_mh_execute_header, "__TEXT", &size);
  if (text) mlock(text, size);
  uint8_t *data = getsegmentdata(&_mh_execute_header, "__DATA", &size);
  if (data) mlock(data, size);

  mach_timebase_info_data_t tb;
  mach_timebase_info(&tb);
  double ticks_per_ms = 1e6 * tb.denom / tb.numer;
  thread_time_constraint_policy_data_t rt = {
      .period = 0,
      .computation = (uint32_t)(5 * ticks_per_ms),
      .constraint = (uint32_t)(20 * ticks_per_ms),
      .preemptible = 1,
  };
  thread_policy_set(pthread_mach_thread_np(pthread_self()), THREAD_TIME_CONSTRAINT_POLICY,
                    (thread_policy_t)&rt, THREAD_TIME_CONSTRAINT_POLICY_COUNT);
}

static void usage(void) {
  fprintf(stderr,
          "usage: memory-guard --shared NAME --uid UID... [--name GLOB]... [--path GLOB]... [--cargo-targets]\n"
          "  [--list] [--dry-run] [--no-notify] [--pause-growth GIB]\n"
          "  [--low-level PCT] [--kill-swap GIB] [--min-disk GIB] [--grace SECONDS]\n"
          "  [--min-size GIB] [--assume-pressure 1|2|4]\n");
  exit(64);
}

static double number(const char *text) {
  char *end;
  double v = strtod(text, &end);
  if (end == text || *end || !(v >= 0)) usage();
  return v;
}

int main(int argc, char **argv) {
  bool list = false;
  enum { NAME = 1, PATH, USER, CARGO, LIST, DRY, QUIET, SHARED, GROWTH, LEVEL, SWAP, DISK, GRACE, SIZE, PRESSURE };
  static const struct option options[] = {
      {"name", required_argument, 0, NAME},
      {"path", required_argument, 0, PATH},
      {"uid", required_argument, 0, USER},
      {"cargo-targets", no_argument, 0, CARGO},
      {"list", no_argument, 0, LIST},
      {"dry-run", no_argument, 0, DRY},
      {"no-notify", no_argument, 0, QUIET},
      {"shared", required_argument, 0, SHARED},
      {"pause-growth", required_argument, 0, GROWTH},
      {"low-level", required_argument, 0, LEVEL},
      {"kill-swap", required_argument, 0, SWAP},
      {"min-disk", required_argument, 0, DISK},
      {"grace", required_argument, 0, GRACE},
      {"min-size", required_argument, 0, SIZE},
      {"assume-pressure", required_argument, 0, PRESSURE},
      {0, 0, 0, 0},
  };
  for (int c; (c = getopt_long(argc, argv, "", options, NULL)) != -1;) switch (c) {
    case NAME: if (name_count == MAX_GLOBS) usage(); name_globs[name_count++] = optarg; break;
    case PATH: if (path_count == MAX_GLOBS) usage(); path_globs[path_count++] = optarg; break;
    case USER: if (uid_count == MAX_GLOBS) usage(); uids[uid_count++] = (uid_t)number(optarg); break;
    case CARGO: cargo_targets = true; break;
    case LIST: list = true; break;
    case DRY: dry_run = true; break;
    case QUIET: notifications = false; break;
    case SHARED: shared_name = optarg; break;
    case GROWTH: cfg.pause_growth = number(optarg); break;
    case LEVEL: cfg.low_level = number(optarg); break;
    case SWAP: cfg.kill_swap = number(optarg); break;
    case DISK: cfg.min_disk = number(optarg); break;
    case GRACE: cfg.grace = number(optarg); break;
    case SIZE: cfg.min_size = number(optarg); break;
    case PRESSURE: assumed_pressure = (int)number(optarg); break;
    default: usage();
    }
  if (optind != argc || uid_count == 0 || name_count + path_count + cargo_targets == 0) usage();
  if (dry_run) shared_name = NULL, notifications = false;
  else if (!list && !shared_name) usage(); // a crash could strand paused jobs

  struct sample s;
  if (list) {
    if (!take_sample(&s)) {
      perror("memory-guard: cannot read memory state");
      return 1;
    }
    printf("level %.0f%%, pressure %d, swap %.1f GB\n", s.level, s.pressure, s.swap);
    scan(0);
    for (int i = 0; i < job_count; i++)
      printf("%7d %6.2f GB  %s%s\n", jobs[i].pid, jobs[i].size, jobs[i].name,
             jobs[i].size < cfg.min_size ? "  (too small to touch)" : "");
    return 0;
  }

  struct sigaction sa = {.sa_handler = on_signal};
  sigaction(SIGTERM, &sa, NULL);
  sigaction(SIGINT, &sa, NULL);
  if (!open_held()) {
    // Without it a crash could strand paused jobs. launchd tries again.
    perror("memory-guard: shared memory");
    return 1;
  }
  pthread_t t;
  if (pthread_create(&t, NULL, log_thread, NULL) != 0 ||
      pthread_create(&t, NULL, disk_thread, NULL) != 0 ||
      pthread_create(&t, NULL, notify_thread, NULL) != 0) {
    while (resume_one(uptime())) {
    }
    return 1;
  }
  harden();
  static struct policy policy;
  policy_init(&policy);

  double last_good = -1, steady = uptime(), reported = -1e9;
  bool blind = false;
  while (!stopping) {
    if (take_sample(&s)) {
      if (last_good < 0)
        say(false, "Watching: %.0f%% left, pressure %d, %.1f GB swap", s.level, s.pressure, s.swap);
      if (last_good >= 0 && s.at - last_good <= GAP) steady = s.at, blind = false;
      last_good = s.at;
      prune();
      enum action act = policy_step(&policy, s, held_count(), held_longest(s.at));
      if (act == PAUSE || act == KILL) {
        scan(cfg.min_size);
        pause_all(&s);
        if (act == KILL) kill_largest(&s);
      } else if (act == RESUME) {
        if (resume_one(s.at)) policy.last_resume = s.at;
      }
      // What it saw whenever memory was busy, to tune the thresholds from.
      double grown = growth(&policy, &s, cfg.growth_window);
      if ((s.pressure >= 4 || grown >= 1) && s.at - reported >= 5) {
        reported = s.at;
        say(false, "Memory: %.0f%% left, pressure %d, %.1f GB swap (+%.1f), %.0f GB disk", s.level,
            s.pressure, s.swap, grown, s.disk);
      }
    } else if (!blind) {
      blind = true;
      say(false, "Cannot read memory state: errno %d", errno);
    }
    // Without steady readings nothing justifies holding a job.
    if (uptime() - steady >= 30 && resume_one(uptime())) policy.last_resume = uptime();
    usleep(500 * 1000);
  }
  // Never leave anything stopped behind.
  while (resume_one(uptime())) {
  }
  usleep(700 * 1000);
  return 0;
}

#endif
