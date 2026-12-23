/* Turns a game rip ZIP (base + expansion folders, optional TSBin) into the pair the engine
 * mounts: game.zip plus its ZMI1 index. Paths in the index are relative to the Legacy game root
 * ("Base/...", "EP1/...", "EP9/..."); stored entries keep their offset in the source archive and
 * deflated entries are appended to it, so one file serves both roles. */
#ifndef IOS_GAME_IMPORT_H
#define IOS_GAME_IMPORT_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    S2_IMPORT_OK = 0,
    S2_IMPORT_ERR_OPEN = 1,
    S2_IMPORT_ERR_NOT_ZIP,
    S2_IMPORT_ERR_EMPTY,
    S2_IMPORT_ERR_NO_BASE,
    S2_IMPORT_ERR_NO_EP9,
    S2_IMPORT_ERR_METHOD,
    S2_IMPORT_ERR_ENCRYPTED,
    S2_IMPORT_ERR_ZIP64,
    S2_IMPORT_ERR_MULTIDISK,
    S2_IMPORT_ERR_IO,
    S2_IMPORT_ERR_CRC,
    S2_IMPORT_ERR_NO_SPACE,
    S2_IMPORT_ERR_NAME
};

#define S2_IMPORT_MAX_PACKS 24

typedef struct {
    char code[8];
    uint8_t valid;          /* <code>/TSData/Res/Objects.package present and non-empty */
    uint32_t files;
    uint64_t bytes;
} s2_pack_info;

typedef struct {
    char root[512];         /* prefix stripped from archive paths ("" when the packs are at the top) */
    uint32_t entries_total;
    uint32_t entries_included;
    uint32_t entries_deflated;
    uint32_t files_ignored;
    uint64_t archive_size;
    uint64_t payload_size;  /* sum of the included files' sizes */
    uint64_t append_size;   /* bytes that s2_import_build will append (deflated entries) */
    uint16_t pack_count;
    s2_pack_info packs[S2_IMPORT_MAX_PACKS];
    uint8_t has_base, has_ep9;
    uint8_t has_exe, has_dll;
    char exe_name[256], dll_name[256];
    void *entries;          /* internal, released by s2_import_free */
    uint32_t entry_count;
} s2_import_plan;

/* fraction 0..1, detail is a short label (entry name) that stays valid during the call */
typedef void (*s2_import_progress)(double fraction, const char *detail, void *user);

/* Reads the archive's index and validates the layout. Fills plan on success. */
int s2_import_scan(const char *zip_path, s2_import_plan *plan, char *err, size_t err_len);

/* Appends the deflated entries and writes the ZMI1 index next to the archive. The archive must be
 * writable and must still match the size it had when scanned. */
int s2_import_build(const char *zip_path, s2_import_plan *plan, const char *zmi_path,
                    s2_import_progress progress, void *user, char *err, size_t err_len);

/* Writes one entry (matched case-insensitively by base name) to dest_path. */
int s2_import_extract(const char *zip_path, const s2_import_plan *plan, const char *name,
                      const char *dest_path, char *err, size_t err_len);

/* Re-checks an installed pair: archive layout plus index header, archive size and record bounds. */
int s2_import_verify(const char *zip_path, const char *zmi_path, s2_import_plan *plan,
                     char *err, size_t err_len);

void s2_import_free(s2_import_plan *plan);

/* "Base,EP1,...,SP8" - the pack folders the game root recognises. */
const char *s2_import_pack_codes(void);

#ifdef __cplusplus
}
#endif

#endif
