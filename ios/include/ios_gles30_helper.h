#ifndef S2_IOS_GLES30_HELPER_H
#define S2_IOS_GLES30_HELPER_H
#include <GLES3/gl32.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static inline char *s2_ios_rewrite_glsl300(const char *src) {
    if (!src) return NULL;
    size_t len = strlen(src);
    char *out = (char *)malloc(len + 64);
    if (!out) return strdup(src);
    const char *p = src;
    char *w = out;
    while (*p) {
        if (!strncmp(p, "#version 310 es", 15)) {
            memcpy(w, "#version 300 es", 15);
            w += 15; p += 15; continue;
        }
        if (!strncmp(p, "layout(std140, binding =", 24)) {
            const char *end = strchr(p, ')');
            if (end) {
                memcpy(w, "layout(std140)", 14);
                w += 14; p = end + 1; continue;
            }
        }
        if (!strncmp(p, "layout(binding =", 16)) {
            const char *end = strchr(p, ')');
            if (end) {
                p = end + 1;
                while (*p == ' ') p++;
                continue;
            }
        }
        if (!strncmp(p, "layout(location =", 17)) {
            const char *end = strchr(p, ')');
            if (end) {
                const char *after = end + 1;
                while (*after == ' ' || *after == '\t') after++;
                /* Keep layout(location = N) ONLY on vertex inputs (in vec4) and fragment color outputs (not io_ varyings) */
                int keep = (!strncmp(after, "in vec4 ", 8)) ||
                           (!strncmp(after, "out ", 4) && !strstr(after, " io_"));
                if (!keep) {
                    p = after;
                    continue;
                }
            }
        }
        *w++ = *p++;
    }
    *w = '\0';
    return out;
}

static inline void s2_ios_bind_gles30_slots(GLuint prog) {
    if (!prog) return;
    struct { const char *name; GLuint slot; } ubos[] = {
        {"S2R_VS_CONST", 0}, {"S2R_PS_CONST", 1}, {"S2R_FF", 2}, {"S2R_PORT", 3}
    };
    for (size_t i = 0; i < 4; ++i) {
        GLuint idx = glGetUniformBlockIndex(prog, ubos[i].name);
        if (idx != GL_INVALID_INDEX) glUniformBlockBinding(prog, idx, ubos[i].slot);
    }
    GLint prev = 0;
    glGetIntegerv(GL_CURRENT_PROGRAM, &prev);
    glUseProgram(prog);
    char uname[32];
    for (int i = 0; i < 8; ++i) {
        const char *pfx[3] = {"ff_2d", "ff_cube", "ff_vol"};
        for (int k = 0; k < 3; ++k) {
            snprintf(uname, sizeof uname, "%s%d", pfx[k], i);
            GLint loc = glGetUniformLocation(prog, uname);
            if (loc >= 0) glUniform1i(loc, 4 + i);
        }
    }
    for (int i = 0; i < 16; ++i) {
        snprintf(uname, sizeof uname, "ps_s%d", i);
        GLint loc = glGetUniformLocation(prog, uname);
        if (loc >= 0) glUniform1i(loc, 4 + i);
        snprintf(uname, sizeof uname, "vs_s%d", i);
        loc = glGetUniformLocation(prog, uname);
        if (loc >= 0) glUniform1i(loc, 20 + i);
    }
    glUseProgram((GLuint)prev);
}
#endif
