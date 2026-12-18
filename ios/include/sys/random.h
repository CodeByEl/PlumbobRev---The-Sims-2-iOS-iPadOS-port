#ifndef S2_IOS_RANDOM_H
#define S2_IOS_RANDOM_H
#include <stdlib.h>
#include <sys/types.h>
static inline ssize_t getrandom(void *buf, size_t buflen, unsigned int flags) {
    (void)flags;
    arc4random_buf(buf, buflen);
    return (ssize_t)buflen;
}
#endif
