/* Required loose startup inputs are not covered by the original per-pack
 * copiedShippedDataToUserDataFolder flag. Preserve nonempty player files.
 * Do not repopulate optional/user-deletable lots, neighborhoods or caches. */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <strings.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>
#include "sims2_packs.h"
#include "zip_files.h"
#include "dircache.h"

void void_log(const char *fmt, ...);
enum { UD_PATH = 2048, UD_MAX_INPUT = 1024 * 1024 };

/* Preserve the spelling from MTP/imports, without following profile links. */
static int ud_child(const char *parent, const char *name, char out[UD_PATH])
{
    if (!*name || strchr(name, '/') || strchr(name, '\\') || !strcmp(name, ".") || !strcmp(name, "..")) return -1;
    if (snprintf(out, UD_PATH, "%s/%s", parent, name) >= UD_PATH) return -1;
    struct stat st;
    if (!lstat(out, &st)) return 1;
    if (errno != ENOENT) return -1;
    DIR *dir = opendir(parent);
    if (!dir) return errno == ENOENT ? 0 : -1;
    struct dirent *entry;
    int found = 0;
    while ((entry = readdir(dir))) {
        if (strcasecmp(entry->d_name, name)) continue;
        found = snprintf(out, UD_PATH, "%s/%s", parent, entry->d_name) < UD_PATH ? 1 : -1;
        break;
    }
    closedir(dir);
    return found;
}

static int ud_directory(const char *parent, const char *name, char out[UD_PATH], int create)
{
    int found = ud_child(parent, name, out);
    if (found < 0) return 0;
    struct stat st;
    if (found) return !lstat(out, &st) && S_ISDIR(st.st_mode);
    if (!create) return 1; /* Also constructs paths for ZIP-backed templates. */
    if (mkdir(out, 0775)) return 0;
    dircache_created(out, 1);
    return 1;
}

static int ud_destination(const char *data, const char *kind, char out[UD_PATH], int create)
{
    const char *parts[] = {"Documents", s2_is_castaway() ? "Electronic Arts" : "EA Games",
                           s2_profile_game_name(), kind};
    char parent[UD_PATH];
    if (snprintf(parent, sizeof parent, "%s", data) >= UD_PATH) return 0;
    struct stat st;
    if (lstat(parent, &st) || !S_ISDIR(st.st_mode)) return 0;
    for (unsigned i = 0; i < sizeof parts / sizeof parts[0]; ++i) {
        if (!ud_directory(parent, parts[i], out, create)) return 0;
        memcpy(parent, out, strlen(out) + 1);
    }
    return 1;
}

static unsigned char *ud_read(const char *path, size_t *length)
{
    FILE *file = fopen(path, "rb");
    const zm_entry *entry = !file && errno == ENOENT ? s2_zip_find(path) : NULL;
    struct stat st;
    if ((!file && !entry) || (file && (fstat(fileno(file), &st) || !S_ISREG(st.st_mode)))) {
        if (file) fclose(file);
        return NULL;
    }
    uint64_t size = entry ? entry->size : (uint64_t)st.st_size;
    if (!size || size > UD_MAX_INPUT) { if (file) fclose(file); return NULL; }
    unsigned char *bytes = malloc((size_t)size);
    int ok = bytes && (entry ? s2_zip_read(entry, bytes, (size_t)size, 0) == (long long)size :
                              fread(bytes, 1, (size_t)size, file) == size);
    if (file) fclose(file);
    if (!ok) { free(bytes); return NULL; }
    *length = (size_t)size;
    return bytes;
}

static int ud_still_empty(const char *path, const struct stat *before, int verify_direct)
{
    int fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (fd < 0) return 0;
    struct stat st;
    unsigned char byte;
    int empty = !fstat(fd, &st) && S_ISREG(st.st_mode) && !st.st_size &&
                st.st_dev == before->st_dev && st.st_ino == before->st_ino &&
                pread(fd, &byte, 1, 0) == 0;
    close(fd);
    if (!empty || !verify_direct) return empty;
#ifdef O_DIRECT
    /* Old sdcardfs can report size=0 AND EOF on ordinary reads of a nonempty
     * lower inode. The nf device matrix proved only O_DIRECT sees those bytes.
     * Never replace an existing apparent zero without this independent probe. */
    fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_DIRECT);
    if (fd < 0) return 0;
    void *block = NULL;
    ssize_t got = -1;
    if (!fstat(fd, &st) && S_ISREG(st.st_mode) && !st.st_size &&
        st.st_dev == before->st_dev && st.st_ino == before->st_ino &&
        !posix_memalign(&block, 4096, 4096)) {
        do { got = pread(fd, block, 4096, 0); } while (got < 0 && errno == EINTR);
    }
    free(block);
    close(fd);
    empty = got == 0;
    if (got > 0) void_log("[userdata] preserved nonempty input with stale zero metadata: %s (direct read %zd)", path, got);
#else
    empty = 0;
#endif
    return empty;
}

static int ud_replace_empty(const char *temp, const char *dest, const struct stat *before, int verify_direct)
{
    struct stat now;
    return !lstat(dest, &now) && S_ISREG(now.st_mode) && !now.st_size &&
           now.st_dev == before->st_dev && now.st_ino == before->st_ino &&
           ud_still_empty(dest, before, verify_direct) && !rename(temp, dest);
}

static int ud_publish_missing(const char *temp, const char *dest)
{
#ifdef SYS_renameat2
    if (!syscall(SYS_renameat2, AT_FDCWD, temp, AT_FDCWD, dest, 1 /* RENAME_NOREPLACE */)) return 1;
    if (errno != ENOSYS && errno != EINVAL && errno != EOPNOTSUPP) return 0;
#endif
    /* Android emulated storage can reject rename flags AND hard links. Reserve
     * the absent name exclusively, then atomically replace our empty inode.
     * A kill in between leaves zero bytes, repairable on the next launch. */
    int fd = open(dest, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0664);
    if (fd < 0) return 0;
    struct stat reservation;
    int ok = !fstat(fd, &reservation);
    if (close(fd)) ok = 0;
    return ok && ud_replace_empty(temp, dest, &reservation, 0);
}

/* A complete temporary file is published only after the source read succeeds.
 * Recheck an empty inode immediately before replacing it; a nonempty file is
 * never intentionally overwritten, including one filled since the first stat. */
static int ud_publish(const char *dest, const unsigned char *bytes, size_t length,
                      int existed, const struct stat *before)
{
    char temp[UD_PATH];
    if (snprintf(temp, sizeof temp, "%s.userdata-XXXXXX", dest) >= UD_PATH) return 0;
    int fd = mkstemp(temp);
    if (fd < 0) return 0;
    int ok = 1;
    for (size_t done = 0; done < length;) {
        ssize_t n = write(fd, bytes + done, length - done);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { ok = 0; break; }
        done += (size_t)n;
    }
    if (ok && (fchmod(fd, 0664) || fsync(fd))) ok = 0;
    if (close(fd)) ok = 0;
    if (ok) ok = existed ? ud_replace_empty(temp, dest, before, 1) : ud_publish_missing(temp, dest);
    unlink(temp);
    if (ok) { dircache_created(dest, 0); dircache_changed(dest); }
    return ok;
}

typedef struct {
    const char *data, *kind;
    char source[UD_PATH];
    unsigned restored;
} ud_scan;

static void ud_file(void *arg, const char *name, unsigned char type)
{
    ud_scan *scan = arg;
    if (type != DT_REG && type != DT_UNKNOWN) return;
    const char *ext = strrchr(name, '.');
    if (!ext || (strcasecmp(ext, ".txt") &&
        (strcmp(scan->kind, "Config") || (strcasecmp(ext, ".ini") && strcasecmp(ext, ".xml"))))) return;
    char dest_dir[UD_PATH], dest[UD_PATH], source[UD_PATH];
    if (!ud_destination(scan->data, scan->kind, dest_dir, 0)) return;
    int existed = ud_child(dest_dir, name, dest);
    struct stat before;
    if (existed < 0 || (existed && (lstat(dest, &before) || !S_ISREG(before.st_mode) || before.st_size))) return;
    if (ud_child(scan->source, name, source) < 0) return;
    size_t length = 0;
    unsigned char *bytes = ud_read(source, &length);
    if (!bytes) return;
    if (ud_destination(scan->data, scan->kind, dest_dir, 1) &&
        ud_publish(dest, bytes, length, existed, &before)) {
        ++scan->restored;
        void_log("[userdata] restored %s from %s (%zu bytes; was %s)",
                 dest, source, length, existed ? "empty" : "missing");
    } else void_log("[userdata] could not restore %s from %s: %s", dest, source, strerror(errno));
    free(bytes);
}

static unsigned ud_pack(const char *game, const char *data, const char *pack, const char *kind)
{
    char path[UD_PATH], next[UD_PATH];
    if (snprintf(path, sizeof path, "%s", game) >= UD_PATH) return 0;
    const char *parts[] = {pack, "TSData", "Res", "UserData", kind};
    for (unsigned i = *pack ? 0 : 1; i < sizeof parts / sizeof parts[0]; ++i) {
        if (!ud_directory(path, parts[i], next, 0)) return 0;
        memcpy(path, next, strlen(next) + 1);
    }
    ud_scan scan = {.data = data, .kind = kind};
    memcpy(scan.source, path, strlen(path) + 1);
    DIR *dir = opendir(path);
    if (dir) {
        struct dirent *entry;
        while ((entry = readdir(dir))) ud_file(&scan, entry->d_name, entry->d_type);
        closedir(dir);
    }
    /* A ZIP sidecar can contain only the compressed entries of this folder;
     * merge its physical children with the stored entries in the archive. */
    s2_zip_list(path, ud_file, &scan);
    return scan.restored;
}

int s2_userdata_restore(const char *game, const char *data)
{
    struct timespec start, end;
    clock_gettime(CLOCK_MONOTONIC, &start);
    /* Reverse shipping order: first readable nonempty template wins; disabled
     * optional packs must not supply a template. EP9 is mandatory. */
    static const char *const packs[] = {"EP9", "EP8", "SP8", "SP7", "EP7", "SP6", "EP6",
        "SP5", "SP4", "EP5", "EP4", "SP2", "SP1", "EP3", "EP2", "EP1", "Base"};
    const char *kinds[] = {"Cameras", "Config"};
    unsigned restored = 0;
    for (unsigned k = 0; k < sizeof kinds / sizeof kinds[0]; ++k) {
        if (s2_is_castaway()) restored += ud_pack(game, data, "", kinds[k]);
        else for (unsigned p = 0; p < sizeof packs / sizeof packs[0]; ++p)
            if (pack_enabled(packs[p])) restored += ud_pack(game, data, packs[p], kinds[k]);
    }
    clock_gettime(CLOCK_MONOTONIC, &end);
    double ms = (end.tv_sec - start.tv_sec) * 1000.0 + (end.tv_nsec - start.tv_nsec) / 1000000.0;
    void_log("[userdata] startup templates: %u restored in %.1f ms", restored, ms);
    return (int)restored;
}

#ifndef S2_USERDATA_FIXTURE
#include "host.h"

/* Observe the original text source, including includes, only while the camera
 * loader runs. Keep bounded evidence for an otherwise opaque NULL getter. */
static unsigned camera_depth, camera_read_count;
static struct { char path[UD_PATH]; long long size; unsigned opened; } camera_reads[64];
static uint32_t camera_reported;
static char camera_bad_optional[UD_PATH];
static int camera_decline_optional;

static int camera_paths_equal(const char *a, const char *b)
{
    do {
        unsigned char x = (unsigned char)*a++, y = (unsigned char)*b++;
        if (x == '\\') x = '/';
        if (y == '\\') y = '/';
        if (x >= 'A' && x <= 'Z') x += 'a' - 'A';
        if (y >= 'A' && y <= 'Z') y += 'a' - 'A';
        if (x != y) return 0;
        if (!x) return 1;
    } while (1);
}

static void camera_parser_error(uint32_t continuation)
{
    if (!camera_depth || !camera_read_count) {
        void_log("[userdata] parser error caught; original continuation %08X", continuation);
        return;
    }
    const char *path = camera_reads[camera_read_count - 1].path;
    void_log("[camera] parser error in %s size=%lld; original continuation %08X",
             path, camera_reads[camera_read_count - 1].size, continuation);
    const char *name = path;
    for (const char *p = path; *p; ++p) if (*p == '/' || *p == '\\') name = p + 1;
    if (!strcasecmp(name, "userCameras.txt"))
        memcpy(camera_bad_optional, path, strlen(path) + 1);
}

static void camera_source(void (*lifted)(void))
{
    unsigned record = 64;
    int decline = 0;
    if (camera_depth && void_vm_readable(g_esp + 4, 4)) {
        uint32_t path = MEM32(g_esp + 4);
        char text[UD_PATH];
        size_t n = 0;
        while (n + 1 < sizeof text && void_vm_readable(path + n, 1)) {
            text[n] = (char)MEM8(path + n);
            if (!text[n]) break;
            ++n;
        }
        if (n && n + 1 < sizeof text && void_vm_readable(path + n, 1) && !MEM8(path + n)) {
            decline = camera_decline_optional && camera_paths_equal(text, camera_bad_optional);
            if (camera_read_count < 64) {
                record = camera_read_count++;
                memcpy(camera_reads[record].path, text, n + 1);
                char *host = void_path_to_host(text);
                struct stat st;
                camera_reads[record].size = host && (!stat(host, &st) || !s2_zip_stat(host, &st)) ?
                                            (long long)st.st_size : -1;
                free(host);
            }
        }
    }
    if (decline) {
        /* Ask the ORIGINAL source routine to fail naturally: a regular text
         * file cannot contain a child path. This preserves its thiscall/ret
         * handling in both engines, including CS computed returns. Only this
         * rejected OPTIONAL include is unavailable for the current retry. */
        void_log("[camera] recovery excludes rejected optional input, file preserved: %s", camera_bad_optional);
        char blocked_path[UD_PATH + 32];
        snprintf(blocked_path, sizeof blocked_path, "%s/.s2-invalid-optional", camera_bad_optional);
        uint32_t blocked = void_gstrdup(blocked_path);
        if (blocked) MEM32(g_esp + 4) = blocked;
        lifted();
        if (blocked) void_gfree(blocked);
    } else lifted();
    if (record < 64) {
        camera_reads[record].opened = g_eax & 255u;
        void_log("[camera] source %s size=%lld opened=%u", camera_reads[record].path,
                 camera_reads[record].size, camera_reads[record].opened);
    }
}

static int camera_empty(uint32_t manager)
{
    return manager && void_vm_readable(manager, 0x20) &&
           MEM32(manager + 0x10) == MEM32(manager + 0x14);
}

static void camera_report(uint32_t manager)
{
    if (camera_reported == manager) return;
    camera_reported = manager;
    void_log("[camera] no controllers: manager=%08X begin=%08X end=%08X selected=%d; %u source opens recorded",
             manager, MEM32(manager + 0x10), MEM32(manager + 0x14),
             (int32_t)MEM32(manager + 0x1C), camera_read_count);
    for (unsigned i = 0; i < camera_read_count; ++i)
        void_log("[camera] no controllers: %s size=%lld opened=%u", camera_reads[i].path,
                 camera_reads[i].size, camera_reads[i].opened);
    char folder[UD_PATH], master[UD_PATH];
    struct stat st;
    if (ud_destination(void_data_dir(), "Cameras", folder, 0) && ud_child(folder, "cameras.txt", master) >= 0)
        void_log("[camera] no controllers: profile master %s size=%lld", master,
                 !stat(master, &st) ? (long long)st.st_size : -1LL);
}

static void camera_load(void (*lifted)(void))
{
    uint32_t manager = g_ecx;
    void_regs entry;
    void_regs_save(&entry);
    uint32_t stack[2] = {0, 0};
    int readable = void_vm_readable(g_esp, sizeof stack);
    if (readable) { stack[0] = MEM32(g_esp); stack[1] = MEM32(g_esp + 4); }
    if (!camera_depth) {
        camera_read_count = 0; camera_reported = 0;
        camera_bad_optional[0] = 0; camera_decline_optional = 0;
    }
    ++camera_depth;
    lifted();
    --camera_depth;
    if (!camera_empty(manager)) return;
    camera_report(manager);
    /* A retry is valid HERE: the caller still owns its path string and this
     * manager has no controllers to duplicate. Do not revive a torn-down scene
     * from Paint or pretend a NULL controller is a successful frame. */
    int restored = s2_userdata_restore(void_root_dir(), void_data_dir());
    if (readable && (restored || *camera_bad_optional)) {
        void_log("[camera] retry original loader: manager=%08X restored=%d exclude_rejected_optional=%d",
                 manager, restored, !!*camera_bad_optional);
        void_regs_load(&entry);
        MEM32(g_esp) = stack[0]; MEM32(g_esp + 4) = stack[1];
        camera_decline_optional = !!*camera_bad_optional;
        ++camera_depth;
        lifted();
        --camera_depth;
        camera_decline_optional = 0;
        camera_reported = 0;
        if (camera_empty(manager)) camera_report(manager);
    }
}

/* EP9's emitted cFileParser::Parse body has no EH landing pad although its
 * original frame catches parser errors and continues at A0B0DE01. Without
 * an owner, an optional malformed userCameras.txt aborts the process. Reuse
 * the original catch funclet, cleanup and continuation; never edit that file.
 * Castaway's 0105F990 already emits RECOMP_EH_ENTER and needs no wrapper. */
void sub_A0B0DD40_lifted(void);
void sub_A0B0DE01(void);
void sub_A0B0DD40(void)
{
    recomp_ehframe_t owner;
    owner.entry_esp = g_esp;
    recomp_eh_push(&owner);
    if (_setjmp(owner.jb)) {
        if (owner.resume != 0xA0B0DE01u)
            void_lift_trap(owner.resume, "unexpected command parser catch continuation");
        camera_parser_error(owner.resume);
        sub_A0B0DE01();
    } else sub_A0B0DD40_lifted();
    recomp_eh_pop(&owner);
}

void sub_A08248A3_lifted(void);
void sub_A08248A3(void)
{
    s2_userdata_restore(void_root_dir(), void_data_dir());
    sub_A08248A3_lifted();
}

void sub_A0CC3940_lifted(void);
void sub_A0CC3940(void) { camera_load(sub_A0CC3940_lifted); }
void sub_A0B035E0_lifted(void);
void sub_A0B035E0(void) { camera_source(sub_A0B035E0_lifted); }
void sub_A0CC2E80_lifted(void);
void sub_A0CC2E80(void)
{
    if (camera_empty(g_ecx)) camera_report(g_ecx);
    sub_A0CC2E80_lifted();
}

#ifdef VOID_HAS_CASTAWAY
void sub_00CFF4DA_lifted(void);
void sub_00CFF4DA(void)
{
    s2_userdata_restore(void_root_dir(), void_data_dir());
    sub_00CFF4DA_lifted();
}
void sub_01053B20_lifted(void);
void sub_01053B20(void) { camera_load(sub_01053B20_lifted); }
void sub_00CB2E80_lifted(void);
void sub_00CB2E80(void) { camera_source(sub_00CB2E80_lifted); }
void sub_0105FA18_lifted(void);
void sub_0105FA18(void)
{
    sub_0105FA18_lifted();
    camera_parser_error(g_eax);
}
void sub_010538A0_lifted(void);
void sub_010538A0(void)
{
    if (camera_empty(g_ecx)) camera_report(g_ecx);
    sub_010538A0_lifted();
}
#endif
#endif
