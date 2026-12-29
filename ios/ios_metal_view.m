#include <math.h>

static void pulse_key(uint32_t vk) {
    void_input_key(vk, 1);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(40 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        void_input_key(vk, 0);
    });
}

@interface Sims2MetalView : UIView <UIKeyInput, UIGestureRecognizerDelegate>
@property (nonatomic, assign) BOOL multiTouchActive;
@property (nonatomic, assign) BOOL pan2Engaged;
@property (nonatomic, assign) BOOL pinch2Engaged;
@property (nonatomic, assign) BOOL orbit3Locked;
@property (nonatomic, assign) BOOL draggingLeft;
@property (nonatomic, assign) BOOL cameraOrbitMode;
@property (nonatomic, assign) BOOL scrollPitchMode;
@property (nonatomic, assign) CGFloat scrollAccumX;
@property (nonatomic, assign) CGFloat scrollAccumPitch;
@property (nonatomic, assign) CGFloat scrollTotalX;
@property (nonatomic, assign) CGFloat scrollTotalY;
@property (nonatomic, assign) BOOL scrollAxisLocked;
@property (nonatomic, assign) BOOL scrollAxisYaw;
@property (nonatomic, assign) BOOL hoverPeek;      /* dedo parado: cursor sem clique */
@property (nonatomic, assign) CGFloat threeFingerAccum;
@property (nonatomic, assign) BOOL previewActive;
@property (nonatomic, assign) BOOL previewTouchOnWorld;
@property (nonatomic, assign) BOOL hasPreviewPt;
@property (nonatomic, assign) uint64_t activeToolToken;
@property (nonatomic, assign) CGPoint lastPreviewPt;
@property (nonatomic, assign) uint32_t touchSeq;
@property (nonatomic, assign) uint64_t twoFingerStartNs;
@property (nonatomic, assign) CGPoint startPt;
@property (nonatomic, assign) CGPoint lastOrbitPt;
@property (nonatomic, assign) CGPoint pan2StartCenter;
@property (nonatomic, assign) CGPoint pan2LastNorm;
@property (nonatomic, assign) CGFloat initialPinchDist;
@property (nonatomic, assign) CGFloat lastPinchDist;
@property (nonatomic, assign) BOOL pan1Engaged;
@property (nonatomic, assign) CGFloat lastAngle;
@property (nonatomic, assign) CGFloat initialAngle;
@property (nonatomic, strong) NSMutableDictionary<NSValue *, NSValue *> *touchPrevPts;
// Estado do mouse / trackpad genérico do iPad
@property (nonatomic, assign) BOOL pointerActive;
@property (nonatomic, assign) NSInteger pointerButton;
@property (nonatomic, assign) BOOL pointerOrbiting;
@property (nonatomic, assign) CGPoint pointerLastPt;
@property (nonatomic, assign) CGFloat scrollAccumY;
@property (nonatomic, assign) uint64_t pointerDownNs;
@property (nonatomic, assign) uint64_t lastSecondaryDownNs;
@property (nonatomic, assign) NSInteger pendingReleaseBtn;
@property (nonatomic, assign) uint32_t pendingReleaseSeq;
- (void)moveCursorTo:(CGPoint)pt;
- (void)mapPoint:(CGPoint)pt toX:(int *)gx y:(int *)gy;
- (void)confirmPlacement;
- (void)cancelPlacement;
- (void)rotatePlacement;
- (void)adjustPlacementHeight:(int)direction;
- (void)releaseAllPointerInputs;
@end

@implementation Sims2MetalView
+ (Class)layerClass { return [CAMetalLayer class]; }
- (BOOL)canBecomeFirstResponder { return YES; }
- (BOOL)hasText { return YES; }
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b { (void)a; (void)b; return YES; }

- (void)insertText:(NSString *)text {
    for (NSUInteger i = 0; i < text.length; ++i) {
        unichar ch = [text characterAtIndex:i];
        if (ch == '\n' || ch == '\r') pulse_key(0x0D);
        else { uint16_t u = (uint16_t)ch; void_input_text(&u, 1); }
    }
}
- (void)deleteBackward { pulse_key(0x08); }

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.multipleTouchEnabled = YES;
        self.contentScaleFactor = [UIScreen mainScreen].nativeScale;
        self.touchPrevPts = [NSMutableDictionary dictionary];
        self.pointerButton = -1;
        self.pendingReleaseBtn = -1;
        self.scrollPitchMode = [[NSUserDefaults standardUserDefaults] boolForKey:@"S2TrackpadPitchMode"];

        // Cursor livre (mover o dedo no trackpad sem clicar)
        UIHoverGestureRecognizer *hover = [[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(onHover:)];
        hover.delegate = self;
        [self addGestureRecognizer:hover];

        // Tres dedos no trackpad: angulo da camera
        UIPanGestureRecognizer *threeFinger = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onThreeFingerPan:)];
        threeFinger.minimumNumberOfTouches = 3;
        threeFinger.maximumNumberOfTouches = 3;
        threeFinger.allowedTouchTypes = @[@(UITouchTypeIndirectPointer)];
        threeFinger.cancelsTouchesInView = NO;
        threeFinger.delaysTouchesBegan = NO;
        threeFinger.delaysTouchesEnded = NO;
        threeFinger.delegate = self;
        [self addGestureRecognizer:threeFinger];

        // Segurar o dedo parado: poe o cursor no ponto sem clicar, revelando o tooltip
        UILongPressGestureRecognizer *peek = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(onHoverPeek:)];
        peek.minimumPressDuration = 0.32;
        peek.allowableMovement = 8.0;
        peek.cancelsTouchesInView = NO;
        peek.allowedTouchTypes = @[@(UITouchTypeDirect)];
        peek.delegate = self;
        [self addGestureRecognizer:peek];

        // Scroll com 2 dedos no trackpad ou rodinha do mouse -> zoom
        UIPanGestureRecognizer *scrollPan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onScrollPan:)];
        scrollPan.allowedScrollTypesMask = UIScrollTypeMaskAll;
        scrollPan.allowedTouchTypes = @[];
        scrollPan.cancelsTouchesInView = NO;
        scrollPan.delaysTouchesBegan = NO;
        scrollPan.delaysTouchesEnded = NO;
        scrollPan.delegate = self;
        [self addGestureRecognizer:scrollPan];

        // Fallback para toque com 2 dedos (clique secundário) em trackpads genéricos
        UITapGestureRecognizer *secondaryTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onSecondaryPointerTap:)];
        secondaryTap.allowedTouchTypes = @[@(UITouchTypeIndirectPointer)];
        secondaryTap.buttonMaskRequired = UIEventButtonMaskSecondary;
        secondaryTap.cancelsTouchesInView = NO;
        secondaryTap.delaysTouchesBegan = NO;
        secondaryTap.delaysTouchesEnded = NO;
        secondaryTap.delegate = self;
        [self addGestureRecognizer:secondaryTap];

        CAMetalLayer *ml = (CAMetalLayer *)self.layer;
        ml.pixelFormat = MTLPixelFormatBGRA8Unorm;
        ml.framebufferOnly = YES;
        [self updateDrawableSize];
        pthread_mutex_lock(&g_win_lock);
        g_metal_layer = ml; g_window_serial++;
        pthread_cond_broadcast(&g_win_cond);
        pthread_mutex_unlock(&g_win_lock);
    }
    return self;
}
- (void)layoutSubviews { [super layoutSubviews]; [self updateDrawableSize]; }
- (void)updateDrawableSize {
    static const CGFloat scales[] = {1.0, 0.75, 0.50, 0.25};
    NSInteger scaleIndex = [[NSUserDefaults standardUserDefaults] integerForKey:@"S2RenderResolutionIndex"];
    scaleIndex = MIN(MAX(scaleIndex, 0), (NSInteger)(sizeof scales / sizeof scales[0]) - 1);
    CGFloat s = self.contentScaleFactor * scales[scaleIndex];
    int w = MAX(1, (int)llround(self.bounds.size.width * s));
    int h = MAX(1, (int)llround(self.bounds.size.height * s));
    ((CAMetalLayer *)self.layer).drawableSize = CGSizeMake(w, h);
    pthread_mutex_lock(&g_win_lock);
    if (w != g_win_w || h != g_win_h) { g_win_w = w; g_win_h = h; g_window_serial++; }
    pthread_mutex_unlock(&g_win_lock);
}
- (CGPoint)normPoint:(CGPoint)pt {
    CGSize b = self.bounds.size;
    float nx = b.width > 0 ? (float)(pt.x / b.width) : 0.5f;
    float ny = b.height > 0 ? (float)(pt.y / b.height) : 0.5f;
    if (nx < 0.0f) nx = 0.0f; if (nx > 1.0f) nx = 1.0f;
    if (ny < 0.0f) ny = 0.0f; if (ny > 1.0f) ny = 1.0f;
    return CGPointMake(nx, ny);
}
- (void)mapPoint:(CGPoint)pt toX:(int *)gx y:(int *)gy {
    int sw = 0, sh = 0; void_input_screen_size(&sw, &sh);
    if (sw <= 0) sw = g_win_w; if (sh <= 0) sh = g_win_h;
    CGSize b = self.bounds.size;
    *gx = b.width > 0 ? (int)((pt.x / b.width) * sw) : 0;
    *gy = b.height > 0 ? (int)((pt.y / b.height) * sh) : 0;
}
- (void)moveCursorTo:(CGPoint)pt {
    s2_touch_camera_pointer_intent();
    int x = 0, y = 0; [self mapPoint:pt toX:&x y:&y];
    void_input_set_cursor(x, y);
    void_input_mouse_warp(x, y);
    void_input_mouse_move(1, 0);
    void_input_mouse_move(-1, 0);
}
- (uint64_t)packedScreenSize {
    int sw = 0, sh = 0;
    void_input_screen_size(&sw, &sh);
    if (sw <= 0 || sh <= 0) return 0;
    return ((uint64_t)(uint32_t)sh << 32) | (uint32_t)sw;
}
- (void)confirmPlacement {
    s2_touch_camera_pointer_intent();
    if (self.hasPreviewPt) {
        [self moveCursorTo:self.lastPreviewPt];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        s2_touch_camera_pointer_intent();
        void_input_mouse_button(0, 1);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(35 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            void_input_mouse_button(0, 0);
        });
    });
}
- (void)cancelPlacement {
    s2_touch_camera_pointer_intent();
    self.hasPreviewPt = NO;
    pulse_key(0x1B); // VK_ESCAPE
}
- (void)rotatePlacement {
    s2_touch_camera_pointer_intent();
    uint64_t token = self.activeToolToken ? self.activeToolToken : s2_touch_tool_token();
    unsigned ctx = s2_touch_context();
    uint64_t size = [self packedScreenSize];
    unsigned epoch = s2_touch_layout_epoch();
    int gx = 0, gy = 0;
    CGPoint pt = self.hasPreviewPt ? self.lastPreviewPt : CGPointMake(self.bounds.size.width * 0.5, self.bounds.size.height * 0.45);
    [self mapPoint:pt toX:&gx y:&gy];
    uint64_t receipt = S2_SLIDER_REJECTED;
    if (token && (ctx == S2_TOUCH_BUY || ctx == S2_TOUCH_BUILD) && size) {
        receipt = s2_touch_rotate_object(gx, gy, token, ctx, size, epoch, 1);
    }
    uint8_t status = (uint8_t)(receipt & 0xFFu);
    if (status == S2_SLIDER_REJECTED || status == S2_SLIDER_FAILED || status == S2_SLIDER_CANCELLED) {
        pulse_key(0xBE); // '.' fallback (rotate 45/90 deg)
    }
}
- (void)adjustPlacementHeight:(int)direction {
    s2_touch_camera_pointer_intent();
    uint64_t token = self.activeToolToken ? self.activeToolToken : s2_touch_tool_token();
    unsigned ctx = s2_touch_context();
    uint64_t size = [self packedScreenSize];
    unsigned epoch = s2_touch_layout_epoch();
    int gx = 0, gy = 0;
    CGPoint pt = self.hasPreviewPt ? self.lastPreviewPt : CGPointMake(self.bounds.size.width * 0.5, self.bounds.size.height * 0.45);
    [self mapPoint:pt toX:&gx y:&gy];
    if (token && (ctx == S2_TOUCH_BUY || ctx == S2_TOUCH_BUILD) && size) {
        s2_touch_height_object(gx, gy, token, ctx, size, epoch, direction);
    }
}

// Garante liberação imediata de um clique pendente antes de iniciar o próximo
- (void)flushPendingPointerRelease {
    if (self.pendingReleaseBtn >= 0) {
        int btn = (int)self.pendingReleaseBtn;
        self.pendingReleaseBtn = -1;
        self.pendingReleaseSeq++;
        void_input_mouse_button(btn, 0);
    }
}

// Mantém cliques/toques rápidos pressionados por pelo menos 45 ms para o jogo não perder o evento
- (void)releaseButtonWithMinHold:(NSInteger)btn {
    const uint64_t MIN_CLICK_HOLD_MS = 45;
    uint64_t now = void_monotonic_ns();
    uint64_t elapsedMs = (now >= self.pointerDownNs) ? (now - self.pointerDownNs) / 1000000ULL : MIN_CLICK_HOLD_MS;
    if (elapsedMs >= MIN_CLICK_HOLD_MS) {
        void_input_mouse_button((int)btn, 0);
        return;
    }
    int64_t remainMs = (int64_t)(MIN_CLICK_HOLD_MS - elapsedMs);
    self.pendingReleaseBtn = btn;
    uint32_t seq = ++self.pendingReleaseSeq;
    __weak Sims2MetalView *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, remainMs * (int64_t)NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        Sims2MetalView *strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.pendingReleaseSeq == seq && strongSelf.pendingReleaseBtn == btn) {
            strongSelf.pendingReleaseBtn = -1;
            void_input_mouse_button((int)btn, 0);
        }
    });
}

// Trackpad / mouse: cursor livre (hover)
- (void)onHover:(UIHoverGestureRecognizer *)rec {
    if (rec.state != UIGestureRecognizerStateBegan && rec.state != UIGestureRecognizerStateChanged) return;
    if (self.pointerActive || self.pointerOrbiting || self.pendingReleaseBtn >= 0 ||
        self.pan1Engaged || self.pan2Engaged || self.orbit3Locked || self.multiTouchActive) return;
    CGPoint pt = [rec locationInView:self];
    if (self.previewActive) {
        self.lastPreviewPt = pt;
        self.hasPreviewPt = YES;
    }
    [self moveCursorTo:pt];
}

// Trackpad: fallback para toque com 2 dedos (botão direito)
- (void)onSecondaryPointerTap:(UITapGestureRecognizer *)rec {
    if (rec.state != UIGestureRecognizerStateEnded) return;
    if (self.pointerActive) return;
    uint64_t now = void_monotonic_ns();
    if (self.lastSecondaryDownNs && (now - self.lastSecondaryDownNs) < 150000000ULL) return;
    [self flushPendingPointerRelease];
    self.lastSecondaryDownNs = now;
    CGPoint pt = [rec locationInView:self];
    [self moveCursorTo:pt];
    self.pointerDownNs = now;
    void_input_mouse_button(1, 1);
    ilog("[ptr] secondary tap fallback");
    [self releaseButtonWithMinHold:1];
}

/* Trackpad / mouse: dois dedos (ou rodinha).
 * Horizontal gira a camera, vertical da zoom. Com Alt/Shift, ou com o modo
 * "Angulo" ligado no painel, o vertical inclina a camera em vez de dar zoom. */
- (void)onThreeFingerPan:(UIPanGestureRecognizer *)rec {
    // Inclina ao contrario? troque 1.0 por -1.0
    const CGFloat PITCH_SIGN = 1.0;
    // Aumente para inclinar mais rapido
    const CGFloat PITCH_SCALE = 2.2;
    CGSize size = self.bounds.size;

    if (rec.state == UIGestureRecognizerStateBegan) {
        self.threeFingerAccum = 0.0;
        s2_touch_camera_contact(1);
        ilog("[3dedos] inicio");
        return;
    }
    if (rec.state == UIGestureRecognizerStateChanged) {
        CGPoint delta = [rec translationInView:self];
        [rec setTranslation:CGPointZero inView:self];
        if (size.height <= 0 || fabs(delta.y) < 0.01) return;
        self.threeFingerAccum += PITCH_SIGN * delta.y;
        float pitch = (float)(-self.threeFingerAccum / size.height) * PITCH_SCALE;
        if (fabsf(pitch) >= 0.0012f && s2_touch_camera(0.0f, 0.0f, 0.0f, 0.0f, pitch))
            self.threeFingerAccum = 0.0;
        return;
    }
    if (rec.state == UIGestureRecognizerStateEnded || rec.state == UIGestureRecognizerStateCancelled ||
        rec.state == UIGestureRecognizerStateFailed) {
        s2_touch_camera_contact(0);
        self.threeFingerAccum = 0.0;
    }
}

- (void)onHoverPeek:(UILongPressGestureRecognizer *)rec {
    CGPoint pt = [rec locationInView:self];
    switch (rec.state) {
        case UIGestureRecognizerStateBegan: {
            self.hoverPeek = YES;
            self.touchSeq++;                 /* cancela o clique programado deste toque */
            self.previewTouchOnWorld = NO;
            if (self.previewActive) { self.lastPreviewPt = pt; self.hasPreviewPt = YES; }
            [self moveCursorTo:pt];
            UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
            [haptic impactOccurred];
            ilog("[peek] cursor em %.0f,%.0f (sem clique)", (double)pt.x, (double)pt.y);
            break;
        }
        case UIGestureRecognizerStateChanged:
            if (self.previewActive) { self.lastPreviewPt = pt; self.hasPreviewPt = YES; }
            [self moveCursorTo:pt];
            break;
        default:
            self.hoverPeek = NO;
            break;
    }
}

- (void)onScrollPan:(UIPanGestureRecognizer *)rec {
    // Scroll vertical: -1.0 = empurrar os dedos para cima aproxima (padrao do iPad)
    const CGFloat ZOOM_SIGN = -1.0;
    // Aumente para zoom mais rápido, diminua para mais suave
    const CGFloat ZOOM_SENS = 3.0;
    // Horizontal: gira. Se girar ao contrário, troque por -1.0
    const CGFloat YAW_SIGN = 1.0;
    const CGFloat YAW_SCALE = 4.5;    // mesma escala do arrasto com botao do meio
    // Angulo: se inclinar ao contrário, troque por -1.0
    const CGFloat PITCH_SIGN = 1.0;
    const CGFloat PITCH_SCALE = 2.2;
    // Movimento necessario para decidir se o gesto gira ou da zoom. Evita girar
    // a camera com o desvio horizontal que vem junto de um zoom.
    const CGFloat AXIS_LOCK_DIST = 8.0;

    CGSize size = self.bounds.size;
    BOOL pitchAxis = self.scrollPitchMode || s2p_camera_modifier_held();

    if (rec.state == UIGestureRecognizerStateBegan) {
        self.scrollAccumY = 0.0;
        self.scrollAccumX = 0.0;
        self.scrollAccumPitch = 0.0;
        self.scrollTotalX = 0.0;
        self.scrollTotalY = 0.0;
        self.scrollAxisLocked = NO;
        s2_touch_camera_contact(1);
    }
    if (rec.state == UIGestureRecognizerStateBegan || rec.state == UIGestureRecognizerStateChanged) {
        CGPoint delta = [rec translationInView:self];
        [rec setTranslation:CGPointZero inView:self];

        if (!self.scrollAxisLocked) {
            self.scrollTotalX += delta.x;
            self.scrollTotalY += delta.y;
            if (hypot(self.scrollTotalX, self.scrollTotalY) < AXIS_LOCK_DIST) return;
            self.scrollAxisLocked = YES;
            self.scrollAxisYaw = fabs(self.scrollTotalX) > fabs(self.scrollTotalY);
            ilog("[scroll] eixo=%s dx=%.1f dy=%.1f pitch=%d",
                 self.scrollAxisYaw ? "giro" : "zoom/angulo",
                 (double)self.scrollTotalX, (double)self.scrollTotalY,
                 self.scrollPitchMode || s2p_camera_modifier_held());
            return;
        }

        if (self.scrollAxisYaw) {
            if (fabs(delta.x) > 0.01 && size.width > 0) {
                self.scrollAccumX += YAW_SIGN * delta.x;
                float radians = (float)(self.scrollAccumX / size.width) * YAW_SCALE;
                if (fabsf(radians) >= 0.0012f && s2_touch_camera(0.0f, 0.0f, radians, 0.0f, 0.0f))
                    self.scrollAccumX = 0.0;
            }
        } else if (fabs(delta.y) > 0.01) {
            if (pitchAxis && size.height > 0) {
                self.scrollAccumPitch += PITCH_SIGN * delta.y;
                float pitch = (float)(-self.scrollAccumPitch / size.height) * PITCH_SCALE;
                if (fabsf(pitch) >= 0.0012f && s2_touch_camera(0.0f, 0.0f, 0.0f, 0.0f, pitch))
                    self.scrollAccumPitch = 0.0;
            } else {
                self.scrollAccumY += delta.y * ZOOM_SIGN;
                int wheel = (int)(self.scrollAccumY * ZOOM_SENS);
                if (wheel != 0) {
                    self.scrollAccumY -= (CGFloat)wheel / ZOOM_SENS;
                    if (wheel > 360) wheel = 360;
                    else if (wheel < -360) wheel = -360;
                    void_input_mouse_wheel(wheel);
                }
            }
        }
    } else if (rec.state == UIGestureRecognizerStateEnded ||
               rec.state == UIGestureRecognizerStateCancelled ||
               rec.state == UIGestureRecognizerStateFailed) {
        self.scrollAccumY = 0.0;
        self.scrollAccumX = 0.0;
        self.scrollAccumPitch = 0.0;
        self.scrollTotalX = 0.0;
        self.scrollTotalY = 0.0;
        self.scrollAxisLocked = NO;
        s2_touch_camera_contact(0);
    }
}

- (UITouch *)indirectPointerTouchInSet:(NSSet<UITouch *> *)ts {
    for (UITouch *t in ts) {
        if (t.type == UITouchTypeIndirectPointer) return t;
    }
    return nil;
}

- (void)releaseAllPointerInputs {
    if (self.pointerOrbiting) {
        self.pointerOrbiting = NO;
        s2_touch_camera_contact(0);
    }
    if (self.draggingLeft) {
        void_input_mouse_button(0, 0);
        self.draggingLeft = NO;
    }
    if (self.pointerActive && self.pointerButton == 1) {
        void_input_mouse_button(1, 0);
    }
    [self flushPendingPointerRelease];
    self.pointerActive = NO;
    self.pointerButton = -1;
    self.scrollAccumY = 0.0;
    [self endAllCameraGestures];
}

- (void)endAllCameraGestures {
    if (self.pan1Engaged || self.pan2Engaged || self.orbit3Locked) {
        s2_touch_camera_contact(0);
    }
    self.pan1Engaged = NO;
    self.pan2Engaged = NO;
    self.orbit3Locked = NO;
    [self.touchPrevPts removeAllObjects];
}
- (NSArray<UITouch *> *)sortedTouches:(UIEvent *)e {
    return [e.allTouches.allObjects sortedArrayUsingComparator:^NSComparisonResult(UITouch *a, UITouch *b) {
        uintptr_t x = (uintptr_t)(__bridge const void *)a, y = (uintptr_t)(__bridge const void *)b;
        return x < y ? NSOrderedAscending : (x > y ? NSOrderedDescending : NSOrderedSame);
    }];
}
- (void)touchesBegan:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)e {
    UITouch *ptr = [self indirectPointerTouchInSet:ts];
    if (ptr) {
        uint64_t now = void_monotonic_ns();
        atomic_store(&g_preview_touch_state, (now & ~UINT64_C(1)) | 1u);
        self.touchSeq++;
        [self flushPendingPointerRelease];
        if (self.pan1Engaged || self.pan2Engaged || self.orbit3Locked) [self endAllCameraGestures];
        if (self.draggingLeft) { void_input_mouse_button(0, 0); self.draggingLeft = NO; }

        CGPoint pt = [ptr locationInView:self];
        UIEventButtonMask mask = e.buttonMask;
        NSInteger btn = 0; // 0 = esquerdo (1 toque / clique), 1 = direito (2 dedos), 2 = meio
        if (mask & UIEventButtonMaskSecondary) btn = 1;
        else if (mask & (UIEventButtonMask)(1 << 2)) btn = 2;

        self.pointerActive = YES;
        self.pointerButton = btn;
        self.pointerLastPt = pt;
        self.pointerDownNs = now;

        if (btn == 2) {
            self.pointerOrbiting = YES;
            s2_touch_camera_contact(1);
            ilog("[ptr] middle button orbit start");
            return;
        }
        [self moveCursorTo:pt];
        if (btn == 1) {
            self.lastSecondaryDownNs = now;
            void_input_mouse_button(1, 1);
            ilog("[ptr] right down");
        } else {
            if (self.previewActive) {
                self.lastPreviewPt = pt;
                self.hasPreviewPt = YES;
            }
            void_input_mouse_button(0, 1);
            self.draggingLeft = YES;
            ilog("[ptr] left down");
        }
        return;
    }

    atomic_store(&g_preview_touch_state, (void_monotonic_ns() & ~UINT64_C(1)) | 1u);
    self.touchSeq++;
    NSArray<UITouch *> *all = e.allTouches.allObjects;
    for (UITouch *item in all) {
        self.touchPrevPts[[NSValue valueWithPointer:(__bridge const void *)item]] =
            [NSValue valueWithCGPoint:[item locationInView:self]];
    }
    if (all.count >= 3) {
        self.multiTouchActive = YES;
        self.pan2Engaged = NO;
        self.pinch2Engaged = NO;
        self.previewTouchOnWorld = NO;
        if (self.draggingLeft) { void_input_mouse_button(0, 0); self.draggingLeft = NO; }
        if (!self.orbit3Locked) {
            self.orbit3Locked = YES;
            s2_touch_camera_contact(1);
            ilog("[orbit3] 3-finger orbit started");
        }
        return;
    }
    if (self.orbit3Locked) return;
    if (all.count == 2) {
        self.multiTouchActive = YES;
        self.previewTouchOnWorld = NO;
        if (self.pan1Engaged) { s2_touch_camera_contact(0); self.pan1Engaged = NO; }
        self.pan2Engaged = NO;
        self.twoFingerStartNs = void_monotonic_ns();
        if (self.draggingLeft) { void_input_mouse_button(0, 0); self.draggingLeft = NO; }
        NSArray<UITouch *> *two = [self sortedTouches:e];
        CGPoint p0 = [two[0] locationInView:self], p1 = [two[1] locationInView:self];
        self.initialAngle = atan2(p1.y - p0.y, p1.x - p0.x);
        self.lastAngle = self.initialAngle;
        self.pan2StartCenter = CGPointMake((p0.x + p1.x) * 0.5, (p0.y + p1.y) * 0.5);
        self.pan2LastNorm = [self normPoint:self.pan2StartCenter];
        self.initialPinchDist = hypot(p1.x - p0.x, p1.y - p0.y);
        self.lastPinchDist = self.initialPinchDist;
        ilog("[pan2] 2-finger start");
        return;
    }
    UITouch *t = [ts anyObject]; if (!t) return;
    CGPoint pt = [t locationInView:self];
    self.multiTouchActive = NO;
    self.draggingLeft = NO;
    self.pan1Engaged = NO;
    self.previewTouchOnWorld = NO;
    self.startPt = pt;

    if (self.previewActive) {
        int gx = 0, gy = 0; [self mapPoint:pt toX:&gx y:&gy];
        int pick = s2_touch_pick(gx, gy);
        BOOL hitUI = ((pick & 3) == 1);
        if (!hitUI) {
            self.previewTouchOnWorld = YES;
            self.lastPreviewPt = pt;
            self.hasPreviewPt = YES;
            [self moveCursorTo:pt];
            return;
        }
    }

    [self moveCursorTo:pt];
    uint32_t seq = self.touchSeq;
    unsigned ctx = s2_touch_context();
    BOOL inBuildBuy = (ctx == S2_TOUCH_BUY || ctx == S2_TOUCH_BUILD);
    int64_t holdMs = self.cameraOrbitMode ? 160 : (inBuildBuy ? 260 : 400);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, holdMs * (int64_t)NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (self.touchSeq == seq && !self.multiTouchActive && !self.draggingLeft && !self.pan1Engaged && !self.previewTouchOnWorld) {
            s2_touch_camera_pointer_intent();
            void_input_mouse_button(0, 1);
            self.draggingLeft = YES;
        }
    });
}
- (void)touchesMoved:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)e {
    if (self.pointerActive) {
        UITouch *ptr = [self indirectPointerTouchInSet:ts];
        if (ptr) {
            CGPoint pt = [ptr locationInView:self];
            if (self.pointerOrbiting) {
                CGSize b = self.bounds.size;
                CGFloat dx = pt.x - self.pointerLastPt.x, dy = pt.y - self.pointerLastPt.y;
                self.pointerLastPt = pt;
                float radians = b.width > 0 ? (float)(dx / b.width) * 4.5f : 0.0f;
                float pitch = b.height > 0 ? (float)(-dy / b.height) * 2.2f : 0.0f;
                if (radians != 0.0f || pitch != 0.0f) s2_touch_camera(0.0f, 0.0f, radians, 0.0f, pitch);
            } else {
                self.pointerLastPt = pt;
                if (self.previewActive && self.pointerButton == 0) {
                    self.lastPreviewPt = pt;
                    self.hasPreviewPt = YES;
                }
                [self moveCursorTo:pt];
            }
            return;
        }
    }

    NSArray<UITouch *> *all = e.allTouches.allObjects;
    if (self.orbit3Locked) {
        CGFloat bestMove = 0.0, bestDx = 0.0, bestDy = 0.0;
        for (UITouch *item in all) {
            NSValue *key = [NSValue valueWithPointer:(__bridge const void *)item];
            CGPoint cur = [item locationInView:self];
            NSValue *prevVal = self.touchPrevPts[key];
            if (prevVal) {
                CGPoint prev = [prevVal CGPointValue];
                CGFloat dx = cur.x - prev.x, dy = cur.y - prev.y, d = hypot(dx, dy);
                if (d > bestMove) { bestMove = d; bestDx = dx; bestDy = dy; }
            }
            self.touchPrevPts[key] = [NSValue valueWithCGPoint:cur];
        }
        CGSize b = self.bounds.size;
        float radians = 0.0f, pitch = 0.0f;
        if (fabs(bestDx) > fabs(bestDy) * 1.35 && b.width > 0) {
            radians = (float)(bestDx / b.width) * 4.5f;
        } else if (fabs(bestDy) > fabs(bestDx) * 1.35 && b.height > 0) {
            pitch = (float)(-bestDy / b.height) * 2.2f;
        }
        if (radians != 0.0f || pitch != 0.0f) {
            s2_touch_camera(0.0f, 0.0f, radians, 0.0f, pitch);
        }
        return;
    }
    if (all.count == 2 || self.multiTouchActive) {
        if (all.count < 2) return;
        NSArray<UITouch *> *two = [self sortedTouches:e];
        CGPoint p0 = [two[0] locationInView:self], p1 = [two[1] locationInView:self];
        CGFloat dist = hypot(p1.x - p0.x, p1.y - p0.y);
        CGFloat angle = atan2(p1.y - p0.y, p1.x - p0.x);
        CGPoint c = CGPointMake((p0.x + p1.x) * 0.5, (p0.y + p1.y) * 0.5);
        if (!self.pan2Engaged) {
            CGFloat turn = remainder(angle - self.initialAngle, 2.0 * M_PI);
            if (fabs(dist - self.initialPinchDist) > 20.0 || fabs(turn) > 0.12 ||
                hypot(c.x - self.pan2StartCenter.x, c.y - self.pan2StartCenter.y) > 14.0) {
                self.pan2Engaged = YES;
                self.lastPinchDist = dist;
                self.lastAngle = angle;
                self.pan2LastNorm = [self normPoint:c];
                s2_touch_camera_contact(1);
            }
            return;
        }
        CGFloat d = dist - self.lastPinchDist;
        if (fabs(d) >= 4.0) {
            void_input_mouse_wheel((int)(d * 3.0));
            self.lastPinchDist = dist;
        }
        const float ROTATE_SIGN = 1.0f;
        CGPoint n = [self normPoint:c];
        float dx = (float)(n.x - self.pan2LastNorm.x);
        float dy = (float)(n.y - self.pan2LastNorm.y);
        float rot = ROTATE_SIGN * (float)remainder(angle - self.lastAngle, 2.0 * M_PI);
        if (fabsf(dx) > 0.0015f || fabsf(dy) > 0.0015f || fabsf(rot) > 0.005f) {
            if (s2_touch_camera(dx, dy, rot, 0.0f, 0.0f)) {
                self.pan2LastNorm = n;
                self.lastAngle = angle;
            }
        }
        return;
    }
    UITouch *t = [ts anyObject]; if (!t) return;
    CGPoint pt = [t locationInView:self];
    if (self.hoverPeek) {
        if (self.previewActive) { self.lastPreviewPt = pt; self.hasPreviewPt = YES; }
        [self moveCursorTo:pt];
        return;
    }
    if (self.previewTouchOnWorld) {
        self.lastPreviewPt = pt;
        self.hasPreviewPt = YES;
        [self moveCursorTo:pt];
        return;
    }
    if (self.cameraOrbitMode || self.draggingLeft) {
        [self moveCursorTo:pt];
        return;
    }
    if (!self.pan1Engaged) {
        if (hypot(pt.x - self.startPt.x, pt.y - self.startPt.y) <= 12.0) return;
        self.pan1Engaged = YES;
        self.pan2LastNorm = [self normPoint:self.startPt];
        s2_touch_camera_contact(1);
    }
    CGPoint n = [self normPoint:pt];
    if (s2_touch_camera((float)(n.x - self.pan2LastNorm.x), (float)(n.y - self.pan2LastNorm.y), 0.0f, 0.0f, 0.0f)) {
        self.pan2LastNorm = n;
    }
}
- (void)touchesEnded:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)e {
    if (self.pointerActive) {
        UITouch *ptr = [self indirectPointerTouchInSet:ts];
        if (ptr) {
            atomic_store(&g_preview_touch_state, void_monotonic_ns() & ~UINT64_C(1));
            self.touchSeq++;
            CGPoint pt = [ptr locationInView:self];
            if (self.pointerOrbiting) {
                self.pointerOrbiting = NO;
                s2_touch_camera_contact(0);
            } else if (self.pointerButton == 1) {
                [self moveCursorTo:pt];
                [self releaseButtonWithMinHold:1];
            } else {
                [self moveCursorTo:pt];
                if (self.draggingLeft) {
                    self.draggingLeft = NO;
                    [self releaseButtonWithMinHold:0];
                }
            }
            self.pointerActive = NO;
            self.pointerButton = -1;
            return;
        }
    }

    atomic_store(&g_preview_touch_state, void_monotonic_ns() & ~UINT64_C(1));
    self.touchSeq++;
    if (self.multiTouchActive) {
        if (self.orbit3Locked && (e.allTouches.count - ts.count) >= 2) return;
        if (e.allTouches.count <= ts.count) {
            uint64_t elapsedMs = (void_monotonic_ns() - self.twoFingerStartNs) / 1000000ull;
            if (!self.pan2Engaged && !self.orbit3Locked && elapsedMs < 300) {
                [self moveCursorTo:self.pan2StartCenter];
                void_input_mouse_button(1, 1);
                ilog("[tap2] right click (%d ms)", (int)elapsedMs);
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(35 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                    void_input_mouse_button(1, 0);
                });
            }
            [self endAllCameraGestures];
            self.multiTouchActive = NO;
            ilog("[multi] all fingers lifted");
        }
        return;
    }
    UITouch *t = [ts anyObject];
    CGPoint pt = t ? [t locationInView:self] : self.startPt;
    if (self.hoverPeek) {
        self.hoverPeek = NO;
        self.previewTouchOnWorld = NO;
        if (self.previewActive) { self.lastPreviewPt = pt; self.hasPreviewPt = YES; }
        [self moveCursorTo:pt];
        return;
    }
    if (self.previewTouchOnWorld) {
        self.lastPreviewPt = pt;
        self.hasPreviewPt = YES;
        self.previewTouchOnWorld = NO;
        [self moveCursorTo:pt];
        return;
    }
    if (self.pan1Engaged) { [self endAllCameraGestures]; return; }
    [self moveCursorTo:pt];
    if (self.draggingLeft) {
        void_input_mouse_button(0, 0);
        self.draggingLeft = NO;
    } else {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(18 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
            s2_touch_camera_pointer_intent();
            void_input_mouse_button(0, 1);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                void_input_mouse_button(0, 0);
            });
        });
    }
}
- (void)touchesCancelled:(NSSet<UITouch *> *)ts withEvent:(UIEvent *)e {
    if (self.pointerActive && [self indirectPointerTouchInSet:ts]) {
        atomic_store(&g_preview_touch_state, void_monotonic_ns() & ~UINT64_C(1));
        self.touchSeq++;
        [self releaseAllPointerInputs];
        return;
    }
    [self touchesEnded:ts withEvent:e];
}
@end
