/* See ios_game_import.h. The engine mounts a stored ZIP through a ZMI1 index of (offset, size)
 * records, so this module reads the rip's central directory itself (including ZIP64 offsets above
 * 4 GiB, which a 10+ GiB game archive needs), rewrites the paths relative to the Legacy game root,
 * and materialises the deflated entries by appending them to the same file. */
#define _FILE_OFFSET_BITS 64
#include "ios_game_import.h"

#include <ctype.h>
#include <errno.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <unistd.h>
#include <zlib.h>

#define PK_LOCAL   0x04034b50u
#define PK_CENTRAL 0x02014b50u
#define PK_EOCD    0x06054b50u
#define PK_EOCD64  0x06064b50u
#define PK_LOC64   0x07064b50u

#define NAME_MAX_LEN 800
#define MAX_CANDIDATES 64
#define PACKS "Base,EP1,EP2,EP3,EP4,EP5,EP6,EP7,EP8,EP9,SP1,SP2,SP4,SP5,SP6,SP7,SP8"

static const char *const kPacks[] = {
    "Base", "EP1", "EP2", "EP3", "EP4", "EP5", "EP6", "EP7", "EP8", "EP9",
    "SP1", "SP2", "SP4", "SP5", "SP6", "SP7", "SP8"
};
enum { PACK_COUNT = sizeof kPacks / sizeof kPacks[0], BASE_INDEX = 0, EP9_INDEX = 9 };

typedef struct {
    char *path;         /* archive path, '/' separated, original case */
    char *rel;          /* path relative to the game root (included entries only) */
    uint64_t src_off;   /* data offset inside the archive as imported */
    uint64_t store_off; /* data offset the index points at (src_off or the appended copy) */
    uint64_t usize;
    uint64_t csize;
    uint32_t crc;
    uint16_t method;
    uint16_t flags;
    uint8_t included;
} imp_entry;

typedef struct {
    imp_entry *v;
    uint32_t count;
} imp_entries;

static uint16_t rd16(const unsigned char *p) { return (uint16_t)(p[0] | (p[1] << 8)); }

static uint32_t rd32(const unsigned char *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t rd64(const unsigned char *p)
{
    return (uint64_t)rd32(p) | ((uint64_t)rd32(p + 4) << 32);
}

static int key_char(int c) { return c == '\\' ? '/' : (c >= 'A' && c <= 'Z' ? c + ('a' - 'A') : c); }

static int eq_nocase(const char *a, size_t alen, const char *b)
{
    size_t n = strlen(b);
    if (alen != n) return 0;
    for (size_t i = 0; i < n; ++i)
        if (key_char((unsigned char)a[i]) != key_char((unsigned char)b[i])) return 0;
    return 1;
}

static void set_err(char *err, size_t len, const char *fmt, ...)
{
    if (!err || !len) return;
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(err, len, fmt, ap);
    va_end(ap);
}

/* ---------------------------------------------------------------- index reading */

typedef struct {
    uint64_t cd_off, cd_size, count;
} zip_index;

static int find_eocd(FILE *f, uint64_t size, zip_index *out, char *err, size_t err_len)
{
    unsigned char tail[66000];
    if (size < 22) { set_err(err, err_len, "file is smaller than a ZIP end record"); return S2_IMPORT_ERR_NOT_ZIP; }
    uint64_t want = size < sizeof tail ? size : sizeof tail;
    if (fseeko(f, (off_t)(size - want), SEEK_SET) != 0) { set_err(err, err_len, "seek failed"); return S2_IMPORT_ERR_IO; }
    if (fread(tail, 1, (size_t)want, f) != (size_t)want) { set_err(err, err_len, "read failed"); return S2_IMPORT_ERR_IO; }

    long at = -1;
    for (long i = (long)want - 22; i >= 0; --i) {
        if (rd32(tail + i) != PK_EOCD) continue;
        if ((uint64_t)i + 22 + rd16(tail + i + 20) <= want) { at = i; break; }
    }
    if (at < 0) { set_err(err, err_len, "no ZIP end-of-central-directory record"); return S2_IMPORT_ERR_NOT_ZIP; }

    const unsigned char *e = tail + at;
    uint16_t disk = rd16(e + 4), cd_disk = rd16(e + 6);
    uint64_t count = rd16(e + 10), cd_size = rd32(e + 12), cd_off = rd32(e + 16);
    uint64_t eocd_global = size - want + (uint64_t)at;

    if (count == 0xFFFFu || cd_size == 0xFFFFFFFFu || cd_off == 0xFFFFFFFFu) {
        if (eocd_global < 20) { set_err(err, err_len, "missing ZIP64 locator"); return S2_IMPORT_ERR_ZIP64; }
        unsigned char loc[20], rec[56];
        if (fseeko(f, (off_t)(eocd_global - 20), SEEK_SET) != 0 || fread(loc, 1, sizeof loc, f) != sizeof loc) {
            set_err(err, err_len, "read failed");
            return S2_IMPORT_ERR_IO;
        }
        if (rd32(loc) != PK_LOC64) { set_err(err, err_len, "missing ZIP64 locator"); return S2_IMPORT_ERR_ZIP64; }
        uint64_t eocd64 = rd64(loc + 8);
        if (rd32(loc + 16) > 1) { set_err(err, err_len, "multi-disk archive"); return S2_IMPORT_ERR_MULTIDISK; }
        if (fseeko(f, (off_t)eocd64, SEEK_SET) != 0 || fread(rec, 1, sizeof rec, f) != sizeof rec) {
            set_err(err, err_len, "read failed");
            return S2_IMPORT_ERR_IO;
        }
        if (rd32(rec) != PK_EOCD64) { set_err(err, err_len, "bad ZIP64 end record"); return S2_IMPORT_ERR_ZIP64; }
        count = rd64(rec + 32);
        cd_size = rd64(rec + 40);
        cd_off = rd64(rec + 48);
        disk = cd_disk = 0;
    }
    if (disk != 0 || cd_disk != 0) { set_err(err, err_len, "multi-disk archive"); return S2_IMPORT_ERR_MULTIDISK; }
    if (cd_off > size || cd_size > size - cd_off) { set_err(err, err_len, "central directory out of bounds"); return S2_IMPORT_ERR_NOT_ZIP; }
    if (count == 0) { set_err(err, err_len, "archive has no files"); return S2_IMPORT_ERR_EMPTY; }
    out->cd_off = cd_off;
    out->cd_size = cd_size;
    out->count = count;
    return S2_IMPORT_OK;
}

/* Applies the 0x0001 extra field for the values the 32-bit header marks as 0xFFFFFFFF. */
static void zip64_extra(const unsigned char *extra, size_t extra_len, uint64_t *usize, uint64_t *csize,
                        uint64_t *lh_off, uint32_t *disk)
{
    size_t at = 0;
    while (at + 4 <= extra_len) {
        uint16_t id = rd16(extra + at), len = rd16(extra + at + 2);
        const unsigned char *body = extra + at + 4;
        if (at + 4 + len > extra_len) return;
        if (id == 0x0001) {
            size_t p = 0;
            if (*usize == 0xFFFFFFFFu && p + 8 <= len) { *usize = rd64(body + p); p += 8; }
            if (*csize == 0xFFFFFFFFu && p + 8 <= len) { *csize = rd64(body + p); p += 8; }
            if (*lh_off == 0xFFFFFFFFu && p + 8 <= len) { *lh_off = rd64(body + p); p += 8; }
            if (*disk == 0xFFFFu && p + 4 <= len) *disk = rd32(body + p);
            return;
        }
        at += 4u + len;
    }
}

static uint64_t read_local_data_off(FILE *f, uint64_t lh_off, uint64_t size, int *ok)
{
    unsigned char h[30];
    *ok = 0;
    if (lh_off > size || size - lh_off < sizeof h) return 0;
    if (fseeko(f, (off_t)lh_off, SEEK_SET) != 0) return 0;
    if (fread(h, 1, sizeof h, f) != sizeof h) return 0;
    if (rd32(h) != PK_LOCAL) return 0;
    uint64_t off = lh_off + 30 + rd16(h + 26) + rd16(h + 28);
    if (off > size) return 0;
    *ok = 1;
    return off;
}

/* Copies the name into a fresh buffer with '/' separators; NULL for entries to ignore outright. */
static char *clean_name(const char *raw, size_t len)
{
    if (!len || len > NAME_MAX_LEN) return NULL;
    char *out = (char *)malloc(len + 1);
    if (!out) return NULL;
    for (size_t i = 0; i < len; ++i) out[i] = raw[i] == '\\' ? '/' : raw[i];
    out[len] = 0;
    size_t n = len;
    while (n && out[n - 1] == '/') out[--n] = 0;      /* directory entry */
    if (!n || out[0] == '/') { free(out); return NULL; }
    for (size_t i = 0; i < n;) {                      /* traversal and macOS metadata */
        if (i + 1 < n && out[i] == '.' && out[i + 1] == '.' && (i + 2 == n || out[i + 2] == '/')) {
            free(out);
            return NULL;
        }
        if (i + 8 <= n && !strncasecmp(out + i, "__MACOSX", 8) && (i + 8 == n || out[i + 8] == '/')) {
            free(out);
            return NULL;
        }
        while (i < n && out[i] != '/') ++i;
        if (i < n) ++i;
    }
    return out;
}

static int load_entries(FILE *f, const zip_index *index, uint64_t size, imp_entries *out,
                        char *err, size_t err_len)
{
    if (index->cd_size > (uint64_t)256 * 1024 * 1024) {
        set_err(err, err_len, "central directory is too large");
        return S2_IMPORT_ERR_NOT_ZIP;
    }
    unsigned char *cd = (unsigned char *)malloc((size_t)index->cd_size);
    if (!cd) { set_err(err, err_len, "out of memory"); return S2_IMPORT_ERR_IO; }
    if (fseeko(f, (off_t)index->cd_off, SEEK_SET) != 0 || fread(cd, 1, (size_t)index->cd_size, f) != index->cd_size) {
        free(cd);
        set_err(err, err_len, "cannot read the central directory");
        return S2_IMPORT_ERR_IO;
    }

    out->v = (imp_entry *)calloc(index->count ? (size_t)index->count : 1, sizeof(imp_entry));
    if (!out->v) { free(cd); set_err(err, err_len, "out of memory"); return S2_IMPORT_ERR_IO; }
    out->count = 0;

    size_t at = 0;
    int rc = S2_IMPORT_OK;
    for (uint64_t i = 0; i < index->count; ++i) {
        if (at + 46 > index->cd_size || rd32(cd + at) != PK_CENTRAL) {
            set_err(err, err_len, "corrupt central directory");
            rc = S2_IMPORT_ERR_NOT_ZIP;
            break;
        }
        const unsigned char *h = cd + at;
        uint16_t flags = rd16(h + 8), method = rd16(h + 10);
        uint32_t crc = rd32(h + 16), disk = rd16(h + 34);
        uint64_t csize = rd32(h + 20), usize = rd32(h + 24), lh_off = rd32(h + 42);
        uint16_t name_len = rd16(h + 28), extra_len = rd16(h + 30), comment_len = rd16(h + 32);
        if (at + 46u + name_len + extra_len + comment_len > index->cd_size) {
            set_err(err, err_len, "corrupt central directory");
            rc = S2_IMPORT_ERR_NOT_ZIP;
            break;
        }
        zip64_extra(h + 46 + name_len, extra_len, &usize, &csize, &lh_off, &disk);
        char *path = clean_name((const char *)(h + 46), name_len);
        at += 46u + name_len + extra_len + comment_len;
        if (!path) continue;
        if (disk != 0) {
            set_err(err, err_len, "multi-disk archive");
            free(path);
            rc = S2_IMPORT_ERR_MULTIDISK;
            break;
        }
        int ok = 0;
        uint64_t data_off = read_local_data_off(f, lh_off, size, &ok);
        if (!ok) {
            set_err(err, err_len, "corrupt local header for %s", path);
            free(path);
            rc = S2_IMPORT_ERR_NOT_ZIP;
            break;
        }
        if (data_off > size || csize > size - data_off) {
            set_err(err, err_len, "file data out of bounds: %s", path);
            free(path);
            rc = S2_IMPORT_ERR_NOT_ZIP;
            break;
        }
        imp_entry *e = &out->v[out->count++];
        e->path = path;
        e->src_off = data_off;
        e->store_off = data_off;
        e->usize = usize;
        e->csize = csize;
        e->crc = crc;
        e->method = method;
        e->flags = flags;
    }
    free(cd);
    return rc;
}

/* ---------------------------------------------------------------- layout detection */

typedef struct {
    char prefix[400];
    size_t prefix_len;
    int root_base;      /* base-game files sit directly under prefix (no "Base" folder) */
} layout_candidate;

static int pack_index(const char *s, size_t len)
{
    for (int i = 0; i < PACK_COUNT; ++i)
        if (eq_nocase(s, len, kPacks[i])) return i;
    return -1;
}

static int split_path(const char *path, const char **start, size_t *len, int max)
{
    int n = 0;
    size_t i = 0, size = strlen(path);
    while (i < size && n < max) {
        start[n] = path + i;
        while (i < size && path[i] != '/') ++i;
        len[n] = (size_t)(path + i - start[n]);
        ++n;
        if (i < size) ++i;
    }
    return n;
}

static void add_candidate(layout_candidate *list, int *count, const char *path, size_t prefix_len, int root_base)
{
    for (int i = 0; i < *count; ++i)
        if (list[i].prefix_len == prefix_len && list[i].root_base == root_base) return;
    if (*count >= MAX_CANDIDATES) return;
    layout_candidate *c = &list[(*count)++];
    if (prefix_len >= sizeof c->prefix) prefix_len = sizeof c->prefix - 1;
    memcpy(c->prefix, path, prefix_len);
    c->prefix[prefix_len] = 0;
    c->prefix_len = prefix_len;
    c->root_base = root_base;
}

static void collect_candidates(const imp_entries *e, layout_candidate *list, int *count)
{
    const char *start[16];
    size_t len[16];
    for (uint32_t i = 0; i < e->count && *count < MAX_CANDIDATES; ++i) {
        int n = split_path(e->v[i].path, start, len, 16);
        for (int k = 0; k < n; ++k) {
            size_t prefix_len = (size_t)(start[k] - e->v[i].path);
            if (pack_index(start[k], len[k]) >= 0 && k + 1 < n && eq_nocase(start[k + 1], len[k + 1], "TSData"))
                add_candidate(list, count, e->v[i].path, prefix_len, 0);
            if (eq_nocase(start[k], len[k], "TSData") && k + 2 < n &&
                eq_nocase(start[k + 1], len[k + 1], "Res") && eq_nocase(start[k + 2], len[k + 2], "Objects.package"))
                add_candidate(list, count, e->v[i].path, prefix_len, 1);
        }
    }
}

/* The path relative to the game root for this candidate; 0 when the file is not game data. */
static int candidate_rel(const layout_candidate *c, const char *path, char *out, size_t out_len)
{
    if (strncmp(path, c->prefix, c->prefix_len) != 0) return 0;
    const char *rest = path + c->prefix_len;
    while (*rest == '/') ++rest;
    if (!*rest) return 0;
    const char *slash = strchr(rest, '/');
    size_t top_len = slash ? (size_t)(slash - rest) : strlen(rest);
    if (pack_index(rest, top_len) >= 0) {
        size_t need = strlen(rest) + 1;
        if (need > out_len) return 0;
        memcpy(out, rest, need);
        return 1;
    }
    if (!c->root_base) return 0;
    /* base-game files stored at the rip's root: Base/TSData/..., Base/TSBin/... */
    size_t need = 5 + strlen(rest) + 1;
    if (need > out_len) return 0;
    memcpy(out, "Base/", 5);
    memcpy(out + 5, rest, strlen(rest) + 1);
    return 1;
}

typedef struct {
    uint8_t valid[PACK_COUNT];
    uint8_t seen[PACK_COUNT];
    uint32_t files[PACK_COUNT];
    uint64_t bytes[PACK_COUNT];
} candidate_stats;

static void score_candidate(const imp_entries *e, const layout_candidate *c, candidate_stats *st)
{
    char rel[1024];
    memset(st, 0, sizeof *st);
    for (uint32_t i = 0; i < e->count; ++i) {
        if (!candidate_rel(c, e->v[i].path, rel, sizeof rel)) continue;
        const char *slash = strchr(rel, '/');
        size_t top_len = slash ? (size_t)(slash - rel) : strlen(rel);
        int pack = pack_index(rel, top_len);
        if (pack < 0) continue;
        st->seen[pack] = 1;
        const char *tail = slash ? slash + 1 : "";
        if (!strcasecmp(tail, "TSData/Res/Objects.package") && e->v[i].usize > 0) st->valid[pack] = 1;
        st->files[pack]++;
        st->bytes[pack] += e->v[i].usize;
    }
}

static int candidate_score(const candidate_stats *st)
{
    int score = 0;
    for (int p = 0; p < PACK_COUNT; ++p)
        if (st->seen[p] && st->valid[p]) score += p == BASE_INDEX ? 4 : 1;
    return score;
}

/* ---------------------------------------------------------------- public: free */

static void free_entries(imp_entries *e)
{
    if (!e->v) return;
    for (uint32_t i = 0; i < e->count; ++i) {
        free(e->v[i].path);
        free(e->v[i].rel);
    }
    free(e->v);
    e->v = NULL;
    e->count = 0;
}

void s2_import_free(s2_import_plan *plan)
{
    if (!plan) return;
    imp_entries e = { (imp_entry *)plan->entries, plan->entry_count };
    free_entries(&e);
    plan->entries = NULL;
    plan->entry_count = 0;
}

const char *s2_import_pack_codes(void) { return PACKS; }

/* ---------------------------------------------------------------- public: scan */

static void note_binary(const imp_entries *entries, const char *name, uint8_t *found, char *out, size_t out_len)
{
    int best_rank = -1;
    for (uint32_t i = 0; i < entries->count; ++i) {
        const imp_entry *e = &entries->v[i];
        const char *base = strrchr(e->path, '/');
        base = base ? base + 1 : e->path;
        if (!eq_nocase(base, strlen(base), name)) continue;
        int rank = e->included ? (!strncasecmp(e->rel, "EP9/", 4) ? 3 : 2) : 1;
        if (rank <= best_rank) continue;
        best_rank = rank;
        *found = 1;
        snprintf(out, out_len, "%s", e->rel ? e->rel : e->path);
    }
}

int s2_import_scan(const char *zip_path, s2_import_plan *plan, char *err, size_t err_len)
{
    if (!plan) return S2_IMPORT_ERR_OPEN;
    memset(plan, 0, sizeof *plan);

    FILE *f = fopen(zip_path, "rb");
    if (!f) { set_err(err, err_len, "cannot open the archive: %s", strerror(errno)); return S2_IMPORT_ERR_OPEN; }
    struct stat st;
    if (fstat(fileno(f), &st) != 0) { fclose(f); set_err(err, err_len, "stat failed"); return S2_IMPORT_ERR_IO; }
    uint64_t size = (uint64_t)st.st_size;

    zip_index index;
    int rc = find_eocd(f, size, &index, err, err_len);
    imp_entries entries = { NULL, 0 };
    if (rc == S2_IMPORT_OK) rc = load_entries(f, &index, size, &entries, err, err_len);
    fclose(f);
    if (rc != S2_IMPORT_OK) { free_entries(&entries); return rc; }

    layout_candidate cand[MAX_CANDIDATES];
    int cand_count = 0;
    collect_candidates(&entries, cand, &cand_count);
    if (!cand_count) {
        free_entries(&entries);
        set_err(err, err_len, "no Base/EPx/SPx folders inside the archive (paths such as Base/TSData/... were not found)");
        return S2_IMPORT_ERR_NO_BASE;
    }

    int best = 0, best_score = -1;
    candidate_stats stats, best_stats;
    memset(&best_stats, 0, sizeof best_stats);
    for (int i = 0; i < cand_count; ++i) {
        score_candidate(&entries, &cand[i], &stats);
        int score = candidate_score(&stats);
        if (score > best_score || (score == best_score && cand[i].prefix_len < cand[best].prefix_len)) {
            best = i;
            best_score = score;
            best_stats = stats;
        }
    }
    const layout_candidate *layout = &cand[best];

    if (!best_stats.seen[BASE_INDEX] || !best_stats.valid[BASE_INDEX]) {
        free_entries(&entries);
        set_err(err, err_len, "the base game is missing: no Base/TSData/Res/Objects.package%s",
                layout->root_base ? " and no TSData/Res/Objects.package at the archive root" : "");
        return S2_IMPORT_ERR_NO_BASE;
    }
    if (!best_stats.seen[EP9_INDEX] || !best_stats.valid[EP9_INDEX]) {
        free_entries(&entries);
        set_err(err, err_len, "EP9 is missing: the game needs EP9/TSData/Res/Objects.package to start");
        return S2_IMPORT_ERR_NO_EP9;
    }

    char rel[1024];
    for (uint32_t i = 0; i < entries.count; ++i) {
        imp_entry *e = &entries.v[i];
        if (!candidate_rel(layout, e->path, rel, sizeof rel)) continue;
        const char *slash = strchr(rel, '/');
        size_t top_len = slash ? (size_t)(slash - rel) : strlen(rel);
        int pack = pack_index(rel, top_len);
        if (pack < 0 || !best_stats.valid[pack]) continue;
        if (e->method != 0 && e->method != 8) {
            set_err(err, err_len, "unsupported compression in %s", rel);
            free_entries(&entries);
            return S2_IMPORT_ERR_METHOD;
        }
        /* bit 0: encrypted, bit 6: strong encryption, bit 13: masked local header (breaks offsets) */
        if (e->flags & (1u | 0x40u | 0x2000u)) {
            set_err(err, err_len, "password-protected entry: %s", rel);
            free_entries(&entries);
            return S2_IMPORT_ERR_ENCRYPTED;
        }
        e->rel = strdup(rel);
        if (!e->rel) { free_entries(&entries); set_err(err, err_len, "out of memory"); return S2_IMPORT_ERR_IO; }
        e->included = 1;
    }

    snprintf(plan->root, sizeof plan->root, "%s", layout->prefix);
    plan->entries_total = entries.count;
    plan->archive_size = size;
    plan->entries = entries.v;
    plan->entry_count = entries.count;
    plan->has_base = 1;
    plan->has_ep9 = 1;
    for (int p = 0; p < PACK_COUNT; ++p) {
        if (!best_stats.seen[p]) continue;
        s2_pack_info *info = &plan->packs[plan->pack_count++];
        snprintf(info->code, sizeof info->code, "%s", kPacks[p]);
        info->valid = best_stats.valid[p];
        info->files = best_stats.files[p];
        info->bytes = best_stats.bytes[p];
        if (info->valid) {
            plan->entries_included += best_stats.files[p];
            plan->payload_size += best_stats.bytes[p];
        }
    }
    plan->files_ignored = plan->entries_total - plan->entries_included;
    for (uint32_t i = 0; i < entries.count; ++i) {
        const imp_entry *e = &entries.v[i];
        if (!e->included) continue;
        if (e->method == 8) {
            plan->entries_deflated++;
            plan->append_size += e->usize;
        }
    }
    if (!plan->entries_included) {
        s2_import_free(plan);
        set_err(err, err_len, "the archive has no usable game files");
        return S2_IMPORT_ERR_EMPTY;
    }
    note_binary(&entries, "Sims2EP9.exe", &plan->has_exe, plan->exe_name, sizeof plan->exe_name);
    note_binary(&entries, "ijl15.dll", &plan->has_dll, plan->dll_name, sizeof plan->dll_name);
    return S2_IMPORT_OK;
}

/* ---------------------------------------------------------------- public: build */

typedef struct {
    const char *path;
    uint64_t off, size;
    uint32_t crc, flags;
    uint32_t order;
} zmi_record;

static int path_cmp(const char *x, const char *y)
{
    const unsigned char *p = (const unsigned char *)x, *q = (const unsigned char *)y;
    while (*p && *q) {
        int cx = key_char(*p), cy = key_char(*q);
        if (cx != cy) return cx < cy ? -1 : 1;
        ++p, ++q;
    }
    if (*p != *q) return *p ? 1 : -1;
    return 0;
}

static int record_cmp(const void *a, const void *b)
{
    const zmi_record *x = (const zmi_record *)a, *y = (const zmi_record *)b;
    int c = path_cmp(x->path, y->path);
    if (c) return c;
    return x->order < y->order ? -1 : x->order > y->order ? 1 : 0;
}

static int write_zmi(const char *zmi_path, const zmi_record *rec, uint32_t count, uint64_t archive_size,
                     char *err, size_t err_len)
{
    FILE *f = fopen(zmi_path, "wb");
    if (!f) { set_err(err, err_len, "cannot write the index: %s", strerror(errno)); return S2_IMPORT_ERR_IO; }
    unsigned char head[48];
    memset(head, 0, sizeof head);
    memcpy(head, "ZMI1", 4);
    for (int i = 0; i < 4; ++i) head[4 + i] = (unsigned char)((count >> (8 * i)) & 0xFF);
    for (int i = 0; i < 8; ++i) head[8 + i] = (unsigned char)((archive_size >> (8 * i)) & 0xFF);
    int ok = fwrite(head, 1, sizeof head, f) == sizeof head;
    for (uint32_t i = 0; ok && i < count; ++i) {
        size_t len = strlen(rec[i].path);
        if (len > 0xFFFF) { ok = 0; break; }
        unsigned char r[34];
        for (int k = 0; k < 8; ++k) r[k] = (unsigned char)((rec[i].off >> (8 * k)) & 0xFF);
        for (int k = 0; k < 8; ++k) r[8 + k] = (unsigned char)((rec[i].size >> (8 * k)) & 0xFF);
        for (int k = 0; k < 4; ++k) r[16 + k] = (unsigned char)((rec[i].crc >> (8 * k)) & 0xFF);
        for (int k = 0; k < 4; ++k) r[20 + k] = (unsigned char)((rec[i].flags >> (8 * k)) & 0xFF);
        for (int k = 0; k < 8; ++k) r[24 + k] = 0;
        r[32] = (unsigned char)(len & 0xFF);
        r[33] = (unsigned char)((len >> 8) & 0xFF);
        ok = fwrite(r, 1, sizeof r, f) == sizeof r && fwrite(rec[i].path, 1, len, f) == len;
    }
    if (ok && fflush(f) != 0) ok = 0;
    if (ok && fsync(fileno(f)) != 0) ok = 0;
    if (fclose(f) != 0) ok = 0;
    if (!ok) {
        unlink(zmi_path);
        set_err(err, err_len, "cannot write the index");
        return S2_IMPORT_ERR_IO;
    }
    return S2_IMPORT_OK;
}

/* Inflates one entry from src into dst at its current position, verifying size and CRC-32. */
static int inflate_copy(FILE *src, FILE *dst, const imp_entry *e, char *err, size_t err_len)
{
    unsigned char in[1 << 20], out[1 << 20];
    if (fseeko(src, (off_t)e->src_off, SEEK_SET) != 0) { set_err(err, err_len, "seek failed"); return S2_IMPORT_ERR_IO; }
    z_stream zs;
    memset(&zs, 0, sizeof zs);
    if (inflateInit2(&zs, -MAX_WBITS) != Z_OK) { set_err(err, err_len, "inflate init failed"); return S2_IMPORT_ERR_IO; }
    uint64_t left = e->csize, produced = 0;
    uLong crc = crc32(0L, Z_NULL, 0);
    int rc = S2_IMPORT_OK;
    while (rc == S2_IMPORT_OK) {
        size_t chunk = left < sizeof in ? (size_t)left : sizeof in;
        if (!chunk) break;
        if (fread(in, 1, chunk, src) != chunk) { set_err(err, err_len, "read failed"); rc = S2_IMPORT_ERR_IO; break; }
        left -= chunk;
        zs.next_in = in;
        zs.avail_in = (uInt)chunk;
        while (zs.avail_in > 0 && rc == S2_IMPORT_OK) {
            zs.next_out = out;
            zs.avail_out = sizeof out;
            int r = inflate(&zs, Z_NO_FLUSH);
            size_t n = sizeof out - zs.avail_out;
            if (n) {
                if (fwrite(out, 1, n, dst) != n) { set_err(err, err_len, "write failed"); rc = S2_IMPORT_ERR_IO; break; }
                crc = crc32(crc, out, (uInt)n);
                produced += n;
            }
            if (r == Z_STREAM_END) break;
            if (r != Z_OK && r != Z_BUF_ERROR) { set_err(err, err_len, "corrupt deflate stream"); rc = S2_IMPORT_ERR_CRC; break; }
            if (!n && !zs.avail_in) break;
        }
    }
    inflateEnd(&zs);
    if (rc == S2_IMPORT_OK && (produced != e->usize || (uint32_t)crc != e->crc)) {
        set_err(err, err_len, "size/CRC mismatch in %s", e->rel ? e->rel : e->path);
        rc = S2_IMPORT_ERR_CRC;
    }
    return rc;
}

int s2_import_build(const char *zip_path, s2_import_plan *plan, const char *zmi_path,
                    s2_import_progress progress, void *user, char *err, size_t err_len)
{
    if (!plan || !plan->entries) { set_err(err, err_len, "no scanned archive"); return S2_IMPORT_ERR_OPEN; }
    imp_entries entries = { (imp_entry *)plan->entries, plan->entry_count };

    struct stat stt;
    if (stat(zip_path, &stt) != 0) { set_err(err, err_len, "cannot stat the archive"); return S2_IMPORT_ERR_OPEN; }
    if ((uint64_t)stt.st_size != plan->archive_size) {
        set_err(err, err_len, "the archive changed since it was checked");
        return S2_IMPORT_ERR_IO;
    }

    char dir[1024];
    snprintf(dir, sizeof dir, "%s", zip_path);
    char *slash = strrchr(dir, '/');
    if (slash) *slash = 0;
    struct statvfs vfs;
    if (statvfs(dir[0] ? dir : ".", &vfs) == 0) {
        uint64_t free_bytes = (uint64_t)vfs.f_bavail * (uint64_t)vfs.f_frsize;
        uint64_t need = plan->append_size + (uint64_t)plan->entries_included * 48 + (8ull << 20);
        if (free_bytes < need) {
            set_err(err, err_len, "needs %llu bytes, %llu free", (unsigned long long)need, (unsigned long long)free_bytes);
            return S2_IMPORT_ERR_NO_SPACE;
        }
    }

    FILE *src = fopen(zip_path, "rb");
    FILE *dst = fopen(zip_path, "r+b");
    if (!src || !dst) {
        if (src) fclose(src);
        if (dst) fclose(dst);
        set_err(err, err_len, "cannot open the archive for writing: %s", strerror(errno));
        return S2_IMPORT_ERR_OPEN;
    }
    if (fseeko(dst, (off_t)plan->archive_size, SEEK_SET) != 0) {
        fclose(src);
        fclose(dst);
        set_err(err, err_len, "seek failed");
        return S2_IMPORT_ERR_IO;
    }

    int rc = S2_IMPORT_OK;
    uint64_t appended = 0;
    for (uint32_t i = 0; i < entries.count; ++i) {
        imp_entry *e = &entries.v[i];
        if (!e->included || e->method != 8) continue;
        rc = inflate_copy(src, dst, e, err, err_len);
        if (rc != S2_IMPORT_OK) break;
        e->store_off = plan->archive_size + appended;
        appended += e->usize;
        if (progress) progress(plan->append_size ? (double)appended / (double)plan->append_size : 1.0, e->rel, user);
    }
    if (rc != S2_IMPORT_OK) {
        fflush(dst);
        (void)ftruncate(fileno(dst), (off_t)plan->archive_size);
        fclose(src);
        fclose(dst);
        return rc;
    }
    if (fflush(dst) != 0 || fsync(fileno(dst)) != 0) {
        fclose(src);
        fclose(dst);
        set_err(err, err_len, "write failed");
        return S2_IMPORT_ERR_IO;
    }

    zmi_record *rec = (zmi_record *)calloc(plan->entries_included ? plan->entries_included : 1, sizeof *rec);
    if (!rec) { fclose(src); fclose(dst); set_err(err, err_len, "out of memory"); return S2_IMPORT_ERR_IO; }
    uint32_t n = 0;
    for (uint32_t i = 0; i < entries.count; ++i) {
        const imp_entry *e = &entries.v[i];
        if (!e->included) continue;
        rec[n].path = e->rel;
        rec[n].off = e->store_off;
        rec[n].size = e->usize;
        rec[n].crc = e->crc;
        rec[n].flags = 0;
        rec[n].order = n;
        ++n;
    }
    qsort(rec, n, sizeof *rec, record_cmp);
    uint32_t kept = 0;
    for (uint32_t i = 0; i < n; ++i)      /* duplicate paths (ignoring case) make lookups ambiguous */
        if (!kept || path_cmp(rec[kept - 1].path, rec[i].path)) rec[kept++] = rec[i];

    struct stat fin;
    if (fstat(fileno(dst), &fin) != 0) {
        free(rec);
        fclose(src);
        fclose(dst);
        set_err(err, err_len, "stat failed");
        return S2_IMPORT_ERR_IO;
    }
    fclose(src);
    fclose(dst);
    plan->archive_size = (uint64_t)fin.st_size;
    rc = write_zmi(zmi_path, rec, kept, plan->archive_size, err, err_len);
    free(rec);
    if (rc == S2_IMPORT_OK && progress) progress(1.0, "game.zmi", user);
    return rc;
}

/* ---------------------------------------------------------------- public: extract */

int s2_import_extract(const char *zip_path, const s2_import_plan *plan, const char *name,
                      const char *dest_path, char *err, size_t err_len)
{
    if (!plan || !plan->entries) { set_err(err, err_len, "no scanned archive"); return S2_IMPORT_ERR_OPEN; }
    const imp_entries entries = { (imp_entry *)plan->entries, plan->entry_count };
    const imp_entry *chosen = NULL;
    int chosen_rank = -1;
    for (uint32_t i = 0; i < entries.count; ++i) {
        const imp_entry *e = &entries.v[i];
        const char *base = strrchr(e->path, '/');
        base = base ? base + 1 : e->path;
        if (!eq_nocase(base, strlen(base), name)) continue;
        int rank = (e->rel && !strncasecmp(e->rel, "EP9/", 4)) ? 2 : e->included ? 1 : 0;
        if (rank > chosen_rank) { chosen = e; chosen_rank = rank; }
    }
    if (!chosen) { set_err(err, err_len, "%s is not inside the archive", name); return S2_IMPORT_ERR_NAME; }
    if (chosen->method != 0 && chosen->method != 8) {
        set_err(err, err_len, "unsupported compression for %s", name);
        return S2_IMPORT_ERR_METHOD;
    }

    FILE *src = fopen(zip_path, "rb");
    if (!src) { set_err(err, err_len, "cannot open the archive"); return S2_IMPORT_ERR_OPEN; }
    FILE *out = fopen(dest_path, "wb");
    if (!out) {
        fclose(src);
        set_err(err, err_len, "cannot create %s: %s", dest_path, strerror(errno));
        return S2_IMPORT_ERR_IO;
    }

    int rc = S2_IMPORT_OK;
    if (chosen->method == 8) {
        rc = inflate_copy(src, out, chosen, err, err_len);
    } else {
        unsigned char buf[1 << 20];
        uint64_t left = chosen->usize;
        if (fseeko(src, (off_t)chosen->src_off, SEEK_SET) != 0) { set_err(err, err_len, "seek failed"); rc = S2_IMPORT_ERR_IO; }
        while (rc == S2_IMPORT_OK && left) {
            size_t chunk = left < sizeof buf ? (size_t)left : sizeof buf;
            if (fread(buf, 1, chunk, src) != chunk) { set_err(err, err_len, "read failed"); rc = S2_IMPORT_ERR_IO; }
            else if (fwrite(buf, 1, chunk, out) != chunk) { set_err(err, err_len, "write failed"); rc = S2_IMPORT_ERR_IO; }
            left -= chunk;
        }
    }
    fclose(src);
    if (fclose(out) != 0 && rc == S2_IMPORT_OK) { set_err(err, err_len, "write failed"); rc = S2_IMPORT_ERR_IO; }
    if (rc != S2_IMPORT_OK) unlink(dest_path);
    return rc;
}

/* ---------------------------------------------------------------- public: verify */

/* The archive is not a parseable ZIP after the first import (appended data sits past the end
 * record), so this checks what the engine actually consumes: the index, its size against the file,
 * and the presence of the base game and EP9 records. */
int s2_import_verify(const char *zip_path, const char *zmi_path, s2_import_plan *plan,
                     char *err, size_t err_len)
{
    if (!plan) return S2_IMPORT_ERR_OPEN;
    memset(plan, 0, sizeof *plan);

    struct stat st;
    if (stat(zip_path, &st) != 0) { set_err(err, err_len, "game.zip is missing"); return S2_IMPORT_ERR_OPEN; }

    FILE *f = fopen(zmi_path, "rb");
    if (!f) { set_err(err, err_len, "game.zmi is missing"); return S2_IMPORT_ERR_OPEN; }
    unsigned char head[48];
    if (fread(head, 1, sizeof head, f) != sizeof head || memcmp(head, "ZMI1", 4) != 0) {
        fclose(f);
        set_err(err, err_len, "game.zmi is not a ZMI1 index");
        return S2_IMPORT_ERR_NOT_ZIP;
    }
    uint32_t count = rd32(head + 4);
    uint64_t archive = rd64(head + 8);
    if ((uint64_t)st.st_size != archive) {
        fclose(f);
        set_err(err, err_len, "game.zmi was built for another archive size (%llu vs %llu)",
                (unsigned long long)archive, (unsigned long long)st.st_size);
        return S2_IMPORT_ERR_CRC;
    }
    plan->archive_size = archive;

    uint8_t seen[PACK_COUNT] = {0}, valid[PACK_COUNT] = {0};
    char *path = (char *)malloc(65536);
    if (!path) { fclose(f); set_err(err, err_len, "out of memory"); return S2_IMPORT_ERR_IO; }
    int rc = S2_IMPORT_OK;
    for (uint32_t i = 0; i < count; ++i) {
        unsigned char rec[34];
        if (fread(rec, 1, sizeof rec, f) != sizeof rec) { set_err(err, err_len, "game.zmi is truncated"); rc = S2_IMPORT_ERR_NOT_ZIP; break; }
        uint16_t len = rd16(rec + 32);
        if (fread(path, 1, len, f) != len) { set_err(err, err_len, "game.zmi is truncated"); rc = S2_IMPORT_ERR_NOT_ZIP; break; }
        path[len] = 0;
        uint64_t off = rd64(rec), size = rd64(rec + 8);
        if (off > archive || size > archive - off) {
            set_err(err, err_len, "game.zmi record out of bounds: %s", path);
            rc = S2_IMPORT_ERR_CRC;
            break;
        }
        plan->entries_included++;
        plan->payload_size += size;
        const char *slash = strchr(path, '/');
        size_t top_len = slash ? (size_t)(slash - path) : strlen(path);
        int pack = pack_index(path, top_len);
        if (pack >= 0) {
            seen[pack] = 1;
            if (!strcasecmp(slash ? slash + 1 : "", "TSData/Res/Objects.package") && size) valid[pack] = 1;
        }
        const char *base = strrchr(path, '/');
        base = base ? base + 1 : path;
        if (eq_nocase(base, strlen(base), "Sims2EP9.exe")) {
            plan->has_exe = 1;
            if (!plan->exe_name[0] || (slash && !strncasecmp(path, "EP9/", 4)))
                snprintf(plan->exe_name, sizeof plan->exe_name, "%s", path);
        }
        if (eq_nocase(base, strlen(base), "ijl15.dll")) {
            plan->has_dll = 1;
            if (!plan->dll_name[0] || (slash && !strncasecmp(path, "EP9/", 4)))
                snprintf(plan->dll_name, sizeof plan->dll_name, "%s", path);
        }
    }
    free(path);
    fclose(f);
    if (rc != S2_IMPORT_OK) return rc;

    for (int p = 0; p < PACK_COUNT; ++p) {
        if (!seen[p]) continue;
        s2_pack_info *info = &plan->packs[plan->pack_count++];
        snprintf(info->code, sizeof info->code, "%s", kPacks[p]);
        info->valid = valid[p];
    }
    if (!valid[BASE_INDEX]) { set_err(err, err_len, "the index has no base game"); return S2_IMPORT_ERR_NO_BASE; }
    if (!valid[EP9_INDEX]) { set_err(err, err_len, "the index has no EP9"); return S2_IMPORT_ERR_NO_EP9; }
    plan->has_base = 1;
    plan->has_ep9 = 1;
    return S2_IMPORT_OK;
}
