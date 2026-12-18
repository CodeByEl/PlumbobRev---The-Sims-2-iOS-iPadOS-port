#ifndef S2_IOS_COMPAT_H
#define S2_IOS_COMPAT_H

#include <errno.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

extern const char s2_macho_shims_start[] __asm("section$start$__DATA$__void_shims");
extern const char s2_macho_shims_stop[]  __asm("section$end$__DATA$__void_shims");

static inline pid_t s2_ios_gettid(void) {
    uint64_t tid = 0;
    pthread_threadid_np(NULL, &tid);
    return (pid_t)(tid & 0x7fffffff);
}
#define gettid() s2_ios_gettid()

#ifndef TIMER_ABSTIME
#define TIMER_ABSTIME 1
#endif
static inline int clock_nanosleep(clockid_t clock_id, int flags, const struct timespec *req, struct timespec *rem) {
    (void)clock_id; (void)rem;
    if (!req) return EINVAL;
    if (flags & TIMER_ABSTIME) {
        struct timespec now;
        clock_gettime(CLOCK_MONOTONIC, &now);
        int64_t ns = (int64_t)(req->tv_sec - now.tv_sec) * 1000000000LL + (req->tv_nsec - now.tv_nsec);
        if (ns <= 0) return 0;
        struct timespec rel = { .tv_sec = ns / 1000000000LL, .tv_nsec = ns % 1000000000LL };
        return nanosleep(&rel, NULL) == 0 ? 0 : errno;
    }
    return nanosleep(req, NULL) == 0 ? 0 : errno;
}

typedef uint64_t cpu_set_t;
#define CPU_SETSIZE 64
#define CPU_ZERO(set) (*(set) = 0)
#define CPU_SET(cpu, set) (*(set) |= (1ULL << ((cpu) & 63)))
#define CPU_ISSET(cpu, set) ((*(set) & (1ULL << ((cpu) & 63))) != 0)
#define CPU_COUNT(set) __builtin_popcountll(*(set))
static inline int sched_getaffinity(pid_t pid, size_t cpusetsize, cpu_set_t *mask) {
    (void)pid; (void)cpusetsize;
    if (mask) *mask = 0xFFULL;
    return 0;
}
static inline int sched_setaffinity(pid_t pid, size_t cpusetsize, const cpu_set_t *mask) {
    (void)pid; (void)cpusetsize; (void)mask;
    return 0;
}

static inline int pthread_getcpuclockid(pthread_t thread, clockid_t *clock_id) {
    (void)thread;
    if (clock_id) *clock_id = CLOCK_THREAD_CPUTIME_ID;
    return 0;
}

struct mallinfo { int arena, ordblks, smblks, hblks, hblkhd, usmblks, fsmblks, uordblks, fordblks, keepcost; };
static inline struct mallinfo mallinfo(void) { struct mallinfo m = {0}; return m; }

#define st_mtim st_mtimespec
#define st_atim st_atimespec
#define st_ctim st_ctimespec

#endif

#ifndef O_DIRECT
#define O_DIRECT 0
#endif
#define pthread_condattr_setclock(attr, clk) ((void)(attr), (void)(clk), 0)
