#import <UIKit/UIKit.h>
#import <sys/utsname.h>

static NSString *s2_sims_base_dir(void) {
    NSString *docDir = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docDir stringByAppendingPathComponent:@"Sims2"];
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

@interface Sims2LauncherViewController : UIViewController <UIDocumentPickerDelegate>
@property (nonatomic, copy) void (^onPlay)(void);
@property (nonatomic, strong) UIButton *playButton;
@property (nonatomic, strong) UILabel *statusBanner;
@property (nonatomic, strong) UILabel *filesListLabel;
@property (nonatomic, strong) UISegmentedControl *langControl;
@property (nonatomic, strong) UISwitch *perfSwitch;
@property (nonatomic, strong) NSMutableSet<NSString *> *disabledPacks;
@property (nonatomic, strong) NSArray<NSString *> *langCodes;
@end

@implementation Sims2LauncherViewController

- (BOOL)prefersStatusBarHidden { return YES; }

- (UIColor *)cardColor {
    return [UIColor colorWithRed:0.11 green:0.16 blue:0.27 alpha:0.94];
}

- (UIView *)makeCard:(NSString *)title content:(NSArray<UIView *> *)views {
    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [self cardColor];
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
    subLbl.text = [NSString stringWithFormat:@"Bem-vindo ao Launcher • %@ • iOS %@", s2_device_model_name(), iosVer];
    subLbl.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    subLbl.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.70];
    subLbl.textAlignment = NSTextAlignmentCenter;
    subLbl.numberOfLines = 0;

    [root addArrangedSubview:titleLbl];
    [root addArrangedSubview:subLbl];

    // Giant PLAY button
    self.playButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.playButton setTitle:@"▶  JOGAR" forState:UIControlStateNormal];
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

    UIButton *importBtn = [self makeActionBtn:@"Importar arquivos (game.zip, .zmi, EP9)"
                                           bg:[UIColor colorWithRed:0.20 green:0.42 blue:0.82 alpha:1.0]
                                           fg:[UIColor whiteColor]
                                       action:@selector(onImportTapped)];
    UIButton *refreshBtn = [self makeActionBtn:@"Verificar arquivos novamente"
                                            bg:[[UIColor whiteColor] colorWithAlphaComponent:0.12]
                                            fg:[UIColor whiteColor]
                                        action:@selector(refreshStatus)];
    [root addArrangedSubview:[self makeCard:@"ARQUIVOS DO JOGO" content:@[self.filesListLabel, importBtn, refreshBtn]]];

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
    perfLbl.text = @"Log de FPS / RAM / Temperatura (perf.log)";
    perfLbl.font = [UIFont systemFontOfSize:13];
    perfLbl.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.85];
    perfLbl.numberOfLines = 0;
    self.perfSwitch = [[UISwitch alloc] init];
    self.perfSwitch.on = [fm fileExistsAtPath:[base stringByAppendingPathComponent:@"perf_enable"]];
    [self.perfSwitch addTarget:self action:@selector(onPerfChanged) forControlEvents:UIControlEventValueChanged];
    [perfRow addArrangedSubview:perfLbl];
    [perfRow addArrangedSubview:self.perfSwitch];

    [root addArrangedSubview:[self makeCard:@"IDIOMA E PREFERÊNCIAS" content:@[self.langControl, perfRow]]];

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
        sw.on = ![self.disabledPacks containsObject:code];
        [sw addTarget:self action:@selector(onPackToggled:) forControlEvents:UIControlEventValueChanged];
        [row addArrangedSubview:lbl];
        [row addArrangedSubview:sw];
        [expViews addObject:row];
    }
    UILabel *expNote = [[UILabel alloc] init];
    expNote.text = @"EP9 é obrigatório para iniciar o jogo. A lista fica salva em Sims2/disabled_packs.txt.";
    expNote.font = [UIFont systemFontOfSize:11];
    expNote.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.55];
    expNote.numberOfLines = 0;
    [expViews addObject:expNote];
    [root addArrangedSubview:[self makeCard:@"EXPANSÕES E COLEÇÕES" content:expViews]];

    // Backup card
    UIButton *backupBtn = [self makeActionBtn:@"Fazer backup dos saves (userdata)"
                                           bg:[UIColor colorWithRed:0.18 green:0.50 blue:0.46 alpha:1.0]
                                           fg:[UIColor whiteColor]
                                       action:@selector(onBackupTapped)];
    [root addArrangedSubview:[self makeCard:@"BACKUP" content:@[backupBtn]]];

    // Credits card
    UILabel *credits = [[UILabel alloc] init];
    credits.text = @"• Port original (Android): phys-winner/pc_decomp_ts2\n"
                   @"• ANGLE Metal (iOS): jm2/angle-ios\n"
                   @"• Port iOS / Melhorias / Launcher: CodeByEl/codebyel";
    credits.font = [UIFont systemFontOfSize:12];
    credits.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.75];
    credits.numberOfLines = 0;
    [root addArrangedSubview:[self makeCard:@"CRÉDITOS" content:@[credits]]];

    [self refreshStatus];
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
        self.statusBanner.text = @"Tudo pronto para jogar!";
        self.statusBanner.textColor = [UIColor colorWithRed:0.42 green:0.90 blue:0.58 alpha:1.0];
    } else {
        self.playButton.alpha = 0.65;
        self.playButton.backgroundColor = [UIColor colorWithRed:0.45 green:0.48 blue:0.55 alpha:1.0];
        self.statusBanner.text = @"Faltam arquivos do jogo. Importe acima ou copie para Arquivos → The Sims 2 → Sims2/.";
        self.statusBanner.textColor = [UIColor colorWithRed:1.0 green:0.78 blue:0.35 alpha:1.0];
    }
}

- (void)showAlert:(NSString *)title message:(NSString *)msg {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)onPlayTapped {
    if (!s2_required_files_ready(nil)) {
        [self showAlert:@"Arquivos ausentes"
                message:@"Importe game.zip, game.zmi, Sims2EP9.exe e ijl15.dll antes de iniciar para evitar que o app feche."];
        return;
    }
    if (self.onPlay) self.onPlay();
}

- (void)onImportTapped {
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initWithDocumentTypes:@[@"public.item", @"public.data", @"public.zip-archive"]
                       inMode:UIDocumentPickerModeImport];
    picker.delegate = self;
    picker.allowsMultipleSelection = YES;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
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
    [self showAlert:@"Importação concluída" message:msg];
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
        [self showAlert:@"Backup" message:@"Não foi possível gerar o arquivo de backup dos saves."];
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
