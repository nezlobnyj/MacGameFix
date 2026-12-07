// mgf-fans: runs the Mac's fans at full speed while a game that asked for it is running.
//
// macOS raises the fans about a minute after a game starts to load its world. By then the chip
// is at 73-78 C and the kernel's power manager cuts the processor to 40% of its speed for
// minutes (engine/README.md). With the fans already turning the chip stays under that.
//
//   mgf-fans              daemon (root): checks actual game executables every second,
//                         ramps each fan to maximum over 10 s in half-second steps,
//                         then restores automatic mode when no requested game remains.
//   mgf-fans --version    the helper's version, a number that goes up when its code changes
//   mgf-fans --status     read only: fan mode, target, speed, and whether a game asks (no root)
//   mgf-fans --test       root: full speed for 20 s, then automatic again, printing the speeds
//   mgf-fans --auto       root: back to automatic now
//   mgf-fans --install    root: copies this program to /Library/PrivilegedHelperTools, writes its
//                         LaunchDaemon and starts it (again, when it was there already)
//   mgf-fans --remove     root: fans back to automatic, the daemon stopped, both files removed
//   mgf-fans --asked <log> <exe>      the NotProton rule against a log file, for the tests
//
// A game asks by NotProton starting it with MGF_FANS=max in its launch options. macOS gives
// nobody another process's environment, root included, so that is read from NotProton's log:
// the last "[launch] handed to /bin/sh -c:" line naming the exe of the running `run` script.
// A live, mapped Windows PE child is required: the shell alone never keeps fans on.
// CrossOver games opt in by absolute executable path in the console user's
// ~/Library/Application Support/MacGameFix/fan-games.conf (one path per line).
// The app’s Choose Games dialog edits this file. No temperature curve or configurable percentage.
//
// During ramping it requests no less than measured RPM. SMC keys: FNum, F<i>Md (0 automatic, 1 forced), F<i>Tg (target rpm),
// F<i>Mx (maximum), Ftst (the unlock some Apple Silicon needs before a forced mode is taken).
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later
#include <IOKit/IOKitLib.h>
#include <libproc.h>
#include <math.h>
#include <limits.h>
#include <strings.h>
#include <sys/proc.h>
#include <sys/resource.h>
#include <pwd.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <sys/wait.h>
#include <errno.h>
#include <fcntl.h>
#include <time.h>
#include <unistd.h>

typedef struct { uint32_t key; struct { char major, minor, build, reserved[1]; uint16_t release; } vers;
  struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } plimit;
  struct { uint32_t dataSize, dataType; char dataAttributes; } keyInfo;
  char result, status, data8; uint32_t data32; char bytes[32]; } SMCParam;

static io_connect_t smc;
static volatile sig_atomic_t quit;
static const char *MARK = "/var/run/io.github.macgamefix.fans.forced";

static uint32_t k4(const char *s) { return ((uint32_t)s[0] << 24) | (s[1] << 16) | (s[2] << 8) | s[3]; }
static int call(SMCParam *in, SMCParam *out) {
  size_t o = sizeof *out;
  memset(out, 0, sizeof *out);
  return IOConnectCallStructMethod(smc, 2, in, sizeof *in, out, &o) || out->result;
}
static int smc_read(const char *key, unsigned char *buf, uint32_t *size) {
  SMCParam in = {0}, out;
  in.key = k4(key); in.data8 = 9;
  if (call(&in, &out)) return -1;
  *size = out.keyInfo.dataSize;
  memset(&in, 0, sizeof in); in.key = k4(key); in.keyInfo.dataSize = *size; in.data8 = 5;
  if (call(&in, &out)) return -1;
  memcpy(buf, out.bytes, *size > 32 ? 32 : *size);
  return 0;
}
static int smc_write(const char *key, const void *data, uint32_t size) {
  SMCParam in = {0}, out;
  in.key = k4(key); in.data8 = 9;
  if (call(&in, &out) || out.keyInfo.dataSize != size) return -1;
  memset(&in, 0, sizeof in); in.key = k4(key); in.keyInfo.dataSize = size; in.data8 = 6;
  memcpy(in.bytes, data, size);
  return call(&in, &out) ? -1 : 0;
}
static double fltkey(const char *key) {
  unsigned char b[32]; uint32_t n; float f;
  if (smc_read(key, b, &n) || n != 4) return -1;
  memcpy(&f, b, 4); return f;
}
static int bytekey(const char *key) {
  unsigned char b[32]; uint32_t n;
  return smc_read(key, b, &n) || n != 1 ? -1 : b[0];
}
static void say(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
static void say(const char *fmt, ...) {
  va_list ap; time_t t = time(NULL); struct tm tm; char ts[32];
  localtime_r(&t, &tm); strftime(ts, sizeof ts, "%Y-%m-%d %H:%M:%S", &tm);
  printf("%s ", ts); va_start(ap, fmt); vprintf(fmt, ap); va_end(ap); printf("\n"); fflush(stdout);
}

static int fans(void) { int n = bytekey("FNum"); return n < 1 ? 0 : n > 8 ? 8 : n; }

static void show(void) {
  for (int i = 0; i < fans(); i++) {
    char md[8], tg[8], ac[8], mx[8];
    snprintf(md, 8, "F%dMd", i); snprintf(tg, 8, "F%dTg", i); snprintf(ac, 8, "F%dAc", i); snprintf(mx, 8, "F%dMx", i);
    say("fan %d: mode %d, target %.0f, speed %.0f, max %.0f", i, bytekey(md), fltkey(tg), fltkey(ac), fltkey(mx));
  }
}

// All timings are monotonic: wall-clock changes must not restart or finish a ramp.
static double monotime(void) {
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts)) return 0;
  return ts.tv_sec + ts.tv_nsec / 1e9;
}

static struct {
  int active, count, started;
  double requested, began;
  struct { float from, maximum; int ready; } fan[8];
} ramp;

// Record ownership before the first SMC write, including a partial takeover.
static int mark_forced(void) {
  int fd = open(MARK, O_WRONLY | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0600);
  if (fd < 0) return 0;
  struct stat st;
  int ok = !fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_uid == 0;
  close(fd);
  return ok;
}

static int begin_ramp(double now) {
  memset(&ramp, 0, sizeof ramp);
  ramp.count = fans();
  if (!ramp.count) { say("no controllable fans"); return 0; }
  for (int i = 0; i < ramp.count; i++) {
    char ac[8], mx[8], mn[8];
    snprintf(ac, 8, "F%dAc", i); snprintf(mx, 8, "F%dMx", i); snprintf(mn, 8, "F%dMn", i);
    double current = fltkey(ac), maximum = fltkey(mx), minimum = fltkey(mn);
    if (!isfinite(current) || current < 0 || !isfinite(maximum) || maximum < 1000 || maximum > 30000) {
      say("fan %d: invalid RPM readings; leaving automatic control", i); return 0;
    }
    if (isfinite(minimum) && minimum > current && minimum <= maximum) current = minimum;
    ramp.fan[i].from = (float)fmin(current, maximum);
    ramp.fan[i].maximum = (float)maximum;
  }
  if (!mark_forced()) { say("cannot record fan ownership; leaving automatic control"); return 0; }
  ramp.requested = now;
  ramp.active = 1;
  return 1;
}

// One short step, never a sleep/retry loop: game exits remain observable while
// Apple Silicon is unlocking forced mode and throughout the ten-second ramp.
static int ramp_step(double now) {
  unsigned char one = 1;
  int ready = 1;
  for (int i = 0; i < ramp.count; i++) {
    char md[8], tg[8], ac[8];
    snprintf(md, 8, "F%dMd", i); snprintf(tg, 8, "F%dTg", i); snprintf(ac, 8, "F%dAc", i);
    double current = fltkey(ac);
    if (!isfinite(current) || current < 0) { say("fan %d: RPM read failed", i); return 0; }
    if (bytekey(md) != 1) {
      // Seed the target before switching modes, so an old maximum target is not
      // used for the initial ramp. Some SMCs require another write after unlock.
      float seed = (float)fmin(fmax(current, ramp.fan[i].from), ramp.fan[i].maximum);
      (void)smc_write(tg, &seed, sizeof seed);
      if (smc_write(md, &one, 1)) {
        if (bytekey("Ftst") >= 0) (void)smc_write("Ftst", &one, 1);
        ready = 0;
        if (now - ramp.requested >= 10) { say("fan %d: forced mode was refused", i); return 0; }
        continue;
      }
    }
    ramp.fan[i].ready = 1;
    if (!ramp.started && current > ramp.fan[i].from) ramp.fan[i].from = (float)fmin(current, ramp.fan[i].maximum);
    double fraction = ramp.started ? fmin(fmax((now - ramp.began) / 10.0, 0), 1) : 0;
    float target = ramp.fan[i].from + (ramp.fan[i].maximum - ramp.fan[i].from) * (float)fraction;
    // Never reduce an already faster fan during the ramp.
    target = (float)fmin(fmax(target, current), ramp.fan[i].maximum);
    double old = fltkey(tg);
    if ((!isfinite(old) || fabs(old - target) >= 1) && smc_write(tg, &target, sizeof target)) {
      say("fan %d: target RPM was refused", i); return 0;
    }
  }
  if (ready && !ramp.started) {
    ramp.started = 1; ramp.began = now;
    say("game executable running: ramping to full speed over 10 seconds");
  } else if (ramp.started == 1 && now - ramp.began >= 10) {
    ramp.started = 2;
    say("game executable running: holding full speed");
  }
  return 1;
}

static int set_auto(void) {
  unsigned char zero = 0;
  int ok = 1, n = fans();
  if (!n && access(MARK, F_OK) == 0) ok = 0;
  for (int i = 0; i < n; i++) {
    char md[8]; snprintf(md, 8, "F%dMd", i);
    int mode = bytekey(md);
    if (mode >= 0 && mode != 1) continue;
    if (smc_write(md, &zero, 1)) {
      mode = bytekey(md);
      if (mode < 0 || mode == 1) {
        say("fan %d: could not go back to automatic", i);
        ok = 0;
      }
    }
  }
  if (bytekey("Ftst") > 0 && smc_write("Ftst", &zero, 1) && bytekey("Ftst") > 0) ok = 0;
  memset(&ramp, 0, sizeof ramp);
  // Keep the recovery marker after any failed restoration, for retries/restart.
  if (ok) unlink(MARK);
  return ok;
}

// The last launch line of NotProton's log that names exe: did it carry MGF_FANS=max?
static int asked_in_log(const char *path, const char *exe) {
  static char tail[400000];
  int fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
  if (fd < 0) return 0;
  struct stat st;
  if (fstat(fd, &st) || !S_ISREG(st.st_mode)) { close(fd); return 0; }
  FILE *f = fdopen(fd, "r");
  if (!f) { close(fd); return 0; }
  fseek(f, 0, SEEK_END); long size = ftell(f), from = size > (long)sizeof tail - 1 ? size - ((long)sizeof tail - 1) : 0;
  fseek(f, from, SEEK_SET);
  size_t n = fread(tail, 1, sizeof tail - 1, f); fclose(f); tail[n] = 0;
  int asked = 0;
  for (char *line = tail; line && *line; ) {
    char *nl = strchr(line, '\n'); if (nl) *nl = 0;
    if (strstr(line, "handed to /bin/sh -c:") && strstr(line, "waitforexitandrun") && strstr(line, exe)) {
      char *m1 = strstr(line, "MGF_FANS=max");
      int ok1 = m1 && (m1[12] == ' ' || m1[12] == 0) && (m1 == line || m1[-1] == ' ');
      char *m2 = strstr(line, "NOTPROTON_MGF_FANS=1");
      int ok2 = m2 && (m2[20] == ' ' || m2[20] == 0) && (m2 == line || m2[-1] == ' ');
      asked = ok1 || ok2;
    }
    line = nl ? nl + 1 : NULL;
  }
  return asked;
}

#define MAX_REQUESTS 128
#define MAX_TRACKED 256
#define ARG_BYTES 262144

typedef struct { pid_t pid, parent; uint64_t sec, usec; } GamePID;
typedef struct {
  pid_t pid; uint64_t sec, usec;
  char executable[MAXPATHLEN];
  int asked;
} Launch;
typedef struct {
  pid_t pid; uint64_t sec, usec, generation;
  uint64_t address;
  char host[PROC_PIDPATHINFO_MAXSIZE], executable[MAXPATHLEN], request_root[MAXPATHLEN];
  int legacy_asked, superseded;
} Tracked;
static Tracked tracked[MAX_TRACKED];
static Launch launch_cache[MAX_REQUESTS];
static uint64_t generation;

static const char *filename(const char *path) {
  const char *name = path;
  for (const char *p = path; *p; p++) if (*p == '/' || *p == '\\') name = p + 1;
  return name;
}
static int is_exe(const char *path) {
  size_t n = strlen(path);
  return n > 4 && !strcasecmp(path + n - 4, ".exe");
}
static int ignored_exe(const char *name) {
  static const char *own[] = { "services.exe", "winedevice.exe", "explorer.exe", "rpcss.exe", "plugplay.exe",
    "conhost.exe", "cmd.exe", "start.exe", "winemenubuilder.exe", "msiexec.exe", "werfault.exe",
    "crashreporter.exe", "crashreportclient.exe", "unitycrashhandler64.exe", "unitycrashhandler32.exe",
    "launcher.exe", "uninstall.exe" };
  for (size_t i = 0; i < sizeof own / sizeof *own; i++) if (!strcasecmp(name, own[i])) return 1;
  return 0;
}

// Read arguments only, not a process's environment. Bound every NUL search.
static int arguments(pid_t pid, char **args, int capacity, char *buf, size_t bufsize) {
  int mib[3] = { CTL_KERN, KERN_PROCARGS2, pid }, argc;
  size_t size = bufsize;
  if (sysctl(mib, 3, buf, &size, NULL, 0) || size < sizeof argc) return 0;
  memcpy(&argc, buf, sizeof argc);
  if (argc < 1 || argc > 65536) return 0;
  char *end = buf + size, *p = memchr(buf + sizeof argc, 0, size - sizeof argc);
  if (!p) return 0;
  while (p < end && !*p) p++;
  int count = 0;
  for (int i = 0; i < argc && count < capacity; i++) {
    if (p >= end) return 0;
    char *next = memchr(p, 0, (size_t)(end - p));
    if (!next) return 0;
    args[count++] = p; p = next + 1;
  }
  return count;
}

// Exact paths, one per line. No commands, recursive discovery, or bottle-wide
// switch. Use the console user's file; a user cannot configure another user's games.
static int configured(const char *home, uid_t user, char paths[MAX_REQUESTS][MAXPATHLEN]) {
  char path[PROC_PIDPATHINFO_MAXSIZE];
  snprintf(path, sizeof path, "%s/Library/Application Support/MacGameFix/fan-games.conf", home);
  int fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
  if (fd < 0) return 0;
  struct stat st;
  if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_uid != user || st.st_size > 65536) { close(fd); return 0; }
  char contents[65537];
  ssize_t bytes = read(fd, contents, sizeof contents - 1);
  close(fd);
  if (bytes < 0) return 0;
  contents[bytes] = 0;
  int count = 0;
  char *line = contents;
  while (*line && count < MAX_REQUESTS) {
    char *next = strchr(line, '\n');
    if (next) *next++ = 0;
    size_t length = strlen(line);
    if (length && line[length - 1] == '\r') line[--length] = 0;
    if (line[0] == '/' && length < MAXPATHLEN && is_exe(line)) {
      char resolved[PATH_MAX];
      if (realpath(line, resolved) && strlen(resolved) < MAXPATHLEN) {
        snprintf(paths[count++], MAXPATHLEN, "%s", resolved);
      }
    }
    if (!next) break;
    line = next;
  }
  return count;
}

static int compare_pid(const void *a, const void *b) {
  pid_t x = ((const GamePID *)a)->pid, y = ((const GamePID *)b)->pid;
  return (x > y) - (x < y);
}
static int descendant(pid_t pid, pid_t ancestor, const GamePID *processes, size_t count) {
  for (int depth = 0; pid > 1 && depth < 64; depth++) {
    if (pid == ancestor) return 1;
    GamePID key = { .pid = pid };
    const GamePID *p = bsearch(&key, processes, count, sizeof *processes, compare_pid);
    if (!p || p->parent == pid) return 0;
    pid = p->parent;
  }
  return 0;
}

// Keep the existing compatibilitytools.d/run + waitforexitandrun + log opt-in.
// The shell authorizes a real child executable; it never keeps fans on itself.
static int notproton_launches(const GamePID *processes, size_t count, const char *log, Launch *out) {
  static char buf[ARG_BYTES];
  int found = 0;
  for (size_t i = 0; i < count && found < MAX_REQUESTS; i++) {
    char native[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(processes[i].pid, native, sizeof native) <= 0) continue;
    if (strcmp(filename(native), "sh") && strcmp(filename(native), "bash")) continue;
    char *args[256];
    int argc = arguments(processes[i].pid, args, 256, buf, sizeof buf), tool = 0;
    const char *exe = NULL;
    for (int a = 0; a < argc; a++) {
      if (strstr(args[a], "/compatibilitytools.d/")) tool = 1;
      if (!strcmp(args[a], "waitforexitandrun") && a + 1 < argc) exe = args[a + 1];
    }
    if (!tool || !exe || exe[0] != '/') continue;
    Launch entry = { .pid = processes[i].pid, .sec = processes[i].sec, .usec = processes[i].usec };
    char resolved[PATH_MAX];
    if (!realpath(exe, resolved) || strlen(resolved) >= sizeof entry.executable) continue;
    snprintf(entry.executable, sizeof entry.executable, "%s", resolved);
    int cached = 0;
    for (int j = 0; j < MAX_REQUESTS; j++) {
      if (launch_cache[j].pid == entry.pid && launch_cache[j].sec == entry.sec && launch_cache[j].usec == entry.usec
          && !strcmp(launch_cache[j].executable, entry.executable)) {
        entry.asked = launch_cache[j].asked; cached = 1; break;
      }
    }
    if (!cached) entry.asked = asked_in_log(log, exe);
    out[found++] = entry;
  }
  memset(launch_cache, 0, sizeof launch_cache);
  memcpy(launch_cache, out, (size_t)found * sizeof *out);
  return found;
}

// A mapped Mach-O Wine loader can also be named Game.exe. Require a real PE
// image, not just that basename, before considering it the Windows executable.
static int pe_file(const char *path) {
  int fd = open(path, O_RDONLY | O_NONBLOCK);
  if (fd < 0) return 0;
  struct stat st; unsigned char dos[64], signature[4];
  int ok = !fstat(fd, &st) && S_ISREG(st.st_mode) && pread(fd, dos, sizeof dos, 0) == sizeof dos;
  if (ok && dos[0] == 'M' && dos[1] == 'Z') {
    uint32_t offset = (uint32_t)dos[60] | (uint32_t)dos[61] << 8 | (uint32_t)dos[62] << 16 | (uint32_t)dos[63] << 24;
    ok = offset <= 4 * 1024 * 1024 && (uint64_t)offset + 4 <= (uint64_t)st.st_size
      && pread(fd, signature, 4, offset) == 4 && !memcmp(signature, "PE\0\0", 4);
  } else ok = 0;
  close(fd);
  return ok;
}

static int mapped_game(pid_t pid, const char *name, char *out, uint64_t *address) {
  uint64_t cursor = 0;
  for (int i = 0; i < 4096; i++) {
    struct proc_regionwithpathinfo region;
    if (proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, cursor, &region, sizeof region) != sizeof region) break;
    uint64_t start = region.prp_prinfo.pri_address, size = region.prp_prinfo.pri_size;
    if (!size || start > UINT64_MAX - size || start + size <= cursor) break;
    const char *file = region.prp_vip.vip_path;
    if (memchr(file, 0, sizeof region.prp_vip.vip_path) && file[0] == '/' && !strcasecmp(filename(file), name)
        && pe_file(file)) {
      char resolved[PATH_MAX];
      if (realpath(file, resolved) && strlen(resolved) < MAXPATHLEN) {
        snprintf(out, MAXPATHLEN, "%s", resolved); *address = start; return 1;
      }
    }
    cursor = start + size;
  }
  return 0;
}

static int same_mapping(const Tracked *entry) {
  struct proc_regionwithpathinfo region;
  char resolved[PATH_MAX];
  return proc_pidinfo(entry->pid, PROC_PIDREGIONPATHINFO, entry->address, &region, sizeof region) == sizeof region
    && region.prp_prinfo.pri_address == entry->address
    && memchr(region.prp_vip.vip_path, 0, sizeof region.prp_vip.vip_path)
    && realpath(region.prp_vip.vip_path, resolved) && !strcmp(resolved, entry->executable);
}

static int inside(const char *file, const char *directory) {
  size_t length = strlen(directory);
  return length && !strncmp(file, directory, length) && file[length] == '/';
}

static int background_auto_enabled(const char *home, uid_t user) {
  char path[PATH_MAX];
  snprintf(path, sizeof path, "%s/Library/Application Support/MacGameFix/fan-background-auto", home);
  int fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
  if (fd < 0) return 0;
  struct stat st;
  char buf[32] = {0};
  ssize_t n = (!fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_uid == user && st.st_size <= 64)
    ? read(fd, buf, sizeof buf - 1) : -1;
  close(fd);
  return n > 0 && atoi(buf) != 0;
}

static pid_t read_frontmost_pid(const char *home, uid_t user) {
  char path[PATH_MAX];
  snprintf(path, sizeof path, "%s/Library/Application Support/MacGameFix/frontmost-pid", home);
  int fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
  if (fd < 0) return 0;
  struct stat st;
  char buf[64] = {0};
  ssize_t n = (!fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_uid == user && st.st_size <= 128)
    ? read(fd, buf, sizeof buf - 1) : -1;
  close(fd);
  if (n <= 0) return 0;
  long v = strtol(buf, NULL, 10);
  if (v <= 0 || v > INT_MAX) return 0;
  struct proc_bsdinfo info;
  if (proc_pidinfo((pid_t)v, PROC_PIDTBSDINFO, 0, &info, sizeof info) != sizeof info
      || info.pbi_uid != user || info.pbi_status == SZOMB) return 0;
  return (pid_t)v;
}

static int pid_is_backgrounded(pid_t game_pid, pid_t frontmost_pid,
                               const GamePID *processes, size_t count) {
  errno = 0;
  if (getpriority(PRIO_DARWIN_PROCESS, (id_t)game_pid) == PRIO_DARWIN_BG && errno == 0) return 1;
  if (frontmost_pid <= 0) return 0;
  if (frontmost_pid == game_pid) return 0;
  if (descendant(game_pid, frontmost_pid, processes, count)) return 0;
  if (descendant(frontmost_pid, game_pid, processes, count)) return 0;
  return 1;
}

// Returns: 0 = no opted-in game running, 1 = opted-in game running in foreground,
//          2 = opted-in game running only in background (with background-auto on).
static int wanted_state(void) {
  struct stat st;
  if (stat("/dev/console", &st)) return 0;
  uid_t user = st.st_uid;
  struct passwd *pw = getpwuid(user);
  if (!pw || user == 0) return 0;
  static char paths[MAX_REQUESTS][MAXPATHLEN], buf[ARG_BYTES];
  static Launch launches[MAX_REQUESTS];
  int requests = configured(pw->pw_dir, user, paths);
  int bg_auto = background_auto_enabled(pw->pw_dir, user);
  pid_t frontmost = bg_auto ? read_frontmost_pid(pw->pw_dir, user) : 0;
  char log[PROC_PIDPATHINFO_MAXSIZE];
  snprintf(log, sizeof log, "%s/Library/Application Support/notproton/notproton.log", pw->pw_dir);
  int capacity = proc_listallpids(NULL, 0);
  if (capacity <= 0 || capacity > 65536) return 0;
  capacity += 256;
  pid_t *pids = calloc((size_t)capacity, sizeof *pids);
  GamePID *processes = calloc((size_t)capacity, sizeof *processes);
  if (!pids || !processes) { free(pids); free(processes); return 0; }
  int n = proc_listallpids(pids, capacity * (int)sizeof *pids);
  if (n > capacity) n = capacity;
  size_t count = 0;
  for (int i = 0; i < n; i++) {
    struct proc_bsdinfo info;
    if (proc_pidinfo(pids[i], PROC_PIDTBSDINFO, 0, &info, sizeof info) != sizeof info || info.pbi_uid != user
        || info.pbi_status == SZOMB) continue;
    processes[count++] = (GamePID){ .pid = pids[i], .parent = info.pbi_ppid,
      .sec = info.pbi_start_tvsec, .usec = info.pbi_start_tvusec };
  }
  free(pids);
  qsort(processes, count, sizeof *processes, compare_pid);
  int launch_count = notproton_launches(processes, count, log, launches);
  generation++;
  for (size_t i = 0; i < count; i++) {
    char native[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(processes[i].pid, native, sizeof native) <= 0) continue;
    // Native Wine paths cover the stock loader, its winetemp link, and the
    // MacGameFix bundle. Do not treat arbitrary shell arguments as game PIDs.
    if (!strstr(native, "/lib/wine/") && !strstr(native, "/winetemp-") && !strstr(native, "/MacGameFix/GameMode/")) continue;
    const char *name = filename(native);
    if (!is_exe(name)) {
      char *args[1];
      if (!arguments(processes[i].pid, args, 1, buf, sizeof buf)) continue;
      name = filename(args[0]);
    }
    if (!is_exe(name) || ignored_exe(name)) continue;
    Tracked *entry = NULL, *oldest = &tracked[0];
    for (int j = 0; j < MAX_TRACKED; j++) {
      if (tracked[j].generation < oldest->generation) oldest = &tracked[j];
      if (tracked[j].pid == processes[i].pid && tracked[j].sec == processes[i].sec && tracked[j].usec == processes[i].usec
          && !strcmp(tracked[j].host, native)) { entry = &tracked[j]; break; }
    }
    if (!entry) { entry = oldest; memset(entry, 0, sizeof *entry); }
    if (!entry->pid || !same_mapping(entry)) {
      memset(entry, 0, sizeof *entry);
      if (!mapped_game(processes[i].pid, name, entry->executable, &entry->address)) continue;
      entry->pid = processes[i].pid; entry->sec = processes[i].sec; entry->usec = processes[i].usec;
      snprintf(entry->host, sizeof entry->host, "%s", native);
    }
    // Recheck birth identity after inspecting mappings: the PID may have exited
    // and been reused during discovery. Never carry an opt-in across that race.
    struct proc_bsdinfo current;
    if (proc_pidinfo(entry->pid, PROC_PIDTBSDINFO, 0, &current, sizeof current) != sizeof current
        || current.pbi_uid != user || current.pbi_status == SZOMB
        || current.pbi_start_tvsec != entry->sec || current.pbi_start_tvusec != entry->usec) {
      memset(entry, 0, sizeof *entry); continue;
    }
    entry->generation = generation;
    if (!entry->legacy_asked) {
      for (int j = 0; j < launch_count; j++) {
        if (!launches[j].asked || !descendant(entry->pid, launches[j].pid, processes, count)) continue;
        const char *slash = strrchr(launches[j].executable, '/');
        size_t length = slash ? (size_t)(slash - launches[j].executable) : 0;
        // A real shipping child can replace the initial bootstrap executable.
        // It must belong to the opted-in game's directory and launch ancestry.
        if (length && !strncmp(entry->executable, launches[j].executable, length) && entry->executable[length] == '/') {
          entry->legacy_asked = 1;
          memcpy(entry->request_root, launches[j].executable, length);
          entry->request_root[length] = 0;
          break;
        }
      }
    }
  }
  // A bootstrap may hand off after the NotProton shell exits. Carry its
  // already verified opt-in to real children, scoped to the same game folder.
  for (int pass = 0; pass < 2; pass++) {
    for (int i = 0; i < MAX_TRACKED; i++) {
      Tracked *entry = &tracked[i];
      if (!entry->pid || entry->generation != generation || entry->legacy_asked) continue;
      for (int j = 0; j < MAX_TRACKED; j++) {
        if (i != j && tracked[j].pid && tracked[j].generation == generation && tracked[j].legacy_asked
            && inside(entry->executable, tracked[j].request_root)
            && descendant(entry->pid, tracked[j].pid, processes, count)) {
          entry->legacy_asked = 1;
          snprintf(entry->request_root, sizeof entry->request_root, "%s", tracked[j].request_root);
          break;
        }
      }
    }
  }
  int asks[MAX_TRACKED] = {0};
  for (int i = 0; i < MAX_TRACKED; i++) {
    Tracked *entry = &tracked[i];
    if (entry->generation != generation || !entry->pid) continue;
    asks[i] = entry->legacy_asked;
    for (int j = 0; j < requests; j++) if (!strcmp(paths[j], entry->executable)) asks[i] = 1;
  }
  int want_fg = 0, any_active = 0;
  for (int i = 0; i < MAX_TRACKED; i++) {
    Tracked *entry = &tracked[i];
    if (!asks[i]) continue;
    // An opted-in shipping child supersedes its surviving bootstrap for the
    // lifetime of that PID. Unrelated services/reporters do not supersede it.
    for (int j = 0; j < MAX_TRACKED; j++) {
      if (i != j && asks[j] && descendant(tracked[j].pid, entry->pid, processes, count)) entry->superseded = 1;
    }
    if (!entry->superseded) {
      any_active = 1;
      if (!bg_auto || !pid_is_backgrounded(entry->pid, frontmost, processes, count)) want_fg = 1;
    }
  }
  free(processes);
  if (want_fg) return 1;
  return any_active ? 2 : 0;
}

static int wanted(void) { return wanted_state() == 1; }

static void stop(int sig) { (void)sig; quit = 1; }

// What the app compares to tell an installed helper from the one it carries. Two builds of the
// same source are signed at different times and differ byte for byte, so the bytes cannot say;
// raise this when the helper's code changes.
#define VERSION 4
#define LABEL "io.github.macgamefix.fans"
static const char *PLIST =
  "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
  "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
  "<plist version=\"1.0\"><dict>\n"
  "  <key>Label</key><string>" LABEL "</string>\n"
  "  <key>ProgramArguments</key><array><string>%s</string></array>\n"
  "  <key>RunAtLoad</key><true/>\n"
  "  <key>KeepAlive</key><true/>\n"
  "  <key>StandardOutPath</key><string>/var/log/" LABEL ".log</string>\n"
  "  <key>StandardErrorPath</key><string>/var/log/" LABEL ".log</string>\n"
  "</dict></plist>\n";

static int child_exit_status(pid_t pid) {
  int status = 0;
  if (pid < 0) return -1;
  pid_t waited;
  do { waited = waitpid(pid, &status, 0); } while (waited < 0 && errno == EINTR);
  return waited < 0 || !WIFEXITED(status) ? -1 : WEXITSTATUS(status);
}

static int launchctl(const char *verb, const char *what) {
  pid_t pid = fork();
  if (!pid) {
    int null = open("/dev/null", O_WRONLY);
    if (null >= 0) { dup2(null, 1); dup2(null, 2); }
    execl("/bin/launchctl", "launchctl", verb, "system", what, (char *)NULL);
    _exit(127);
  }
  return child_exit_status(pid);
}

static int ensure_dir(const char *path) {
  char buf[1024];
  if (snprintf(buf, sizeof buf, "%s", path) >= (int)sizeof buf) return -1;
  for (char *p = buf + 1; *p; p++) {
    if (*p != '/') continue;
    *p = 0;
    if (mkdir(buf, 0755) && errno != EEXIST) return -1;
    *p = '/';
  }
  if (mkdir(buf, 0755) && errno != EEXIST) return -1;
  struct stat st;
  return !stat(buf, &st) && S_ISDIR(st.st_mode) ? 0 : -1;
}

// MGF_FANS_PREFIX stands in for / in the tests, where nothing is started.
static int install(const char *self, int remove_it) {
  const char *prefix = getenv("MGF_FANS_PREFIX");
  char bin_dir[1024], plist_dir[1024], bin[1024], plist[1024], tmp[1100];
  int a = snprintf(bin_dir, sizeof bin_dir, "%s/Library/PrivilegedHelperTools", prefix ? prefix : "");
  int b = snprintf(plist_dir, sizeof plist_dir, "%s/Library/LaunchDaemons", prefix ? prefix : "");
  if (a < 0 || (size_t)a >= sizeof bin_dir || b < 0 || (size_t)b >= sizeof plist_dir) {
    fprintf(stderr, "helper directory path is too long\n");
    return 1;
  }
  a = snprintf(bin, sizeof bin, "%s/" LABEL, bin_dir);
  b = snprintf(plist, sizeof plist, "%s/" LABEL ".plist", plist_dir);
  if (a < 0 || (size_t)a >= sizeof bin || b < 0 || (size_t)b >= sizeof plist) {
    fprintf(stderr, "helper path is too long\n");
    return 1;
  }
  if (!prefix) launchctl("bootout", plist);
  if (remove_it) {
    if (!prefix && !set_auto()) {
      (void)launchctl("bootstrap", plist);
      fprintf(stderr, "could not restore automatic fans; helper retained for recovery\n");
      return 1;
    }
    unlink(bin); unlink(plist);
    return 0;
  }
  if (ensure_dir(bin_dir) || ensure_dir(plist_dir)) {
    fprintf(stderr, "cannot create helper directories\n");
    return 1;
  }
  FILE *in = fopen(self, "rb");
  snprintf(tmp, sizeof tmp, "%s.new", bin);
  FILE *out = in ? fopen(tmp, "wb") : NULL;
  if (!out) { if (in) fclose(in); fprintf(stderr, "cannot write %s\n", tmp); return 1; }
  char block[65536]; size_t n; int bad = 0;
  while ((n = fread(block, 1, sizeof block, in)) > 0) if (fwrite(block, 1, n, out) != n) bad = 1;
  fclose(in); if (fclose(out)) bad = 1;
  if (bad || chmod(tmp, 0755) || (!prefix && chown(tmp, 0, 0)) || rename(tmp, bin)) { unlink(tmp); fprintf(stderr, "cannot install %s\n", bin); return 1; }
  FILE *f = fopen(plist, "w");
  if (!f) { fprintf(stderr, "cannot write %s\n", plist); return 1; }
  fprintf(f, PLIST, "/Library/PrivilegedHelperTools/" LABEL);
  if (fclose(f) || chmod(plist, 0644) || (!prefix && chown(plist, 0, 0))) return 1;
  if (!prefix && launchctl("bootstrap", plist)) { fprintf(stderr, "launchctl could not start it\n"); return 1; }
  return 0;
}

int main(int argc, char **argv) {
  const char *mode = argc > 1 ? argv[1] : "";
  if (!strcmp(mode, "--version")) { printf("%d\n", VERSION); return 0; }
  if (!strcmp(mode, "--asked") && argc == 4) { puts(asked_in_log(argv[2], argv[3]) ? "yes" : "no"); return 0; }
  if (!strcmp(mode, "--install") || !strcmp(mode, "--remove")) {
    if (geteuid() && !getenv("MGF_FANS_PREFIX")) { fprintf(stderr, "this needs root\n"); return 1; }
    char self[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(getpid(), self, sizeof self) <= 0) return 1;
    if (!getenv("MGF_FANS_PREFIX")) {
      io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
      if (svc) IOServiceOpen(svc, mach_task_self(), 0, &smc);
    }
    return install(self, mode[2] == 'r');
  }
  io_service_t s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
  if (!s || IOServiceOpen(s, mach_task_self(), 0, &smc)) { fprintf(stderr, "no SMC\n"); return 1; }
  if (!strcmp(mode, "--status")) { show(); say("a game asks for full speed: %s", wanted() ? "yes" : "no"); return 0; }
  if (geteuid()) { fprintf(stderr, "this needs root (sudo)\n"); return 1; }
  if (!strcmp(mode, "--auto")) { int ok = set_auto(); show(); return ok ? 0 : 1; }
  if (!strcmp(mode, "--test")) {
    signal(SIGTERM, stop); signal(SIGINT, stop);
    show();
    double began = monotime();
    if (begin_ramp(began)) {
      while (!quit && monotime() - began < 20) {
        if (!ramp_step(monotime())) break;
        struct timespec interval = { .tv_sec = 0, .tv_nsec = 500000000 };
        nanosleep(&interval, NULL);
      }
    }
    (void)set_auto(); say("back to automatic"); show(); return 0;
  }
  signal(SIGTERM, stop); signal(SIGINT, stop);
  // A killed helper cannot run cleanup. A restarted daemon first releases any
  // recorded partial/complete takeover, then discovers the real game PIDs again.
  if (access(MARK, F_OK) == 0) (void)set_auto();
  say("started; fans %d; 10-second ramp; actual executable tracking", fans());
  double next_scan = 0, next_retry = 0, next_restore = 0, bg_since = 0;
  int state = 0, want = 0;
  while (!quit) {
    double now = monotime();
    if (now >= next_scan) {
      state = wanted_state();
      if (state == 1) {
        bg_since = 0;
        want = 1;
      } else if (state == 2) {
        // Grace period (5 s) before easing fans when a game moves to background
        // so brief Cmd+Tab or Spotlight flashes do not cycle the fans.
        if (bg_since == 0) bg_since = now;
        want = (ramp.active && now - bg_since < 5.0) ? 1 : 0;
      } else {
        bg_since = 0;
        want = 0;
      }
      next_scan = now + 1;
    }
    if (!want) {
      if ((ramp.active || access(MARK, F_OK) == 0) && now >= next_restore) {
        int ok = set_auto();
        say(state == 2 ? "game in background: automatic %s" : "no requested game executable remains: automatic %s",
            ok ? "on" : "restore failed; retrying");
        next_restore = now + 2;
      }
      next_retry = 0;
    } else if (!ramp.active && now >= next_retry) {
      // Do not start over a failed partial restoration.
      if (access(MARK, F_OK) == 0 && !set_auto()) next_retry = now + 2;
      else if (!begin_ramp(now)) next_retry = now + 30;
    }
    if (want && ramp.active && !ramp_step(now)) {
      (void)set_auto(); next_retry = now + 30;
      say("fan ramp failed; automatic requested; retry in 30 seconds");
    }
    struct timespec interval = { .tv_sec = 0, .tv_nsec = 500000000 };
    nanosleep(&interval, NULL);
  }
  if (ramp.active || access(MARK, F_OK) == 0) (void)set_auto();
  say("stopped");
  return 0;
}
