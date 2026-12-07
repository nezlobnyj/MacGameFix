// Lightweight universal (x86_64 + arm64) NotProton-compatible plugin host for
// standalone CrossOver bottles. Exports `np_plugin_api_get(NP_PLUGIN_API_VERSION)`
// and dynamically loads colon-separated plugin dylibs listed in `MGF_PLUGINS`.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

#include "../notproton-plugins/notproton_plugin.h"

#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define MAX_WATCHERS 64

struct image_watcher {
    char name[128];
    char path_contains[256];
    np_image_fn fn;
    bool fired;
};

static pthread_mutex_t host_lock = PTHREAD_MUTEX_INITIALIZER;
static struct image_watcher watchers[MAX_WATCHERS];
static int watcher_count = 0;
static bool dyld_registered = false;
static FILE *log_fp = NULL;
static bool log_opened = false;

static void open_log_locked(void) {
    if (log_opened) return;
    log_opened = true;
    const char *path = getenv("MGF_PLUGIN_LOG");
    char fallback[PATH_MAX];
    if (!path || !*path) {
        const char *home = getenv("HOME");
        if (!home || !*home) return;
        snprintf(fallback, sizeof(fallback),
                 "%s/Library/Application Support/MacGameFix/crossover-plugins.log", home);
        path = fallback;
    }
    log_fp = fopen(path, "a");
    if (log_fp) setvbuf(log_fp, NULL, _IOLBF, 0);
}

static void host_log(const char *tag, const char *fmt, ...) {
    pthread_mutex_lock(&host_lock);
    open_log_locked();
    if (log_fp) {
        time_t now = time(NULL);
        struct tm tm_now;
        localtime_r(&now, &tm_now);
        char ts[32];
        strftime(ts, sizeof(ts), "%Y-%m-%d %H:%M:%S", &tm_now);
        fprintf(log_fp, "%s [%d] [%s] ", ts, (int)getpid(), tag ? tag : "host");
        va_list ap;
        va_start(ap, fmt);
        vfprintf(log_fp, fmt, ap);
        va_end(ap);
        fputc('\n', log_fp);
    }
    pthread_mutex_unlock(&host_lock);
}

static const char *image_basename(const char *path) {
    if (!path) return "";
    const char *slash = strrchr(path, '/');
    return slash ? slash + 1 : path;
}

static bool watcher_matches(const struct image_watcher *w, const char *path) {
    if (!path || !*path) return false;
    if (w->name[0] && strcmp(image_basename(path), w->name) != 0) return false;
    if (w->path_contains[0] && !strstr(path, w->path_contains)) return false;
    return true;
}

static const char *path_for_header(const struct mach_header_64 *mh) {
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        if ((const struct mach_header_64 *)_dyld_get_image_header(i) == mh) {
            return _dyld_get_image_name(i);
        }
    }
    return NULL;
}

static void on_dyld_image_added(const struct mach_header *mh_raw, intptr_t slide) {
    if (!mh_raw || mh_raw->magic != MH_MAGIC_64) return;
    const struct mach_header_64 *mh = (const struct mach_header_64 *)mh_raw;
    const char *path = path_for_header(mh);
    if (!path) return;

    np_image_fn to_call[MAX_WATCHERS];
    int n_call = 0;

    pthread_mutex_lock(&host_lock);
    for (int i = 0; i < watcher_count; i++) {
        if (!watchers[i].fired && watcher_matches(&watchers[i], path)) {
            watchers[i].fired = true;
            to_call[n_call++] = watchers[i].fn;
        }
    }
    pthread_mutex_unlock(&host_lock);

    for (int i = 0; i < n_call; i++) {
        to_call[i](mh, slide, path);
    }
}

static int host_on_first_image(const char *name, const char *path_contains, np_image_fn fn) {
    if (!fn) return 0;

    // Check already-loaded images first so plugins loaded after an image still arm.
    uint32_t count = _dyld_image_count();
    struct image_watcher tmp;
    memset(&tmp, 0, sizeof(tmp));
    if (name) strlcpy(tmp.name, name, sizeof(tmp.name));
    if (path_contains) strlcpy(tmp.path_contains, path_contains, sizeof(tmp.path_contains));
    tmp.fn = fn;

    for (uint32_t i = 0; i < count; i++) {
        const char *path = _dyld_get_image_name(i);
        const struct mach_header *mh_raw = _dyld_get_image_header(i);
        if (mh_raw && mh_raw->magic == MH_MAGIC_64 && watcher_matches(&tmp, path)) {
            fn((const struct mach_header_64 *)mh_raw, _dyld_get_image_vmaddr_slide(i), path);
            return 1;
        }
    }

    pthread_mutex_lock(&host_lock);
    if (watcher_count >= MAX_WATCHERS) {
        pthread_mutex_unlock(&host_lock);
        return 0;
    }
    watchers[watcher_count++] = tmp;
    bool need_reg = !dyld_registered;
    if (need_reg) dyld_registered = true;
    pthread_mutex_unlock(&host_lock);

    if (need_reg) {
        _dyld_register_func_for_add_image(on_dyld_image_added);
    }
    return 1;
}

static bool find_symtab(const struct mach_header_64 *mh, intptr_t slide,
                        const struct nlist_64 **out_syms, uint32_t *out_nsyms,
                        const char **out_strtab, uint32_t *out_strsize) {
    if (!mh || mh->magic != MH_MAGIC_64) return false;
    const struct segment_command_64 *linkedit = NULL;
    const struct symtab_command *symtab = NULL;
    const uint8_t *cmd = (const uint8_t *)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cmd;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, SEG_LINKEDIT) == 0) linkedit = seg;
        } else if (lc->cmd == LC_SYMTAB) {
            symtab = (const struct symtab_command *)lc;
        }
        cmd += lc->cmdsize;
    }
    if (!linkedit || !symtab) return false;
    uintptr_t linkedit_base = (uintptr_t)slide + (uintptr_t)linkedit->vmaddr - (uintptr_t)linkedit->fileoff;
    *out_syms = (const struct nlist_64 *)(linkedit_base + symtab->symoff);
    *out_nsyms = symtab->nsyms;
    *out_strtab = (const char *)(linkedit_base + symtab->stroff);
    *out_strsize = symtab->strsize;
    return true;
}

static uintptr_t host_symbol(const struct mach_header_64 *mh, intptr_t slide, const char *name) {
    if (!name || !*name) return 0;
    const struct nlist_64 *syms = NULL;
    uint32_t nsyms = 0, strsize = 0;
    const char *strtab = NULL;
    if (!find_symtab(mh, slide, &syms, &nsyms, &strtab, &strsize)) return 0;

    for (uint32_t i = 0; i < nsyms; i++) {
        if ((syms[i].n_type & N_STAB) != 0) continue;
        if ((syms[i].n_type & N_TYPE) != N_SECT) continue;
        uint32_t off = syms[i].n_un.n_strx;
        if (off >= strsize) continue;
        if (strcmp(strtab + off, name) == 0) {
            return (uintptr_t)syms[i].n_value + (uintptr_t)slide;
        }
    }
    return 0;
}

static const char *host_symbol_name(const struct mach_header_64 *mh, intptr_t slide, uintptr_t addr) {
    if (!addr) return NULL;
    const struct nlist_64 *syms = NULL;
    uint32_t nsyms = 0, strsize = 0;
    const char *strtab = NULL;
    if (!find_symtab(mh, slide, &syms, &nsyms, &strtab, &strsize)) return NULL;

    uintptr_t target = addr - (uintptr_t)slide;
    for (uint32_t i = 0; i < nsyms; i++) {
        if ((syms[i].n_type & N_STAB) != 0) continue;
        if ((syms[i].n_type & N_TYPE) != N_SECT) continue;
        if ((uintptr_t)syms[i].n_value == target) {
            uint32_t off = syms[i].n_un.n_strx;
            if (off < strsize) return strtab + off;
        }
    }
    return NULL;
}

static int host_count_pointers(const struct mach_header_64 *mh, intptr_t slide,
                               uintptr_t value, uintptr_t **first) {
    if (!mh || mh->magic != MH_MAGIC_64 || !value) return 0;
    int found = 0;
    if (first) *first = NULL;

    const uint8_t *cmd = (const uint8_t *)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cmd;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strncmp(seg->segname, "__DATA", 6) == 0) {
                const struct section_64 *sec = (const struct section_64 *)(seg + 1);
                for (uint32_t j = 0; j < seg->nsects; j++) {
                    if (sec[j].size < sizeof(uintptr_t)) continue;
                    uintptr_t start = (uintptr_t)sec[j].addr + (uintptr_t)slide;
                    size_t count = (size_t)(sec[j].size / sizeof(uintptr_t));
                    uintptr_t *p = (uintptr_t *)start;
                    for (size_t k = 0; k < count; k++) {
                        if (p[k] == value) {
                            if (found == 0 && first) *first = &p[k];
                            found++;
                        }
                    }
                }
            }
        }
        cmd += lc->cmdsize;
    }
    return found;
}

static int host_swap_pointer(uintptr_t *slot, uintptr_t expect, uintptr_t value) {
    if (!slot) return 0;
    uintptr_t page_size = (uintptr_t)getpagesize();
    uintptr_t page = (uintptr_t)slot & ~(page_size - 1);

    vm_prot_t orig_prot = VM_PROT_READ | VM_PROT_WRITE;
    mach_vm_address_t region_addr = (mach_vm_address_t)page;
    mach_vm_size_t region_size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t info_count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t obj_name = MACH_PORT_NULL;
    if (mach_vm_region(mach_task_self(), &region_addr, &region_size,
                       VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info,
                       &info_count, &obj_name) == KERN_SUCCESS) {
        orig_prot = info.protection;
        if (obj_name != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), obj_name);
    }

    kern_return_t kr = mach_vm_protect(mach_task_self(), (mach_vm_address_t)page,
                                       (mach_vm_size_t)page_size, FALSE,
                                       VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) {
        kr = mach_vm_protect(mach_task_self(), (mach_vm_address_t)page,
                             (mach_vm_size_t)page_size, FALSE,
                             VM_PROT_READ | VM_PROT_WRITE);
        if (kr != KERN_SUCCESS) return 0;
    }

    uintptr_t expected = expect;
    bool swapped = __atomic_compare_exchange_n(slot, &expected, value, false,
                                               __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
    if (!(orig_prot & VM_PROT_WRITE)) {
        mach_vm_protect(mach_task_self(), (mach_vm_address_t)page,
                        (mach_vm_size_t)page_size, FALSE, orig_prot);
    }
    return swapped ? 1 : 0;
}

static int host_bundle_short_version(const char *image_path, char *out, size_t len) {
    if (!image_path || !out || len == 0) return 0;
    out[0] = '\0';

    const char *slash = strrchr(image_path, '/');
    if (!slash) return 0;
    size_t dir_len = (size_t)(slash - image_path);
    char plist_path[PATH_MAX];
    if (dir_len + 24 >= sizeof(plist_path)) return 0;
    memcpy(plist_path, image_path, dir_len);
    strcpy(plist_path + dir_len, "/Resources/Info.plist");

    FILE *f = fopen(plist_path, "rb");
    if (!f) {
        strcpy(plist_path + dir_len, "/Info.plist");
        f = fopen(plist_path, "rb");
        if (!f) return 0;
    }
    if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return 0; }
    long sz = ftell(f);
    if (sz <= 0 || sz > 262144 || fseek(f, 0, SEEK_SET) != 0) { fclose(f); return 0; }
    uint8_t *buf = (uint8_t *)malloc((size_t)sz);
    if (!buf) { fclose(f); return 0; }
    size_t n = fread(buf, 1, (size_t)sz, f);
    fclose(f);
    if (n != (size_t)sz) { free(buf); return 0; }

    CFDataRef data = CFDataCreateWithBytesNoCopy(kCFAllocatorDefault, buf, (CFIndex)n, kCFAllocatorNull);
    if (!data) { free(buf); return 0; }
    CFPropertyListRef plist = CFPropertyListCreateWithData(kCFAllocatorDefault, data, kCFPropertyListImmutable, NULL, NULL);
    CFRelease(data);
    free(buf);
    if (!plist || CFGetTypeID(plist) != CFDictionaryGetTypeID()) {
        if (plist) CFRelease(plist);
        return 0;
    }
    CFStringRef ver = (CFStringRef)CFDictionaryGetValue((CFDictionaryRef)plist, CFSTR("CFBundleShortVersionString"));
    int ok = 0;
    if (ver && CFGetTypeID(ver) == CFStringGetTypeID()) {
        ok = CFStringGetCString(ver, out, (CFIndex)len, kCFStringEncodingUTF8) ? 1 : 0;
    }
    CFRelease(plist);
    return ok;
}

static int host_patch_noop(const char *tag, const char *patches) {
    (void)tag; (void)patches;
    return 0;
}

static int host_redirect_noop(const struct mach_header_64 *mh, intptr_t slide,
                              const char *symbol, uintptr_t replacement, uintptr_t *original) {
    (void)mh; (void)slide; (void)symbol; (void)replacement; (void)original;
    return 0;
}

static const struct np_plugin_api g_api = {
    .version = NP_PLUGIN_API_VERSION,
    .log = host_log,
    .on_first_image = host_on_first_image,
    .symbol = host_symbol,
    .symbol_name = host_symbol_name,
    .count_pointers = host_count_pointers,
    .swap_pointer = host_swap_pointer,
    .bundle_short_version = host_bundle_short_version,
    .patch = host_patch_noop,
    .redirect = host_redirect_noop,
};

__attribute__((visibility("default")))
const struct np_plugin_api *np_plugin_api_get(unsigned version) {
    if (version != NP_PLUGIN_API_VERSION) return NULL;
    return &g_api;
}

__attribute__((constructor))
static void mgf_plugin_host_init(void) {
    const char *list = getenv("MGF_PLUGINS");
    if (!list || !*list) return;

    char *copy = strdup(list);
    if (!copy) return;

    char *cursor = copy;
    char *tok = NULL;
    while ((tok = strsep(&cursor, ":")) != NULL) {
        if (!*tok) continue;
        void *handle = dlopen(tok, RTLD_NOW | RTLD_GLOBAL);
        if (!handle) {
            host_log("plugin-host", "failed to load %s: %s", tok, dlerror());
        } else {
            host_log("plugin-host", "loaded %s", image_basename(tok));
        }
    }
    free(copy);
}
