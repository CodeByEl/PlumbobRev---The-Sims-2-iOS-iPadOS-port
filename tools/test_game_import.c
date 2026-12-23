/* Host harness for ios/ios_game_import.c: scans, builds and then re-reads the archive through the
 * engine's own mount (android/launcher/native/zipmount.c) so offsets and sizes are verified the way
 * the game will use them. Driven by tools/test_game_import.py. */
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "../android/launcher/native/zipmount.h"
#include "../ios/ios_game_import.h"

static void print_plan(const s2_import_plan *plan)
{
    printf("root=%s\n", plan->root[0] ? plan->root : "(none)");
    printf("packs=%u\n", plan->pack_count);
    printf("included=%u\n", plan->entries_included);
    printf("deflated=%u\n", plan->entries_deflated);
    printf("append=%llu\n", (unsigned long long)plan->append_size);
    printf("payload=%llu\n", (unsigned long long)plan->payload_size);
    printf("ignored=%u\n", plan->files_ignored);
    printf("exe=%d\n", plan->has_exe);
    printf("dll=%d\n", plan->has_dll);
    for (uint16_t i = 0; i < plan->pack_count; ++i)
        printf("pack %s valid=%u files=%u bytes=%llu\n", plan->packs[i].code, plan->packs[i].valid,
               plan->packs[i].files, (unsigned long long)plan->packs[i].bytes);
    if (plan->has_exe) printf("exe %s\n", plan->exe_name);
    if (plan->has_dll) printf("dll %s\n", plan->dll_name);
}

static void progress(double fraction, const char *detail, void *user)
{
    (void)user;
    (void)fraction;
    (void)detail;
}

int main(int argc, char **argv)
{
    char err[512] = {0};
    if (argc < 3) { fprintf(stderr, "usage: %s <scan|build|extract|verify|readcmp> ...\n", argv[0]); return 2; }
    const char *cmd = argv[1], *zip = argv[2];

    if (!strcmp(cmd, "scan")) {
        s2_import_plan plan;
        int rc = s2_import_scan(zip, &plan, err, sizeof err);
        printf("rc=%d\n", rc);
        if (err[0]) printf("err=%s\n", err);
        if (rc == S2_IMPORT_OK) print_plan(&plan);
        s2_import_free(&plan);
        return rc;
    }
    if (!strcmp(cmd, "build")) {
        if (argc < 4) return 2;
        s2_import_plan plan;
        int rc = s2_import_scan(zip, &plan, err, sizeof err);
        if (rc != S2_IMPORT_OK) { printf("rc=%d\n", rc);
            if (err[0]) printf("err=%s\n", err);
            return rc;
        }
        rc = s2_import_build(zip, &plan, argv[3], progress, NULL, err, sizeof err);
        printf("rc=%d\n", rc);
        if (err[0]) printf("err=%s\n", err);
        if (rc == S2_IMPORT_OK) print_plan(&plan);
        s2_import_free(&plan);
        return rc;
    }
    if (!strcmp(cmd, "extract")) {
        if (argc < 5) return 2;
        s2_import_plan plan;
        int rc = s2_import_scan(zip, &plan, err, sizeof err);
        if (rc != S2_IMPORT_OK) { printf("rc=%d\n", rc);
            if (err[0]) printf("err=%s\n", err);
            return rc;
        }
        rc = s2_import_extract(zip, &plan, argv[3], argv[4], err, sizeof err);
        printf("rc=%d\n", rc);
        if (err[0]) printf("err=%s\n", err);
        s2_import_free(&plan);
        return rc;
    }
    if (!strcmp(cmd, "verify")) {
        if (argc < 4) return 2;
        s2_import_plan plan;
        int rc = s2_import_verify(zip, argv[3], &plan, err, sizeof err);
        printf("rc=%d\n", rc);
        if (err[0]) printf("err=%s\n", err);
        if (rc == S2_IMPORT_OK) print_plan(&plan);
        s2_import_free(&plan);
        return rc;
    }
    if (!strcmp(cmd, "readcmp")) {
        if (argc < 5) return 2;
        const char *zmi = argv[3], *entry = argv[4], *expected = argv[5];
        int fd = open(zip, O_RDONLY);
        if (fd < 0) { perror("open"); return 1; }
        zm_mount *m = zm_open(fd, zmi, NULL);
        if (!m) { fprintf(stderr, "zm_open failed\n"); return 1; }
        const zm_entry *e = zm_find(m, entry);
        if (!e) { fprintf(stderr, "entry not found: %s\n", entry); return 1; }
        unsigned char *data = malloc((size_t)e->size + 1);
        long long got = zm_pread(m, e, data, (size_t)e->size, 0);
        if (got != (long long)e->size) { fprintf(stderr, "short read\n"); return 1; }
        FILE *f = fopen(expected, "rb");
        if (!f) { perror("open expected"); return 1; }
        fseek(f, 0, SEEK_END);
        long n = ftell(f);
        fseek(f, 0, SEEK_SET);
        unsigned char *want = malloc((size_t)n);
        if (fread(want, 1, (size_t)n, f) != (size_t)n) { fprintf(stderr, "short read expected\n"); return 1; }
        fclose(f);
        int same = n == (long)e->size && !memcmp(want, data, (size_t)n);
        printf("entry=%s size=%llu expected=%ld match=%d\n", entry, (unsigned long long)e->size, n, same);
        free(want);
        free(data);
        zm_close(m);
        close(fd);
        return same ? 0 : 1;
    }
    fprintf(stderr, "unknown command %s\n", cmd);
    return 2;
}
