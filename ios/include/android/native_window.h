#ifndef S2_IOS_NATIVE_WINDOW_H
#define S2_IOS_NATIVE_WINDOW_H
#include <stdint.h>
typedef struct ANativeWindow ANativeWindow;
extern int ios_window_width(ANativeWindow *window);
extern int ios_window_height(ANativeWindow *window);
static inline void ANativeWindow_release(ANativeWindow *window) { (void)window; }
static inline int ANativeWindow_getWidth(ANativeWindow *window) { return ios_window_width(window); }
static inline int ANativeWindow_getHeight(ANativeWindow *window) { return ios_window_height(window); }
#endif
