#import <UIKit/UIKit.h>
#import <QuartzCore/CAMetalLayer.h>
#include "host.h"
#include "input.h"
#include "sims2_settings.h"
#include "../../android/render/s2r_internal.h"
#include <fcntl.h>
#include <math.h>
#include <mach/mach.h>
#include <os/proc.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

int void_game_main(const char *game, const char *data, const char *images, int selftest);
void void_process_exit(uint32_t code, int run_detach);
void s2r_set_cache_dir(const char *p);
extern const char *void_command_line;

static CAMetalLayer *g_metal_layer = nil;
static int g_win_w = 1280, g_win_h = 800;
static uint32_t g_window_serial = 1, g_window_acked = 0;
static _Atomic int g_game_started = 0;
static _Atomic uint64_t g_audio_pause_state = 0, g_preview_touch_state = 0;
static pthread_mutex_t g_win_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_win_cond = PTHREAD_COND_INITIALIZER;
static pthread_t g_game_thread;
static char g_game_dir[1024], g_data_dir[1024], g_images_dir[1024];
static FILE *g_input_log = NULL;

static void ilog(const char *fmt, ...) {
    if (!g_input_log) return;
    va_list ap; va_start(ap, fmt);
    vfprintf(g_input_log, fmt, ap);
    fprintf(g_input_log, "\n");
    fflush(g_input_log);
    va_end(ap);
}

int ios_window_width(void *window) { (void)window; return g_win_w; }
int ios_window_height(void *window) { (void)window; return g_win_h; }
uint64_t void_android_preview_idle_ns(void) {
    uint64_t state = atomic_load_explicit(&g_preview_touch_state, memory_order_acquire);
    if (!state) return UINT64_MAX;
    if (state & 1u) return 0;
    uint64_t now = void_monotonic_ns();
    return now >= state ? now - state : 0;
}
uint64_t void_audio_pause_state(void) { return atomic_load_explicit(&g_audio_pause_state, memory_order_acquire); }
void void_android_gpu_strings(const char *r, const char *v) { void_log("[ios-gpu] %s | %s", r ? r : "", v ? v : ""); }
void *void_android_window_current(uint32_t *serial, int wait) {
    pthread_mutex_lock(&g_win_lock);
    while (wait && !g_metal_layer) pthread_cond_wait(&g_win_cond, &g_win_lock);
    if (serial) *serial = g_window_serial;
    void *w = (__bridge void *)g_metal_layer;
    pthread_mutex_unlock(&g_win_lock);
    return w;
}
void *void_android_window_acquire(uint32_t *serial) { return void_android_window_current(serial, 0); }
void void_android_window_ack(uint32_t serial) { pthread_mutex_lock(&g_win_lock); g_window_acked = serial; pthread_mutex_unlock(&g_win_lock); }
void void_android_screen_size(int *w, int *h) { if (w) *w = g_win_w; if (h) *h = g_win_h; }
int void_android_display_size(int *w, int *h) { if (w) *w = g_win_w; if (h) *h = g_win_h; return 1; }
static _Atomic int g_ui_scale_pending = -1;   /* valor pedido no launcher, -1 = nada */
static _Atomic int g_ui_scale_tries = 0;      /* tentativas ja feitas para o pedido atual */
static _Atomic int g_camera_modifier = 0;     /* Alt ou Shift pressionado: vertical vira angulo */

static int s2p_camera_modifier_held(void) { return atomic_load(&g_camera_modifier) != 0; }
static void s2p_camera_modifier_set(UIKeyModifierFlags flags) {
    atomic_store(&g_camera_modifier, (flags & (UIKeyModifierAlternate | UIKeyModifierShift)) != 0);
}
static _Atomic uint64_t g_perf_frames = 0;
static _Atomic uint64_t g_fps_hud_frames = 0;
static _Atomic int g_fps_hud_enabled = 0;
static double g_perf_peak_mb = 0.0;
void void_android_frame_presented(void) {
    uint64_t frame = atomic_fetch_add_explicit(&g_perf_frames, 1, memory_order_relaxed) + 1;
    if (atomic_load_explicit(&g_fps_hud_enabled, memory_order_relaxed))
        atomic_fetch_add_explicit(&g_fps_hud_frames, 1, memory_order_relaxed);

    int pending = atomic_load_explicit(&g_ui_scale_pending, memory_order_relaxed);
    if (pending < 100) return;
    /* a UI do jogo pode nao existir nos primeiros frames: tenta a cada 45 frames,
     * ate 120 vezes (~90 s), e desiste em vez de insistir para sempre */
    if (frame < 60 || (frame % 45) != 0) return;
    if (atomic_load_explicit(&g_ui_scale_tries, memory_order_relaxed) >= 120) return;
    atomic_fetch_add_explicit(&g_ui_scale_tries, 1, memory_order_relaxed);
    dispatch_async(dispatch_get_main_queue(), ^{
        int value = atomic_load(&g_ui_scale_pending);
        if (value < 100) return;
        if (s2_ui_scale() == value) {
            atomic_store(&g_ui_scale_pending, -1);
            fprintf(stderr, "[ui-scale] frame=%llu value=%d already applied\n", (unsigned long long)frame, value);
            return;
        }
        int accepted = s2_touch_ui_command(S2_UI_SCALE, (uint32_t)value);
        fprintf(stderr, "[ui-scale] frame=%llu value=%d accepted=%d current=%d try=%d\n",
                (unsigned long long)frame, value, accepted, s2_ui_scale(),
                atomic_load_explicit(&g_ui_scale_tries, memory_order_relaxed));
    });
}

static void start_perf_logger(NSString *baseSims) {
    NSString *perfPath = [baseSims stringByAppendingPathComponent:@"perf.log"];
    FILE *pf = fopen(perfPath.UTF8String, "w");
    if (!pf) return;
    fprintf(pf, "sec,fps,ram_mb,peak_mb,avail_mb,thermal\n");
    fflush(pf);
    dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
    static dispatch_source_t timer;
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), 5 * NSEC_PER_SEC, 200 * NSEC_PER_MSEC);
    __block uint64_t sec = 0;
    dispatch_source_set_event_handler(timer, ^{
        sec += 5;
        uint64_t frames = atomic_exchange_explicit(&g_perf_frames, 0, memory_order_relaxed);
        double fps = (double)frames / 5.0;
        task_vm_info_data_t vm;
        mach_msg_type_number_t cnt = TASK_VM_INFO_COUNT;
        double ram_mb = 0.0;
        if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &cnt) == KERN_SUCCESS) {
            ram_mb = (double)vm.phys_footprint / (1024.0 * 1024.0);
        }
        if (ram_mb > g_perf_peak_mb) g_perf_peak_mb = ram_mb;
        double avail_mb = (double)os_proc_available_memory() / (1024.0 * 1024.0);
        int therm = (int)[NSProcessInfo processInfo].thermalState;
        fprintf(pf, "%llu,%.1f,%.1f,%.1f,%.1f,%d\n", (unsigned long long)sec, fps, ram_mb, g_perf_peak_mb, avail_mb, therm);
        fflush(pf);
    });
    dispatch_resume(timer);
}

static UIWindow *ios_active_window(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        for (UIWindow *window in windowScene.windows)
            if (window.isKeyWindow) return window;
        if (windowScene.windows.firstObject) return windowScene.windows.firstObject;
    }
    return nil;
}

static void start_fps_hud(NSString *baseSims) {
    NSString *flag = [baseSims stringByAppendingPathComponent:@"fps_hud_enable"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:flag]) return;
    atomic_store_explicit(&g_fps_hud_enabled, 1, memory_order_relaxed);
    dispatch_queue_t queue = dispatch_get_main_queue();
    static dispatch_source_t timer;
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                              NSEC_PER_SEC, 100 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(timer, ^{
        uint64_t fps = atomic_exchange_explicit(&g_fps_hud_frames, 0, memory_order_relaxed);
        UIWindow *window = ios_active_window();
        if (!window) return;
        static UILabel *hud;
        if (!hud) {
            hud = [[UILabel alloc] init];
            hud.tag = 0x50324650;
            hud.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightBold];
            hud.textColor = UIColor.whiteColor;
            hud.backgroundColor = [UIColor colorWithWhite:0 alpha:0.70];
            hud.textAlignment = NSTextAlignmentCenter;
            hud.layer.cornerRadius = 8;
            hud.clipsToBounds = YES;
            hud.userInteractionEnabled = NO;
            [hud.widthAnchor constraintEqualToConstant:92].active = YES;
            [hud.heightAnchor constraintEqualToConstant:28].active = YES;
        }
        if (hud.superview != window) {
            [hud removeFromSuperview];
            hud.translatesAutoresizingMaskIntoConstraints = NO;
            [window addSubview:hud];
            [NSLayoutConstraint activateConstraints:@[
                [hud.topAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.topAnchor constant:8],
                [hud.leadingAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.leadingAnchor constant:10],
            ]];
        }
        hud.text = [NSString stringWithFormat:@"%.0f FPS", (double)fps];
        [window bringSubviewToFront:hud];
    });
    dispatch_resume(timer);
}

int void_android_game_started(void) { return atomic_load(&g_game_started); }
void void_android_renderer_failed(const char *r, int l, int rec) { void_log("[ios-render-fail] %s (%d,%d)", r ? r : "", l, rec); }
void void_android_game_exited(int code) { exit(code); }
static int ios_vk_unavail(s2r_device *d) { (void)d; s2r_fail_note("iOS uses ANGLE Metal"); return 0; }
const s2r_backend s2r_vulkan_backend = { .init = ios_vk_unavail };
void s2r_set_vk_kind(int k) { (void)k; }
void s2r_set_vk_driver(int k, const char *p) { (void)k; (void)p; }
int s2r_vk_driver(void) { return S2R_VK_SYSTEM; }
int s2r_vk_active_driver(void) { return S2R_VK_SYSTEM; }

static void *game_thread_main(void *arg) {
    (void)arg;
    atomic_store(&g_game_started, 1);
    int code = void_game_main(g_game_dir, g_data_dir, g_images_dir, 0);
    void_process_exit((uint32_t)code, 0);
    return NULL;
}

static NSString *s2_active_userdata_dir(NSString *base, NSError **error);

static void s2_apply_pack_settings(NSString *baseSims) {
    NSArray<NSString *> *packs = @[
        @"EP1", @"EP2", @"EP3", @"EP4", @"EP5", @"EP6", @"EP7", @"EP8",
        @"SP1", @"SP2", @"SP4", @"SP5", @"SP6", @"SP7"
    ];
    NSString *path = [baseSims stringByAppendingPathComponent:@"disabled_packs.txt"];
    NSString *contents = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    NSMutableSet<NSString *> *disabled = [NSMutableSet set];
    for (NSString *line in [contents componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *code = [[line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] uppercaseString];
        if (code.length) [disabled addObject:code];
    }
    for (NSString *code in packs) {
        NSString *key = [@"PORT_OPTION_PACK_" stringByAppendingString:code];
        setenv(key.UTF8String, [disabled containsObject:code] ? "0" : "1", 1);
    }
}

/* Marca o tamanho de interface escolhido no launcher. A aplicacao acontece
 * nos primeiros frames apresentados, quando a UI do jogo ja existe. */
static void s2p_apply_startup_ui_scale(void) {
    NSInteger stored = [[NSUserDefaults standardUserDefaults] integerForKey:@"S2UIScalePercent"];
    if (stored < 100 || stored > 300) return;
    if (s2_ui_scale() == (int)stored) return;
    atomic_store(&g_ui_scale_tries, 0);
    atomic_store(&g_ui_scale_pending, (int)stored);
    fprintf(stderr, "[ui-scale] pending=%ld current=%d\n", (long)stored, s2_ui_scale());
}

static void start_game_once(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *docDir = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString *cacheBase = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
        NSString *baseSims = [docDir stringByAppendingPathComponent:@"Sims2"];
        NSString *gamePath = [baseSims stringByAppendingPathComponent:@"game"];
        NSError *profileError = nil;
        NSString *dataPath = s2_active_userdata_dir(baseSims, &profileError);
        if (!dataPath) {
            NSLog(@"Could not load active save profile: %@", profileError.localizedDescription);
            return;
        }
        NSString *extRuntime = [baseSims stringByAppendingPathComponent:@"runtime"];
        NSString *shaderCache = [cacheBase stringByAppendingPathComponent:@"Sims2Shaders_v2"];
        NSString *bundleRuntime = [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"runtime"];
        (void)bundleRuntime;

        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:gamePath withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:dataPath withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:extRuntime withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:shaderCache withIntermediateDirectories:YES attributes:nil error:nil];
        setenv("S2_PROGRAM_CACHE", "0", 1);
        s2_apply_pack_settings(baseSims);
        start_fps_hud(baseSims);

        NSString *langFile = [dataPath stringByAppendingPathComponent:@"language.txt"];
        NSString *savedLang = [NSString stringWithContentsOfFile:langFile encoding:NSUTF8StringEncoding error:nil];
        savedLang = [savedLang stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (savedLang.length > 0) {
            setenv("S2_STEAM_LANGUAGE", savedLang.UTF8String, 1);
        } else {
            setenv("S2_STEAM_LANGUAGE", "brazilian", 1);
        }

        NSString *bootLogPath = [baseSims stringByAppendingPathComponent:@"boot.log"];
        freopen(bootLogPath.UTF8String, "w", stderr);
        freopen(bootLogPath.UTF8String, "a", stdout);
        setvbuf(stderr, NULL, _IOLBF, 4096);
        setvbuf(stdout, NULL, _IOLBF, 4096);

        NSString *inLogPath = [baseSims stringByAppendingPathComponent:@"input.log"];
        g_input_log = NULL; (void)inLogPath;
        if ([fm fileExistsAtPath:[baseSims stringByAppendingPathComponent:@"perf_enable"]]) start_perf_logger(baseSims);

        NSString *zipFile = [baseSims stringByAppendingPathComponent:@"game.zip"];
        NSString *zmiFile = [baseSims stringByAppendingPathComponent:@"game.zmi"];
        if (![fm fileExistsAtPath:zipFile]) {
            zipFile = [gamePath stringByAppendingPathComponent:@"game.zip"];
            zmiFile = [gamePath stringByAppendingPathComponent:@"game.zmi"];
        }
        if ([fm fileExistsAtPath:zipFile] && [fm fileExistsAtPath:zmiFile]) {
            int zfd = open(zipFile.UTF8String, O_RDONLY);
            if (zfd >= 0) {
                char fdBuf[32];
                snprintf(fdBuf, sizeof(fdBuf), "%d", zfd);
                setenv("PORT_MOUNT_GAME", zmiFile.UTF8String, 1);
                setenv("PORT_MOUNT_FD_GAME", fdBuf, 1);
            }
        }
        NSString *tsBinPath = [gamePath stringByAppendingPathComponent:@"EP9/TSBin"];
        NSString *altBinPath = [baseSims stringByAppendingPathComponent:@"EP9/TSBin"];
        NSString *resPath = extRuntime;
        if ([fm fileExistsAtPath:[extRuntime stringByAppendingPathComponent:@"Sims2EP9.exe"]]) resPath = extRuntime;
        else if ([fm fileExistsAtPath:[tsBinPath stringByAppendingPathComponent:@"Sims2EP9.exe"]]) resPath = tsBinPath;
        else if ([fm fileExistsAtPath:[altBinPath stringByAppendingPathComponent:@"Sims2EP9.exe"]]) resPath = altBinPath;
        snprintf(g_game_dir, sizeof(g_game_dir), "%s", gamePath.UTF8String);
        snprintf(g_data_dir, sizeof(g_data_dir), "%s", dataPath.UTF8String);
        snprintf(g_images_dir, sizeof(g_images_dir), "%s", resPath.UTF8String);

        static char cmdline[2048];
        snprintf(cmdline, sizeof(cmdline), "\"%s/Sims2EP9.exe\"", g_images_dir);
        void_command_line = cmdline;
        pthread_create(&g_game_thread, NULL, game_thread_main, NULL);
        s2p_apply_startup_ui_scale();
    });
}

// Mapeamento de teclado físico genérico (USB / Bluetooth) -> Windows VK_*
static uint32_t s2_hid_to_vk(UIKeyboardHIDUsage code) {
    if (code >= UIKeyboardHIDUsageKeyboardA && code <= UIKeyboardHIDUsageKeyboardZ) {
        return (uint32_t)('A' + (code - UIKeyboardHIDUsageKeyboardA));
    }
    if (code >= UIKeyboardHIDUsageKeyboard1 && code <= UIKeyboardHIDUsageKeyboard9) {
        return (uint32_t)('1' + (code - UIKeyboardHIDUsageKeyboard1));
    }
    if (code >= UIKeyboardHIDUsageKeyboardF1 && code <= UIKeyboardHIDUsageKeyboardF12) {
        return (uint32_t)(0x70 + (code - UIKeyboardHIDUsageKeyboardF1));
    }
    if (code >= UIKeyboardHIDUsageKeypad1 && code <= UIKeyboardHIDUsageKeypad9) {
        return (uint32_t)('1' + (code - UIKeyboardHIDUsageKeypad1));
    }
    switch (code) {
        case UIKeyboardHIDUsageKeyboard0:
        case UIKeyboardHIDUsageKeypad0:              return '0';
        case UIKeyboardHIDUsageKeyboardReturnOrEnter:
        case UIKeyboardHIDUsageKeypadEnter:          return 0x0D; // VK_RETURN
        case UIKeyboardHIDUsageKeyboardEscape:       return 0x1B; // VK_ESCAPE
        case UIKeyboardHIDUsageKeyboardDeleteOrBackspace: return 0x08; // VK_BACK
        case UIKeyboardHIDUsageKeyboardDeleteForward: return 0x2E; // VK_DELETE
        case UIKeyboardHIDUsageKeyboardTab:          return 0x09; // VK_TAB
        case UIKeyboardHIDUsageKeyboardSpacebar:     return 0x20; // VK_SPACE
        case UIKeyboardHIDUsageKeyboardCapsLock:     return 0x14; // VK_CAPITAL
        case UIKeyboardHIDUsageKeyboardRightArrow:   return 0x27; // VK_RIGHT
        case UIKeyboardHIDUsageKeyboardLeftArrow:    return 0x25; // VK_LEFT
        case UIKeyboardHIDUsageKeyboardDownArrow:    return 0x28; // VK_DOWN
        case UIKeyboardHIDUsageKeyboardUpArrow:      return 0x26; // VK_UP
        case UIKeyboardHIDUsageKeyboardHome:         return 0x24; // VK_HOME
        case UIKeyboardHIDUsageKeyboardEnd:          return 0x23; // VK_END
        case UIKeyboardHIDUsageKeyboardPageUp:       return 0x21; // VK_PRIOR
        case UIKeyboardHIDUsageKeyboardPageDown:     return 0x22; // VK_NEXT
        case UIKeyboardHIDUsageKeyboardInsert:       return 0x2D; // VK_INSERT
        case UIKeyboardHIDUsageKeyboardHyphen:       return 0xBD; // VK_OEM_MINUS
        case UIKeyboardHIDUsageKeyboardEqualSign:    return 0xBB; // VK_OEM_PLUS
        case UIKeyboardHIDUsageKeyboardOpenBracket:  return 0xDB; // VK_OEM_4
        case UIKeyboardHIDUsageKeyboardCloseBracket: return 0xDD; // VK_OEM_6
        case UIKeyboardHIDUsageKeyboardBackslash:
        case UIKeyboardHIDUsageKeyboardNonUSPound:   return 0xDC; // VK_OEM_5
        case UIKeyboardHIDUsageKeyboardNonUSBackslash: return 0xE2; // VK_OEM_102 (ABNT2/ISO)
        case UIKeyboardHIDUsageKeyboardSemicolon:    return 0xBA; // VK_OEM_1
        case UIKeyboardHIDUsageKeyboardQuote:        return 0xDE; // VK_OEM_7
        case UIKeyboardHIDUsageKeyboardGraveAccentAndTilde: return 0xC0; // VK_OEM_3
        case UIKeyboardHIDUsageKeyboardComma:        return 0xBC; // VK_OEM_COMMA
        case UIKeyboardHIDUsageKeyboardPeriod:       return 0xBE; // VK_OEM_PERIOD
        case UIKeyboardHIDUsageKeyboardSlash:        return 0xBF; // VK_OEM_2
        case UIKeyboardHIDUsageKeypadPlus:           return 0x6B; // VK_ADD
        case UIKeyboardHIDUsageKeypadHyphen:         return 0x6D; // VK_SUBTRACT
        case UIKeyboardHIDUsageKeypadAsterisk:       return 0x6A; // VK_MULTIPLY
        case UIKeyboardHIDUsageKeypadSlash:          return 0x6F; // VK_DIVIDE
        case UIKeyboardHIDUsageKeypadPeriod:         return 0x6E; // VK_DECIMAL
        case UIKeyboardHIDUsageKeyboardLeftShift:
        case UIKeyboardHIDUsageKeyboardRightShift:   return 0x10; // VK_SHIFT
        case UIKeyboardHIDUsageKeyboardLeftControl:
        case UIKeyboardHIDUsageKeyboardRightControl: return 0x11; // VK_CONTROL
        case UIKeyboardHIDUsageKeyboardLeftAlt:
        case UIKeyboardHIDUsageKeyboardRightAlt:     return 0x12; // VK_MENU
        default:                                     return 0;
    }
}

static BOOL s2_is_navigation_or_mod_vk(uint32_t vk) {
    if (vk == 0x09 || vk == 0x10 || vk == 0x11 || vk == 0x12 || vk == 0x14 || vk == 0x1B) return YES;
    if (vk >= 0x21 && vk <= 0x28) return YES;
    if (vk == 0x2D || vk == 0x2E) return YES;
    if (vk >= 0x70 && vk <= 0x7B) return YES;
    return NO;
}

/* ---- HUD do jogo: snapshot de save, idioma e textos ---- */

static NSString *s2p_base_dir(void) {
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [doc stringByAppendingPathComponent:@"Sims2"];
}

static NSString *s2p_text(NSString *pt, NSString *en, NSString *es) {
    NSString *userdata = s2_active_userdata_dir(s2p_base_dir(), nil);
    NSString *value = [NSString stringWithContentsOfFile:[userdata stringByAppendingPathComponent:@"language.txt"]
                                                encoding:NSUTF8StringEncoding error:nil];
    value = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    if ([value hasPrefix:@"english"]) return en;
    if ([value hasPrefix:@"spanish"]) return es;
    return pt;
}

static unsigned long long s2p_path_size(NSString *path) {
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDirectory = NO;
    if (![fm fileExistsAtPath:path isDirectory:&isDirectory]) return 0;
    if (!isDirectory) return [[fm attributesOfItemAtPath:path error:nil][NSFileSize] unsignedLongLongValue];
    unsigned long long total = 0;
    for (NSString *child in [fm enumeratorAtPath:path])
        total += [[fm attributesOfItemAtPath:[path stringByAppendingPathComponent:child] error:nil][NSFileSize] unsignedLongLongValue];
    return total;
}

static NSString *s2p_fmt_bytes(unsigned long long bytes) {
    NSByteCountFormatter *formatter = [[NSByteCountFormatter alloc] init];
    formatter.countStyle = NSByteCountFormatterCountStyleFile;
    return [formatter stringFromByteCount:(long long)bytes];
}

// Copia a pasta do perfil ativo para backups/. O jogo grava no disco quando salva,
// entao o snapshot guarda exatamente o estado que ja esta gravado.
static NSString *s2p_snapshot_save(NSString *label, NSError **error) {
    NSString *base = s2p_base_dir();
    NSError *profileError = nil;
    NSString *userdata = s2_active_userdata_dir(base, &profileError);
    if (!userdata) {
        if (error) *error = profileError;
        return nil;
    }
    NSString *backups = [base stringByAppendingPathComponent:@"backups"];
    [[NSFileManager defaultManager] createDirectoryAtPath:backups withIntermediateDirectories:YES attributes:nil error:nil];
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateFormat = @"yyyy-MM-dd_HH-mm-ss";
    NSString *name = [NSString stringWithFormat:@"Sims2_%@_%@.zip", label, [formatter stringFromDate:[NSDate date]]];
    NSString *destination = [backups stringByAppendingPathComponent:name];

    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] init];
    __block NSError *coordinatorError = nil;
    __block NSError *copyError = nil;
    __block BOOL copied = NO;
    [coordinator coordinateReadingItemAtURL:[NSURL fileURLWithPath:userdata isDirectory:YES]
                                    options:NSFileCoordinatorReadingForUploading
                                      error:&coordinatorError
                                 byAccessor:^(NSURL *newURL) {
        copied = [[NSFileManager defaultManager] copyItemAtURL:newURL
                                                        toURL:[NSURL fileURLWithPath:destination]
                                                        error:&copyError];
    }];
    if (!copied) {
        if (error) *error = coordinatorError ?: copyError;
        return nil;
    }
    return destination;
}

static NSString *s2p_keys_text(void) {
    NSMutableString *text = [NSMutableString string];
    void (^group)(NSString *) = ^(NSString *title) {
        [text appendFormat:@"\n%@\n", title];
    };
    void (^row)(NSString *, NSString *) = ^(NSString *keys, NSString *action) {
        [text appendFormat:@"  %-16@ %@\n", keys, action];
    };
    group(s2p_text(@"TOQUE", @"TOUCH", @"TÁCTIL"));
    row(s2p_text(@"1 toque", @"1 tap", @"1 toque"), s2p_text(@"Clicar", @"Click", @"Clic"));
    row(s2p_text(@"Arrastar", @"Drag", @"Arrastrar"), s2p_text(@"Mover a câmera", @"Move the camera", @"Mover la cámara"));
    row(s2p_text(@"Segurar e arrastar", @"Hold and drag", @"Mantener y arrastrar"), s2p_text(@"Usar ferramentas", @"Use tools", @"Usar herramientas"));
    row(s2p_text(@"Pinça", @"Pinch", @"Pellizcar"), s2p_text(@"Zoom", @"Zoom", @"Zoom"));
    row(s2p_text(@"2 dedos girando", @"2-finger twist", @"2 dedos girando"), s2p_text(@"Girar a câmera", @"Rotate the camera", @"Girar la cámara"));
    row(s2p_text(@"Toque rápido, 2 dedos", @"2-finger quick tap", @"Toque rápido, 2 dedos"), s2p_text(@"Clique direito", @"Right click", @"Clic derecho"));
    row(s2p_text(@"3 dedos", @"3 fingers", @"3 dedos"), s2p_text(@"Girar ou inclinar a câmera", @"Rotate or tilt the camera", @"Girar o inclinar la cámara"));
    group(s2p_text(@"TECLADO — CÂMERA", @"KEYBOARD — CAMERA", @"TECLADO — CÁMARA"));
    row(@",  .", s2p_text(@"Girar a câmera", @"Rotate the camera", @"Girar la cámara"));
    row(@"+  -", s2p_text(@"Zoom (aproximar e afastar)", @"Zoom in and out", @"Zoom (acercar y alejar)"));
    row(@"Ctrl + clique", s2p_text(@"Girar e inclinar", @"Rotate and tilt", @"Girar e inclinar"));
    row(@"Enter", s2p_text(@"Centralizar no Sim", @"Focus the selected Sim", @"Centrar en el Sim"));
    group(s2p_text(@"TECLADO — CINEGRAFISTA", @"KEYBOARD — CAMERAMAN MODE", @"TECLADO — MODO CÁMARA"));
    row(@"Tab", s2p_text(@"Entrar ou sair do modo", @"Enter or leave the mode", @"Entrar o salir del modo"));
    row(@"W A S D", s2p_text(@"Mover a câmera", @"Move the camera", @"Mover la cámara"));
    row(@"Q  E", s2p_text(@"Descer e subir a câmera", @"Lower and raise the camera", @"Bajar y subir la cámara"));
    group(s2p_text(@"TECLADO — VIDA", @"KEYBOARD — LIVE MODE", @"TECLADO — VIDA"));
    row(@"Espaço", s2p_text(@"Próximo Sim", @"Next Sim", @"Siguiente Sim"));
    row(@"F5", s2p_text(@"Opções do jogo", @"Game options", @"Opciones del juego"));
    row(@"Esc", s2p_text(@"Fechar menus e cancelar", @"Close menus and cancel", @"Cerrar menús y cancelar"));
    group(s2p_text(@"TECLADO — COMPRAR E CONSTRUIR", @"KEYBOARD — BUY AND BUILD", @"TECLADO — COMPRAR Y CONSTRUIR"));
    row(@"H", s2p_text(@"Ferramenta mão", @"Hand tool", @"Herramienta mano"));
    row(@"E", s2p_text(@"Conta-gotas", @"Eyedropper", @"Cuentagotas"));
    row(@"R", s2p_text(@"Design / recolorir", @"Design / recolour", @"Diseño / recolorear"));
    row(@"T", s2p_text(@"Vista de cima", @"Top-down view", @"Vista superior"));
    row(@"G", s2p_text(@"Ângulo de 45°", @"45 degree angle", @"Ángulo de 45°"));
    row(@"<  >", s2p_text(@"Girar o objeto em 45°", @"Rotate the object 45°", @"Girar el objeto 45°"));
    row(@"Ctrl+Z / Ctrl+Y", s2p_text(@"Desfazer e refazer", @"Undo and redo", @"Deshacer y rehacer"));
    group(s2p_text(@"TECLADO — TEXTO E CONSOLE", @"KEYBOARD — TEXT AND CONSOLE", @"TECLADO — TEXTO Y CONSOLA"));
    row(@"A–Z 0–9", s2p_text(@"Digitar nas caixas de texto", @"Type in text fields", @"Escribir en los campos"));
    row(@"Enter", s2p_text(@"Confirmar", @"Confirm", @"Confirmar"));
    row(@"Backspace", s2p_text(@"Apagar texto", @"Delete text", @"Borrar texto"));
    row(@"Ctrl+Shift+C", s2p_text(@"Console de cheats", @"Cheat console", @"Consola de trucos"));
    [text appendFormat:@"\n%@\n", s2p_text(@"Pausa e velocidade ficam nos botões de tempo da tela do jogo.",
                                           @"Pause and speed stay on the in-game time buttons.",
                                           @"La pausa y la velocidad siguen en los botones de tiempo del juego.")];
    return text;
}

#import "ios_metal_view.m"

@interface Sims2ViewController : UIViewController <UIGestureRecognizerDelegate>
@property (nonatomic, strong) UIStackView *toolbar;
@property (nonatomic, strong) UIStackView *hudRows;
@property (nonatomic, strong) UIButton *hudToggle;
@property (nonatomic, strong) NSMutableArray<NSLayoutConstraint *> *hudWidthConstraints;
@property (nonatomic, strong) UIButton *uiScaleRow;
@property (nonatomic, strong) UIButton *pitchRow;
@property (nonatomic, strong) UILabel *uiScaleValueLabel;
@property (nonatomic) int uiScaleValue;
@property (nonatomic) BOOL hudLayoutApplied;
@property (nonatomic, strong) UIButton *orbitBtn;
@property (nonatomic, strong) UIStackView *placementStack;
@property (nonatomic, strong) UILabel *placementCostLabel;
@property (nonatomic, strong) UIStackView *heightRow;
@property (nonatomic, strong) NSTimer *previewTimer;
@property (nonatomic, strong) UIImpactFeedbackGenerator *haptics;
@property (nonatomic, assign) BOOL lastPreviewShown;
@property (nonatomic, assign) CGPoint lastPan;
@property (nonatomic, strong) NSMutableSet<NSNumber *> *activeHidCodes;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSNumber *> *keyRefCounts;
@end

@implementation Sims2ViewController
- (void)loadView { self.view = [[Sims2MetalView alloc] initWithFrame:[UIScreen mainScreen].bounds]; }
- (BOOL)canBecomeFirstResponder { return YES; }
- (BOOL)prefersStatusBarHidden { return YES; }
- (UIRectEdge)preferredScreenEdgesDeferringSystemGestures { return UIRectEdgeAll; }
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b { (void)a; (void)b; return YES; }

- (void)styleHudButton:(UIButton *)button
                  title:(NSString *)title
                  color:(UIColor *)background {
    UIButtonConfiguration *configuration = [UIButtonConfiguration plainButtonConfiguration];
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(7, 12, 7, 14);
    configuration.baseForegroundColor = [UIColor whiteColor];
    configuration.attributedTitle = [[NSAttributedString alloc]
        initWithString:title
            attributes:@{NSFontAttributeName: [UIFont boldSystemFontOfSize:13],
                         NSForegroundColorAttributeName: [UIColor whiteColor]}];
    configuration.background.backgroundColor = background;
    configuration.background.cornerRadius = 10;
    button.configuration = configuration;
    button.layer.cornerRadius = 10;
    button.layer.borderWidth = 1;
    button.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.25].CGColor;
}

- (UIButton *)makeHudRow:(NSString *)icon title:(NSString *)title tag:(NSInteger)tag {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [self styleHudButton:button
                   title:[NSString stringWithFormat:@"%@   %@", icon, title]
                   color:[[UIColor blackColor] colorWithAlphaComponent:0.55]];
    button.tag = tag;
    UIButtonConfiguration *configuration = button.configuration;
    configuration.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
    button.configuration = configuration;
    [button addTarget:self action:@selector(onHudBtn:) forControlEvents:UIControlEventTouchUpInside];
    if (!self.hudWidthConstraints) self.hudWidthConstraints = [NSMutableArray array];
    NSLayoutConstraint *width = [button.widthAnchor constraintEqualToConstant:178.0];
    width.active = YES;
    [self.hudWidthConstraints addObject:width];
    return button;
}

- (void)updateHudToggleTitle {
    NSString *title = self.hudRows.hidden
        ? [NSString stringWithFormat:@"☰   %@", s2p_text(@"Opções", @"Options", @"Opciones")]
        : [NSString stringWithFormat:@"⌃   %@", s2p_text(@"Recolher", @"Collapse", @"Contraer")];
    [self styleHudButton:self.hudToggle
                   title:title
                   color:[UIColor colorWithRed:0.15 green:0.25 blue:0.46 alpha:0.93]];
}

- (void)onToggleHudPanel {
    BOOL collapsing = !self.hudRows.hidden;
    if (collapsing) {
        [UIView animateWithDuration:0.18 animations:^{
            self.hudRows.alpha = 0.0;
            self.hudRows.transform = CGAffineTransformMakeTranslation(0, -18);
        } completion:^(BOOL finished) {
            (void)finished;
            self.hudRows.hidden = YES;
            self.hudRows.alpha = 1.0;
            self.hudRows.transform = CGAffineTransformIdentity;
            [self updateHudToggleTitle];
        }];
    } else {
        self.hudRows.hidden = NO;
        self.uiScaleValue = s2_ui_scale();
        [self updateUiScaleRowTitle];
        self.hudRows.alpha = 0.0;
        self.hudRows.transform = CGAffineTransformMakeTranslation(0, -18);
        [UIView animateWithDuration:0.18 animations:^{
            self.hudRows.alpha = 1.0;
            self.hudRows.transform = CGAffineTransformIdentity;
        }];
        [self updateHudToggleTitle];
    }
}

- (UIButton *)makeCircleBtn:(NSString *)symbol fallback:(NSString *)fallback size:(CGFloat)size bg:(UIColor *)bg fg:(UIColor *)fg action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.translatesAutoresizingMaskIntoConstraints = NO;
    b.backgroundColor = bg;
    b.tintColor = fg;
    b.layer.cornerRadius = size * 0.5;
    b.layer.shadowColor = [UIColor blackColor].CGColor;
    b.layer.shadowOpacity = 0.28f;
    b.layer.shadowRadius = 6.0f;
    b.layer.shadowOffset = CGSizeMake(0, 2);
    if (@available(iOS 13.0, *)) {
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:size * 0.40 weight:UIImageSymbolWeightSemibold];
        UIImage *img = [UIImage systemImageNamed:symbol withConfiguration:cfg];
        if (img) {
            [b setImage:img forState:UIControlStateNormal];
        } else {
            [b setTitle:fallback forState:UIControlStateNormal];
            [b setTitleColor:fg forState:UIControlStateNormal];
            b.titleLabel.font = [UIFont boldSystemFontOfSize:size * 0.42];
        }
    } else {
        [b setTitle:fallback forState:UIControlStateNormal];
        [b setTitleColor:fg forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont boldSystemFontOfSize:size * 0.42];
    }
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [NSLayoutConstraint activateConstraints:@[
        [b.widthAnchor constraintEqualToConstant:size],
        [b.heightAnchor constraintEqualToConstant:size],
    ]];
    return b;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.hudLayoutApplied) return;
    self.hudLayoutApplied = YES;

    CGSize size = self.view.bounds.size;
    BOOL compact = size.height < 500.0;
    CGFloat rowWidth = compact ? MIN(152.0, size.width * 0.42) : 178.0;
    for (NSLayoutConstraint *constraint in self.hudWidthConstraints) constraint.constant = rowWidth;

    CGFloat rowsHeight = self.hudRows.arrangedSubviews.count * 34.0;
    if (compact || rowsHeight > size.height * 0.55) {
        self.hudRows.hidden = YES;
        [self updateHudToggleTitle];
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.activeHidCodes = [NSMutableSet set];
    self.keyRefCounts = [NSMutableDictionary dictionary];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(onAppWillResignActive)
                                                 name:UIApplicationWillResignActiveNotification
                                               object:nil];

    if (@available(iOS 10.0, *)) {
        self.haptics = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    }

    self.orbitBtn = [self makeHudRow:@"🎥" title:s2p_text(@"Órbita", @"Orbit", @"Órbita") tag:9];
    self.uiScaleValue = s2_ui_scale();
    self.pitchRow = [self makeHudRow:@"↕"
                                title:s2p_text(@"Ângulo (2 dedos)", @"Pitch (2 fingers)", @"Ángulo (2 dedos)")
                                  tag:14];
    if (((Sims2MetalView *)self.view).scrollPitchMode) {
        [self styleHudButton:self.pitchRow
                       title:[NSString stringWithFormat:@"↕   %@", s2p_text(@"Ângulo (2 dedos)", @"Pitch (2 fingers)", @"Ángulo (2 dedos)")]
                       color:[[UIColor systemBlueColor] colorWithAlphaComponent:0.85]];
        UIButtonConfiguration *configuration = self.pitchRow.configuration;
        configuration.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
        self.pitchRow.configuration = configuration;
    }
    self.uiScaleRow = [self makeHudRow:@"📐"
                                 title:[NSString stringWithFormat:@"%@ %d%%", s2p_text(@"Interface", @"Interface", @"Interfaz"), self.uiScaleValue]
                                   tag:13];
    NSArray *rows = @[
        self.orbitBtn,
        [self makeHudRow:@"↻" title:s2p_text(@"Girar câmera", @"Rotate camera", @"Girar cámara") tag:2],
        [self makeHudRow:@"⏸" title:s2p_text(@"Pausar", @"Pause", @"Pausar") tag:3],
        [self makeHudRow:@"1x" title:s2p_text(@"Velocidade 1x", @"Speed 1x", @"Velocidad 1x") tag:4],
        [self makeHudRow:@"2x" title:s2p_text(@"Velocidade 2x", @"Speed 2x", @"Velocidad 2x") tag:5],
        [self makeHudRow:@"3x" title:s2p_text(@"Velocidade 3x", @"Speed 3x", @"Velocidad 3x") tag:6],
        [self makeHudRow:@"⌨️" title:s2p_text(@"Teclado", @"Keyboard", @"Teclado") tag:7],
        [self makeHudRow:@"💾" title:s2p_text(@"Salvar", @"Save", @"Guardar") tag:10],
        [self makeHudRow:@"📖" title:s2p_text(@"Teclas", @"Keys", @"Teclas") tag:11],
        self.uiScaleRow,
        self.pitchRow,
        [self makeHudRow:@"🏠" title:s2p_text(@"Sair do jogo", @"Leave game", @"Salir del juego") tag:12],
    ];
    self.hudRows = [[UIStackView alloc] initWithArrangedSubviews:rows];
    self.hudRows.axis = UILayoutConstraintAxisVertical;
    self.hudRows.spacing = 5;
    self.hudRows.alignment = UIStackViewAlignmentTrailing;

    self.hudToggle = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.hudToggle addTarget:self action:@selector(onToggleHudPanel) forControlEvents:UIControlEventTouchUpInside];
    if (!self.hudWidthConstraints) self.hudWidthConstraints = [NSMutableArray array];
    NSLayoutConstraint *toggleWidth = [self.hudToggle.widthAnchor constraintEqualToConstant:178.0];
    toggleWidth.active = YES;
    [self.hudWidthConstraints addObject:toggleWidth];
    [self updateHudToggleTitle];

    self.toolbar = [[UIStackView alloc] initWithArrangedSubviews:@[self.hudToggle, self.hudRows]];
    self.toolbar.axis = UILayoutConstraintAxisVertical;
    self.toolbar.spacing = 6;
    self.toolbar.alignment = UIStackViewAlignmentTrailing;
    self.toolbar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.toolbar];
    [NSLayoutConstraint activateConstraints:@[
        [self.toolbar.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:8],
        [self.toolbar.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-12],
    ]];

    UIColor *navyBg = [UIColor colorWithRed:0.15 green:0.25 blue:0.46 alpha:0.93];
    UIColor *lightBg = [UIColor colorWithRed:0.86 green:0.90 blue:0.97 alpha:0.95];
    UIColor *darkFg = [UIColor colorWithRed:0.10 green:0.14 blue:0.24 alpha:1.0];

    self.placementCostLabel = [[UILabel alloc] init];
    self.placementCostLabel.font = [UIFont boldSystemFontOfSize:17];
    self.placementCostLabel.textColor = [UIColor whiteColor];
    self.placementCostLabel.textAlignment = NSTextAlignmentCenter;
    self.placementCostLabel.shadowColor = [[UIColor blackColor] colorWithAlphaComponent:0.75];
    self.placementCostLabel.shadowOffset = CGSizeMake(0, 1);
    self.placementCostLabel.text = @"";

    UIButton *heightUpBtn = [self makeCircleBtn:@"chevron.up" fallback:@"▲" size:36 bg:navyBg fg:[UIColor whiteColor] action:@selector(onHeightUp)];
    UIButton *heightDownBtn = [self makeCircleBtn:@"chevron.down" fallback:@"▼" size:36 bg:navyBg fg:[UIColor whiteColor] action:@selector(onHeightDown)];
    self.heightRow = [[UIStackView alloc] initWithArrangedSubviews:@[heightUpBtn, heightDownBtn]];
    self.heightRow.axis = UILayoutConstraintAxisHorizontal;
    self.heightRow.spacing = 6;
    self.heightRow.hidden = YES;

    UIButton *rotateBtn = [self makeCircleBtn:@"arrow.counterclockwise" fallback:@"↻" size:58 bg:navyBg fg:[UIColor whiteColor] action:@selector(onPlacementRotate)];
    UIButton *confirmBtn = [self makeCircleBtn:@"checkmark" fallback:@"✓" size:58 bg:lightBg fg:darkFg action:@selector(onPlacementConfirm)];
    UIButton *cancelBtn = [self makeCircleBtn:@"xmark" fallback:@"✕" size:58 bg:lightBg fg:darkFg action:@selector(onPlacementCancel)];

    self.placementStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        self.placementCostLabel,
        self.heightRow,
        rotateBtn,
        confirmBtn,
        cancelBtn,
    ]];
    self.placementStack.axis = UILayoutConstraintAxisVertical;
    self.placementStack.alignment = UIStackViewAlignmentCenter;
    self.placementStack.spacing = 10;
    self.placementStack.translatesAutoresizingMaskIntoConstraints = NO;
    self.placementStack.hidden = YES;
    self.placementStack.alpha = 0.0;
    [self.view addSubview:self.placementStack];
    [NSLayoutConstraint activateConstraints:@[
        [self.placementStack.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-16],
        [self.placementStack.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor constant:-8],
    ]];

    __weak Sims2ViewController *weakSelf = self;
    self.previewTimer = [NSTimer scheduledTimerWithTimeInterval:0.10 repeats:YES block:^(NSTimer * _Nonnull t) {
        (void)t;
        [weakSelf updatePlacementHUD];
    }];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // Permite receber teclas de teclado físico sem abrir o teclado virtual
    if (![self.view isFirstResponder] && ![self isFirstResponder]) {
        [self becomeFirstResponder];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self releaseAllKeyboardKeys];
    [(Sims2MetalView *)self.view releaseAllPointerInputs];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self.previewTimer invalidate];
    self.previewTimer = nil;
}

- (void)onAppWillResignActive {
    [self releaseAllKeyboardKeys];
    [(Sims2MetalView *)self.view releaseAllPointerInputs];
}

- (void)releaseAllKeyboardKeys {
    for (NSNumber *vkNum in [self.keyRefCounts.allKeys copy]) {
        void_input_key((uint32_t)vkNum.unsignedIntValue, 0);
    }
    [self.keyRefCounts removeAllObjects];
    [self.activeHidCodes removeAllObjects];
}

- (NSSet<UIPress *> *)handlePhysicalPresses:(NSSet<UIPress *> *)presses isDown:(BOOL)isDown {
    NSMutableSet<UIPress *> *unhandled = [NSMutableSet set];
    BOOL textMode = [self.view isFirstResponder];

    for (UIPress *press in presses) {
        UIKey *key = press.key;
        if (!key) {
            [unhandled addObject:press];
            continue;
        }
        // Preserva atalhos do iPadOS (Cmd+Tab, Cmd+H, etc.)
        if (key.modifierFlags & UIKeyModifierCommand) {
            [unhandled addObject:press];
            continue;
        }
        UIKeyboardHIDUsage hid = key.keyCode;
        uint32_t vk = s2_hid_to_vk(hid);
        if (vk == 0) {
            [unhandled addObject:press];
            continue;
        }
        BOOL hasCtrlOrAlt = (key.modifierFlags & (UIKeyModifierControl | UIKeyModifierAlternate)) != 0;
        // Se o teclado virtual (UIKeyInput) estiver aberto para digitação, deixa letras/Enter/Backspace com insertText:
        if (textMode && !hasCtrlOrAlt && !s2_is_navigation_or_mod_vk(vk)) {
            [unhandled addObject:press];
            continue;
        }

        NSNumber *hidKey = @((NSInteger)hid);
        NSNumber *vkKey = @(vk);
        if (isDown) {
            if ([self.activeHidCodes containsObject:hidKey]) continue;
            [self.activeHidCodes addObject:hidKey];
            NSInteger cnt = self.keyRefCounts[vkKey].integerValue;
            self.keyRefCounts[vkKey] = @(cnt + 1);
            if (cnt == 0) void_input_key(vk, 1);
        } else {
            if (![self.activeHidCodes containsObject:hidKey]) continue;
            [self.activeHidCodes removeObject:hidKey];
            NSInteger cnt = self.keyRefCounts[vkKey].integerValue - 1;
            if (cnt <= 0) {
                [self.keyRefCounts removeObjectForKey:vkKey];
                void_input_key(vk, 0);
            } else {
                self.keyRefCounts[vkKey] = @(cnt);
            }
        }
    }
    return unhandled;
}

- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    s2p_camera_modifier_set(event.modifierFlags);
    NSSet<UIPress *> *unhandled = [self handlePhysicalPresses:presses isDown:YES];
    if (unhandled.count > 0) [super pressesBegan:unhandled withEvent:event];
}

- (void)pressesEnded:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    s2p_camera_modifier_set(event.modifierFlags);
    NSSet<UIPress *> *unhandled = [self handlePhysicalPresses:presses isDown:NO];
    if (unhandled.count > 0) [super pressesEnded:unhandled withEvent:event];
}

- (void)pressesCancelled:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    s2p_camera_modifier_set(event.modifierFlags);
    NSSet<UIPress *> *unhandled = [self handlePhysicalPresses:presses isDown:NO];
    if (unhandled.count > 0) [super pressesCancelled:unhandled withEvent:event];
}

- (void)updatePlacementHUD {
    Sims2MetalView *v = (Sims2MetalView *)self.view;
    uint64_t token = s2_touch_tool_token();
    BOOL active = token && s2_touch_object_preview(token);

    if (active != v.previewActive) {
        v.previewActive = active;
        if (!active) {
            v.hasPreviewPt = NO;
            v.previewTouchOnWorld = NO;
        }
    }
    v.activeToolToken = active ? token : 0;

    if (active) {
        int cost = s2_touch_object_cost();
        if (cost >= 0) {
            self.placementCostLabel.text = [NSString stringWithFormat:@"§ %d", cost];
            self.placementCostLabel.hidden = NO;
        } else {
            self.placementCostLabel.hidden = YES;
        }
        self.heightRow.hidden = !s2_touch_object_height_capable(token);
    }

    if (active != self.lastPreviewShown) {
        self.lastPreviewShown = active;
        if (active) {
            self.placementStack.hidden = NO;
            [UIView animateWithDuration:0.16 animations:^{ self.placementStack.alpha = 1.0; }];
        } else {
            [UIView animateWithDuration:0.14 animations:^{ self.placementStack.alpha = 0.0; } completion:^(BOOL finished) {
                (void)finished;
                if (!self.lastPreviewShown) self.placementStack.hidden = YES;
            }];
        }
    }
}

- (void)onPlacementRotate {
    [self.haptics impactOccurred];
    [(Sims2MetalView *)self.view rotatePlacement];
}

- (void)onPlacementConfirm {
    [self.haptics impactOccurred];
    [(Sims2MetalView *)self.view confirmPlacement];
}

- (void)onPlacementCancel {
    [self.haptics impactOccurred];
    [(Sims2MetalView *)self.view cancelPlacement];
}

- (void)onHeightUp {
    [self.haptics impactOccurred];
    [(Sims2MetalView *)self.view adjustPlacementHeight:1];
}

- (void)onHeightDown {
    [self.haptics impactOccurred];
    [(Sims2MetalView *)self.view adjustPlacementHeight:-1];
}

- (void)showHudAlert:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)onSaveSnapshot {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        NSString *path = s2p_snapshot_save(@"Save", &error);
        unsigned long long size = path ? s2p_path_size(path) : 0;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!path) {
                [self showHudAlert:s2p_text(@"Não deu para salvar", @"Could not save", @"No se pudo guardar")
                           message:error.localizedDescription ?: @"-"];
                return;
            }
            [self showHudAlert:s2p_text(@"Save atualizado", @"Save updated", @"Partida actualizada")
                       message:[NSString stringWithFormat:
                                s2p_text(@"Snapshot criado: %@ (%@).\n\nEle guarda o estado que o jogo já gravou no disco e aparece em Backups, na aba inicial do launcher. O que o jogo ainda não gravou continua só na memória: para gravar o lote atual, use o Salvar do menu do jogo.",
                                         @"Snapshot created: %@ (%@).\n\nIt holds the state the game already wrote to disk and shows up under Backups on the launcher Home tab. Whatever the game has not written yet lives only in memory: to write the current lot, use the game's own Save.",
                                         @"Copia creada: %@ (%@).\n\nGuarda el estado que el juego ya escribió al disco y aparece en Copias, en la pestaña inicial del launcher. Lo que el juego aún no escribió sigue solo en memoria: para guardar el solar actual, usa el Guardar del juego."),
                                path.lastPathComponent, s2p_fmt_bytes(size)]];
        });
    });
}

- (void)onShowKeyReference {
    UIViewController *controller = [[UIViewController alloc] init];
    controller.view.backgroundColor = [UIColor colorWithRed:0.06 green:0.09 blue:0.17 alpha:1.0];
    controller.title = s2p_text(@"Teclas e controles", @"Keys and controls", @"Teclas y controles");
    UITextView *textView = [[UITextView alloc] initWithFrame:controller.view.bounds];
    textView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    textView.editable = NO;
    textView.backgroundColor = UIColor.clearColor;
    textView.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.92];
    textView.font = [UIFont monospacedSystemFontOfSize:12.5 weight:UIFontWeightRegular];
    textView.textContainerInset = UIEdgeInsetsMake(16, 16, 32, 16);
    textView.text = s2p_keys_text();
    [controller.view addSubview:textView];
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:controller];
    navigation.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    controller.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonItemStyleDone
                                                      target:self
                                                      action:@selector(dismissKeyReference)];
    [self presentViewController:navigation animated:YES completion:nil];
}

- (void)dismissKeyReference {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)updateUiScaleRowTitle {
    if (!self.uiScaleRow) return;
    [self styleHudButton:self.uiScaleRow
                   title:[NSString stringWithFormat:@"📐   %@ %d%%",
                          s2p_text(@"Interface", @"Interface", @"Interfaz"), self.uiScaleValue]
                   color:[[UIColor blackColor] colorWithAlphaComponent:0.55]];
    UIButtonConfiguration *configuration = self.uiScaleRow.configuration;
    configuration.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
    self.uiScaleRow.configuration = configuration;
}

- (void)onShowUiScale {
    self.uiScaleValue = s2_ui_scale();
    [self updateUiScaleRowTitle];
    UIViewController *controller = [[UIViewController alloc] init];
    controller.view.backgroundColor = [UIColor colorWithRed:0.06 green:0.09 blue:0.17 alpha:1.0];
    controller.title = s2p_text(@"Tamanho da interface", @"Interface size", @"Tamaño de la interfaz");
    controller.preferredContentSize = CGSizeMake(380, 190);
    controller.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonItemStyleDone
                                                      target:self
                                                      action:@selector(dismissUiScale)];

    UILabel *valueLabel = [[UILabel alloc] init];
    valueLabel.text = [NSString stringWithFormat:@"%d%%", self.uiScaleValue];
    valueLabel.font = [UIFont boldSystemFontOfSize:34];
    valueLabel.textColor = [UIColor whiteColor];
    valueLabel.textAlignment = NSTextAlignmentCenter;
    valueLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.uiScaleValueLabel = valueLabel;

    UISlider *slider = [[UISlider alloc] init];
    slider.minimumValue = 100.0f;
    slider.maximumValue = 250.0f;
    slider.value = (float)self.uiScaleValue;
    slider.continuous = NO;
    slider.translatesAutoresizingMaskIntoConstraints = NO;
    [slider addTarget:self action:@selector(onUiScaleSlider:) forControlEvents:UIControlEventValueChanged];

    UILabel *hint = [[UILabel alloc] init];
    hint.text = s2p_text(@"Vale assim que o jogo redesenha a interface. Se nada mudar, saia para o launcher e entre de novo: o jogo guarda a escolha.",
                         @"Takes effect once the game redraws its interface. If nothing changes, leave to the launcher and open the game again: the choice is kept.",
                         @"Se aplica cuando el juego redibuja la interfaz. Si nada cambia, sal al launcher y entra otra vez: el juego guarda la elección.");
    hint.font = [UIFont systemFontOfSize:12];
    hint.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.60];
    hint.numberOfLines = 0;
    hint.textAlignment = NSTextAlignmentCenter;
    hint.translatesAutoresizingMaskIntoConstraints = NO;

    [controller.view addSubview:valueLabel];
    [controller.view addSubview:slider];
    [controller.view addSubview:hint];
    UILayoutGuide *safe = controller.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [valueLabel.topAnchor constraintEqualToAnchor:safe.topAnchor constant:28],
        [valueLabel.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [valueLabel.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
        [slider.topAnchor constraintEqualToAnchor:valueLabel.bottomAnchor constant:18],
        [slider.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:28],
        [slider.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-28],
        [hint.topAnchor constraintEqualToAnchor:slider.bottomAnchor constant:16],
        [hint.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:20],
        [hint.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-20],
    ]];

    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:controller];
    navigation.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    if (navigation.sheetPresentationController) {
        navigation.sheetPresentationController.detents = @[UISheetPresentationControllerDetent.mediumDetent];
        navigation.sheetPresentationController.prefersGrabberVisible = YES;
    }
    [self presentViewController:navigation animated:YES completion:nil];
}

- (void)onUiScaleSlider:(UISlider *)slider {
    int value = (int)(lroundf(slider.value / 25.0f) * 25);
    if (value < 100) value = 100;
    if (value > 250) value = 250;
    slider.value = (float)value;
    self.uiScaleValue = value;
    atomic_store(&g_ui_scale_pending, -1);
    [[NSUserDefaults standardUserDefaults] setInteger:value forKey:@"S2UIScalePercent"];
    self.uiScaleValueLabel.text = [NSString stringWithFormat:@"%d%%", value];
    [self updateUiScaleRowTitle];
    if (!s2_touch_ui_command(S2_UI_SCALE, (uint32_t)value))
        self.uiScaleValueLabel.text = [NSString stringWithFormat:@"%d%% …", value];
}

- (void)dismissUiScale {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)onQuitToLauncher {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:s2p_text(@"Sair do jogo", @"Leave the game", @"Salir del juego")
                                                                  message:s2p_text(@"Você quer sair agora e voltar para o launcher?", @"Do you want to leave now and go back to the launcher?", @"¿Quieres salir ahora y volver al launcher?")
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:s2p_text(@"Cancelar", @"Cancel", @"Cancelar")
                                              style:UIAlertActionStyleCancel handler:nil]];
    __weak Sims2ViewController *weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:s2p_text(@"Sair", @"Leave", @"Salir")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        (void)action;
        [weakSelf askAboutUnsavedProgress];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)askAboutUnsavedProgress {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:s2p_text(@"O jogo não foi salvo", @"The game was not saved", @"El juego no se guardó")
                                                                  message:s2p_text(@"O que você fez desde o último salvamento em jogo será perdido. Quer atualizar o save antes de sair?",
                                                                                   @"Whatever you did since the last in-game save will be lost. Do you want to update the save before leaving?",
                                                                                   @"Lo que hiciste desde el último guardado en el juego se perderá. ¿Quieres actualizar la partida antes de salir?")
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:s2p_text(@"Cancelar", @"Cancel", @"Cancelar")
                                              style:UIAlertActionStyleCancel handler:nil]];
    __weak Sims2ViewController *weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:s2p_text(@"Sair sem salvar", @"Leave without saving", @"Salir sin guardar")
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
        (void)action;
        [weakSelf finishQuitWithSnapshot:nil];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:s2p_text(@"Salvar e sair", @"Save and leave", @"Guardar y salir")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        (void)action;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *error = nil;
            NSString *path = s2p_snapshot_save(@"Exit", &error);
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf finishQuitWithSnapshot:path ?: @""];
            });
        });
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)finishQuitWithSnapshot:(NSString *)snapshotPath {
    NSString *message = snapshotPath.length > 0
        ? [NSString stringWithFormat:
            s2p_text(@"Save atualizado: %@.\n\nO app vai fechar agora. Abra ele de novo para voltar ao launcher.",
                     @"Save updated: %@.\n\nThe app closes now. Open it again to get back to the launcher.",
                     @"Partida actualizada: %@.\n\nLa app se cerrará ahora. Ábrela de nuevo para volver al launcher."),
            snapshotPath.lastPathComponent]
        : s2p_text(@"Saindo sem salvar.\n\nO app vai fechar agora. Abra ele de novo para voltar ao launcher.",
                   @"Leaving without saving.\n\nThe app closes now. Open it again to get back to the launcher.",
                   @"Saliendo sin guardar.\n\nLa app se cerrará ahora. Ábrela de nuevo para volver al launcher.");
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:s2p_text(@"Fechando o jogo", @"Closing the game", @"Cerrando el juego")
                                                                  message:message
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:s2p_text(@"Fechar", @"Close", @"Cerrar")
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        (void)action;
        exit(0);
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)onHudBtn:(UIButton *)sender {
    Sims2MetalView *v = (Sims2MetalView *)self.view;
    switch (sender.tag) {
        case 2: pulse_key(0xBE); break;
        case 3: pulse_key('P'); break;
        case 4: pulse_key('1'); break;
        case 5: pulse_key('2'); break;
        case 6: pulse_key('3'); break;
        case 7:
            if ([v isFirstResponder]) {
                [v resignFirstResponder];
                [self becomeFirstResponder];
            } else {
                [self releaseAllKeyboardKeys];
                [v becomeFirstResponder];
            }
            break;
        case 10: [self onSaveSnapshot]; break;
        case 11: [self onShowKeyReference]; break;
        case 13: [self onShowUiScale]; break;
        case 14: {
            v.scrollPitchMode = !v.scrollPitchMode;
            [[NSUserDefaults standardUserDefaults] setBool:v.scrollPitchMode forKey:@"S2TrackpadPitchMode"];
            [self styleHudButton:sender
                           title:[NSString stringWithFormat:@"↕   %@", s2p_text(@"Ângulo (2 dedos)", @"Pitch (2 fingers)", @"Ángulo (2 dedos)")]
                           color:v.scrollPitchMode
                                 ? [[UIColor systemBlueColor] colorWithAlphaComponent:0.85]
                                 : [[UIColor blackColor] colorWithAlphaComponent:0.55]];
            UIButtonConfiguration *configuration = sender.configuration;
            configuration.titleAlignment = UIButtonConfigurationTitleAlignmentLeading;
            sender.configuration = configuration;
            ilog("[hud] scrollPitchMode=%d", v.scrollPitchMode);
            break;
        }
        case 12: [self onQuitToLauncher]; break;
        case 9:
            v.cameraOrbitMode = !v.cameraOrbitMode;
            [self styleHudButton:sender
                           title:[NSString stringWithFormat:@"🎥   %@", s2p_text(@"Órbita", @"Orbit", @"Órbita")]
                           color:v.cameraOrbitMode
                                 ? [[UIColor systemBlueColor] colorWithAlphaComponent:0.85]
                                 : [[UIColor blackColor] colorWithAlphaComponent:0.55]];
            ilog("[hud] cameraOrbitMode=%d", v.cameraOrbitMode);
            break;
    }
}

@end

#import "ios_launcher.m"

@interface Sims2SceneDelegate : UIResponder <UIWindowSceneDelegate>
@property (strong, nonatomic) UIWindow *window;
@end
@implementation Sims2SceneDelegate
- (void)scene:(UIScene *)s willConnectToSession:(UISceneSession *)sess options:(UISceneConnectionOptions *)opt {
    (void)sess; (void)opt;
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)s];
    Sims2LauncherViewController *launcher = [[Sims2LauncherViewController alloc] init];
    __weak Sims2SceneDelegate *weakSelf = self;
    launcher.onPlay = ^{
        Sims2SceneDelegate *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.window.rootViewController = [[Sims2ViewController alloc] init];
        [strongSelf.window makeKeyAndVisible];
        start_game_once();
    };
    self.window.rootViewController = launcher;
    [self.window makeKeyAndVisible];
}
- (void)sceneWillResignActive:(UIScene *)s { (void)s; atomic_fetch_add(&g_audio_pause_state, 1); }
- (void)sceneDidBecomeActive:(UIScene *)s { (void)s; atomic_fetch_add(&g_audio_pause_state, 1); }
@end

@interface Sims2AppDelegate : UIResponder <UIApplicationDelegate>
@end
@implementation Sims2AppDelegate
- (BOOL)application:(UIApplication *)a didFinishLaunchingWithOptions:(NSDictionary *)o { (void)a; (void)o; return YES; }
- (UISceneConfiguration *)application:(UIApplication *)a configurationForConnectingSceneSession:(UISceneSession *)s options:(UISceneConnectionOptions *)o {
    (void)a; (void)o;
    UISceneConfiguration *c = [[UISceneConfiguration alloc] initWithName:@"Default Configuration" sessionRole:s.role];
    c.delegateClass = [Sims2SceneDelegate class];
    return c;
}
@end

int main(int argc, char *argv[]) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass([Sims2AppDelegate class])); }
}
// build_stamp 1797734350

