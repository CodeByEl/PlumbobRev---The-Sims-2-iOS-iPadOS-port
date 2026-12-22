#import <UIKit/UIKit.h>
#import <sys/utsname.h>
#import <zlib.h>

static NSString *s2_sims_base_dir(void) {
    NSString *docDir = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docDir stringByAppendingPathComponent:@"Sims2"];
}

static uint32_t s2_u16(const uint8_t *p) { return p[0] | (p[1] << 8); }
static uint32_t s2_u32(const uint8_t *p) { return s2_u16(p) | (s2_u16(p + 2) << 16); }

// devolve EP1..SP8 se o texto for o nome de um pacote que pode ser importado
static BOOL s2_is_pack(NSString *c) {
    return [@[@"EP1",@"EP2",@"EP3",@"EP4",@"EP5",@"EP6",@"EP7",@"EP8",@"SP1",@"SP2",@"SP4",@"SP5",@"SP6",@"SP7",@"SP8"]
            containsObject:c.uppercaseString];
}

// extrai as pastas EPx/SPx de um zip para dest; devolve quantos arquivos gravou (-1 = zip inválido)
static NSInteger s2_unzip_packs(NSString *zip, NSString *dest) {
    NSData *z = [NSData dataWithContentsOfFile:zip options:NSDataReadingMappedIfSafe error:nil];
    const uint8_t *d = z.bytes; NSUInteger len = z.length;
    if (len < 22) return -1;
    NSUInteger e = len - 22;
    while (e > 0 && s2_u32(d + e) != 0x06054b50 && len - e < 66000) e--;
    if (s2_u32(d + e) != 0x06054b50) return -1;
    NSUInteger count = s2_u16(d + e + 10), c = s2_u32(d + e + 16);
    if (count == 0xFFFF || c == 0xFFFFFFFF) return -1; // zip64 não suportado
    NSInteger done = 0;
    for (NSUInteger i = 0; i < count && c + 46 <= len; i++) {
        @autoreleasepool {
            uint32_t method = s2_u16(d + c + 10), csize = s2_u32(d + c + 20), usize = s2_u32(d + c + 24);
            uint32_t nl = s2_u16(d + c + 28), skip = s2_u16(d + c + 30) + s2_u16(d + c + 32), lh = s2_u32(d + c + 42);
            if (c + 46 + nl > len) return -1;
            NSString *name = [[NSString alloc] initWithBytes:d + c + 46 length:nl encoding:NSUTF8StringEncoding];
            c += 46 + nl + skip;
            NSArray<NSString *> *parts = [[name stringByReplacingOccurrencesOfString:@"\\" withString:@"/"] componentsSeparatedByString:@"/"];
            NSUInteger k = 0;
            while (k < parts.count && !s2_is_pack(parts[k])) k++;
            if (k == parts.count || [parts containsObject:@".."] || !parts.lastObject.length) continue;
            if ((method != 0 && method != 8) || lh + 30 > len) return -1;
            NSUInteger off = lh + 30 + s2_u16(d + lh + 26) + s2_u16(d + lh + 28);
            if (off + csize > len) return -1;
            NSMutableArray *rel = [[parts subarrayWithRange:NSMakeRange(k, parts.count - k)] mutableCopy];
            rel[0] = [rel[0] uppercaseString];
            NSString *out = [dest stringByAppendingPathComponent:[NSString pathWithComponents:rel]];
            [[NSFileManager defaultManager] createDirectoryAtPath:out.stringByDeletingLastPathComponent
                                      withIntermediateDirectories:YES attributes:nil error:nil];
            FILE *f = fopen(out.fileSystemRepresentation, "wb");
            if (!f) return -1;
            BOOL ok = YES;
            if (method == 0) {
                ok = fwrite(d + off, 1, csize, f) == csize;
            } else {
                z_stream st = {0}; uint8_t buf[65536]; int r = Z_OK; uint64_t total = 0;
                if (inflateInit2(&st, -MAX_WBITS) != Z_OK) { fclose(f); return -1; }
                st.next_in = (Bytef *)(d + off); st.avail_in = csize;
                while (r == Z_OK && ok) {
                    st.next_out = buf; st.avail_out = sizeof buf;
                    r = inflate(&st, Z_NO_FLUSH);
                    size_t n = sizeof buf - st.avail_out;
                    total += n; ok = fwrite(buf, 1, n, f) == n;
                }
                inflateEnd(&st);
                ok = ok && r == Z_STREAM_END && total == usize;
            }
            if (fclose(f) != 0) ok = NO;
            if (!ok) { [[NSFileManager defaultManager] removeItemAtPath:out error:nil]; return -1; }
            done++;
        }
    }
    return done;
}

// tamanho por pacote: dentro do game.zip (pelo .zmi) mais arquivos soltos
static NSString *s2_size_report(void) {
    NSString *base = s2_sims_base_dir();
    NSMutableDictionary<NSString *, NSNumber *> *sizes = [NSMutableDictionary dictionary];
    void (^add)(NSString *, unsigned long long) = ^(NSString *path, unsigned long long n) {
        NSString *top = path.pathComponents.firstObject.uppercaseString;
        if (s2_is_pack(top) || [top isEqualToString:@"EP9"] || [top isEqualToString:@"BASE"])
            sizes[top] = @(sizes[top].unsignedLongLongValue + n);
    };
    for (NSString *dir in @[base, [base stringByAppendingPathComponent:@"game"]]) {
        @autoreleasepool {
            NSData *z = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"game.zmi"]
                                               options:NSDataReadingMappedIfSafe error:nil];
            const uint8_t *p = z.bytes;
            for (NSUInteger i = 48; i + 34 <= z.length; ) {
                NSUInteger n = s2_u16(p + i + 32);
                if (i + 34 + n > z.length) break;
                NSString *name = [[NSString alloc] initWithBytes:p + i + 34 length:n encoding:NSUTF8StringEncoding];
                add(name, s2_u32(p + i + 8) | ((unsigned long long)s2_u32(p + i + 12) << 32));
                i += 34 + n;
            }
            NSDirectoryEnumerator *en = [[NSFileManager defaultManager] enumeratorAtPath:dir];
            for (NSString *f in en) {
                if ([f hasPrefix:@"game/"] || ![en.fileAttributes.fileType isEqualToString:NSFileTypeRegular]) continue;
                add(f, en.fileAttributes.fileSize);
            }
        }
    }
    NSMutableString *out = [NSMutableString string];
    unsigned long long total = 0;
    for (NSString *k in [sizes.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        total += sizes[k].unsignedLongLongValue;
        [out appendFormat:@"%-5s %8.0f MB\n", k.UTF8String, sizes[k].doubleValue / 1e6];
    }
    [out appendFormat:@"\nTOTAL %8.0f MB", total / 1e6];
    return out;
}


static NSString *s2_device_model_name(void) {
    struct utsname sysInfo;
    uname(&sysInfo);
    return [NSString stringWithCString:sysInfo.machine encoding:NSUTF8StringEncoding] ?: @"iOS Device";
}

static BOOL s2_required_files_ready(NSDictionary<NSString *, NSNumber *> **outStatus) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = s2_sims_base_dir();
    NSString *game = [base stringByAppendingPathComponent:@"game"];
    NSString *extRuntime = [base stringByAppendingPathComponent:@"runtime"];
    NSString *tsBin = [game stringByAppendingPathComponent:@"EP9/TSBin"];
    NSString *altBin = [base stringByAppendingPathComponent:@"EP9/TSBin"];

    BOOL hasZip = [fm fileExistsAtPath:[base stringByAppendingPathComponent:@"game.zip"]] ||
                  [fm fileExistsAtPath:[game stringByAppendingPathComponent:@"game.zip"]];
    BOOL hasZmi = [fm fileExistsAtPath:[base stringByAppendingPathComponent:@"game.zmi"]] ||
                  [fm fileExistsAtPath:[game stringByAppendingPathComponent:@"game.zmi"]];
    BOOL hasExe = [fm fileExistsAtPath:[extRuntime stringByAppendingPathComponent:@"Sims2EP9.exe"]] ||
                  [fm fileExistsAtPath:[tsBin stringByAppendingPathComponent:@"Sims2EP9.exe"]] ||
                  [fm fileExistsAtPath:[altBin stringByAppendingPathComponent:@"Sims2EP9.exe"]];
    BOOL hasDll = [fm fileExistsAtPath:[extRuntime stringByAppendingPathComponent:@"ijl15.dll"]] ||
                  [fm fileExistsAtPath:[tsBin stringByAppendingPathComponent:@"ijl15.dll"]] ||
                  [fm fileExistsAtPath:[altBin stringByAppendingPathComponent:@"ijl15.dll"]];

    if (outStatus) {
        *outStatus = @{
            @"game.zip": @(hasZip),
            @"game.zmi": @(hasZmi),
            @"Sims2EP9.exe": @(hasExe),
            @"ijl15.dll": @(hasDll),
        };
    }
    return hasZip && hasZmi && hasExe && hasDll;
}

// texto no idioma escolhido no seletor (PT, EN, ES)
static NSString *L(NSString *pt, NSString *en, NSString *es) {
    NSString *f = [s2_sims_base_dir() stringByAppendingPathComponent:@"userdata/language.txt"];
    NSString *v = [NSString stringWithContentsOfFile:f encoding:NSUTF8StringEncoding error:nil];
    if ([v hasPrefix:@"english"]) return en;
    if ([v hasPrefix:@"spanish"]) return es;
    return pt;
}

static BOOL s2_pack_installed(NSString *code) {
    NSString *base = s2_sims_base_dir();
    NSString *want = [[code stringByAppendingString:@"/tsdata/"] lowercaseString];
    for (NSString *dir in @[base, [base stringByAppendingPathComponent:@"game"]]) {
        NSString *loose = [dir stringByAppendingPathComponent:[code stringByAppendingString:@"/TSData"]];
        if ([[NSFileManager defaultManager] fileExistsAtPath:loose]) return YES;
        NSData *z = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"game.zmi"]
                                           options:NSDataReadingMappedIfSafe error:nil];
        const uint8_t *p = z.bytes;
        for (NSUInteger i = 48; i + 34 <= z.length; ) {
            NSUInteger n = p[i + 32] | (p[i + 33] << 8);
            if (i + 34 + n > z.length) break;
            if (n >= want.length && !strncasecmp((const char *)p + i + 34, want.UTF8String, want.length)) return YES;
            i += 34 + n;
        }
    }
    return NO;
}

@interface Sims2LauncherViewController : UIViewController <UIDocumentPickerDelegate>
@property (nonatomic, copy) void (^onPlay)(void);
@property (nonatomic, strong) UIButton *playButton;
@property (nonatomic, strong) UILabel *statusBanner;
@property (nonatomic, strong) UILabel *filesListLabel;
@property (nonatomic, strong) UISegmentedControl *langControl;
@property (nonatomic, strong) UISwitch *perfSwitch;
@property (nonatomic, strong) NSMutableSet<NSString *> *disabledPacks;
@property (nonatomic, strong) NSArray<NSString *> *langCodes;
@property (nonatomic, assign) NSInteger tab;
@property (nonatomic, assign) BOOL importingPack;
@property (nonatomic, strong) NSArray<UIView *> *cards;
@end

@implementation Sims2LauncherViewController

- (BOOL)prefersStatusBarHidden { return YES; }

- (UIColor *)cardColor {
    return [UIColor colorWithRed:0.11 green:0.16 blue:0.27 alpha:0.94];
}

- (UIView *)makeCard:(NSString *)title content:(NSArray<UIView *> *)views {
    UIView *card = [[UIView alloc] init];
    Class glass = NSClassFromString(@"UIGlassEffect");
    UIVisualEffect *fx = glass ? [[glass alloc] init]
        : [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterialDark];
    UIVisualEffectView *bg = [[UIVisualEffectView alloc] initWithEffect:fx];
    bg.frame = card.bounds;
    bg.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    bg.layer.cornerRadius = 16;
    bg.clipsToBounds = YES;
    [card addSubview:bg];
    card.layer.cornerRadius = 16;
    card.layer.borderWidth = 1;
    card.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.10].CGColor;
    card.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10;
    stack.translatesAutoresizingMaskIntoConstraints = NO;

    if (title.length > 0) {
        UILabel *t = [[UILabel alloc] init];
        t.text = title;
        t.font = [UIFont boldSystemFontOfSize:15];
        t.textColor = [UIColor colorWithRed:0.65 green:0.80 blue:1.0 alpha:1.0];
        [stack addArrangedSubview:t];
    }
    for (UIView *v in views) {
        [stack addArrangedSubview:v];
    }
    [card addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:16],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-16],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
    ]];
    return card;
}

- (UIButton *)makeActionBtn:(NSString *)title bg:(UIColor *)bg fg:(UIColor *)fg action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:fg forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    b.backgroundColor = bg;
    b.layer.cornerRadius = 12;
    [b.heightAnchor constraintEqualToConstant:44].active = YES;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)loadDisabledPacks {
    self.disabledPacks = [NSMutableSet set];
    NSString *path = [s2_sims_base_dir() stringByAppendingPathComponent:@"disabled_packs.txt"];
    NSString *txt = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    for (NSString *line in [txt componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (trimmed.length > 0) [self.disabledPacks addObject:trimmed];
    }
}

- (void)saveDisabledPacks {
    NSString *path = [s2_sims_base_dir() stringByAppendingPathComponent:@"disabled_packs.txt"];
    NSArray *sorted = [[self.disabledPacks allObjects] sortedArrayUsingSelector:@selector(compare:)];
    NSString *out = [sorted componentsJoinedByString:@"\n"];
    [out writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.06 green:0.09 blue:0.17 alpha:1.0];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    NSArray *colors = @[UIColor.systemTealColor, UIColor.systemBlueColor, UIColor.systemGreenColor];
    for (int i = 0; i < 3; i++) {
        UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(i * 260 - 80, i * 280 + 40, 360, 360)];
        dot.backgroundColor = [colors[i] colorWithAlphaComponent:0.40];
        dot.layer.cornerRadius = 180;
        [self.view addSubview:dot];
        [UIView animateWithDuration:6 + i delay:0
                            options:UIViewAnimationOptionRepeat | UIViewAnimationOptionAutoreverse
                         animations:^{ dot.transform = CGAffineTransformMakeTranslation(120 - i * 90, 90); }
                         completion:nil];
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = s2_sims_base_dir();
    [fm createDirectoryAtPath:[base stringByAppendingPathComponent:@"game/EP9/TSBin"] withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:[base stringByAppendingPathComponent:@"userdata"] withIntermediateDirectories:YES attributes:nil error:nil];
    [self loadDisabledPacks];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor],
    ]];

    UIStackView *root = [[UIStackView alloc] init];
    root.axis = UILayoutConstraintAxisVertical;
    root.spacing = 14;
    root.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:root];
    [NSLayoutConstraint activateConstraints:@[
        [root.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:20],
        [root.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-28],
        [root.centerXAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.centerXAnchor],
        [root.widthAnchor constraintLessThanOrEqualToConstant:620],
        [root.leadingAnchor constraintGreaterThanOrEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:16],
        [root.trailingAnchor constraintLessThanOrEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-16],
    ]];

    // Header: welcome + device model
    UILabel *titleLbl = [[UILabel alloc] init];
    titleLbl.text = @"The Sims 2";
    titleLbl.font = [UIFont systemFontOfSize:34 weight:UIFontWeightHeavy];
    titleLbl.textColor = [UIColor whiteColor];
    titleLbl.textAlignment = NSTextAlignmentCenter;

    UILabel *subLbl = [[UILabel alloc] init];
    NSString *iosVer = [UIDevice currentDevice].systemVersion;
    subLbl.text = [NSString stringWithFormat:L(@"Bem-vindo ao Launcher • %@ • iOS %@", @"Welcome • %@ • iOS %@", @"Bienvenido • %@ • iOS %@"), s2_device_model_name(), iosVer];
    subLbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    subLbl.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.70];
    subLbl.textAlignment = NSTextAlignmentCenter;
    subLbl.numberOfLines = 0;

    UIView *top = [[UIView alloc] init];
    [top.heightAnchor constraintEqualToConstant:84].active = YES;
    UIView *bob = [[UIView alloc] init];
    bob.translatesAutoresizingMaskIntoConstraints = NO;
    [top addSubview:bob];
    [NSLayoutConstraint activateConstraints:@[
        [bob.centerXAnchor constraintEqualToAnchor:top.centerXAnchor], [bob.topAnchor constraintEqualToAnchor:top.topAnchor],
        [bob.widthAnchor constraintEqualToConstant:44], [bob.heightAnchor constraintEqualToConstant:72]]];
    UIBezierPath *d = [UIBezierPath bezierPath];
    [d moveToPoint:CGPointMake(22, 0)]; [d addLineToPoint:CGPointMake(44, 36)];
    [d addLineToPoint:CGPointMake(22, 72)]; [d addLineToPoint:CGPointMake(0, 36)]; [d closePath];
    CAShapeLayer *gem = [CAShapeLayer layer];
    gem.path = d.CGPath;
    gem.fillColor = UIColor.systemGreenColor.CGColor;
    gem.shadowColor = UIColor.greenColor.CGColor;
    gem.shadowOpacity = 0.9f; gem.shadowRadius = 14; gem.shadowOffset = CGSizeZero;
    [bob.layer addSublayer:gem];
    [UIView animateWithDuration:1.4 delay:0 options:UIViewAnimationOptionRepeat | UIViewAnimationOptionAutoreverse
                     animations:^{ bob.transform = CGAffineTransformMakeTranslation(0, 10); } completion:nil];
    [root addArrangedSubview:top];
    [root addArrangedSubview:titleLbl];
    [root addArrangedSubview:subLbl];

    // Giant PLAY button
    self.playButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.playButton setTitle:L(@"▶  JOGAR", @"▶  PLAY", @"▶  JUGAR") forState:UIControlStateNormal];
    [self.playButton setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    self.playButton.titleLabel.font = [UIFont systemFontOfSize:26 weight:UIFontWeightBlack];
    self.playButton.backgroundColor = [UIColor colorWithRed:0.13 green:0.65 blue:0.35 alpha:1.0];
    self.playButton.layer.cornerRadius = 18;
    self.playButton.layer.shadowColor = [UIColor blackColor].CGColor;
    self.playButton.layer.shadowOpacity = 0.35f;
    self.playButton.layer.shadowRadius = 10.0f;
    self.playButton.layer.shadowOffset = CGSizeMake(0, 4);
    [self.playButton.heightAnchor constraintEqualToConstant:68].active = YES;
    [self.playButton addTarget:self action:@selector(onPlayTapped) forControlEvents:UIControlEventTouchUpInside];
    [root addArrangedSubview:self.playButton];

    self.statusBanner = [[UILabel alloc] init];
    self.statusBanner.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    self.statusBanner.textAlignment = NSTextAlignmentCenter;
    self.statusBanner.numberOfLines = 0;
    [root addArrangedSubview:self.statusBanner];

    // Import & files status card
    self.filesListLabel = [[UILabel alloc] init];
    self.filesListLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightMedium];
    self.filesListLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.90];
    self.filesListLabel.numberOfLines = 0;

    UIButton *importBtn = [self makeActionBtn:L(@"Importar arquivos (game.zip, .zmi, EP9)", @"Import files (game.zip, .zmi, EP9)", @"Importar archivos (game.zip, .zmi, EP9)")
                                           bg:[UIColor colorWithRed:0.20 green:0.42 blue:0.82 alpha:1.0]
                                           fg:[UIColor whiteColor]
                                       action:@selector(onImportTapped)];
    UIButton *refreshBtn = [self makeActionBtn:L(@"Verificar arquivos novamente", @"Check files again", @"Verificar archivos de nuevo")
                                            bg:[[UIColor whiteColor] colorWithAlphaComponent:0.12]
                                            fg:[UIColor whiteColor]
                                        action:@selector(refreshStatus)];
    [root addArrangedSubview:[self makeCard:L(@"ARQUIVOS DO JOGO", @"GAME FILES", @"ARCHIVOS DEL JUEGO") content:@[self.filesListLabel, importBtn, refreshBtn]]];

    // Language & preferences card
    self.langCodes = @[@"brazilian", @"portuguese", @"english", @"spanish"];
    self.langControl = [[UISegmentedControl alloc] initWithItems:@[@"PT-BR", @"PT-PT", @"EN", @"ES"]];
    self.langControl.selectedSegmentIndex = [self currentLangIndex];
    if (@available(iOS 13.0, *)) {
        self.langControl.selectedSegmentTintColor = [UIColor colorWithRed:0.20 green:0.42 blue:0.82 alpha:1.0];
        [self.langControl setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor]} forState:UIControlStateNormal];
        [self.langControl setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor]} forState:UIControlStateSelected];
    }
    [self.langControl addTarget:self action:@selector(onLangChanged) forControlEvents:UIControlEventValueChanged];

    UIStackView *perfRow = [[UIStackView alloc] init];
    perfRow.axis = UILayoutConstraintAxisHorizontal;
    perfRow.alignment = UIStackViewAlignmentCenter;
    UILabel *perfLbl = [[UILabel alloc] init];
    perfLbl.text = L(@"Log de FPS / RAM / Temperatura (perf.log)", @"FPS / RAM / heat counter", @"Contador de FPS / RAM / calor");
    perfLbl.font = [UIFont systemFontOfSize:13];
    perfLbl.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.85];
    perfLbl.numberOfLines = 0;
    self.perfSwitch = [[UISwitch alloc] init];
    self.perfSwitch.on = [fm fileExistsAtPath:[base stringByAppendingPathComponent:@"perf_enable"]];
    [self.perfSwitch addTarget:self action:@selector(onPerfChanged) forControlEvents:UIControlEventValueChanged];
    [perfRow addArrangedSubview:perfLbl];
    [perfRow addArrangedSubview:self.perfSwitch];

    [root addArrangedSubview:[self makeCard:L(@"IDIOMA E PREFERÊNCIAS", @"LANGUAGE AND PREFERENCES", @"IDIOMA Y PREFERENCIAS") content:@[self.langControl, perfRow]]];

    // Expansions card
    NSMutableArray<UIView *> *expViews = [NSMutableArray array];
    NSArray<NSArray<NSString *> *> *packs = @[
        @[@"EP1", @"Vida de Universitário"],
        @[@"EP2", @"Vida Noturna"],
        @[@"EP3", @"Aberto para Negócios"],
        @[@"EP4", @"Bichos de Estimação"],
        @[@"EP5", @"Quatro Estações"],
        @[@"EP6", @"Bon Voyage"],
        @[@"EP7", @"Tempo Livre"],
        @[@"EP8", @"Vida de Apartamento"],
        @[@"SP1", @"Diversão em Família"],
        @[@"SP2", @"Glamour"],
        @[@"SP4", @"Festas"],
        @[@"SP5", @"Moda H&M"],
        @[@"SP6", @"Estilo Teen"],
        @[@"SP7", @"Cozinha & Banho"],
        @[@"SP8", @"Mansões & Jardins"],
    ];
    for (NSUInteger i = 0; i < packs.count; ++i) {
        NSString *code = packs[i][0];
        NSString *name = packs[i][1];
        UIStackView *row = [[UIStackView alloc] init];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.alignment = UIStackViewAlignmentCenter;
        UILabel *lbl = [[UILabel alloc] init];
        lbl.text = [NSString stringWithFormat:@"%@ — %@", code, name];
        lbl.font = [UIFont systemFontOfSize:13];
        lbl.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.88];
        UISwitch *sw = [[UISwitch alloc] init];
        sw.tag = (NSInteger)i;
        sw.accessibilityIdentifier = code;
        BOOL has = s2_pack_installed(code);
        sw.enabled = has;
        sw.on = has && ![self.disabledPacks containsObject:code];
        if (!has) lbl.text = [lbl.text stringByAppendingString:L(@" (não instalado)", @" (not installed)", @" (no instalado)")];
        [sw addTarget:self action:@selector(onPackToggled:) forControlEvents:UIControlEventValueChanged];
        [row addArrangedSubview:lbl];
        [row addArrangedSubview:sw];
        [expViews addObject:row];
    }
    [expViews addObject:[self makeActionBtn:L(@"Importar expansão (.zip)", @"Import expansion (.zip)", @"Importar expansión (.zip)")
                                         bg:[UIColor colorWithRed:0.20 green:0.42 blue:0.82 alpha:1.0]
                                         fg:[UIColor whiteColor]
                                     action:@selector(onImportPackTapped)]];
    UILabel *expNote = [[UILabel alloc] init];
    expNote.text = L(@"EP9 é obrigatório para iniciar o jogo. A lista fica salva em Sims2/disabled_packs.txt.", @"EP9 is required to start the game.", @"EP9 es obligatorio para iniciar el juego.");
    expNote.font = [UIFont systemFontOfSize:11];
    expNote.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.55];
    expNote.numberOfLines = 0;
    [expViews addObject:expNote];
    [root addArrangedSubview:[self makeCard:L(@"EXPANSÕES E COLEÇÕES", @"EXPANSIONS AND STUFF PACKS", @"EXPANSIONES Y ACCESORIOS") content:expViews]];

    // Backup card
    UIButton *backupBtn = [self makeActionBtn:L(@"Fazer backup dos saves (userdata)", @"Back up saves (userdata)", @"Copia de seguridad de partidas")
                                           bg:[UIColor colorWithRed:0.18 green:0.50 blue:0.46 alpha:1.0]
                                           fg:[UIColor whiteColor]
                                       action:@selector(onBackupTapped)];
    [root addArrangedSubview:[self makeCard:@"BACKUP" content:@[backupBtn]]];

    // Credits card
    UILabel *credits = [[UILabel alloc] init];
    credits.text = L(@"• Port iOS: Wahadinho\n• ANGLE Metal (iOS): jm2/angle-ios\n• Melhorias e Launcher: CodeByEl",
                     @"• iOS port: Wahadinho\n• ANGLE Metal (iOS): jm2/angle-ios\n• Improvements and launcher: CodeByEl",
                     @"• Port iOS: Wahadinho\n• ANGLE Metal (iOS): jm2/angle-ios\n• Mejoras y launcher: CodeByEl");
    credits.font = [UIFont systemFontOfSize:12];
    credits.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.75];
    credits.numberOfLines = 0;
    [root addArrangedSubview:[self makeCard:L(@"CRÉDITOS", @"CREDITS", @"CRÉDITOS") content:@[credits]]];

    UILabel *sizeLbl = [[UILabel alloc] init];
    sizeLbl.font = [UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightMedium];
    sizeLbl.textColor = UIColor.whiteColor;
    sizeLbl.numberOfLines = 0;
    sizeLbl.text = L(@"Calculando…", @"Calculating…", @"Calculando…");
    [root addArrangedSubview:[self makeCard:L(@"TAMANHO DO JOGO", @"GAME SIZE", @"TAMAÑO DEL JUEGO") content:@[sizeLbl]]];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *report = s2_size_report();
        dispatch_async(dispatch_get_main_queue(), ^{ sizeLbl.text = report; });
    });

    NSMutableArray<UIView *> *cards = [NSMutableArray array];
    for (UIView *v in root.arrangedSubviews) if ([v.subviews.firstObject isKindOfClass:UIVisualEffectView.class]) [cards addObject:v];
    self.cards = cards; // ordem: arquivos, ajustes, expansões, backup, créditos
    UISegmentedControl *tabs = [[UISegmentedControl alloc] initWithItems:@[
        L(@"Início", @"Home", @"Inicio"), L(@"Expansões", @"Expansions", @"Expansiones"),
        L(@"Ajustes", @"Settings", @"Ajustes"), @"Saves", L(@"Tamanho", @"Size", @"Tamaño")]];
    tabs.selectedSegmentIndex = self.tab;
    [tabs addTarget:self action:@selector(onTab:) forControlEvents:UIControlEventValueChanged];
    [root insertArrangedSubview:tabs atIndex:[root.arrangedSubviews indexOfObject:self.statusBanner] + 1];
    [self onTab:tabs];
    [self refreshStatus];
}

- (void)onTab:(UISegmentedControl *)tabs {
    self.tab = tabs.selectedSegmentIndex;
    const NSInteger page[] = {0, 2, 1, 3, 3, 4};
    for (NSUInteger i = 0; i < self.cards.count && i < 6; i++) self.cards[i].hidden = page[i] != self.tab;
}

- (NSInteger)currentLangIndex {
    NSString *langFile = [s2_sims_base_dir() stringByAppendingPathComponent:@"userdata/language.txt"];
    NSString *saved = [NSString stringWithContentsOfFile:langFile encoding:NSUTF8StringEncoding error:nil];
    saved = [[saved stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    NSInteger idx = [self.langCodes indexOfObject:saved];
    return idx == NSNotFound ? 0 : idx;
}

- (void)onLangChanged {
    NSString *code = self.langCodes[self.langControl.selectedSegmentIndex];
    NSString *langFile = [s2_sims_base_dir() stringByAppendingPathComponent:@"userdata/language.txt"];
    [code writeToFile:langFile atomically:YES encoding:NSUTF8StringEncoding error:nil];
    setenv("S2_STEAM_LANGUAGE", code.UTF8String, 1);
    for (UIView *v in self.view.subviews.copy) [v removeFromSuperview];
    [self viewDidLoad]; // redesenha no novo idioma
}

- (void)onPerfChanged {
    NSString *flag = [s2_sims_base_dir() stringByAppendingPathComponent:@"perf_enable"];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (self.perfSwitch.on) {
        [@"" writeToFile:flag atomically:YES encoding:NSUTF8StringEncoding error:nil];
    } else {
        [fm removeItemAtPath:flag error:nil];
    }
}

- (void)onPackToggled:(UISwitch *)sw {
    NSString *code = sw.accessibilityIdentifier;
    if (!code) return;
    if (sw.on) [self.disabledPacks removeObject:code];
    else [self.disabledPacks addObject:code];
    [self saveDisabledPacks];
}

- (void)refreshStatus {
    NSDictionary<NSString *, NSNumber *> *st = nil;
    BOOL ready = s2_required_files_ready(&st);
    NSArray<NSString *> *order = @[@"game.zip", @"game.zmi", @"Sims2EP9.exe", @"ijl15.dll"];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *k in order) {
        BOOL ok = st[k].boolValue;
        [lines addObject:[NSString stringWithFormat:@"%@  %@", ok ? @"✓" : @"✗", k]];
    }
    self.filesListLabel.text = [lines componentsJoinedByString:@"\n"];

    if (ready) {
        self.playButton.alpha = 1.0;
        self.playButton.backgroundColor = [UIColor colorWithRed:0.13 green:0.65 blue:0.35 alpha:1.0];
        self.statusBanner.text = L(@"Tudo pronto para jogar!", @"Ready to play!", @"¡Listo para jugar!");
        self.statusBanner.textColor = [UIColor colorWithRed:0.42 green:0.90 blue:0.58 alpha:1.0];
    } else {
        self.playButton.alpha = 0.65;
        self.playButton.backgroundColor = [UIColor colorWithRed:0.45 green:0.48 blue:0.55 alpha:1.0];
        self.statusBanner.text = L(@"Faltam arquivos do jogo. Importe acima ou copie para Arquivos → The Sims 2 → Sims2/.", @"Game files are missing. Import them or copy them to Sims2/.", @"Faltan archivos del juego. Impórtalos o cópialos en Sims2/.");
        self.statusBanner.textColor = [UIColor colorWithRed:1.0 green:0.78 blue:0.35 alpha:1.0];
    }
}

- (void)showAlert:(NSString *)title message:(NSString *)msg {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)onPlayTapped {
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleHeavy] impactOccurred];
    if (!s2_required_files_ready(nil)) {
        [self showAlert:L(@"Arquivos ausentes", @"Missing files", @"Faltan archivos")
                message:L(@"Importe game.zip, game.zmi, Sims2EP9.exe e ijl15.dll antes de iniciar para evitar que o app feche.", @"Import game.zip, game.zmi, Sims2EP9.exe and ijl15.dll first.", @"Importa game.zip, game.zmi, Sims2EP9.exe e ijl15.dll primero.")];
        return;
    }
    if (self.onPlay) self.onPlay();
}

- (void)onImportPackTapped {
    [self onImportTapped];
    self.importingPack = YES;
}

- (void)installPacks:(NSArray<NSURL *> *)urls {
    UIAlertController *wait = [UIAlertController alertControllerWithTitle:L(@"Extraindo…", @"Extracting…", @"Extrayendo…")
        message:L(@"Não feche o app.", @"Keep the app open.", @"No cierres la app.") preferredStyle:UIAlertControllerStyleAlert];
    [self presentViewController:wait animated:YES completion:^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSInteger total = 0; BOOL bad = NO;
            for (NSURL *url in urls) {
                BOOL scoped = [url startAccessingSecurityScopedResource];
                NSInteger n = s2_unzip_packs(url.path, [s2_sims_base_dir() stringByAppendingPathComponent:@"game"]);
                if (scoped) [url stopAccessingSecurityScopedResource];
                if (n < 0) bad = YES; else total += n;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [wait dismissViewControllerAnimated:YES completion:^{
                    for (UIView *v in self.view.subviews.copy) [v removeFromSuperview];
                    [self viewDidLoad];
                    NSString *msg = bad
                        ? L(@"Falhou: zip inválido ou sem espaço. Importe de novo.", @"Failed: bad zip or no space. Import again.", @"Error: zip inválido o sin espacio.")
                        : [NSString stringWithFormat:L(@"%ld arquivos extraídos.", @"%ld files extracted.", @"%ld archivos extraídos."), (long)total];
                    [self showAlert:L(@"Expansão", @"Expansion", @"Expansión") message:msg];
                }];
            });
        });
    }];
}

- (void)onImportTapped {
    self.importingPack = NO;
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initWithDocumentTypes:@[@"public.item", @"public.data", @"public.zip-archive"]
                       inMode:UIDocumentPickerModeImport];
    picker.delegate = self;
    picker.allowsMultipleSelection = YES;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    if (self.importingPack) { [self installPacks:urls]; return; }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = s2_sims_base_dir();
    NSString *tsBin = [base stringByAppendingPathComponent:@"game/EP9/TSBin"];
    [fm createDirectoryAtPath:tsBin withIntermediateDirectories:YES attributes:nil error:nil];

    NSMutableArray<NSString *> *copied = [NSMutableArray array];
    NSMutableArray<NSString *> *failed = [NSMutableArray array];

    for (NSURL *url in urls) {
        BOOL scoped = [url startAccessingSecurityScopedResource];
        NSString *name = url.lastPathComponent;
        NSString *lower = name.lowercaseString;
        NSString *destDir = base;
        if ([lower isEqualToString:@"sims2ep9.exe"] || [lower isEqualToString:@"ijl15.dll"]) {
            destDir = tsBin;
        }
        NSString *destPath = [destDir stringByAppendingPathComponent:name];
        [fm removeItemAtPath:destPath error:nil];
        NSError *err = nil;
        if ([fm copyItemAtURL:url toURL:[NSURL fileURLWithPath:destPath] error:&err]) {
            [copied addObject:name];
        } else {
            [failed addObject:[NSString stringWithFormat:@"%@ (%@)", name, err.localizedDescription ?: @"erro"]];
        }
        if (scoped) [url stopAccessingSecurityScopedResource];
    }
    [self refreshStatus];
    NSString *msg = [NSString stringWithFormat:@"Importados: %@%@",
                     copied.count ? [copied componentsJoinedByString:@", "] : @"nenhum",
                     failed.count ? [NSString stringWithFormat:@"\nFalhas: %@", [failed componentsJoinedByString:@", "]] : @""];
    [self showAlert:L(@"Importação concluída", @"Import finished", @"Importación terminada") message:msg];
}

- (void)onBackupTapped {
    NSString *userdata = [s2_sims_base_dir() stringByAppendingPathComponent:@"userdata"];
    NSURL *folderURL = [NSURL fileURLWithPath:userdata isDirectory:YES];
    NSFileCoordinator *coord = [[NSFileCoordinator alloc] init];
    __block NSError *coordErr = nil;
    __block NSURL *zipCopy = nil;
    [coord coordinateReadingItemAtURL:folderURL
                              options:NSFileCoordinatorReadingForUploading
                                error:&coordErr
                           byAccessor:^(NSURL * _Nonnull newURL) {
        NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:@"Sims2_Backup.zip"];
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm removeItemAtPath:tmp error:nil];
        if ([fm copyItemAtURL:newURL toURL:[NSURL fileURLWithPath:tmp] error:nil]) {
            zipCopy = [NSURL fileURLWithPath:tmp];
        }
    }];
    if (coordErr || !zipCopy) {
        [self showAlert:@"Backup" message:L(@"Não foi possível gerar o arquivo de backup dos saves.", @"Could not create the save backup.", @"No se pudo crear la copia de las partidas.")];
        return;
    }
    UIActivityViewController *avc = [[UIActivityViewController alloc] initWithActivityItems:@[zipCopy] applicationActivities:nil];
    if (avc.popoverPresentationController) {
        avc.popoverPresentationController.sourceView = self.view;
        avc.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
    }
    [self presentViewController:avc animated:YES completion:nil];
}

@end
