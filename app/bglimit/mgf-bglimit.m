// mgf-bglimit: universal (x86_64 + arm64) dylib for CrossOver / NotProton games.
//
// Limits rendering FPS and optionally shifts the process to Apple Silicon
// Efficiency cores (PRIO_DARWIN_BG) whenever the game loses foreground focus,
// then restores full speed immediately on return.
//
// Zero WindowServer initialization in headless Wine helpers (wineserver,
// services.exe, wineboot): links only libobjc and activates lazily via
// _dyld_register_func_for_add_image once QuartzCore (CAMetalLayer) loads.
//
// Live config (checked at most every 2 s, reloaded on mtime change):
//   ~/Library/Application Support/MacGameFix/background-limit.conf
//     enabled=1
//     fps=10
//     ecores=1
//     exclude=/canonical/path/to/game.exe
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <os/lock.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define MGF_MAX_EXCLUDES 128
#define MGF_CONF_MAX_BYTES 65536

static atomic_int g_installed = 0;
static atomic_int g_in_background = 0;
static atomic_int g_enabled = 0;
static atomic_int g_fps = 10;
static atomic_int g_ecores = 1;
static atomic_int g_excluded = 0;
static atomic_int g_bg_qos_applied = 0;

static os_unfair_lock g_pace_lock = OS_UNFAIR_LOCK_INIT;
static uint64_t g_last_frame_ns = 0;

static os_unfair_lock g_conf_lock = OS_UNFAIR_LOCK_INIT;
static char g_conf_path[PATH_MAX];
static char g_game_exe[PATH_MAX];
static int g_game_exe_probed = 0;
static uint64_t g_last_stat_ns = 0;
static time_t g_conf_mtime_sec = 0;
static long g_conf_mtime_nsec = 0;
static int g_conf_loaded_once = 0;

typedef id (*NextDrawableIMP)(id, SEL);
static NextDrawableIMP g_orig_nextDrawable = NULL;

static uint64_t mono_ns(void) {
  return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

static void apply_qos(int background) {
  if (background) {
    if (atomic_exchange_explicit(&g_bg_qos_applied, 1, memory_order_acq_rel) == 0) {
      (void)setpriority(PRIO_DARWIN_PROCESS, 0, PRIO_DARWIN_BG);
    }
  } else {
    if (atomic_exchange_explicit(&g_bg_qos_applied, 0, memory_order_acq_rel) != 0) {
      (void)setpriority(PRIO_DARWIN_PROCESS, 0, 0);
    }
  }
}

static const char *basename_of(const char *path) {
  const char *slash = strrchr(path, '/');
  return slash ? slash + 1 : path;
}

static int is_pe_exe(const char *path) {
  size_t len = strlen(path);
  if (len < 4 || strcasecmp(path + len - 4, ".exe") != 0) return 0;
  int fd = open(path, O_RDONLY | O_NONBLOCK);
  if (fd < 0) return 0;
  struct stat st;
  unsigned char dos[64], sig[4];
  int ok = !fstat(fd, &st) && S_ISREG(st.st_mode) && pread(fd, dos, sizeof dos, 0) == sizeof dos;
  if (ok && dos[0] == 'M' && dos[1] == 'Z') {
    uint32_t off = (uint32_t)dos[60] | ((uint32_t)dos[61] << 8) |
                   ((uint32_t)dos[62] << 16) | ((uint32_t)dos[63] << 24);
    ok = off <= 4 * 1024 * 1024 && (uint64_t)off + 4 <= (uint64_t)st.st_size &&
         pread(fd, sig, 4, (off_t)off) == 4 && memcmp(sig, "PE\0\0", 4) == 0;
  } else {
    ok = 0;
  }
  close(fd);
  return ok;
}

static void probe_game_exe_locked(void) {
  if (g_game_exe_probed) return;
  g_game_exe_probed = 1;
  uint64_t cursor = 0;
  pid_t me = getpid();
  for (int i = 0; i < 4096; i++) {
    struct proc_regionwithpathinfo region;
    if (proc_pidinfo(me, PROC_PIDREGIONPATHINFO, cursor, &region, sizeof region) != sizeof region) break;
    uint64_t start = region.prp_prinfo.pri_address;
    uint64_t size = region.prp_prinfo.pri_size;
    if (!size || start > UINT64_MAX - size || start + size <= cursor) break;
    const char *file = region.prp_vip.vip_path;
    if (memchr(file, 0, sizeof region.prp_vip.vip_path) && file[0] == '/' && is_pe_exe(file)) {
      char resolved[PATH_MAX];
      if (realpath(file, resolved) && strlen(resolved) < sizeof g_game_exe) {
        snprintf(g_game_exe, sizeof g_game_exe, "%s", resolved);
        return;
      }
    }
    cursor = start + size;
  }
}

static void reload_config_if_needed(int force) {
  uint64_t now = mono_ns();
  if (!force && now - g_last_stat_ns < 2000000000ULL) return;

  os_unfair_lock_lock(&g_conf_lock);
  if (!force && now - g_last_stat_ns < 2000000000ULL) {
    os_unfair_lock_unlock(&g_conf_lock);
    return;
  }
  g_last_stat_ns = now;
  probe_game_exe_locked();

  if (!g_conf_path[0]) {
    const char *override = getenv("MGF_BGLIMIT_CONF");
    if (override && override[0] == '/') {
      snprintf(g_conf_path, sizeof g_conf_path, "%s", override);
    } else {
      const char *home = getenv("HOME");
      if (home && home[0] == '/') {
        snprintf(g_conf_path, sizeof g_conf_path,
                 "%s/Library/Application Support/MacGameFix/background-limit.conf", home);
      }
    }
  }
  if (!g_conf_path[0]) {
    atomic_store_explicit(&g_enabled, 0, memory_order_relaxed);
    os_unfair_lock_unlock(&g_conf_lock);
    return;
  }

  struct stat st;
  if (lstat(g_conf_path, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size > MGF_CONF_MAX_BYTES) {
    atomic_store_explicit(&g_enabled, 0, memory_order_relaxed);
    atomic_store_explicit(&g_excluded, 0, memory_order_relaxed);
    g_conf_loaded_once = 0;
    os_unfair_lock_unlock(&g_conf_lock);
    return;
  }
  if (g_conf_loaded_once &&
      st.st_mtimespec.tv_sec == g_conf_mtime_sec &&
      st.st_mtimespec.tv_nsec == g_conf_mtime_nsec) {
    os_unfair_lock_unlock(&g_conf_lock);
    return;
  }

  int fd = open(g_conf_path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
  if (fd < 0) {
    os_unfair_lock_unlock(&g_conf_lock);
    return;
  }
  struct stat fst;
  if (fstat(fd, &fst) != 0 || !S_ISREG(fst.st_mode) || fst.st_size > MGF_CONF_MAX_BYTES) {
    close(fd);
    os_unfair_lock_unlock(&g_conf_lock);
    return;
  }
  char *buf = malloc((size_t)fst.st_size + 1);
  if (!buf) {
    close(fd);
    os_unfair_lock_unlock(&g_conf_lock);
    return;
  }
  ssize_t nread = read(fd, buf, (size_t)fst.st_size);
  close(fd);
  if (nread < 0) {
    free(buf);
    os_unfair_lock_unlock(&g_conf_lock);
    return;
  }
  buf[nread] = '\0';

  int enabled = 0, fps = 10, ecores = 1, excluded = 0;
  const char *my_base = g_game_exe[0] ? basename_of(g_game_exe) : NULL;

  char *line = buf;
  while (line && *line) {
    char *nl = strchr(line, '\n');
    if (nl) *nl = '\0';
    size_t len = strlen(line);
    if (len > 0 && line[len - 1] == '\r') line[len - 1] = '\0';
    if (strncmp(line, "enabled=", 8) == 0) {
      enabled = atoi(line + 8) ? 1 : 0;
    } else if (strncmp(line, "fps=", 4) == 0) {
      int v = atoi(line + 4);
      if (v >= 1 && v <= 60) fps = v;
    } else if (strncmp(line, "ecores=", 7) == 0) {
      ecores = atoi(line + 7) ? 1 : 0;
    } else if (strncmp(line, "exclude=", 8) == 0 && !excluded && g_game_exe[0]) {
      const char *val = line + 8;
      if (val[0] == '/') {
        if (strcmp(val, g_game_exe) == 0) excluded = 1;
      } else if (val[0] && my_base && strcasecmp(val, my_base) == 0) {
        excluded = 1;
      }
    }
    line = nl ? nl + 1 : NULL;
  }
  free(buf);

  g_conf_mtime_sec = fst.st_mtimespec.tv_sec;
  g_conf_mtime_nsec = fst.st_mtimespec.tv_nsec;
  g_conf_loaded_once = 1;
  atomic_store_explicit(&g_enabled, enabled, memory_order_relaxed);
  atomic_store_explicit(&g_fps, fps, memory_order_relaxed);
  atomic_store_explicit(&g_ecores, ecores, memory_order_relaxed);
  atomic_store_explicit(&g_excluded, excluded, memory_order_relaxed);
  os_unfair_lock_unlock(&g_conf_lock);
}

static void on_did_resign_active(id self, SEL _cmd, id note) {
  (void)self; (void)_cmd; (void)note;
  atomic_store_explicit(&g_in_background, 1, memory_order_release);
  reload_config_if_needed(1);
  if (atomic_load_explicit(&g_enabled, memory_order_relaxed) &&
      !atomic_load_explicit(&g_excluded, memory_order_relaxed) &&
      atomic_load_explicit(&g_ecores, memory_order_relaxed)) {
    apply_qos(1);
  }
}

static void on_did_become_active(id self, SEL _cmd, id note) {
  (void)self; (void)_cmd; (void)note;
  atomic_store_explicit(&g_in_background, 0, memory_order_release);
  apply_qos(0);
}

static pthread_once_t g_notify_once = PTHREAD_ONCE_INIT;

static void register_app_notifications(void) {
  const char *force_bg = getenv("MGF_BGLIMIT_FORCE_BG");
  if (force_bg && force_bg[0] == '1') {
    atomic_store_explicit(&g_in_background, 1, memory_order_release);
  }
  reload_config_if_needed(1);

  Class nsObject = objc_getClass("NSObject");
  Class nsCenter = objc_getClass("NSNotificationCenter");
  Class nsString = objc_getClass("NSString");
  if (!nsObject || !nsCenter || !nsString) return;

  Class obsCls = objc_allocateClassPair(nsObject, "MGFBgLimitObserver", 0);
  if (!obsCls) return;
  SEL selResign = sel_registerName("mgfDidResignActive:");
  SEL selBecome = sel_registerName("mgfDidBecomeActive:");
  class_addMethod(obsCls, selResign, (IMP)on_did_resign_active, "v@:@");
  class_addMethod(obsCls, selBecome, (IMP)on_did_become_active, "v@:@");
  objc_registerClassPair(obsCls);

  id observer = ((id (*)(id, SEL))objc_msgSend)((id)obsCls, sel_registerName("new"));
  id center = ((id (*)(id, SEL))objc_msgSend)((id)nsCenter, sel_registerName("defaultCenter"));
  id resignName = ((id (*)(id, SEL, const char *))objc_msgSend)(
      (id)nsString, sel_registerName("stringWithUTF8String:"), "NSApplicationDidResignActiveNotification");
  id becomeName = ((id (*)(id, SEL, const char *))objc_msgSend)(
      (id)nsString, sel_registerName("stringWithUTF8String:"), "NSApplicationDidBecomeActiveNotification");

  SEL addSel = sel_registerName("addObserver:selector:name:object:");
  ((void (*)(id, SEL, id, SEL, id, id))objc_msgSend)(center, addSel, observer, selResign, resignName, nil);
  ((void (*)(id, SEL, id, SEL, id, id))objc_msgSend)(center, addSel, observer, selBecome, becomeName, nil);

  // Read NSApp via dlsym without ever instantiating NSApplication in headless processes.
  id *nsAppPtr = (id *)dlsym(RTLD_DEFAULT, "NSApp");
  if (nsAppPtr && *nsAppPtr) {
    BOOL active = ((BOOL (*)(id, SEL))objc_msgSend)(*nsAppPtr, sel_registerName("isActive"));
    if (!active) atomic_store_explicit(&g_in_background, 1, memory_order_release);
  }
}

static id mgf_nextDrawable(id self, SEL _cmd) {
  pthread_once(&g_notify_once, register_app_notifications);
  if (atomic_load_explicit(&g_in_background, memory_order_acquire)) {
    reload_config_if_needed(0);
    int enabled = atomic_load_explicit(&g_enabled, memory_order_relaxed);
    int excluded = atomic_load_explicit(&g_excluded, memory_order_relaxed);
    int fps = atomic_load_explicit(&g_fps, memory_order_relaxed);
    if (enabled && !excluded && fps >= 1 && fps <= 60) {
      apply_qos(atomic_load_explicit(&g_ecores, memory_order_relaxed) ? 1 : 0);
      uint64_t interval = 1000000000ULL / (uint64_t)fps;
      os_unfair_lock_lock(&g_pace_lock);
      uint64_t target = g_last_frame_ns + interval;
      uint64_t now = mono_ns();
      os_unfair_lock_unlock(&g_pace_lock);

      while (now < target &&
             atomic_load_explicit(&g_in_background, memory_order_acquire) &&
             atomic_load_explicit(&g_enabled, memory_order_relaxed)) {
        uint64_t rem = target - now;
        uint64_t slice = rem > 10000000ULL ? 10000000ULL : rem;
        struct timespec ts = {
          .tv_sec = (time_t)(slice / 1000000000ULL),
          .tv_nsec = (long)(slice % 1000000000ULL),
        };
        nanosleep(&ts, NULL);
        now = mono_ns();
      }
      os_unfair_lock_lock(&g_pace_lock);
      g_last_frame_ns = now;
      os_unfair_lock_unlock(&g_pace_lock);
    } else {
      apply_qos(0);
    }
  } else {
    apply_qos(0);
    os_unfair_lock_lock(&g_pace_lock);
    g_last_frame_ns = mono_ns();
    os_unfair_lock_unlock(&g_pace_lock);
  }
  return g_orig_nextDrawable(self, _cmd);
}

static void try_install_hooks(void) {
  if (atomic_load_explicit(&g_installed, memory_order_acquire)) return;
  Class metalLayer = objc_getClass("CAMetalLayer");
  if (!metalLayer) return;
  Method m = class_getInstanceMethod(metalLayer, sel_registerName("nextDrawable"));
  if (!m) return;
  if (atomic_exchange_explicit(&g_installed, 1, memory_order_acq_rel) != 0) return;

  g_orig_nextDrawable = (NextDrawableIMP)method_setImplementation(m, (IMP)mgf_nextDrawable);
}

static void on_image_added(const struct mach_header *mh, intptr_t slide) {
  (void)mh; (void)slide;
  if (!atomic_load_explicit(&g_installed, memory_order_acquire)) {
    try_install_hooks();
  }
}

__attribute__((constructor))
static void mgf_bglimit_init(void) {
  try_install_hooks();
  if (!atomic_load_explicit(&g_installed, memory_order_acquire)) {
    _dyld_register_func_for_add_image(on_image_added);
  }
}
