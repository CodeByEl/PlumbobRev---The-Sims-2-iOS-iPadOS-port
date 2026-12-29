#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <AVFoundation/AVFoundation.h>
#import <sys/utsname.h>
#import <zlib.h>
#include <fcntl.h>
#include <stdlib.h>
#include <unistd.h>

#import "ios_game_import.h"

static NSString *const S2_WAHADINHO_URL    = @"https://github.com/Wahadinho/The-Sims-2-iOS-The-Sims-2-Legacy-Collection-for-iPad-OS";
static NSString *const S2_ANDROID_PORT_URL = @"https://github.com/phys-winner/pc_decomp_ts2";
/* 100% deixa a interface minuscula; no iPad ~225% e o confortavel, no iPhone 250%. */
static NSInteger S2DefaultUiScale(void) {
    return [[UIDevice currentDevice] userInterfaceIdiom] == UIUserInterfaceIdiomPad ? 225 : 250;
}

static NSString *const S2_CODEBYEL_REPO    = @"CodeByEl/PlumbobRev---The-Sims-2-iOS-iPadOS-port";
static NSString *const S2_CODEBYEL_URL     = @"https://github.com/CodeByEl/PlumbobRev---The-Sims-2-iOS-iPadOS-port";
static NSString *const S2_ANGLE_IOS_URL    = @"https://github.com/jm2/angle-ios";
static NSString *const S2_WAHADINHO_KOFI_URL = @"https://ko-fi.com/wahadinho";
static NSString *const S2_CODEBYEL_KOFI_URL = @"https://ko-fi.com/codebyel";
static NSString *const S2_REQUIRED_VERSION = @"The Sims 2 Legacy Collection (Steam build 18015495)";

static NSString *s2_sims_base_dir(void) {
    NSString *docDir = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    return [docDir stringByAppendingPathComponent:@"Sims2"];
}

static NSString *s2_backups_dir(void) {
    NSString *dir = [s2_sims_base_dir() stringByAppendingPathComponent:@"backups"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

static NSString *const S2SaveProfilesIndexFile = @"save_profiles.plist";
static NSString *const S2SaveProfilesDirectory = @"save_profiles";
static NSString *const S2DefaultSaveProfileID = @"default";
static NSString *L(NSString *pt, NSString *en, NSString *es);

static void s2_set_save_profile_error(NSError **error, NSInteger code, NSString *description) {
    if (error) {
        *error = [NSError errorWithDomain:@"PlumbobRev.SaveProfiles"
                                     code:code
                                 userInfo:@{NSLocalizedDescriptionKey: description}];
    }
}

static NSDictionary *s2_default_save_profile_index(void) {
    return @{
        @"version": @1,
        @"activeProfileID": S2DefaultSaveProfileID,
        @"profiles": @[@{@"id": S2DefaultSaveProfileID, @"name": @"Default"}],
    };
}

static NSDictionary *s2_load_save_profile_index(NSString *base, NSError **error) {
    NSString *path = [base stringByAppendingPathComponent:S2SaveProfilesIndexFile];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) return s2_default_save_profile_index();

    NSError *readError = nil;
    NSData *data = [NSData dataWithContentsOfFile:path options:0 error:&readError];
    if (!data) {
        if (error) *error = readError;
        return nil;
    }

    NSError *parseError = nil;
    id value = [NSPropertyListSerialization propertyListWithData:data
                                                        options:NSPropertyListImmutable
                                                         format:NULL
                                                          error:&parseError];
    if (![value isKindOfClass:NSDictionary.class]) {
        if (error) *error = parseError ?: [NSError errorWithDomain:@"PlumbobRev.SaveProfiles" code:1 userInfo:@{NSLocalizedDescriptionKey: @"Save profile index is not a dictionary."}];
        return nil;
    }

    NSDictionary *index = value;
    NSArray *profiles = index[@"profiles"];
    NSString *activeID = index[@"activeProfileID"];
    if (![index[@"version"] isEqual:@1] || ![profiles isKindOfClass:NSArray.class] || ![activeID isKindOfClass:NSString.class]) {
        s2_set_save_profile_error(error, 2, @"Save profile index has an unsupported format.");
        return nil;
    }

    NSMutableSet<NSString *> *identifiers = [NSMutableSet set];
    NSMutableSet<NSString *> *names = [NSMutableSet set];
    BOOL foundDefault = NO;
    for (id item in profiles) {
        if (![item isKindOfClass:NSDictionary.class]) {
            s2_set_save_profile_error(error, 3, @"Save profile metadata is invalid.");
            return nil;
        }
        NSString *identifier = item[@"id"];
        NSString *name = item[@"name"];
        if (![identifier isKindOfClass:NSString.class] || ![name isKindOfClass:NSString.class] ||
            name.length == 0 || name.length > 40 ||
            ![[name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] isEqualToString:name]) {
            s2_set_save_profile_error(error, 4, @"A save profile has an invalid name or identifier.");
            return nil;
        }

        if ([identifier isEqualToString:S2DefaultSaveProfileID]) {
            if (foundDefault || ![name isEqualToString:@"Default"]) {
                s2_set_save_profile_error(error, 5, @"The default save profile metadata is invalid.");
                return nil;
            }
            foundDefault = YES;
        } else {
            NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:identifier];
            if (!uuid || ![uuid.UUIDString.lowercaseString isEqualToString:identifier]) {
                s2_set_save_profile_error(error, 6, @"A save profile identifier is invalid.");
                return nil;
            }
        }

        NSString *normalizedName = name.lowercaseString;
        if ([identifiers containsObject:identifier] || [names containsObject:normalizedName]) {
            s2_set_save_profile_error(error, 7, @"Save profile names and identifiers must be unique.");
            return nil;
        }
        [identifiers addObject:identifier];
        [names addObject:normalizedName];
    }

    if (!foundDefault || ![identifiers containsObject:activeID]) {
        s2_set_save_profile_error(error, 8, @"The active save profile is missing.");
        return nil;
    }
    return index;
}

static BOOL s2_write_save_profile_index(NSString *base, NSDictionary *index, NSError **error) {
    NSError *serializeError = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:index
                                                               format:NSPropertyListBinaryFormat_v1_0
                                                              options:0
                                                                error:&serializeError];
    if (!data) {
        if (error) *error = serializeError;
        return NO;
    }
    return [data writeToFile:[base stringByAppendingPathComponent:S2SaveProfilesIndexFile]
                     options:NSDataWritingAtomic
                       error:error];
}

static NSString *s2_save_profile_directory(NSString *base, NSString *identifier) {
    if ([identifier isEqualToString:S2DefaultSaveProfileID])
        return [base stringByAppendingPathComponent:@"userdata"];
    NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:identifier];
    if (!uuid || ![uuid.UUIDString.lowercaseString isEqualToString:identifier]) return nil;
    NSString *profiles = [base stringByAppendingPathComponent:S2SaveProfilesDirectory];
    return [profiles stringByAppendingPathComponent:identifier];
}

static NSString *s2_active_userdata_dir(NSString *base, NSError **error) {
    NSDictionary *index = s2_load_save_profile_index(base, error);
    if (!index) return nil;
    NSString *identifier = index[@"activeProfileID"];
    NSString *profileDir = s2_save_profile_directory(base, identifier);
    if (!profileDir) {
        s2_set_save_profile_error(error, 9, @"The active save profile path is invalid.");
        return nil;
    }
    if (![identifier isEqualToString:S2DefaultSaveProfileID]) {
        BOOL isDirectory = NO;
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:profileDir isDirectory:&isDirectory] || !isDirectory) {
            s2_set_save_profile_error(error, 10, @"The active save profile folder is missing.");
            return nil;
        }
        profileDir = [profileDir stringByAppendingPathComponent:@"userdata"];
        if (![fm fileExistsAtPath:profileDir isDirectory:&isDirectory] || !isDirectory) {
            s2_set_save_profile_error(error, 11, @"The active save profile data folder is missing.");
            return nil;
        }
    }
    return profileDir;
}

static NSString *s2_save_profile_name(NSDictionary *index, NSString *identifier) {
    for (NSDictionary *profile in index[@"profiles"]) {
        if ([profile[@"id"] isEqualToString:identifier]) {
            if ([identifier isEqualToString:S2DefaultSaveProfileID])
                return L(@"Padrão (saves existentes)", @"Default (existing saves)", @"Predeterminado (partidas existentes)");
            return profile[@"name"];
        }
    }
    return nil;
}

static NSString *s2_shader_cache_dir(void) {
    NSString *cacheBase = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    return [cacheBase stringByAppendingPathComponent:@"Sims2Shaders_v2"];
}

static uint32_t s2_u16(const uint8_t *p) { return p[0] | (p[1] << 8); }
static uint32_t s2_u32(const uint8_t *p) { return s2_u16(p) | (s2_u16(p + 2) << 16); }

// texto no idioma escolhido no seletor (PT-BR, PT-PT, EN, ES)
static NSString *L(NSString *pt, NSString *en, NSString *es) {
    NSString *base = s2_sims_base_dir();
    NSString *userdata = s2_active_userdata_dir(base, nil) ?: [base stringByAppendingPathComponent:@"userdata"];
    NSString *f = [userdata stringByAppendingPathComponent:@"language.txt"];
    NSString *v = [NSString stringWithContentsOfFile:f encoding:NSUTF8StringEncoding error:nil];
    if ([v hasPrefix:@"english"]) return en;
    if ([v hasPrefix:@"spanish"]) return es;
    return pt;
}

static NSString *S2CurrentVersion(void) {
    NSString *version = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    return version.length ? version : @"0";
}

/* Compara numeros por componente. Tags sem numero ("jogo") nunca contam como mais novas. */
static BOOL S2VersionIsNewer(NSString *candidate, NSString *current) {
    NSString *a = candidate.lowercaseString, *b = current.lowercaseString;
    if ([a hasPrefix:@"v"]) a = [a substringFromIndex:1];
    if ([b hasPrefix:@"v"]) b = [b substringFromIndex:1];
    NSArray<NSString *> *left = [a componentsSeparatedByString:@"."];
    NSArray<NSString *> *right = [b componentsSeparatedByString:@"."];
    NSUInteger count = MAX(left.count, right.count);
    for (NSUInteger i = 0; i < count; ++i) {
        NSInteger l = 0, r = 0;
        if (![[NSScanner scannerWithString:(i < left.count ? left[i] : @"0")] scanInteger:&l]) return NO;
        if (![[NSScanner scannerWithString:(i < right.count ? right[i] : @"0")] scanInteger:&r]) return NO;
        if (l != r) return l > r;
    }
    return NO;
}

static NSString *S2PreviewVersion(NSString *version) {
    NSMutableArray<NSString *> *parts = [[version componentsSeparatedByString:@"."] mutableCopy];
    if (parts.count < 2) return [version stringByAppendingString:@".1"];
    parts[parts.count - 1] = [NSString stringWithFormat:@"%ld", (long)([parts.lastObject integerValue] + 1)];
    return [parts componentsJoinedByString:@"."];
}

static unsigned long long s2_free_disk_bytes(void) {
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfFileSystemForPath:s2_sims_base_dir() error:nil];
    return [attrs[NSFileSystemFreeSize] unsignedLongLongValue];
}

static unsigned long long s2_dir_size(NSString *path) {
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:path isDirectory:&isDir]) return 0;
    if (!isDir) return [[fm attributesOfItemAtPath:path error:nil][NSFileSize] unsignedLongLongValue];
    unsigned long long total = 0;
    NSDirectoryEnumerator *en = [fm enumeratorAtPath:path];
    for (NSString *rel in en) {
        if ([en.fileAttributes.fileType isEqualToString:NSFileTypeRegular]) {
            total += en.fileAttributes.fileSize;
        }
    }
    return total;
}

static NSString *s2_fmt_bytes(unsigned long long bytes) {
    if (bytes >= 1024ULL * 1024 * 1024) return [NSString stringWithFormat:@"%.2f GB", bytes / (1024.0 * 1024.0 * 1024.0)];
    if (bytes >= 1024ULL * 1024) return [NSString stringWithFormat:@"%.1f MB", bytes / (1024.0 * 1024.0)];
    if (bytes >= 1024ULL) return [NSString stringWithFormat:@"%.0f KB", bytes / 1024.0];
    return [NSString stringWithFormat:@"%llu B", bytes];
}

// devolve EP1..SP8 se o texto for o nome de um pacote que pode ser importado
static BOOL s2_is_pack(NSString *c) {
    return [@[@"EP1",@"EP2",@"EP3",@"EP4",@"EP5",@"EP6",@"EP7",@"EP8",@"SP1",@"SP2",@"SP4",@"SP5",@"SP6",@"SP7",@"SP8"]
            containsObject:c.uppercaseString];
}

// copia arquivo grande em blocos de 1 MB atualizando o progresso real
static BOOL s2_copy_file_with_progress(NSString *src,
                                       NSString *dst,
                                       unsigned long long fileSize,
                                       unsigned long long baseDone,
                                       unsigned long long grandTotal,
                                       NSString *label,
                                       void (^progress)(float frac, NSString *detail)) {
    int inFd = open(src.fileSystemRepresentation, O_RDONLY);
    if (inFd < 0) return NO;
    int outFd = open(dst.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (outFd < 0) {
        close(inFd);
        return NO;
    }

    const size_t bufSize = 1024 * 1024;
    uint8_t *buf = (uint8_t *)malloc(bufSize);
    if (!buf) {
        close(inFd);
        close(outFd);
        unlink(dst.fileSystemRepresentation);
        return NO;
    }

    unsigned long long copied = 0;
    unsigned long long lastReport = 0;
    BOOL ok = YES;
    ssize_t r;
    while ((r = read(inFd, buf, bufSize)) > 0) {
        ssize_t written = 0;
        while (written < r) {
            ssize_t w = write(outFd, buf + written, (size_t)(r - written));
            if (w <= 0) { ok = NO; break; }
            written += w;
        }
        if (!ok) break;
        copied += (unsigned long long)r;
        if (progress && (copied - lastReport >= 4ULL * 1024 * 1024 || (fileSize > 0 && copied >= fileSize))) {
            lastReport = copied;
            double frac = grandTotal > 0 ? (double)(baseDone + copied) / (double)grandTotal : 1.0;
            if (frac > 1.0) frac = 1.0;
            NSString *detail = fileSize > 0
                ? [NSString stringWithFormat:@"%@ — %@ / %@", label, s2_fmt_bytes(copied), s2_fmt_bytes(fileSize)]
                : [NSString stringWithFormat:@"%@ — %@", label, s2_fmt_bytes(copied)];
            progress((float)frac, detail);
        }
    }
    if (r < 0) ok = NO;

    free(buf);
    close(inFd);
    if (close(outFd) != 0) ok = NO;
    if (!ok) unlink(dst.fileSystemRepresentation);
    return ok;
}

// extrai um zip para dest com mapeamento único, checagem de espaço e barra de progresso
// retorno: quantidade extraída (>= 0), -1 = zip inválido/Zip64, -2 = espaço insuficiente
static NSInteger s2_unzip_to_dir(NSString *zip, NSString *dest, BOOL onlyPacks, void (^progress)(float frac, NSString *label)) {
    NSData *z = [NSData dataWithContentsOfFile:zip options:NSDataReadingMappedIfSafe error:nil];
    const uint8_t *d = z.bytes;
    NSUInteger len = z.length;
    if (len < 22) return -1;

    NSUInteger e = len - 22;
    while (e > 0 && s2_u32(d + e) != 0x06054b50 && len - e < 66000) e--;
    if (s2_u32(d + e) != 0x06054b50) return -1;

    NSUInteger count = s2_u16(d + e + 10);
    NSUInteger cdStart = s2_u32(d + e + 16);
    if (count == 0xFFFF || cdStart == 0xFFFFFFFF) return -1; // zip64 não suportado

    // primeira passada: calcula tamanho descompactado necessário sem mapear o zip duas vezes
    unsigned long long need = 0;
    NSUInteger cScan = cdStart;
    for (NSUInteger i = 0; i < count && cScan <= len && len - cScan >= 46; i++) {
        uint32_t usize = s2_u32(d + cScan + 24);
        uint32_t nl = s2_u16(d + cScan + 28);
        uint32_t skip = s2_u16(d + cScan + 30) + s2_u16(d + cScan + 32);
        if (nl > len - (cScan + 46) || skip > len - (cScan + 46 + nl)) return -1;
        NSString *name = [[NSString alloc] initWithBytes:d + cScan + 46 length:nl encoding:NSUTF8StringEncoding];
        cScan += 46 + nl + skip;
        if (!name || [name hasPrefix:@"/"] || [name hasPrefix:@"\\"]) continue;
        NSArray<NSString *> *parts = [[name stringByReplacingOccurrencesOfString:@"\\" withString:@"/"] componentsSeparatedByString:@"/"];
        if ([parts containsObject:@".."] || [parts containsObject:@"__MACOSX"] || !parts.lastObject.length) continue;
        if (onlyPacks) {
            NSUInteger k = 0;
            while (k < parts.count && !s2_is_pack(parts[k])) k++;
            if (k < parts.count) need += usize;
        } else {
            need += usize;
        }
    }

    if (need > 0 && s2_free_disk_bytes() < need + (64ULL * 1024 * 1024)) return -2;

    // segunda passada: extração efetiva
    NSUInteger c = cdStart;
    NSInteger done = 0;
    for (NSUInteger i = 0; i < count && c <= len && len - c >= 46; i++) {
        @autoreleasepool {
            uint32_t method = s2_u16(d + c + 10);
            uint32_t csize  = s2_u32(d + c + 20);
            uint32_t usize  = s2_u32(d + c + 24);
            uint32_t nl     = s2_u16(d + c + 28);
            uint32_t skip   = s2_u16(d + c + 30) + s2_u16(d + c + 32);
            uint32_t lh     = s2_u32(d + c + 42);
            if (nl > len - (c + 46) || skip > len - (c + 46 + nl)) return -1;

            NSString *name = [[NSString alloc] initWithBytes:d + c + 46 length:nl encoding:NSUTF8StringEncoding];
            c += 46 + nl + skip;
            if (!name || [name hasPrefix:@"/"] || [name hasPrefix:@"\\"]) continue;

            NSArray<NSString *> *parts = [[name stringByReplacingOccurrencesOfString:@"\\" withString:@"/"] componentsSeparatedByString:@"/"];
            if ([parts containsObject:@".."] || [parts containsObject:@"__MACOSX"] || !parts.lastObject.length) continue;

            NSArray<NSString *> *relParts = parts;
            if (onlyPacks) {
                NSUInteger k = 0;
                while (k < parts.count && !s2_is_pack(parts[k])) k++;
                if (k == parts.count) continue;
                NSMutableArray *rel = [[parts subarrayWithRange:NSMakeRange(k, parts.count - k)] mutableCopy];
                rel[0] = [rel[0] uppercaseString];
                relParts = rel;
            }
            if ((method != 0 && method != 8) || lh > len || len - lh < 30) return -1;
            NSUInteger headerSkip = 30 + s2_u16(d + lh + 26) + s2_u16(d + lh + 28);
            if (headerSkip > len - lh) return -1;
            NSUInteger off = lh + headerSkip;
            if (csize > len - off) return -1;

            NSString *out = [dest stringByAppendingPathComponent:[NSString pathWithComponents:relParts]];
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
            if (progress && (i == 0 || i == count - 1 || (i % 5) == 0)) {
                float frac = count > 0 ? (float)(i + 1) / (float)count : 1.0f;
                NSString *detail = [NSString stringWithFormat:@"%@ (%.0f%%)", relParts.lastObject ?: @"", frac * 100.0f];
                progress(frac, detail);
            }
        }
    }
    return done;
}

static NSString *s2_case_insensitive_child(NSString *directory, NSString *name) {
    NSArray<NSString *> *children = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory error:nil];
    for (NSString *child in children) {
        if ([child caseInsensitiveCompare:name] == NSOrderedSame)
            return [directory stringByAppendingPathComponent:child];
    }
    return nil;
}

static BOOL s2_file_is_dbpf(NSString *path) {
    FILE *file = fopen(path.fileSystemRepresentation, "rb");
    if (!file) return NO;
    char signature[4];
    BOOL valid = fread(signature, 1, sizeof signature, file) == sizeof signature &&
                 memcmp(signature, "DBPF", sizeof signature) == 0;
    fclose(file);
    return valid;
}

// O jogo procura <EPx>/TSData/Res/Objects.package. Algumas edições e alguns rips guardam o pacote
// em outra subpasta de TSData, então o layout clássico é o caminho rápido e qualquer .package
// DBPF sob <EPx>/TSData serve de confirmação.
static BOOL s2_pack_has_core_resources(NSString *root, NSString *code) {
    NSString *pack = [root stringByAppendingPathComponent:code];
    NSString *tsdata = s2_case_insensitive_child(pack, @"TSData");
    if (!tsdata) return NO;

    NSString *res = s2_case_insensitive_child(tsdata, @"Res");
    NSString *objects = res ? s2_case_insensitive_child(res, @"Objects.package") : nil;
    if (objects && s2_file_is_dbpf(objects)) return YES;

    NSDirectoryEnumerator<NSString *> *walker = [[NSFileManager defaultManager] enumeratorAtPath:tsdata];
    NSUInteger inspected = 0;
    for (NSString *relative in walker) {
        if (![relative.pathExtension.lowercaseString isEqualToString:@"package"]) continue;
        if (s2_file_is_dbpf([tsdata stringByAppendingPathComponent:relative])) return YES;
        if (++inspected >= 64) break;
    }
    return NO;
}

// Zip feito da pasta de fora deixa <EPx>/<EPx>/TSData; promove o conteúdo quando há
// uma única pasta intermediária que já contém TSData.
static void s2_flatten_single_wrapper(NSString *packDir) {
    NSFileManager *fm = [NSFileManager defaultManager];
    if (s2_case_insensitive_child(packDir, @"TSData")) return;
    NSMutableArray<NSString *> *kids = [NSMutableArray array];
    for (NSString *kid in [fm contentsOfDirectoryAtPath:packDir error:nil])
        if (![kid isEqualToString:@".DS_Store"] && ![kid isEqualToString:@"__MACOSX"]) [kids addObject:kid];
    if (kids.count != 1) return;
    NSString *only = [packDir stringByAppendingPathComponent:kids[0]];
    BOOL isDirectory = NO;
    if (![fm fileExistsAtPath:only isDirectory:&isDirectory] || !isDirectory) return;
    if (!s2_case_insensitive_child(only, @"TSData")) return;
    for (NSString *item in [fm contentsOfDirectoryAtPath:only error:nil])
        [fm moveItemAtPath:[only stringByAppendingPathComponent:item]
                    toPath:[packDir stringByAppendingPathComponent:item] error:nil];
    [fm removeItemAtPath:only error:nil];
}

// Amostra do que veio no zip: a mensagem de erro passa a dizer o que faltou.
static NSString *s2_pack_layout_hint(NSString *packDir) {
    NSMutableArray<NSString *> *sample = [NSMutableArray array];
    NSUInteger files = 0;
    for (NSString *relative in [[NSFileManager defaultManager] enumeratorAtPath:packDir]) {
        ++files;
        if (sample.count < 3) [sample addObject:relative];
        if (files >= 4000) break;
    }
    if (files == 0) return @"pasta vazia";
    return [NSString stringWithFormat:@"%lu arquivos, ex.: %@", (unsigned long)files,
            [sample componentsJoinedByString:@", "]];
}

typedef NS_ENUM(NSInteger, S2PackStageResult) {
    S2PackStageOK = 0,
    S2PackStageNoSpace,
    S2PackStageBadZip,
    S2PackStageNoPack,
    S2PackStageWeakContent,
};

// Extrai um ZIP de expansão para stage e devolve o código do pack encontrado.
// Aceita o layout pedido (EP7.zip → EP7/TSData/…) e também o ZIP feito da pasta de dentro
// (TSData na raiz), usando o nome do arquivo como código nesse caso.
static S2PackStageResult s2_stage_pack_archive(NSString *zipPath, NSString *stage, NSString *fallbackCode,
                                               NSInteger *extracted, NSString **codeOut, NSString **detailOut,
                                               void (^progress)(float frac, NSString *label)) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSInteger n = s2_unzip_to_dir(zipPath, stage, YES, progress);
    if (n == -2) return S2PackStageNoSpace;
    if (n < 0) return S2PackStageBadZip;
    *extracted = n;

    NSString *code = nil;
    for (NSString *child in [fm contentsOfDirectoryAtPath:stage error:nil]) {
        NSString *candidate = child.uppercaseString;
        if (!s2_is_pack(candidate)) continue;
        s2_flatten_single_wrapper([stage stringByAppendingPathComponent:child]);
        code = candidate;
        break;
    }
    if (!code && fallbackCode.length > 0) {
        NSString *alt = [stage stringByAppendingPathComponent:fallbackCode];
        [fm createDirectoryAtPath:alt withIntermediateDirectories:YES attributes:nil error:nil];
        NSInteger extra = s2_unzip_to_dir(zipPath, alt, NO, progress);
        if (extra == -2) return S2PackStageNoSpace;
        if (extra < 0) return S2PackStageBadZip;
        *extracted += extra;
        s2_flatten_single_wrapper(alt);
        if (s2_pack_has_core_resources(stage, fallbackCode)) code = fallbackCode;
    }
    if (!code) return S2PackStageNoPack;
    *codeOut = code;
    if (!s2_pack_has_core_resources(stage, code)) {
        *detailOut = [NSString stringWithFormat:@"%@ (%@)", code,
                      s2_pack_layout_hint([stage stringByAppendingPathComponent:code])];
        return S2PackStageWeakContent;
    }
    return S2PackStageOK;
}

// devolve caminho solto da expansão apenas se for EP1..SP8 válido
static NSString *s2_pack_loose_dir(NSString *code) {
    if (!code || !s2_is_pack(code)) return nil;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = s2_sims_base_dir();
    for (NSString *root in @[[base stringByAppendingPathComponent:@"game"], base]) {
        NSString *p = [root stringByAppendingPathComponent:code.uppercaseString];
        if ([fm fileExistsAtPath:p]) return p;
    }
    return nil;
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
    [out appendFormat:@"\nTOTAL %8.0f MB\n", total / 1e6];
    [out appendFormat:L(@"LIVRE %8.0f MB", @"FREE  %8.0f MB", @"LIBRE %8.0f MB"), s2_free_disk_bytes() / 1e6];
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

static BOOL s2_pack_installed(NSString *code) {
    NSString *base = s2_sims_base_dir();
    NSString *game = [base stringByAppendingPathComponent:@"game"];
    if (s2_pack_has_core_resources(game, code)) return YES;
    // pasta solta com TSData preenchido vale como instalada, mesmo sem o Objects.package classico
    for (NSString *dir in @[game, base]) {
        NSString *tsdata = s2_case_insensitive_child([dir stringByAppendingPathComponent:code], @"TSData");
        BOOL isDirectory = NO;
        if (tsdata && [[NSFileManager defaultManager] fileExistsAtPath:tsdata isDirectory:&isDirectory] && isDirectory &&
            [[NSFileManager defaultManager] contentsOfDirectoryAtPath:tsdata error:nil].count > 0)
            return YES;
    }
    for (NSString *dir in @[base, game]) {
        NSData *z = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"game.zmi"]
                                           options:NSDataReadingMappedIfSafe error:nil];
        const uint8_t *p = z.bytes;
        for (NSUInteger i = 48; i + 34 <= z.length; ) {
            NSUInteger n = p[i + 32] | (p[i + 33] << 8);
            if (i + 34 + n > z.length) break;
            NSString *path = [[NSString alloc] initWithBytes:p + i + 34 length:n encoding:NSUTF8StringEncoding];
            NSString *want = [NSString stringWithFormat:@"%@/TSData/Res/Objects.package", code];
            if (path && [path caseInsensitiveCompare:want] == NSOrderedSame) return YES;
            i += 34 + n;
        }
    }
    return NO;
}

typedef NS_ENUM(NSInteger, S2PickerMode) {
    S2PickerModeGameFiles = 0,
    S2PickerModePackZip,
    S2PickerModeRestoreBackup,
};

static NSString *s2_runtime_dir(void) {
    return [s2_sims_base_dir() stringByAppendingPathComponent:@"runtime"];
}

/* Packs present in an installed index: every <code>/TSData/Res/Objects.package it lists. */
static NSArray<NSString *> *s2_zmi_pack_codes(NSString *zmiPath) {
    NSData *z = [NSData dataWithContentsOfFile:zmiPath options:NSDataReadingMappedIfSafe error:nil];
    const uint8_t *p = z.bytes;
    NSMutableSet<NSString *> *codes = [NSMutableSet set];
    for (NSUInteger i = 48; i + 34 <= z.length; ) {
        NSUInteger n = s2_u16(p + i + 32);
        if (i + 34 + n > z.length) break;
        NSString *path = [[NSString alloc] initWithBytes:p + i + 34 length:n encoding:NSUTF8StringEncoding];
        NSArray<NSString *> *parts = [path componentsSeparatedByString:@"/"];
        if (parts.count == 4 && [parts[1] caseInsensitiveCompare:@"TSData"] == NSOrderedSame &&
            [parts[2] caseInsensitiveCompare:@"Res"] == NSOrderedSame &&
            [parts[3] caseInsensitiveCompare:@"Objects.package"] == NSOrderedSame)
            [codes addObject:parts[0].uppercaseString];
        i += 34 + n;
    }
    return [codes.allObjects sortedArrayUsingSelector:@selector(compare:)];
}

static NSString *s2_pack_list_text(const s2_import_plan *plan) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (uint16_t i = 0; i < plan->pack_count; i++) {
        NSString *code = [NSString stringWithUTF8String:plan->packs[i].code] ?: @"?";
        if (!plan->packs[i].valid)
            code = [code stringByAppendingString:L(@" (incompleto)", @" (incomplete)", @" (incompleto)")];
        [names addObject:code];
    }
    return names.count ? [names componentsJoinedByString:@", "] : L(@"nenhum", @"none", @"ninguno");
}

static NSString *s2_import_error_text(int code, NSString *detail) {
    NSString *what;
    switch (code) {
        case S2_IMPORT_ERR_OPEN:
            what = L(@"Não foi possível abrir o arquivo.", @"Could not open the file.", @"No se pudo abrir el archivo.");
            break;
        case S2_IMPORT_ERR_NOT_ZIP:
        case S2_IMPORT_ERR_ZIP64:
        case S2_IMPORT_ERR_MULTIDISK:
            what = L(@"O arquivo não é um ZIP íntegro (ou está dividido em partes).",
                     @"The file is not an intact ZIP (or it is split into parts).",
                     @"El archivo no es un ZIP íntegro (o está dividido en partes).");
            break;
        case S2_IMPORT_ERR_EMPTY:
            what = L(@"O ZIP não tem arquivos do jogo.", @"The ZIP has no game files.", @"El ZIP no tiene archivos del juego.");
            break;
        case S2_IMPORT_ERR_NO_BASE:
            what = L(@"Não encontrei o jogo base no ZIP. A estrutura precisa ser Base/, EP1..EP9/, SP1..SP8/ como na Legacy Collection.",
                     @"The base game was not found in the ZIP. The layout must be Base/, EP1..EP9/, SP1..SP8/ as in the Legacy Collection.",
                     @"No encontré el juego base en el ZIP. La estructura debe ser Base/, EP1..EP9/, SP1..SP8/ como en Legacy Collection.");
            break;
        case S2_IMPORT_ERR_NO_EP9:
            what = L(@"Falta a expansão EP9 no ZIP — o jogo não inicia sem ela.",
                     @"The EP9 expansion is missing from the ZIP — the game does not start without it.",
                     @"Falta la expansión EP9 en el ZIP — el juego no inicia sin ella.");
            break;
        case S2_IMPORT_ERR_METHOD:
            what = L(@"O ZIP usa uma compressão não suportada (use Deflate ou sem compressão).",
                     @"The ZIP uses unsupported compression (use Deflate or store).",
                     @"El ZIP usa una compresión no compatible (usa Deflate o sin compresión).");
            break;
        case S2_IMPORT_ERR_ENCRYPTED:
            what = L(@"O ZIP tem senha. Remova a proteção e importe de novo.",
                     @"The ZIP is password protected. Remove it and import again.",
                     @"El ZIP tiene contraseña. Quítala e importa de nuevo.");
            break;
        case S2_IMPORT_ERR_CRC:
            what = L(@"Um arquivo do ZIP está corrompido (o CRC não confere).",
                     @"A file inside the ZIP is corrupt (CRC mismatch).",
                     @"Un archivo del ZIP está dañado (el CRC no coincide).");
            break;
        case S2_IMPORT_ERR_NO_SPACE:
            what = L(@"Espaço insuficiente para preparar o game.zip.",
                     @"Not enough storage to prepare game.zip.",
                     @"Espacio insuficiente para preparar game.zip.");
            break;
        case S2_IMPORT_ERR_NAME:
            what = L(@"Arquivo não encontrado dentro do ZIP.", @"File not found inside the ZIP.", @"Archivo no encontrado dentro del ZIP.");
            break;
        default:
            what = L(@"Não foi possível preparar o ZIP do jogo.", @"Could not prepare the game ZIP.", @"No se pudo preparar el ZIP del juego.");
            break;
    }
    return detail.length ? [NSString stringWithFormat:@"%@\n\n%@", what, detail] : what;
}

static NSString *s2_plan_summary_text(const s2_import_plan *plan) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    [lines addObject:[NSString stringWithFormat:L(@"Packs: %@", @"Packs: %@", @"Packs: %@"), s2_pack_list_text(plan)]];
    [lines addObject:[NSString stringWithFormat:L(@"Arquivos do jogo: %lu (%@)", @"Game files: %lu (%@)", @"Archivos del juego: %lu (%@)"),
                    (unsigned long)plan->entries_included, s2_fmt_bytes(plan->payload_size)]];
    if (plan->append_size > 0)
        [lines addObject:[NSString stringWithFormat:L(@"Descompactar agora: %@", @"To unpack now: %@", @"Descomprimir ahora: %@"),
                        s2_fmt_bytes(plan->append_size)]];
    else
        [lines addObject:L(@"Nada a descompactar: o ZIP já está sem compressão.",
                           @"Nothing to unpack: the ZIP is already stored.",
                           @"Nada que descomprimir: el ZIP ya está sin compresión.")];
    [lines addObject:[NSString stringWithFormat:@"Sims2EP9.exe: %@",
                     plan->has_exe ? [NSString stringWithUTF8String:plan->exe_name]
                                   : L(@"não está no ZIP", @"not in the ZIP", @"no está en el ZIP")]];
    [lines addObject:[NSString stringWithFormat:@"ijl15.dll: %@",
                     plan->has_dll ? [NSString stringWithUTF8String:plan->dll_name]
                                   : L(@"não está no ZIP", @"not in the ZIP", @"no está en el ZIP")]];
    if (plan->files_ignored)
        [lines addObject:[NSString stringWithFormat:L(@"%u arquivo(s) fora dos packs serão ignorados",
                                                    @"%u file(s) outside the packs will be ignored",
                                                    @"%u archivo(s) fuera de los packs se ignorarán"), plan->files_ignored]];
    return [lines componentsJoinedByString:@"\n"];
}

@interface Sims2LauncherViewController : UIViewController <UIDocumentPickerDelegate>
- (void)onCreateSaveProfileTapped;
- (void)createSaveProfileNamed:(NSString *)name copyActiveSaves:(BOOL)copyActiveSaves;
- (void)onSelectSaveProfile:(UIButton *)sender;
- (void)updateProgress:(float)frac detail:(NSString *)detail;
- (void)importGameArchive:(NSURL *)url;
- (BOOL)urlIsZipArchive:(NSURL *)url;
- (void)runGameArchiveImport:(NSURL *)url scoped:(BOOL)scoped;
@property (nonatomic, copy) void (^onPlay)(void);
@property (nonatomic, strong) UIButton *playButton;
@property (nonatomic, strong) UILabel *statusBanner;
@property (nonatomic, strong) UILabel *filesListLabel;
@property (nonatomic, strong) UISegmentedControl *langControl;
@property (nonatomic, strong) UISwitch *perfSwitch;
@property (nonatomic, strong) UISwitch *fpsHudSwitch;
@property (nonatomic, strong) UISegmentedControl *resolutionControl;
@property (nonatomic, strong) UILabel *uiScaleLabel;
@property (nonatomic, strong) UISlider *uiScaleSlider;
@property (nonatomic, assign) BOOL updateCheckInFlight;
@property (nonatomic, strong) NSMutableSet<NSString *> *disabledPacks;
@property (nonatomic, strong) NSArray<NSString *> *langCodes;
@property (nonatomic, assign) NSInteger tab;
@property (nonatomic, assign) S2PickerMode pickerMode;
@property (nonatomic, strong) NSArray<UIView *> *cards;
@property (nonatomic, strong) UIView *progressOverlay;
@property (nonatomic, strong) UIProgressView *progressView;
@property (nonatomic, strong) UILabel *progressTitle;
@property (nonatomic, strong) UILabel *progressDetail;
// Easter egg do Plumbob
@property (nonatomic, strong) UIView *plumbobView;
@property (nonatomic, strong) CAShapeLayer *plumbobLayer;
@property (nonatomic, strong) UIView *plumbobEggPill;
@property (nonatomic, strong) UILabel *plumbobEggLabel;
@property (nonatomic, strong) NSTimer *plumbobEggTimer;
@property (nonatomic, assign) NSInteger plumbobTapCount;
@property (nonatomic, assign) NSInteger plumbobMoodIndex;
// Trilha do launcher
@property (nonatomic, strong) AVAudioPlayer *bgmPlayer;
@property (nonatomic, strong) UIButton *muteButton;
@property (nonatomic, assign) BOOL bgmMuted;
@end

/* Called from the import worker thread; the UI hop keeps UIKit on the main queue. */
static void s2_import_progress_cb(double fraction, const char *detail, void *user) {
    Sims2LauncherViewController *launcher = (__bridge Sims2LauncherViewController *)user;
    NSString *label = detail ? [NSString stringWithUTF8String:detail] : @"";
    [launcher updateProgress:(float)fraction detail:label ?: @""];
}

@interface S2UpdateNoticeController : UIViewController
@property (nonatomic, copy) NSString *latestTag;
@property (nonatomic, copy) NSString *currentVersion;
@property (nonatomic, copy) void (^onClose)(BOOL openPage, BOOL skip);
@end

@implementation S2UpdateNoticeController {
    UIButton *_skipBox;
    BOOL _skipChecked;
}

- (UIButton *)buttonWithTitle:(NSString *)title background:(UIColor *)background action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *configuration = [UIButtonConfiguration plainButtonConfiguration];
    configuration.contentInsets = NSDirectionalEdgeInsetsMake(12, 16, 12, 16);
    configuration.baseForegroundColor = [UIColor whiteColor];
    configuration.background.backgroundColor = background;
    configuration.background.cornerRadius = 12;
    configuration.attributedTitle = [[NSAttributedString alloc]
        initWithString:title
            attributes:@{NSFontAttributeName: [UIFont boldSystemFontOfSize:15],
                         NSForegroundColorAttributeName: [UIColor whiteColor]}];
    button.configuration = configuration;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (UILabel *)label:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)weight alpha:(CGFloat)alpha {
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.font = [UIFont systemFontOfSize:size weight:weight];
    label.textColor = [[UIColor whiteColor] colorWithAlphaComponent:alpha];
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 0;
    return label;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.72];

    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [UIColor colorWithRed:0.10 green:0.14 blue:0.24 alpha:1.0];
    card.layer.cornerRadius = 18;
    card.layer.borderWidth = 1;
    card.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.14].CGColor;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:card];

    UILabel *badge = [self label:@"🎉" size:38 weight:UIFontWeightRegular alpha:1.0];
    UILabel *title = [self label:L(@"Boa notícia!", @"Good news!", @"¡Buenas noticias!")
                            size:20 weight:UIFontWeightBold alpha:1.0];
    UILabel *message = [self label:L(@"Uma nova versão do PlumbobRev está disponível no GitHub.",
                                     @"A new version of PlumbobRev is available on GitHub.",
                                     @"Hay una nueva versión de PlumbobRev disponible en GitHub.")
                             size:14 weight:UIFontWeightRegular alpha:0.85];
    UILabel *versions = [self label:[NSString stringWithFormat:
                                        L(@"Instalada %@ · Nova %@", @"Installed %@ · New %@", @"Instalada %@ · Nueva %@"),
                                        self.currentVersion, self.latestTag]
                              size:12 weight:UIFontWeightRegular alpha:0.55];

    _skipBox = [UIButton buttonWithType:UIButtonTypeSystem];
    [_skipBox setImage:[UIImage systemImageNamed:@"square"] forState:UIControlStateNormal];
    [_skipBox setTitle:L(@"  Não avisar novamente", @"  Don't remind me again", @"  No avisar de nuevo")
              forState:UIControlStateNormal];
    _skipBox.tintColor = [[UIColor whiteColor] colorWithAlphaComponent:0.75];
    [_skipBox setTitleColor:[[UIColor whiteColor] colorWithAlphaComponent:0.75] forState:UIControlStateNormal];
    _skipBox.titleLabel.font = [UIFont systemFontOfSize:13];
    _skipBox.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    [_skipBox addTarget:self action:@selector(onToggleSkip) forControlEvents:UIControlEventTouchUpInside];

    UIButton *update = [self buttonWithTitle:L(@"Atualizar no GitHub", @"Update on GitHub", @"Actualizar en GitHub")
                                  background:[UIColor colorWithRed:0.20 green:0.42 blue:0.82 alpha:1.0]
                                      action:@selector(onUpdate)];
    UIButton *later = [self buttonWithTitle:L(@"Agora não", @"Not now", @"Ahora no")
                                 background:[[UIColor whiteColor] colorWithAlphaComponent:0.14]
                                     action:@selector(onLater)];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[badge, title, message, versions, _skipBox, update, later]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10;
    stack.alignment = UIStackViewAlignmentFill;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [stack setCustomSpacing:4 afterView:badge];
    [stack setCustomSpacing:18 afterView:versions];
    [card addSubview:stack];

    NSLayoutConstraint *width = [card.widthAnchor constraintEqualToConstant:440];
    width.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        width,
        [card.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [card.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor constant:24],
        [card.trailingAnchor constraintLessThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor constant:-24],
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:24],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-24],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-20],
    ]];
}

- (void)onToggleSkip {
    _skipChecked = !_skipChecked;
    [_skipBox setImage:[UIImage systemImageNamed:_skipChecked ? @"checkmark.square.fill" : @"square"]
              forState:UIControlStateNormal];
}

- (void)onUpdate {
    void (^close)(BOOL, BOOL) = self.onClose;
    BOOL skip = _skipChecked;
    [self dismissViewControllerAnimated:YES completion:^{ if (close) close(YES, skip); }];
}

- (void)onLater {
    void (^close)(BOOL, BOOL) = self.onClose;
    BOOL skip = _skipChecked;
    [self dismissViewControllerAnimated:YES completion:^{ if (close) close(NO, skip); }];
}

@end

@implementation Sims2LauncherViewController

- (BOOL)prefersStatusBarHidden { return YES; }

- (void)dealloc {
    [self.plumbobEggTimer invalidate];
    self.plumbobEggTimer = nil;
    [self stopLauncherBGM];
}

- (void)reloadUI {
    [self.plumbobEggTimer invalidate];
    self.plumbobEggTimer = nil;
    self.progressOverlay = nil;
    for (UIView *v in self.view.subviews.copy) [v removeFromSuperview];
    [self viewDidLoad];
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
    for (UIView *v in views) [stack addArrangedSubview:v];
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
    b.titleLabel.adjustsFontSizeToFitWidth = YES;
    b.titleLabel.minimumScaleFactor = 0.78;
    b.backgroundColor = bg;
    b.layer.cornerRadius = 12;
    [b.heightAnchor constraintEqualToConstant:44].active = YES;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (UIButton *)makeLinkBtn:(NSString *)title urlString:(NSString *)urlStr {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor colorWithRed:0.55 green:0.82 blue:1.0 alpha:1.0] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    b.titleLabel.numberOfLines = 0;
    b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    b.accessibilityHint = urlStr;
    [b addTarget:self action:@selector(onOpenLink:) forControlEvents:UIControlEventTouchUpInside];
    return b;
}

/* Body text with paragraph spacing: the cards used to pack paragraphs into one tight label. */
- (UILabel *)makeBodyLabel:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)weight
                     color:(UIColor *)color lineSpacing:(CGFloat)lineSpacing
                 alignment:(NSTextAlignment)alignment {
    UILabel *l = [[UILabel alloc] init];
    NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
    para.lineSpacing = lineSpacing;
    para.alignment = alignment;
    l.attributedText = [[NSAttributedString alloc] initWithString:(text ?: @"")
                                                      attributes:@{NSFontAttributeName: [UIFont systemFontOfSize:size weight:weight],
                                                                   NSForegroundColorAttributeName: color,
                                                                   NSParagraphStyleAttributeName: para}];
    l.numberOfLines = 0;
    return l;
}

- (UILabel *)makeCaption:(NSString *)text {
    return [self makeBodyLabel:text.uppercaseString size:12 weight:UIFontWeightSemibold
                         color:[UIColor colorWithRed:0.62 green:0.78 blue:1.0 alpha:1.0]
                   lineSpacing:0 alignment:NSTextAlignmentNatural];
}

- (UIView *)makeSection:(NSString *)title body:(NSString *)body {
    UIStackView *section = [[UIStackView alloc] init];
    section.axis = UILayoutConstraintAxisVertical;
    section.spacing = 6;
    [section addArrangedSubview:[self makeCaption:title]];
    if (body.length > 0)
        [section addArrangedSubview:[self makeBodyLabel:body size:15 weight:UIFontWeightRegular
                                                  color:[[UIColor whiteColor] colorWithAlphaComponent:0.92]
                                            lineSpacing:4 alignment:NSTextAlignmentNatural]];
    return section;
}

- (UIView *)makeBoxed:(UIView *)content {
    UIView *box = [[UIView alloc] init];
    box.translatesAutoresizingMaskIntoConstraints = NO;
    box.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.08];
    box.layer.cornerRadius = 10;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.topAnchor constraintEqualToAnchor:box.topAnchor constant:10],
        [content.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-10],
        [content.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:12],
        [content.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-12],
    ]];
    return box;
}

- (void)addGroupHeader:(NSString *)title to:(UIStackView *)stack {
    UIView *last = stack.arrangedSubviews.lastObject;
    if (last) [stack setCustomSpacing:20 afterView:last];
    [stack addArrangedSubview:[self makeCaption:title]];
}

- (void)addKeyRow:(NSString *)keys action:(NSString *)action to:(UIStackView *)stack {
    [stack addArrangedSubview:[self makeKeyRow:keys action:action]];
}

- (UIView *)makeKeyRow:(NSString *)keys action:(NSString *)action {
    UIView *chip = [[UIView alloc] init];
    chip.translatesAutoresizingMaskIntoConstraints = NO;
    chip.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.16];
    chip.layer.cornerRadius = 7;
    UILabel *k = [[UILabel alloc] init];
    k.text = keys;
    k.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightSemibold];
    k.textColor = [UIColor whiteColor];
    k.adjustsFontSizeToFitWidth = YES;
    k.minimumScaleFactor = 0.72;
    k.translatesAutoresizingMaskIntoConstraints = NO;
    [chip addSubview:k];
    [NSLayoutConstraint activateConstraints:@[
        [k.topAnchor constraintEqualToAnchor:chip.topAnchor constant:3],
        [k.bottomAnchor constraintEqualToAnchor:chip.bottomAnchor constant:-3],
        [k.leadingAnchor constraintEqualToAnchor:chip.leadingAnchor constant:8],
        [k.trailingAnchor constraintEqualToAnchor:chip.trailingAnchor constant:-8],
    ]];
    [chip setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [chip setContentCompressionResistancePriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
    UILabel *a = [self makeBodyLabel:action size:15 weight:UIFontWeightRegular
                               color:[[UIColor whiteColor] colorWithAlphaComponent:0.92]
                         lineSpacing:2 alignment:NSTextAlignmentNatural];
    [a setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [a setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *row = [[UIStackView alloc] init];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 10;
    [row addArrangedSubview:chip];
    [row addArrangedSubview:a];
    return row;
}

- (UIButton *)makeIconBtn:(NSString *)symbol fallback:(NSString *)fallback tint:(UIColor *)tint identifier:(NSString *)ident action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    if (@available(iOS 13.0, *)) [b setImage:[UIImage systemImageNamed:symbol] forState:UIControlStateNormal];
    else [b setTitle:fallback forState:UIControlStateNormal];
    b.tintColor = tint;
    b.accessibilityIdentifier = ident;
    [b.widthAnchor constraintEqualToConstant:34].active = YES;
    [b.heightAnchor constraintEqualToConstant:34].active = YES;
    [b setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [b setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)onOpenLink:(UIButton *)sender {
    NSString *s = sender.accessibilityHint;
    NSURL *u = s.length ? [NSURL URLWithString:s] : nil;
    if (u && [u.scheme hasPrefix:@"http"] && u.host.length > 0) {
        [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
    }
}

- (void)startLauncherBGM {
    if (self.bgmPlayer) {
        if (!self.bgmMuted && !self.bgmPlayer.isPlaying) [self.bgmPlayer play];
        return;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *base = s2_sims_base_dir();
    NSArray<NSString *> *candidates = @[
        [base stringByAppendingPathComponent:@"launcher_bgm.m4a"],
        [base stringByAppendingPathComponent:@"launcher_bgm.mp3"],
        [[NSBundle mainBundle] pathForResource:@"launcher_bgm" ofType:@"m4a"] ?: @"",
        [[NSBundle mainBundle] pathForResource:@"launcher_bgm" ofType:@"mp3"] ?: @"",
    ];
    NSString *audioPath = nil;
    for (NSString *p in candidates) {
        if (p.length && [fm fileExistsAtPath:p]) { audioPath = p; break; }
    }
    if (!audioPath) {
        self.muteButton.hidden = YES;
        return;
    }

    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryAmbient error:nil];
    [[AVAudioSession sharedInstance] setActive:YES error:nil];

    NSURL *url = [NSURL fileURLWithPath:audioPath];
    self.bgmPlayer = [[AVAudioPlayer alloc] initWithContentsOfURL:url error:nil];
    self.bgmPlayer.numberOfLoops = -1;
    self.bgmPlayer.volume = 0.35f;
    [self.bgmPlayer prepareToPlay];
    if (!self.bgmMuted) [self.bgmPlayer play];
}

- (void)stopLauncherBGM {
    if (!self.bgmPlayer) return;
    [self.bgmPlayer stop];
    self.bgmPlayer = nil;
}

- (void)onToggleMute {
    self.bgmMuted = !self.bgmMuted;
    [[NSUserDefaults standardUserDefaults] setBool:self.bgmMuted forKey:@"S2LauncherMuted"];

    if (self.bgmMuted) [self.bgmPlayer pause];
    else [self.bgmPlayer play];

    if (@available(iOS 13.0, *)) {
        NSString *sym = self.bgmMuted ? @"speaker.slash.fill" : @"speaker.wave.2.fill";
        [self.muteButton setImage:[UIImage systemImageNamed:sym] forState:UIControlStateNormal];
    } else {
        [self.muteButton setTitle:(self.bgmMuted ? @"🔇" : @"🔊") forState:UIControlStateNormal];
    }
}

- (void)showProgress:(NSString *)title detail:(NSString *)detail {
    if (!self.progressOverlay) {
        UIView *ov = [[UIView alloc] initWithFrame:self.view.bounds];
        ov.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.65];
        ov.translatesAutoresizingMaskIntoConstraints = NO;
        UIView *box = [self makeCard:@"" content:@[]];
        UIStackView *st = nil;
        for (UIView *sub in box.subviews) if ([sub isKindOfClass:UIStackView.class]) st = (UIStackView *)sub;
        self.progressTitle = [[UILabel alloc] init];
        self.progressTitle.font = [UIFont boldSystemFontOfSize:16];
        self.progressTitle.textColor = UIColor.whiteColor;
        self.progressTitle.textAlignment = NSTextAlignmentCenter;
        self.progressView = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
        self.progressView.progressTintColor = UIColor.systemGreenColor;
        self.progressDetail = [[UILabel alloc] init];
        self.progressDetail.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
        self.progressDetail.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.8];
        self.progressDetail.textAlignment = NSTextAlignmentCenter;
        self.progressDetail.numberOfLines = 2;
        [st addArrangedSubview:self.progressTitle];
        [st addArrangedSubview:self.progressView];
        [st addArrangedSubview:self.progressDetail];
        [ov addSubview:box];
        [NSLayoutConstraint activateConstraints:@[
            [box.centerXAnchor constraintEqualToAnchor:ov.centerXAnchor],
            [box.centerYAnchor constraintEqualToAnchor:ov.centerYAnchor],
            [box.widthAnchor constraintEqualToConstant:300],
        ]];
        self.progressOverlay = ov;
    }
    self.progressTitle.text = title;
    self.progressDetail.text = detail ?: @"";
    self.progressView.progress = 0.0f;
    if (!self.progressOverlay.superview) {
        [self.view addSubview:self.progressOverlay];
        [NSLayoutConstraint activateConstraints:@[
            [self.progressOverlay.topAnchor constraintEqualToAnchor:self.view.topAnchor],
            [self.progressOverlay.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
            [self.progressOverlay.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
            [self.progressOverlay.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        ]];
    }
    [self.view bringSubviewToFront:self.progressOverlay];
}

- (void)updateProgress:(float)frac detail:(NSString *)detail {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.progressView.progress = MAX(0.0f, MIN(1.0f, frac));
        if (detail) self.progressDetail.text = detail;
    });
}

- (void)hideProgress {
    [self.progressOverlay removeFromSuperview];
    self.progressOverlay = nil;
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
    [[sorted componentsJoinedByString:@"\n"] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

// Easter egg: chuva temporária de § (Simoleons) na tela do launcher
- (void)spawnSimoleonRain {
    CGFloat w = self.view.bounds.size.width;
    CGFloat h = self.view.bounds.size.height;
    if (w <= 0 || h <= 0) return;

    NSArray<UIColor *> *palette = @[
        [UIColor colorWithRed:0.35 green:0.95 blue:0.48 alpha:1.0],
        [UIColor colorWithRed:1.00 green:0.86 blue:0.30 alpha:1.0],
        [UIColor colorWithRed:0.55 green:0.92 blue:1.00 alpha:1.0],
    ];
    for (int i = 0; i < 16; i++) {
        UILabel *coin = [[UILabel alloc] init];
        coin.text = (i % 4 == 0) ? @"♦" : @"§";
        coin.font = [UIFont systemFontOfSize:18 + (arc4random_uniform(14)) weight:UIFontWeightBlack];
        coin.textColor = palette[i % palette.count];
        coin.userInteractionEnabled = NO;
        CGFloat startX = (CGFloat)arc4random_uniform((uint32_t)MAX(1, w - 28)) + 14;
        CGFloat startY = -30.0 - (CGFloat)arc4random_uniform(80);
        coin.frame = CGRectMake(startX, startY, 32, 32);
        coin.alpha = 0.95;
        [self.view addSubview:coin];

        NSTimeInterval delay = (NSTimeInterval)i * 0.06;
        NSTimeInterval dur = 1.6 + (double)arc4random_uniform(80) / 100.0;
        CGFloat driftX = (CGFloat)((int)arc4random_uniform(90) - 45);
        CGFloat spin = (arc4random_uniform(2) == 0 ? 1.0 : -1.0) * (M_PI * 1.5);
        [UIView animateWithDuration:dur delay:delay options:UIViewAnimationOptionCurveEaseIn animations:^{
            coin.center = CGPointMake(startX + driftX, h + 40);
            coin.transform = CGAffineTransformMakeRotation(spin);
            coin.alpha = 0.0;
        } completion:^(BOOL finished) {
            (void)finished;
            [coin removeFromSuperview];
        }];
    }
}

- (void)onPlumbobTapped {
    self.plumbobTapCount++;
    self.plumbobMoodIndex = (self.plumbobMoodIndex + 1) % 5;
    BOOL motherlode = (self.plumbobTapCount % 5 == 0);

    if (motherlode) {
        UINotificationFeedbackGenerator *gen = [[UINotificationFeedbackGenerator alloc] init];
        [gen notificationOccurred:UINotificationFeedbackTypeSuccess];
    } else {
        UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
        [gen impactOccurred];
    }

    // Cores dos humores do Plumbob
    NSArray<UIColor *> *moodColors = @[
        UIColor.systemGreenColor,
        [UIColor colorWithRed:0.96 green:0.83 blue:0.16 alpha:1.0],
        [UIColor colorWithRed:0.96 green:0.55 blue:0.16 alpha:1.0],
        [UIColor colorWithRed:0.94 green:0.24 blue:0.24 alpha:1.0],
        [UIColor colorWithRed:0.55 green:0.91 blue:1.00 alpha:1.0],
    ];
    UIColor *targetColor = moodColors[self.plumbobMoodIndex];

    // Animação de giro 3D + pulo no Plumbob
    CAKeyframeAnimation *pop = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    pop.values = @[@1.0, @1.28, @0.92, @1.08, @1.0];
    pop.duration = 0.45;
    pop.removedOnCompletion = YES;
    [self.plumbobView.layer addAnimation:pop forKey:@"eggPop"];

    CABasicAnimation *spin = [CABasicAnimation animationWithKeyPath:@"transform.rotation.y"];
    spin.fromValue = @0;
    spin.toValue = @(motherlode ? M_PI * 4.0 : M_PI * 2.0);
    spin.duration = motherlode ? 0.9 : 0.48;
    spin.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    spin.removedOnCompletion = YES;
    [self.plumbobView.layer addAnimation:spin forKey:@"eggSpin"];

    if (motherlode) {
        CAKeyframeAnimation *disco = [CAKeyframeAnimation animationWithKeyPath:@"fillColor"];
        disco.values = @[
            (id)UIColor.systemGreenColor.CGColor,
            (id)UIColor.systemYellowColor.CGColor,
            (id)UIColor.systemPinkColor.CGColor,
            (id)UIColor.systemCyanColor.CGColor,
            (id)targetColor.CGColor,
        ];
        disco.duration = 1.6;
        disco.removedOnCompletion = YES;
        [self.plumbobLayer addAnimation:disco forKey:@"eggDisco"];
        self.plumbobLayer.fillColor = targetColor.CGColor;
        self.plumbobLayer.shadowColor = targetColor.CGColor;
        [self spawnSimoleonRain];
    } else {
        self.plumbobLayer.fillColor = targetColor.CGColor;
        self.plumbobLayer.shadowColor = targetColor.CGColor;
    }

    NSArray<NSString *> *phrases = @[
        L(@"Sul Sul!", @"Sul Sul!", @"¡Sul Sul!"),
        L(@"Salve pro Wahadinho! ♦", @"Shoutout to Wahadinho! ♦", @"¡Un saludo a Wahadinho! ♦"),
        L(@"Launcher por CodeByEl ✨", @"Launcher by CodeByEl ✨", @"Launcher por CodeByEl ✨"),
        L(@"Reticulando splines…", @"Reticulating splines…", @"Reticulando splines…"),
        L(@"Dag Dag!", @"Dag Dag!", @"¡Dag Dag!"),
        L(@"rosebud (+§1.000)", @"rosebud (+§1,000)", @"rosebud (+§1.000)"),
        L(@"moveObjects on", @"moveObjects on", @"moveObjects on"),
        L(@"Chum-cha! Hora de salvar", @"Chum-cha! Time to save", @"¡Hora de guardar!"),
        L(@"boolProp testingCheatsEnabled true", @"boolProp testingCheatsEnabled true", @"boolProp testingCheatsEnabled true"),
        L(@"kaching (+§1.000)", @"kaching (+§1,000)", @"kaching (+§1,000)"),
    ];
    static NSInteger lastPhraseIdx = -1;
    NSString *text = nil;
    if (motherlode) {
        text = L(@"MOTHERLODE! +§50.000 ✨", @"MOTHERLODE! +§50,000 ✨", @"¡MOTHERLODE! +§50.000 ✨");
    } else {
        NSInteger phraseIdx = 0;
        if (phrases.count > 1) {
            do {
                phraseIdx = (NSInteger)arc4random_uniform((uint32_t)phrases.count);
            } while (phraseIdx == lastPhraseIdx);
        }
        lastPhraseIdx = phraseIdx;
        text = phrases[(NSUInteger)phraseIdx];
    }

    self.plumbobEggLabel.text = text;
    self.plumbobEggLabel.textColor = motherlode
        ? [UIColor colorWithRed:1.0 green:0.90 blue:0.35 alpha:1.0]
        : UIColor.whiteColor;
    self.plumbobEggPill.layer.borderColor = [targetColor colorWithAlphaComponent:0.55].CGColor;

    [UIView animateWithDuration:0.20 animations:^{
        self.plumbobEggPill.alpha = 1.0;
        self.plumbobEggPill.transform = CGAffineTransformIdentity;
    }];

    [self.plumbobEggTimer invalidate];
    __weak Sims2LauncherViewController *weakSelf = self;
    self.plumbobEggTimer = [NSTimer scheduledTimerWithTimeInterval:(motherlode ? 2.8 : 2.0) repeats:NO block:^(NSTimer * _Nonnull t) {
        (void)t;
        Sims2LauncherViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        [UIView animateWithDuration:0.35 animations:^{
            strongSelf.plumbobEggPill.alpha = 0.0;
            strongSelf.plumbobEggPill.transform = CGAffineTransformMakeTranslation(0, 6);
            if (motherlode) {
                strongSelf.plumbobLayer.fillColor = UIColor.systemGreenColor.CGColor;
                strongSelf.plumbobLayer.shadowColor = UIColor.greenColor.CGColor;
            }
        }];
    }];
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
    s2_backups_dir();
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

    // Header: welcome + device model + interactive plumbob easter egg + mute button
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
    top.userInteractionEnabled = YES;
    [top.heightAnchor constraintEqualToConstant:88].active = YES;
    CATransform3D persp = CATransform3DIdentity;
    persp.m34 = -1.0 / 500.0;
    top.layer.sublayerTransform = persp;

    UIView *bob = [[UIView alloc] init];
    bob.translatesAutoresizingMaskIntoConstraints = NO;
    bob.userInteractionEnabled = YES;
    [top addSubview:bob];
    [NSLayoutConstraint activateConstraints:@[
        [bob.centerXAnchor constraintEqualToAnchor:top.centerXAnchor],
        [bob.topAnchor constraintEqualToAnchor:top.topAnchor constant:4],
        [bob.widthAnchor constraintEqualToConstant:44],
        [bob.heightAnchor constraintEqualToConstant:72],
    ]];
    UIBezierPath *d = [UIBezierPath bezierPath];
    [d moveToPoint:CGPointMake(22, 0)]; [d addLineToPoint:CGPointMake(44, 36)];
    [d addLineToPoint:CGPointMake(22, 72)]; [d addLineToPoint:CGPointMake(0, 36)]; [d closePath];
    CAShapeLayer *gem = [CAShapeLayer layer];
    gem.path = d.CGPath;
    gem.fillColor = UIColor.systemGreenColor.CGColor;
    gem.shadowColor = UIColor.greenColor.CGColor;
    gem.shadowOpacity = 0.9f; gem.shadowRadius = 14; gem.shadowOffset = CGSizeZero;
    [bob.layer addSublayer:gem];
    self.plumbobView = bob;
    self.plumbobLayer = gem;

    UITapGestureRecognizer *eggTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onPlumbobTapped)];
    [top addGestureRecognizer:eggTap];

    [UIView animateWithDuration:1.4 delay:0
                        options:UIViewAnimationOptionRepeat | UIViewAnimationOptionAutoreverse | UIViewAnimationOptionAllowUserInteraction
                     animations:^{ bob.transform = CGAffineTransformMakeTranslation(0, 10); }
                     completion:nil];

    self.bgmMuted = [[NSUserDefaults standardUserDefaults] boolForKey:@"S2LauncherMuted"];
    UIButton *muteBtn = [self makeIconBtn:(self.bgmMuted ? @"speaker.slash.fill" : @"speaker.wave.2.fill")
                                 fallback:(self.bgmMuted ? @"🔇" : @"🔊")
                                     tint:[[UIColor whiteColor] colorWithAlphaComponent:0.85]
                               identifier:@"bgm_mute"
                                   action:@selector(onToggleMute)];
    muteBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [top addSubview:muteBtn];
    [NSLayoutConstraint activateConstraints:@[
        [muteBtn.topAnchor constraintEqualToAnchor:top.topAnchor constant:4],
        [muteBtn.trailingAnchor constraintEqualToAnchor:top.trailingAnchor constant:0],
    ]];
    self.muteButton = muteBtn;

    // Balão discreto do easter egg ao lado do Plumbob
    UIView *pill = [[UIView alloc] init];
    pill.translatesAutoresizingMaskIntoConstraints = NO;
    pill.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.55];
    pill.layer.cornerRadius = 12;
    pill.layer.borderWidth = 1;
    pill.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.18].CGColor;
    pill.alpha = 0.0;
    pill.userInteractionEnabled = NO;
    pill.transform = CGAffineTransformMakeTranslation(0, 6);

    UILabel *eggLbl = [[UILabel alloc] init];
    eggLbl.translatesAutoresizingMaskIntoConstraints = NO;
    eggLbl.font = [UIFont boldSystemFontOfSize:11.5];
    eggLbl.textColor = UIColor.whiteColor;
    eggLbl.numberOfLines = 2;
    eggLbl.adjustsFontSizeToFitWidth = YES;
    eggLbl.minimumScaleFactor = 0.78;
    [pill addSubview:eggLbl];
    [top addSubview:pill];
    [NSLayoutConstraint activateConstraints:@[
        [eggLbl.topAnchor constraintEqualToAnchor:pill.topAnchor constant:5],
        [eggLbl.bottomAnchor constraintEqualToAnchor:pill.bottomAnchor constant:-5],
        [eggLbl.leadingAnchor constraintEqualToAnchor:pill.leadingAnchor constant:10],
        [eggLbl.trailingAnchor constraintEqualToAnchor:pill.trailingAnchor constant:-10],
        [pill.leadingAnchor constraintEqualToAnchor:bob.trailingAnchor constant:12],
        [pill.centerYAnchor constraintEqualToAnchor:bob.centerYAnchor],
        [pill.trailingAnchor constraintLessThanOrEqualToAnchor:muteBtn.leadingAnchor constant:-6],
    ]];
    self.plumbobEggPill = pill;
    self.plumbobEggLabel = eggLbl;

    [root addArrangedSubview:top];
    [root addArrangedSubview:titleLbl];
    UILabel *projLbl = [[UILabel alloc] init];
    projLbl.text = @"PlumbobRev";
    projLbl.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
    projLbl.textColor = UIColor.systemGreenColor;
    projLbl.textAlignment = NSTextAlignmentCenter;
    [root addArrangedSubview:projLbl];
    [root addArrangedSubview:subLbl];

    // PLAY button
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

    // Card 0: Arquivos (aba Início)
    self.filesListLabel = [[UILabel alloc] init];
    self.filesListLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightMedium];
    self.filesListLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.90];
    self.filesListLabel.numberOfLines = 0;

    UIButton *importBtn = [self makeActionBtn:L(@"Importar arquivos do jogo (ZIP)", @"Import game files (ZIP)", @"Importar archivos del juego (ZIP)")
                                           bg:[UIColor colorWithRed:0.20 green:0.42 blue:0.82 alpha:1.0]
                                           fg:[UIColor whiteColor]
                                       action:@selector(onImportTapped)];
    UIButton *refreshBtn = [self makeActionBtn:L(@"Verificar arquivos", @"Check files", @"Verificar archivos")
                                            bg:[[UIColor systemGreenColor] colorWithAlphaComponent:0.30]
                                            fg:[UIColor whiteColor]
                                        action:@selector(onRecheckFiles)];
    UIButton *guideBtn = [self makeActionBtn:L(@"Guia de primeiro uso", @"First-time setup guide", @"Guía de primer uso")
                                          bg:[[UIColor systemTealColor] colorWithAlphaComponent:0.28]
                                          fg:[UIColor whiteColor]
                                      action:@selector(onShowGuide)];
    [root addArrangedSubview:[self makeCard:L(@"ARQUIVOS DO JOGO", @"GAME FILES", @"ARCHIVOS DEL JUEGO") content:@[self.filesListLabel, importBtn, refreshBtn, guideBtn]]];

    // Card 1: Idioma, preferências e limpeza de cache (aba Ajustes)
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
    perfLbl.text = L(@"Gravar log de FPS / RAM / temperatura (perf.log)", @"Write FPS / RAM / thermal log (perf.log)", @"Guardar registro de FPS / RAM / temperatura (perf.log)");
    perfLbl.font = [UIFont systemFontOfSize:13];
    perfLbl.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.85];
    perfLbl.numberOfLines = 0;
    [perfLbl setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    self.perfSwitch = [[UISwitch alloc] init];
    self.perfSwitch.on = [fm fileExistsAtPath:[base stringByAppendingPathComponent:@"perf_enable"]];
    [self.perfSwitch setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [self.perfSwitch setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [self.perfSwitch addTarget:self action:@selector(onPerfChanged) forControlEvents:UIControlEventValueChanged];
    [perfRow addArrangedSubview:perfLbl];
    [perfRow addArrangedSubview:self.perfSwitch];

    UIStackView *fpsHudRow = [[UIStackView alloc] init];
    fpsHudRow.axis = UILayoutConstraintAxisHorizontal;
    fpsHudRow.alignment = UIStackViewAlignmentCenter;
    UILabel *fpsHudLabel = [[UILabel alloc] init];
    fpsHudLabel.text = L(@"Contador de FPS na tela do jogo", @"In-game FPS counter", @"Contador de FPS en el juego");
    fpsHudLabel.font = [UIFont systemFontOfSize:13];
    fpsHudLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.85];
    fpsHudLabel.numberOfLines = 0;
    [fpsHudLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    self.fpsHudSwitch = [[UISwitch alloc] init];
    self.fpsHudSwitch.on = [fm fileExistsAtPath:[base stringByAppendingPathComponent:@"fps_hud_enable"]];
    [self.fpsHudSwitch setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [self.fpsHudSwitch setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [self.fpsHudSwitch addTarget:self action:@selector(onFPSHudChanged) forControlEvents:UIControlEventValueChanged];
    [fpsHudRow addArrangedSubview:fpsHudLabel];
    [fpsHudRow addArrangedSubview:self.fpsHudSwitch];

    UILabel *resolutionLabel = [[UILabel alloc] init];
    resolutionLabel.text = L(@"Resolução de renderização (aplica ao iniciar o jogo)", @"Render resolution (applies next game launch)", @"Resolución de renderizado (se aplica al iniciar el juego)");
    resolutionLabel.font = [UIFont systemFontOfSize:13];
    resolutionLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.85];
    resolutionLabel.numberOfLines = 0;
    self.resolutionControl = [[UISegmentedControl alloc] initWithItems:@[
        L(@"Nativa", @"Native", @"Nativa"), @"75%", @"50%", @"25%"
    ]];
    NSInteger resolutionIndex = [[NSUserDefaults standardUserDefaults] integerForKey:@"S2RenderResolutionIndex"];
    self.resolutionControl.selectedSegmentIndex = MIN(MAX(resolutionIndex, 0), 3);
    if (@available(iOS 13.0, *)) {
        self.resolutionControl.selectedSegmentTintColor = [UIColor colorWithRed:0.20 green:0.42 blue:0.82 alpha:1.0];
        [self.resolutionControl setTitleTextAttributes:@{NSForegroundColorAttributeName: UIColor.whiteColor} forState:UIControlStateNormal];
        [self.resolutionControl setTitleTextAttributes:@{NSForegroundColorAttributeName: UIColor.whiteColor} forState:UIControlStateSelected];
    }
    [self.resolutionControl addTarget:self action:@selector(onResolutionChanged) forControlEvents:UIControlEventValueChanged];

    NSInteger storedUiScale = [[NSUserDefaults standardUserDefaults] integerForKey:@"S2UIScalePercent"];
    if (storedUiScale < 100 || storedUiScale > 300) storedUiScale = S2DefaultUiScale();
    self.uiScaleLabel = [[UILabel alloc] init];
    self.uiScaleLabel.font = [UIFont systemFontOfSize:13];
    self.uiScaleLabel.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.85];
    self.uiScaleLabel.numberOfLines = 0;
    self.uiScaleLabel.text = [NSString stringWithFormat:
        L(@"Tamanho da interface do jogo: %ld%% (aplica ao iniciar)",
          @"Game interface size: %ld%% (applies next game launch)",
          @"Tamaño de la interfaz del juego: %ld%% (se aplica al iniciar)"), (long)storedUiScale];
    self.uiScaleSlider = [[UISlider alloc] init];
    self.uiScaleSlider.minimumValue = 100.0f;
    self.uiScaleSlider.maximumValue = 300.0f;
    self.uiScaleSlider.value = (float)storedUiScale;
    self.uiScaleSlider.continuous = NO;
    [self.uiScaleSlider addTarget:self action:@selector(onUiScaleChanged:) forControlEvents:UIControlEventValueChanged];
    UILabel *uiScaleHint = [[UILabel alloc] init];
    uiScaleHint.text = L(@"É uma escala: 100% deixa tudo pequeno. No iPad, 200% a 225% costuma ficar certo; no iPhone, 250% a 300%.",
                         @"It is a scale: 100% makes everything small. On iPad, 200% to 225% is usually right; on iPhone, 250% to 300%.",
                         @"Es una escala: 100% deja todo pequeño. En iPad, 200% a 225% suele quedar bien; en iPhone, 250% a 300%.");
    uiScaleHint.font = [UIFont systemFontOfSize:12];
    uiScaleHint.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.60];
    uiScaleHint.numberOfLines = 0;
    UIButton *uiScaleResetBtn = [self makeActionBtn:[NSString stringWithFormat:
                                                     L(@"Restaurar recomendado (%ld%%)", @"Reset to recommended (%ld%%)", @"Restaurar recomendado (%ld%%)"),
                                                     (long)S2DefaultUiScale()]
                                                 bg:[[UIColor whiteColor] colorWithAlphaComponent:0.12]
                                                 fg:[UIColor whiteColor]
                                             action:@selector(onUiScaleResetTapped)];

    UIButton *checkUpdatesBtn = [self makeActionBtn:L(@"Verificar atualizações", @"Check for updates", @"Buscar actualizaciones")
                                                 bg:[[UIColor whiteColor] colorWithAlphaComponent:0.12]
                                                 fg:[UIColor whiteColor]
                                             action:@selector(onCheckUpdatesTapped)];

    unsigned long long cacheBytes = s2_dir_size(s2_shader_cache_dir())
                                  + s2_dir_size([base stringByAppendingPathComponent:@"boot.log"])
                                  + s2_dir_size([base stringByAppendingPathComponent:@"perf.log"]);
    UIButton *clearCacheBtn = [self makeActionBtn:[NSString stringWithFormat:L(@"Limpar cache (%@)", @"Clear cache (%@)", @"Limpiar caché (%@)"), s2_fmt_bytes(cacheBytes)]
                                               bg:[UIColor colorWithRed:0.62 green:0.28 blue:0.22 alpha:1.0]
                                               fg:[UIColor whiteColor]
                                           action:@selector(onClearCacheTapped)];
    [root addArrangedSubview:[self makeCard:L(@"IDIOMA E PREFERÊNCIAS", @"LANGUAGE AND PREFERENCES", @"IDIOMA Y PREFERENCIAS") content:@[self.langControl, perfRow, fpsHudRow, resolutionLabel, self.resolutionControl,
                                self.uiScaleLabel, self.uiScaleSlider, uiScaleHint, uiScaleResetBtn,
                                checkUpdatesBtn, clearCacheBtn]]];

    // Card 2: Expansões com botão de excluir (aba Expansões)
    NSMutableArray<UIView *> *expViews = [NSMutableArray array];
    NSArray<NSArray<NSString *> *> *packs = @[
        @[@"EP1", L(@"Vida de Universitário", @"University",             @"Universitarios")],
        @[@"EP2", L(@"Vida Noturna",          @"Nightlife",              @"Noctámbulos")],
        @[@"EP3", L(@"Aberto para Negócios",  @"Open for Business",      @"Abren Negocios")],
        @[@"EP4", L(@"Bichos de Estimação",   @"Pets",                   @"Mascotas")],
        @[@"EP5", L(@"Quatro Estações",       @"Seasons",                @"Y las Cuatro Estaciones")],
        @[@"EP6", L(@"Bon Voyage",            @"Bon Voyage",             @"Bon Voyage")],
        @[@"EP7", L(@"Tempo Livre",           @"FreeTime",               @"Y sus Hobbies")],
        @[@"EP8", L(@"Vida de Apartamento",   @"Apartment Life",         @"Comparten Piso")],
        @[@"SP1", L(@"Diversão em Família",   @"Family Fun Stuff",       @"Decora tu Familia")],
        @[@"SP2", L(@"Glamour",               @"Glamour Life Stuff",     @"Todo Glamour")],
        @[@"SP4", L(@"Festas",                @"Celebration! Stuff",     @"¡De Fiesta!")],
        @[@"SP5", L(@"Moda H&M",              @"H&M Fashion Stuff",      @"H&M Moda")],
        @[@"SP6", L(@"Estilo Teen",           @"Teen Style Stuff",       @"Jóvenes Urbanos")],
        @[@"SP7", L(@"Cozinha & Banho",       @"Kitchen & Bath",         @"Cocina y Baño")],
        @[@"SP8", L(@"Mansões & Jardins",     @"Mansion & Garden Stuff", @"Mansiones y Jardines")],
    ];
    for (NSUInteger i = 0; i < packs.count; ++i) {
        NSString *code = packs[i][0];
        NSString *name = packs[i][1];
        UIStackView *row = [[UIStackView alloc] init];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.alignment = UIStackViewAlignmentCenter;
        row.spacing = 8;

        UILabel *lbl = [[UILabel alloc] init];
        lbl.text = [NSString stringWithFormat:@"%@ — %@", code, name];
        lbl.font = [UIFont systemFontOfSize:15];
        lbl.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.88];
        lbl.numberOfLines = 0;
        [lbl setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [lbl setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];

        BOOL has = s2_pack_installed(code);
        BOOL loose = (s2_pack_loose_dir(code) != nil);
        if (!has) lbl.text = [lbl.text stringByAppendingString:L(@" (não instalado)", @" (not installed)", @" (no instalado)")];
        else if ([code isEqualToString:@"SP8"])
            lbl.text = [lbl.text stringByAppendingString:L(@" (sempre ativo)", @" (always enabled)", @" (siempre activo)")];
        [row addArrangedSubview:lbl];

        if (loose) {
            UIButton *del = [self makeIconBtn:@"trash"
                                     fallback:@"🗑"
                                         tint:[UIColor colorWithRed:1.0 green:0.45 blue:0.45 alpha:1.0]
                                   identifier:code
                                       action:@selector(onDeletePackTapped:)];
            [row addArrangedSubview:del];
        }

        UISwitch *sw = [[UISwitch alloc] init];
        sw.tag = (NSInteger)i;
        sw.accessibilityIdentifier = code;
        BOOL toggleSupported = ![code isEqualToString:@"SP8"];
        sw.enabled = has && toggleSupported;
        sw.on = has && (!toggleSupported || ![self.disabledPacks containsObject:code]);
        [sw setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [sw setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        [sw addTarget:self action:@selector(onPackToggled:) forControlEvents:UIControlEventValueChanged];
        [row addArrangedSubview:sw];
        [expViews addObject:row];
    }
    [expViews addObject:[self makeActionBtn:L(@"Importar expansão (.zip)", @"Import expansion (.zip)", @"Importar expansión (.zip)")
                                         bg:[UIColor colorWithRed:0.20 green:0.42 blue:0.82 alpha:1.0]
                                         fg:[UIColor whiteColor]
                                     action:@selector(onImportPackTapped)]];
    UILabel *packNewSaveWarn = [[UILabel alloc] init];
    packNewSaveWarn.text = L(@"Atenção: a expansão só entra em partida NOVA. O jogo grava quais packs cada save usa na hora em que ele é criado — ative o pack, crie um save (ou uma vizinhança) novo e jogue por ele. Save antigo continua rodando sem o pack.",
                             @"Heads-up: an expansion only applies to a NEW save. The game records which packs a save uses when the save is created — enable the pack, create a new save (or neighborhood) and play that one. An existing save keeps running without the pack.",
                             @"Aviso: la expansión solo entra en una partida NUEVA. El juego guarda qué packs usa cada partida al crearla — activa el pack, crea una partida (o vecindario) nuevo y juega con ella. Una partida antigua sigue sin el pack.");
    packNewSaveWarn.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    packNewSaveWarn.textColor = [UIColor colorWithRed:1.0 green:0.82 blue:0.40 alpha:1.0];
    packNewSaveWarn.numberOfLines = 0;
    [expViews addObject:packNewSaveWarn];

    UILabel *expNote = [[UILabel alloc] init];
    expNote.text = L(@"EP9 é obrigatório para iniciar o jogo. A lixeira remove expansões instaladas como pasta solta (as que estão dentro do game.zip podem ser desativadas pelo botão). Lista salva em Sims2/disabled_packs.txt.",
                     @"EP9 is required to start the game. Trash removes loose expansion folders (packs inside game.zip can be toggled off). Saved to Sims2/disabled_packs.txt.",
                     @"EP9 es obligatorio. La papelera elimina expansiones sueltas (las de game.zip se desactivan con el interruptor). Guardado en Sims2/disabled_packs.txt.");
    expNote.font = [UIFont systemFontOfSize:13];
    expNote.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.62];
    expNote.numberOfLines = 0;
    [expViews addObject:expNote];
    // Ajuda de expansoes
    UIStackView *packHelp = [[UIStackView alloc] init];
    packHelp.axis = UILayoutConstraintAxisVertical;
    packHelp.spacing = 14;
    [packHelp addArrangedSubview:[self makeSection:L(@"Como instalar", @"How to install", @"Cómo instalar")
        body:L(@"1. No app Arquivos, coloque a pasta TSData dentro de uma pasta com o código da expansão (ex.: EP1).\n2. Segure a pasta EP1 e toque em Comprimir.\n3. Toque em “Importar expansão (.zip)” e escolha o arquivo.",
               @"1. In the Files app, put the TSData folder inside a folder named with the pack code (e.g. EP1).\n2. Long-press the EP1 folder and tap Compress.\n3. Tap “Import expansion (.zip)” and pick the file.",
               @"1. En la app Archivos, pon la carpeta TSData dentro de una carpeta con el código de la expansión (ej.: EP1).\n2. Mantén pulsada la carpeta EP1 y toca Comprimir.\n3. Toca “Importar expansión (.zip)” y elige el archivo.")]];
    UILabel *packTree = [[UILabel alloc] init];
    packTree.text = @"EP1.zip\n └ EP1\n    └ TSData";
    packTree.font = [UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightMedium];
    packTree.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.92];
    packTree.numberOfLines = 0;
    [packHelp addArrangedSubview:[self makeCaption:L(@"O ZIP deve ficar assim", @"The ZIP must look like this", @"El ZIP debe quedar así")]];
    [packHelp addArrangedSubview:[self makeBoxed:packTree]];
    [packHelp addArrangedSubview:[self makeSection:L(@"Observações", @"Notes", @"Notas")
        body:L(@"• Códigos aceitos: EP1 a EP8, SP1, SP2 e SP4 a SP8.\n• Várias de uma vez: selecione as pastas juntas e comprima.\n• Use .zip (não .rar), sem outro zip dentro.\n• Se o arquivo tiver ícone de nuvem, baixe antes.\n• Use os arquivos da sua própria cópia do jogo.",
               @"• Accepted codes: EP1 to EP8, SP1, SP2 and SP4 to SP8.\n• Several at once: select the folders together and compress.\n• Use .zip (not .rar), with no zip inside.\n• If the file shows a cloud icon, download it first.\n• Use files from your own copy of the game.",
               @"• Códigos aceptados: EP1 a EP8, SP1, SP2 y SP4 a SP8.\n• Varias a la vez: selecciona las carpetas juntas y comprime.\n• Usa .zip (no .rar), sin otro zip dentro.\n• Si el archivo muestra una nube, descárgalo antes.\n• Usa los archivos de tu propia copia del juego.")]];
    [expViews insertObject:packHelp atIndex:0];
    [root addArrangedSubview:[self makeCard:L(@"EXPANSÕES E COLEÇÕES", @"EXPANSIONS AND STUFF PACKS", @"EXPANSIONES Y ACCESORIOS") content:expViews]];

    // Card 3: Perfis e backups de saves
    NSMutableArray<UIView *> *saveViews = [NSMutableArray array];
    NSError *profilesError = nil;
    NSDictionary *profileIndex = s2_load_save_profile_index(base, &profilesError);
    if (!profileIndex) {
        UILabel *profileErrorLabel = [[UILabel alloc] init];
        profileErrorLabel.text = [NSString stringWithFormat:L(@"Não foi possível ler os perfis de saves: %@", @"Could not read save profiles: %@", @"No se pudieron leer los perfiles: %@"), profilesError.localizedDescription ?: @"Unknown error"];
        profileErrorLabel.font = [UIFont systemFontOfSize:12];
        profileErrorLabel.textColor = UIColor.systemRedColor;
        profileErrorLabel.numberOfLines = 0;
        [saveViews addObject:profileErrorLabel];
    } else {
        NSString *activeProfileID = profileIndex[@"activeProfileID"];
        NSString *activeProfileName = s2_save_profile_name(profileIndex, activeProfileID);
        UILabel *profileDescription = [[UILabel alloc] init];
        profileDescription.text = [NSString stringWithFormat:L(@"Perfil ativo: %@\nCada perfil mantém seus próprios dados. A troca vale na próxima inicialização do jogo.",
                                                                @"Active profile: %@\nEach profile has separate game data. Switching applies the next time you launch the game.",
                                                                @"Perfil activo: %@\nCada perfil tiene sus propios datos. El cambio se aplica al iniciar el juego."),
                                   activeProfileName ?: @"—"];
        profileDescription.font = [UIFont systemFontOfSize:12];
        profileDescription.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.75];
        profileDescription.numberOfLines = 0;
        [saveViews addObject:profileDescription];
        NSError *activeProfileError = nil;
        if (!s2_active_userdata_dir(base, &activeProfileError)) {
            UILabel *activeProfileWarning = [[UILabel alloc] init];
            activeProfileWarning.text = [NSString stringWithFormat:L(@"O perfil ativo não está disponível: %@", @"The active profile is unavailable: %@", @"El perfil activo no está disponible: %@"),
                                         activeProfileError.localizedDescription ?: @""];
            activeProfileWarning.font = [UIFont systemFontOfSize:12];
            activeProfileWarning.textColor = UIColor.systemRedColor;
            activeProfileWarning.numberOfLines = 0;
            [saveViews addObject:activeProfileWarning];
        }
        [saveViews addObject:[self makeActionBtn:L(@"＋ Criar perfil de saves", @"＋ Create save profile", @"＋ Crear perfil de partidas")
                                              bg:[UIColor colorWithRed:0.18 green:0.50 blue:0.46 alpha:1.0]
                                              fg:UIColor.whiteColor
                                          action:@selector(onCreateSaveProfileTapped)]];

        NSArray<NSDictionary *> *profiles = [profileIndex[@"profiles"] sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            BOOL aDefault = [a[@"id"] isEqualToString:S2DefaultSaveProfileID];
            BOOL bDefault = [b[@"id"] isEqualToString:S2DefaultSaveProfileID];
            if (aDefault != bDefault) return aDefault ? NSOrderedAscending : NSOrderedDescending;
            return [s2_save_profile_name(profileIndex, a[@"id"]) localizedCaseInsensitiveCompare:s2_save_profile_name(profileIndex, b[@"id"])];
        }];
        for (NSDictionary *profile in profiles) {
            NSString *identifier = profile[@"id"];
            NSString *name = s2_save_profile_name(profileIndex, identifier);
            BOOL isActive = [identifier isEqualToString:activeProfileID];
            NSString *profileDir = s2_save_profile_directory(base, identifier);
            unsigned long long profileSize = profileDir ? s2_dir_size(profileDir) : 0;
            NSString *profileState = profileSize > 0 ? s2_fmt_bytes(profileSize)
                                                     : L(@"vazio", @"empty", @"vacío");
            NSString *title = isActive
                ? [NSString stringWithFormat:L(@"✓ %@ — ativo · %@", @"✓ %@ — active · %@", @"✓ %@ — activo · %@"), name, profileState]
                : [NSString stringWithFormat:L(@"Usar: %@ · %@", @"Use: %@ · %@", @"Usar: %@ · %@"), name, profileState];
            UIButton *selectButton = [self makeActionBtn:title
                                                      bg:isActive ? [UIColor colorWithRed:0.18 green:0.50 blue:0.46 alpha:0.45] : [[UIColor whiteColor] colorWithAlphaComponent:0.10]
                                                      fg:UIColor.whiteColor
                                                  action:@selector(onSelectSaveProfile:)];
            selectButton.accessibilityIdentifier = identifier;
            selectButton.enabled = !isActive;
            if ([identifier isEqualToString:S2DefaultSaveProfileID]) {
                [saveViews addObject:selectButton];
            } else {
                UIButton *deleteProfileButton = [self makeIconBtn:@"trash"
                                                          fallback:@"🗑"
                                                              tint:[UIColor colorWithRed:1.0 green:0.45 blue:0.45 alpha:1.0]
                                                        identifier:identifier
                                                            action:@selector(onDeleteProfileTapped:)];
                UIStackView *profileRow = [[UIStackView alloc] initWithArrangedSubviews:@[selectButton, deleteProfileButton]];
                profileRow.axis = UILayoutConstraintAxisHorizontal;
                profileRow.spacing = 8;
                profileRow.alignment = UIStackViewAlignmentFill;
                [selectButton setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
                [saveViews addObject:profileRow];
            }
        }
    }

    UILabel *backupNote = [[UILabel alloc] init];
    backupNote.text = L(@"Backups e restaurações usam o perfil atualmente selecionado.",
                        @"Backups and restores use the currently selected profile.",
                        @"Las copias y restauraciones usan el perfil seleccionado.");
    backupNote.font = [UIFont systemFontOfSize:12];
    backupNote.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.65];
    backupNote.numberOfLines = 0;
    [saveViews addObject:backupNote];
    [saveViews addObject:[self makeActionBtn:L(@"Fazer backup do perfil ativo", @"Back up active profile", @"Crear copia del perfil activo")
                                          bg:[UIColor colorWithRed:0.18 green:0.50 blue:0.46 alpha:1.0]
                                          fg:[UIColor whiteColor]
                                      action:@selector(onBackupTapped)]];
    [saveViews addObject:[self makeActionBtn:L(@"Restaurar backup (.zip)", @"Restore backup (.zip)", @"Restaurar copia (.zip)")
                                          bg:[UIColor colorWithRed:0.20 green:0.42 blue:0.82 alpha:1.0]
                                          fg:[UIColor whiteColor]
                                      action:@selector(onRestoreBackupPickerTapped)]];
    [saveViews addObject:[self makeActionBtn:L(@"Excluir save do perfil ativo", @"Delete active profile save", @"Eliminar partida del perfil activo")
                                          bg:[UIColor colorWithRed:0.58 green:0.16 blue:0.16 alpha:1.0]
                                          fg:[UIColor whiteColor]
                                      action:@selector(onDeleteSaveTapped)]];

    UILabel *listTitle = [[UILabel alloc] init];
    listTitle.text = L(@"Backups salvos no app:", @"Saved backups:", @"Copias guardadas:");
    listTitle.font = [UIFont boldSystemFontOfSize:13];
    listTitle.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.85];
    [saveViews addObject:listTitle];

    NSString *bdir = s2_backups_dir();
    NSArray<NSString *> *bfiles = [[fm contentsOfDirectoryAtPath:bdir error:nil]
        filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *f, id _) {
            return [f.lowercaseString hasSuffix:@".zip"];
        }]];
    bfiles = [bfiles sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) { return [b compare:a]; }];

    if (bfiles.count == 0) {
        UILabel *empty = [[UILabel alloc] init];
        empty.text = L(@"Nenhum backup salvo ainda.", @"No backups saved yet.", @"Aún no hay copias guardadas.");
        empty.font = [UIFont systemFontOfSize:12];
        empty.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.55];
        [saveViews addObject:empty];
    } else {
        for (NSString *fname in bfiles) {
            NSString *fpath = [bdir stringByAppendingPathComponent:fname];
            unsigned long long fsize = s2_dir_size(fpath);
            UIStackView *row = [[UIStackView alloc] init];
            row.axis = UILayoutConstraintAxisHorizontal;
            row.alignment = UIStackViewAlignmentCenter;
            row.spacing = 6;

            UILabel *bl = [[UILabel alloc] init];
            bl.text = [NSString stringWithFormat:@"%@\n%@", fname, s2_fmt_bytes(fsize)];
            bl.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
            bl.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.9];
            bl.numberOfLines = 2;
            [bl setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
            [bl setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
            [row addArrangedSubview:bl];

            [row addArrangedSubview:[self makeIconBtn:@"square.and.arrow.up" fallback:@"↗" tint:UIColor.systemTealColor identifier:fpath action:@selector(onShareBackupItem:)]];
            [row addArrangedSubview:[self makeIconBtn:@"arrow.counterclockwise" fallback:@"↺" tint:UIColor.systemGreenColor identifier:fpath action:@selector(onRestoreBackupItem:)]];
            [row addArrangedSubview:[self makeIconBtn:@"trash" fallback:@"🗑" tint:[UIColor colorWithRed:1.0 green:0.45 blue:0.45 alpha:1.0] identifier:fpath action:@selector(onDeleteBackupItem:)]];
            [saveViews addObject:row];
        }
    }
    [root addArrangedSubview:[self makeCard:@"BACKUP & SAVES" content:saveViews]];

    // Card 4: Créditos (aba Sobre)
    NSArray<NSArray<NSString *> *> *creditItems = @[
        @[L(@"Port iOS/iPadOS", @"iOS/iPadOS port", @"Port iOS/iPadOS"), @"Wahadinho"],
        @[L(@"Melhorias e otimizações", @"Improvements and optimizations", @"Mejoras y optimizaciones"), @"CodeByEl"],
        @[L(@"Projeto original", @"Original project", @"Proyecto original"),
          L(@"phys-winner/pc_decomp_ts2 — recompilação estática, runtime Win32/D3D9, renderizador GLES, conversor ASTC e port Android que tornou o port iOS possível.",
            @"phys-winner/pc_decomp_ts2 — static recompilation, Win32/D3D9 runtime, GLES renderer, ASTC converter, and the Android port that made the iOS port possible.",
            @"phys-winner/pc_decomp_ts2 — recompilación estática, runtime Win32/D3D9, renderizador GLES, conversor ASTC y el port Android que hizo posible el port iOS.")],
        @[@"ANGLE",
          L(@"jm2/angle-ios — XCFrameworks com backend Metal.",
            @"jm2/angle-ios — XCFrameworks with the Metal backend.",
            @"jm2/angle-ios — XCFrameworks con backend Metal.")],
        @[L(@"Desenvolvimento assistido por IA", @"AI-assisted development", @"Desarrollo asistido por IA"),
          L(@"Apoio na adaptação Darwin/Mach-O, shaders GLES, CoreAudio e controles multitoque em UIKit.",
            @"Assistance with the Darwin/Mach-O adaptation, GLES shaders, CoreAudio, and UIKit multitouch controls.",
            @"Apoyo en la adaptación Darwin/Mach-O, shaders GLES, CoreAudio y controles multitáctiles de UIKit.")],
    ];
    UIStackView *creditStack = [[UIStackView alloc] init];
    creditStack.axis = UILayoutConstraintAxisVertical;
    creditStack.spacing = 14;
    for (NSArray<NSString *> *item in creditItems) {
        UIStackView *entry = [[UIStackView alloc] init];
        entry.axis = UILayoutConstraintAxisVertical;
        entry.spacing = 4;
        [entry addArrangedSubview:[self makeCaption:item[0]]];
        [entry addArrangedSubview:[self makeBodyLabel:item[1] size:15 weight:UIFontWeightRegular
                                                color:[[UIColor whiteColor] colorWithAlphaComponent:0.92]
                                          lineSpacing:3 alignment:NSTextAlignmentNatural]];
        [creditStack addArrangedSubview:entry];
    }
    [root addArrangedSubview:[self makeCard:L(@"CRÉDITOS", @"CREDITS", @"CRÉDITOS") content:@[
        creditStack,
        [self makeLinkBtn:@"↗ GitHub — Wahadinho (iOS/iPadOS port)" urlString:S2_WAHADINHO_URL],
        [self makeLinkBtn:@"↗ GitHub — CodeByEl (PlumbobRev improvements)" urlString:S2_CODEBYEL_URL],
        [self makeLinkBtn:@"↗ GitHub — phys-winner/pc_decomp_ts2 (original project)" urlString:S2_ANDROID_PORT_URL],
        [self makeLinkBtn:@"↗ GitHub — jm2/angle-ios (ANGLE for iOS)" urlString:S2_ANGLE_IOS_URL],
        [self makeLinkBtn:L(@"♡ Apoie Wahadinho no Ko-fi", @"♡ Support Wahadinho on Ko-fi", @"♡ Apoya a Wahadinho en Ko-fi") urlString:S2_WAHADINHO_KOFI_URL],
        [self makeLinkBtn:L(@"♡ Apoie CodeByEl no Ko-fi", @"♡ Support CodeByEl on Ko-fi", @"♡ Apoya a CodeByEl en Ko-fi") urlString:S2_CODEBYEL_KOFI_URL],
    ]]];

    // Card 5: Licenças e Avisos Legais (aba Sobre)
    UILabel *licInfo = [[UILabel alloc] init];
    licInfo.text = L(@"Este projeto distribui apenas o código do launcher/port sob licença open-source. Nenhum arquivo protegido do jogo está incluído.\n\nThe Sims 2 é marca registrada da Electronic Arts Inc.",
                     @"This project distributes only the launcher/port source code under an open-source license. No copyrighted game files are included.\n\nThe Sims 2 is a trademark of Electronic Arts Inc.",
                     @"Este proyecto distribuye únicamente el código del launcher/port bajo licencia de código abierto. No se incluyen archivos del juego.\n\nThe Sims 2 es una marca registrada de Electronic Arts Inc.");
    licInfo.font = [UIFont systemFontOfSize:14];
    licInfo.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.85];
    licInfo.numberOfLines = 0;

    UIButton *btnLicense = [self makeActionBtn:L(@"Ver LICENSE", @"View LICENSE", @"Ver LICENSE")
                                            bg:[[UIColor whiteColor] colorWithAlphaComponent:0.12]
                                            fg:UIColor.whiteColor
                                        action:@selector(onViewLicenseTapped)];
    UIButton *btnThirdParty = [self makeActionBtn:L(@"Ver THIRD_PARTY_NOTICES", @"View THIRD_PARTY_NOTICES", @"Ver THIRD_PARTY_NOTICES")
                                               bg:[[UIColor whiteColor] colorWithAlphaComponent:0.12]
                                               fg:UIColor.whiteColor
                                           action:@selector(onViewThirdPartyTapped)];

    [root addArrangedSubview:[self makeCard:L(@"LICENÇAS E AVISOS", @"LICENSES & NOTICES", @"LICENCIAS Y AVISOS")
                                    content:@[licInfo, btnLicense, btnThirdParty]]];

    // Card 6: Tamanho (aba Tamanho)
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

    // Card 7: Controles (aba Ajustes)
    UIStackView *ctrlStack = [[UIStackView alloc] init];
    ctrlStack.axis = UILayoutConstraintAxisVertical;
    ctrlStack.spacing = 8;

    [self addGroupHeader:L(@"Toque", @"Touch", @"Táctil") to:ctrlStack];
    [self addKeyRow:L(@"1 toque", @"1 tap", @"1 toque") action:L(@"Clicar", @"Click", @"Clic") to:ctrlStack];
    [self addKeyRow:L(@"Arrastar", @"Drag", @"Arrastrar") action:L(@"Mover a câmera", @"Move the camera", @"Mover la cámara") to:ctrlStack];
    [self addKeyRow:L(@"Segurar e arrastar", @"Hold and drag", @"Mantener y arrastrar") action:L(@"Usar ferramentas", @"Use tools", @"Usar herramientas") to:ctrlStack];
    [self addKeyRow:L(@"2 dedos arrastando", @"2-finger drag", @"2 dedos arrastrando") action:L(@"Mover a câmera", @"Move the camera", @"Mover la cámara") to:ctrlStack];
    [self addKeyRow:L(@"Pinça", @"Pinch", @"Pellizcar") action:L(@"Zoom", @"Zoom", @"Zoom") to:ctrlStack];
    [self addKeyRow:L(@"Girar com 2 dedos", @"2-finger twist", @"Girar con 2 dedos") action:L(@"Girar a câmera", @"Rotate the camera", @"Girar la cámara") to:ctrlStack];
    [self addKeyRow:L(@"Toque rápido, 2 dedos", @"2-finger quick tap", @"Toque rápido, 2 dedos") action:L(@"Clique direito", @"Right click", @"Clic derecho") to:ctrlStack];
    [self addKeyRow:L(@"3 dedos", @"3 fingers", @"3 dedos") action:L(@"Girar ou inclinar a câmera", @"Rotate or tilt the camera", @"Girar o inclinar la cámara") to:ctrlStack];

    [self addGroupHeader:L(@"Mouse e trackpad", @"Mouse and trackpad", @"Ratón y trackpad") to:ctrlStack];
    [self addKeyRow:L(@"Clique esquerdo", @"Left click", @"Clic izquierdo") action:L(@"Selecionar e interagir", @"Select and interact", @"Seleccionar e interactuar") to:ctrlStack];
    [self addKeyRow:L(@"Clique direito", @"Right click", @"Clic derecho") action:L(@"Abrir o menu de contexto", @"Open the context menu", @"Abrir el menú contextual") to:ctrlStack];
    [self addKeyRow:L(@"Botão do meio", @"Middle button", @"Botón central") action:L(@"Girar e inclinar a câmera", @"Rotate and tilt the camera", @"Girar e inclinar la cámara") to:ctrlStack];
    [self addKeyRow:L(@"Rolagem / 2 dedos", @"Scroll / 2 fingers", @"Desplazar / 2 dedos") action:L(@"Zoom", @"Zoom", @"Zoom") to:ctrlStack];

    [self addGroupHeader:L(@"Teclado — câmera", @"Keyboard — camera", @"Teclado — cámara") to:ctrlStack];
    [self addKeyRow:@", ." action:L(@"Girar a câmera", @"Rotate the camera", @"Girar la cámara") to:ctrlStack];
    [self addKeyRow:@"+ / −" action:L(@"Zoom (aproximar e afastar)", @"Zoom in and out", @"Zoom (acercar y alejar)") to:ctrlStack];
    [self addKeyRow:@"Ctrl + clique" action:L(@"Girar e inclinar a câmera", @"Rotate and tilt the camera", @"Girar e inclinar la cámara") to:ctrlStack];
    [self addKeyRow:@"Enter" action:L(@"Centralizar no Sim selecionado", @"Focus the selected Sim", @"Centrar en el Sim seleccionado") to:ctrlStack];

    [self addGroupHeader:L(@"Teclado — modo cinegrafista", @"Keyboard — cameraman mode", @"Teclado — modo cámara") to:ctrlStack];
    [self addKeyRow:@"Tab" action:L(@"Entrar ou sair do modo cinegrafista", @"Enter or leave cameraman mode", @"Entrar o salir del modo cámara") to:ctrlStack];
    [self addKeyRow:@"W A S D" action:L(@"Mover a câmera", @"Move the camera", @"Mover la cámara") to:ctrlStack];
    [self addKeyRow:@"Q / E" action:L(@"Descer e subir a câmera", @"Lower and raise the camera", @"Bajar y subir la cámara") to:ctrlStack];

    [self addGroupHeader:L(@"Teclado — vida", @"Keyboard — live mode", @"Teclado — vida") to:ctrlStack];
    [self addKeyRow:L(@"Espaço", @"Space", @"Espacio") action:L(@"Passar para o próximo Sim", @"Switch to the next Sim", @"Pasar al siguiente Sim") to:ctrlStack];
    [self addKeyRow:@"F5" action:L(@"Abrir as opções do jogo", @"Open the game options", @"Abrir las opciones del juego") to:ctrlStack];
    [self addKeyRow:@"Esc" action:L(@"Fechar menus e cancelar", @"Close menus and cancel", @"Cerrar menús y cancelar") to:ctrlStack];

    [self addGroupHeader:L(@"Teclado — comprar e construir", @"Keyboard — buy and build", @"Teclado — comprar y construir") to:ctrlStack];
    [self addKeyRow:@"H" action:L(@"Ferramenta mão", @"Hand tool", @"Herramienta mano") to:ctrlStack];
    [self addKeyRow:@"E" action:L(@"Conta-gotas", @"Eyedropper", @"Cuentagotas") to:ctrlStack];
    [self addKeyRow:@"R" action:L(@"Design / recolorir", @"Design / recolour", @"Diseño / recolorear") to:ctrlStack];
    [self addKeyRow:@"T" action:L(@"Vista de cima", @"Top-down view", @"Vista superior") to:ctrlStack];
    [self addKeyRow:@"G" action:L(@"Ângulo de 45°", @"45 degree angle", @"Ángulo de 45°") to:ctrlStack];
    [self addKeyRow:@"J" action:L(@"Marreta (Pets)", @"Sledgehammer (Pets)", @"Mazo (Mascotas)") to:ctrlStack];
    [self addKeyRow:@"< >" action:L(@"Girar o objeto em 45°", @"Rotate the object 45°", @"Girar el objeto 45°") to:ctrlStack];
    [self addKeyRow:@"Ctrl+Z / Ctrl+Y" action:L(@"Desfazer e refazer", @"Undo and redo", @"Deshacer y rehacer") to:ctrlStack];
    [self addKeyRow:@"Shift / Ctrl" action:L(@"Pintar a parede toda e remover", @"Paint the whole wall and remove", @"Pintar toda la pared y quitar") to:ctrlStack];

    [self addGroupHeader:L(@"Teclado — texto e console", @"Keyboard — text and console", @"Teclado — texto y consola") to:ctrlStack];
    [self addKeyRow:@"A–Z 0–9" action:L(@"Digitar nas caixas de texto", @"Type in text fields", @"Escribir en los campos de texto") to:ctrlStack];
    [self addKeyRow:@"Enter" action:L(@"Confirmar", @"Confirm", @"Confirmar") to:ctrlStack];
    [self addKeyRow:@"Backspace" action:L(@"Apagar texto", @"Delete text", @"Borrar texto") to:ctrlStack];
    [self addKeyRow:@"Ctrl+Shift+C" action:L(@"Abrir o console de cheats", @"Open the cheat console", @"Abrir la consola de trucos") to:ctrlStack];

    UILabel *ctrlNote = [self makeBodyLabel:
        L(@"Atalhos padrão do The Sims 2: o teclado físico é enviado direto para o jogo. Pausa e velocidade continuam nos botões de tempo da tela do jogo.",
          @"Default The Sims 2 shortcuts: a physical keyboard is forwarded straight to the game. Pause and speed stay on the in-game time buttons.",
          @"Atajos estándar de The Sims 2: el teclado físico se envía directo al juego. La pausa y la velocidad siguen en los botones de tiempo del juego.")
        size:13 weight:UIFontWeightRegular color:[[UIColor whiteColor] colorWithAlphaComponent:0.62]
        lineSpacing:3 alignment:NSTextAlignmentNatural];
    [ctrlStack setCustomSpacing:20 afterView:ctrlStack.arrangedSubviews.lastObject];
    [ctrlStack addArrangedSubview:ctrlNote];
    [root addArrangedSubview:[self makeCard:L(@"CONTROLES", @"CONTROLS", @"CONTROLES") content:@[ctrlStack]]];

    // Card 8: assinatura e versao (aba Início)
    NSString *shortVersion = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?";
    NSString *buildNumber = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"?";
    UILabel *madeBy = [self makeBodyLabel:@"Made by CodeByEl" size:14 weight:UIFontWeightSemibold
                                    color:[[UIColor whiteColor] colorWithAlphaComponent:0.72]
                              lineSpacing:0 alignment:NSTextAlignmentCenter];
    UILabel *versionLine = [self makeBodyLabel:[NSString stringWithFormat:@"PlumbobRev v%@ · build %@", shortVersion, buildNumber]
                                         size:12 weight:UIFontWeightRegular
                                        color:[[UIColor whiteColor] colorWithAlphaComponent:0.50]
                                  lineSpacing:0 alignment:NSTextAlignmentCenter];
    UILabel *builtLine = [self makeBodyLabel:[NSString stringWithFormat:@"built %s %s", __DATE__, __TIME__]
                                        size:11 weight:UIFontWeightRegular
                                       color:[[UIColor whiteColor] colorWithAlphaComponent:0.35]
                                 lineSpacing:0 alignment:NSTextAlignmentCenter];
    versionLine.userInteractionEnabled = YES;
    [versionLine addGestureRecognizer:[[UILongPressGestureRecognizer alloc] initWithTarget:self
                                                                                  action:@selector(onVersionLongPress:)]];
    [root addArrangedSubview:[self makeCard:@"" content:@[madeBy, versionLine, builtLine]]];

    NSMutableArray<UIView *> *cards = [NSMutableArray array];
    for (UIView *v in root.arrangedSubviews) if ([v.subviews.firstObject isKindOfClass:UIVisualEffectView.class]) [cards addObject:v];
    self.cards = cards; // ordem: 0=arquivos, 1=ajustes, 2=expansões, 3=backups, 4=créditos, 5=licenças, 6=tamanho, 7=controles, 8=assinatura
    UISegmentedControl *tabs = [[UISegmentedControl alloc] initWithItems:@[
        L(@"Início", @"Home", @"Inicio"),
        L(@"Expansões", @"Expansions", @"Expansiones"),
        L(@"Ajustes", @"Settings", @"Ajustes"),
        @"Saves",
        L(@"Tamanho", @"Size", @"Tamaño"),
        L(@"Sobre", @"About", @"Acerca de")]];
    tabs.selectedSegmentIndex = self.tab;
    [tabs addTarget:self action:@selector(onTab:) forControlEvents:UIControlEventValueChanged];
    [root insertArrangedSubview:tabs atIndex:[root.arrangedSubviews indexOfObject:self.statusBanner] + 1];
    [self onTab:tabs];
    [self refreshStatus];
    [self startLauncherBGM];
}

- (void)onTab:(UISegmentedControl *)tabs {
    self.tab = tabs.selectedSegmentIndex;
    // ordem de self.cards: arquivos, ajustes, expansões, backups, créditos, licenças, tamanho, controles, assinatura
    const NSInteger page[] = {0, 2, 1, 3, 5, 5, 4, 2, 0};
    for (NSUInteger i = 0; i < self.cards.count && i < 9; i++) {
        self.cards[i].hidden = (page[i] != self.tab);
    }
}

- (NSInteger)currentLangIndex {
    NSString *base = s2_sims_base_dir();
    NSString *userdata = s2_active_userdata_dir(base, nil) ?: [base stringByAppendingPathComponent:@"userdata"];
    NSString *langFile = [userdata stringByAppendingPathComponent:@"language.txt"];
    NSString *saved = [NSString stringWithContentsOfFile:langFile encoding:NSUTF8StringEncoding error:nil];
    saved = [[saved stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    NSInteger idx = [self.langCodes indexOfObject:saved];
    return idx == NSNotFound ? 0 : idx;
}

- (void)onLangChanged {
    NSString *code = self.langCodes[self.langControl.selectedSegmentIndex];
    NSError *profileError = nil;
    NSString *userdata = s2_active_userdata_dir(s2_sims_base_dir(), &profileError);
    if (!userdata) {
        [self showAlert:L(@"Perfil de saves indisponível", @"Save profile unavailable", @"Perfil de partidas no disponible")
                message:profileError.localizedDescription];
        return;
    }
    NSError *writeError = nil;
    NSString *langFile = [userdata stringByAppendingPathComponent:@"language.txt"];
    if (![code writeToFile:langFile atomically:YES encoding:NSUTF8StringEncoding error:&writeError]) {
        [self showAlert:L(@"Erro ao salvar idioma", @"Could not save language", @"No se pudo guardar el idioma")
                message:writeError.localizedDescription];
        return;
    }
    setenv("S2_STEAM_LANGUAGE", code.UTF8String, 1);
    [self reloadUI];
}

- (void)onPerfChanged {
    NSString *flag = [s2_sims_base_dir() stringByAppendingPathComponent:@"perf_enable"];
    if (self.perfSwitch.on) [@"" writeToFile:flag atomically:YES encoding:NSUTF8StringEncoding error:nil];
    else [[NSFileManager defaultManager] removeItemAtPath:flag error:nil];
}

- (void)onFPSHudChanged {
    NSString *flag = [s2_sims_base_dir() stringByAppendingPathComponent:@"fps_hud_enable"];
    if (self.fpsHudSwitch.on) [@"" writeToFile:flag atomically:YES encoding:NSUTF8StringEncoding error:nil];
    else [[NSFileManager defaultManager] removeItemAtPath:flag error:nil];
}

- (void)onResolutionChanged {
    [[NSUserDefaults standardUserDefaults] setInteger:self.resolutionControl.selectedSegmentIndex
                                               forKey:@"S2RenderResolutionIndex"];
}

- (void)onClearCacheTapped {
    NSString *base = s2_sims_base_dir();
    NSString *shaders = s2_shader_cache_dir();
    NSString *bootLog = [base stringByAppendingPathComponent:@"boot.log"];
    NSString *perfLog = [base stringByAppendingPathComponent:@"perf.log"];
    unsigned long long bytes = s2_dir_size(shaders) + s2_dir_size(bootLog) + s2_dir_size(perfLog);
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:L(@"Limpar cache", @"Clear cache", @"Limpiar caché")
        message:[NSString stringWithFormat:L(@"Isso apaga o cache de shaders e os logs (%@). Seus saves e arquivos do jogo não são afetados.",
                                             @"This deletes shader cache and logs (%@). Your saves and game files are safe.",
                                             @"Esto borra el caché de shaders y los logs (%@). Tus partidas no se borran."), s2_fmt_bytes(bytes)]
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:L(@"Cancelar", @"Cancel", @"Cancelar") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:L(@"Limpar", @"Clear", @"Limpiar") style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull a) {
        (void)a;
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm removeItemAtPath:shaders error:nil];
        [fm removeItemAtPath:bootLog error:nil];
        [fm removeItemAtPath:perfLog error:nil];
        [fm createDirectoryAtPath:shaders withIntermediateDirectories:YES attributes:nil error:nil];
        [self reloadUI];
        [self showAlert:L(@"Cache limpo", @"Cache cleared", @"Caché limpio")
                message:[NSString stringWithFormat:L(@"Espaço liberado: %@", @"Freed: %@", @"Espacio liberado: %@"), s2_fmt_bytes(bytes)]];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)onPackToggled:(UISwitch *)sw {
    NSString *code = sw.accessibilityIdentifier;
    if (!code) return;
    if (sw.on) [self.disabledPacks removeObject:code];
    else [self.disabledPacks addObject:code];
    [self saveDisabledPacks];
}

- (void)onDeletePackTapped:(UIButton *)sender {
    NSString *code = sender.accessibilityIdentifier;
    NSString *dir = code ? s2_pack_loose_dir(code) : nil;
    if (!dir) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:L(@"Excluir %@", @"Delete %@", @"Eliminar %@"), code]
        message:[NSString stringWithFormat:L(@"Remover a pasta %@ (%@)? Isso não pode ser desfeito.",
                                             @"Delete folder %@ (%@)? This cannot be undone.",
                                             @"¿Eliminar la carpeta %@ (%@)? Esta acción no se puede deshacer."), code, s2_fmt_bytes(s2_dir_size(dir))]
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:L(@"Cancelar", @"Cancel", @"Cancelar") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:L(@"Excluir", @"Delete", @"Eliminar") style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull a) {
        (void)a;
        [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
        [self.disabledPacks removeObject:code];
        [self saveDisabledPacks];
        [self reloadUI];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)onShowGuide {
    NSString *msg = [NSString stringWithFormat:
        L(@"1) Versão compatível:\n%@\n\n2) O que importar:\nUm único ZIP com as pastas do jogo: Base, EP1..EP9 e SP1..SP8 (a mesma estrutura da Legacy Collection). O ZIP pode ter uma pasta externa; o launcher encontra o jogo dentro dela. Se o ZIP já trouxer EP9/TSBin/Sims2EP9.exe e ijl15.dll, eles são instalados automaticamente.\n\n3) Como importar:\nToque em \"Importar arquivos do jogo (ZIP)\" na aba Início e escolha o arquivo. O launcher confere a estrutura (base + EP9), cria o game.zip e o game.zmi e mostra o progresso.\n\n4) Se faltar o executável:\nImporte Sims2EP9.exe e ijl15.dll na mesma seleção; eles vão para Sims2/runtime.\n\n5) Expansões:\nOs packs dentro do ZIP já ficam ativos. A aba Expansões serve para instalar packs soltos depois.\n\n6) Espaço livre:\nO launcher avisa antes de descompactar; mantenha livre o tamanho dos arquivos comprimidos dentro do ZIP.\n\n7) Conferir depois:\nUse \"Verificar arquivos\".",
          @"1) Compatible version:\n%@\n\n2) What to import:\nA single ZIP with the game folders: Base, EP1..EP9 and SP1..SP8 (the Legacy Collection layout). The ZIP may sit inside a wrapper folder; the launcher finds the game inside it. If the ZIP also carries EP9/TSBin/Sims2EP9.exe and ijl15.dll they are installed automatically.\n\n3) How to import:\nTap \"Import game files (ZIP)\" on Home and pick the file. The launcher checks the layout (base + EP9), creates game.zip and game.zmi and shows progress.\n\n4) Missing executable:\nImport Sims2EP9.exe and ijl15.dll in the same selection; they land in Sims2/runtime.\n\n5) Expansions:\nPacks inside the ZIP are active right away. The Expansions tab installs loose packs later.\n\n6) Free space:\nThe launcher warns before unpacking; keep free the size of the compressed files inside the ZIP.\n\n7) Checking later:\nUse \"Check files\".",
          @"1) Versión compatible:\n%@\n\n2) Qué importar:\nUn único ZIP con las carpetas del juego: Base, EP1..EP9 y SP1..SP8 (la estructura de Legacy Collection). El ZIP puede estar dentro de una carpeta externa. Si el ZIP trae EP9/TSBin/Sims2EP9.exe e ijl15.dll se instalan solos.\n\n3) Cómo importar:\nToca \"Importar archivos del juego (ZIP)\" en Inicio y elige el archivo. El launcher comprueba la estructura (base + EP9), crea game.zip y game.zmi y muestra el progreso.\n\n4) Si falta el ejecutable:\nImporta Sims2EP9.exe e ijl15.dll en la misma selección; van a Sims2/runtime.\n\n5) Expansiones:\nLos packs del ZIP quedan activos. La pestaña Expansiones instala packs sueltos después.\n\n6) Espacio libre:\nEl launcher avisa antes de descomprimir.\n\n7) Comprobar después:\nUsa \"Verificar archivos\"."),
        S2_REQUIRED_VERSION];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:L(@"Guia de primeiro uso", @"First-time guide", @"Guía de primer uso")
        message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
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
    NSString *baseDir = s2_sims_base_dir();
    NSString *zmiPath = [baseDir stringByAppendingPathComponent:@"game.zmi"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:zmiPath])
        zmiPath = [[baseDir stringByAppendingPathComponent:@"game"] stringByAppendingPathComponent:@"game.zmi"];
    NSArray<NSString *> *installedPacks = [[NSFileManager defaultManager] fileExistsAtPath:zmiPath]
        ? s2_zmi_pack_codes(zmiPath) : @[];
    [lines addObject:@""];
    [lines addObject:[NSString stringWithFormat:L(@"Packs no índice: %@", @"Packs in the index: %@", @"Packs en el índice: %@"),
                    installedPacks.count ? [installedPacks componentsJoinedByString:@", "] : L(@"nenhum", @"none", @"ninguno")]];
    self.filesListLabel.text = [lines componentsJoinedByString:@"\n"];

    if (ready) {
        self.playButton.alpha = 1.0;
        self.playButton.backgroundColor = [UIColor colorWithRed:0.13 green:0.65 blue:0.35 alpha:1.0];
        self.statusBanner.text = L(@"Tudo pronto para jogar!", @"Ready to play!", @"¡Listo para jugar!");
        self.statusBanner.textColor = [UIColor colorWithRed:0.42 green:0.90 blue:0.58 alpha:1.0];
    } else {
        self.playButton.alpha = 0.65;
        self.playButton.backgroundColor = [UIColor colorWithRed:0.45 green:0.48 blue:0.55 alpha:1.0];
        self.statusBanner.text = L(@"Faltam arquivos do jogo. Importe acima ou veja o Guia de primeiro uso.", @"Game files are missing. Import above or check the First-time guide.", @"Faltan archivos. Impórtalos o abre la Guía.");
        self.statusBanner.textColor = [UIColor colorWithRed:1.0 green:0.78 blue:0.35 alpha:1.0];
    }
}

/* Uma frase por codigo de erro: o relatorio mostra o motivo, nao o texto cru do host. */
static NSString *s2_import_short_error(int rc) {
    switch (rc) {
        case S2_IMPORT_ERR_NO_BASE:
            return L(@"o índice não tem a pasta Base. Se o jogo abre, siga; se faltar conteúdo, reimporte o ZIP.",
                     @"the index has no Base folder. If the game opens, go ahead; if content is missing, import the ZIP again.",
                     @"el índice no tiene la carpeta Base. Si el juego abre, sigue; si falta contenido, importa el ZIP otra vez.");
        case S2_IMPORT_ERR_NO_EP9:
            return L(@"falta EP9/TSBin — a pasta do executável não entrou no ZIP.",
                     @"EP9/TSBin is missing — the executable folder was not in the ZIP.",
                     @"falta EP9/TSBin — la carpeta del ejecutable no estaba en el ZIP.");
        case S2_IMPORT_ERR_NOT_ZIP:
            return L(@"o arquivo não é um ZIP válido.",
                     @"the file is not a valid ZIP.",
                     @"el archivo no es un ZIP válido.");
        case S2_IMPORT_ERR_EMPTY:
            return L(@"o ZIP está vazio.",
                     @"the ZIP is empty.",
                     @"el ZIP está vacío.");
        case S2_IMPORT_ERR_CRC:
            return L(@"o ZIP está corrompido (CRC). Baixe de novo.",
                     @"the ZIP is damaged (CRC). Download it again.",
                     @"el ZIP está dañado (CRC). Descárgalo otra vez.");
        case S2_IMPORT_ERR_NO_SPACE:
            return L(@"não há espaço livre para descompactar.",
                     @"not enough free space to unpack.",
                     @"no hay espacio libre para descomprimir.");
        case S2_IMPORT_ERR_ENCRYPTED:
        case S2_IMPORT_ERR_METHOD:
            return L(@"o ZIP usa uma compressão não suportada.",
                     @"the ZIP uses an unsupported compression.",
                     @"el ZIP usa una compresión no soportada.");
        case S2_IMPORT_ERR_ZIP64:
        case S2_IMPORT_ERR_MULTIDISK:
            return L(@"o ZIP é ZIP64 ou está dividido em partes — refaça em um arquivo só.",
                     @"the ZIP is ZIP64 or split — rebuild it as a single file.",
                     @"el ZIP es ZIP64 o está dividido — rehazlo en un solo archivo.");
        default:
            return L(@"não consegui ler o game.zip.",
                     @"could not read game.zip.",
                     @"no pude leer game.zip.");
    }
}

- (NSString *)filesReportText {
    NSDictionary<NSString *, NSNumber *> *st = nil;
    BOOL ready = s2_required_files_ready(&st);
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *baseDir = s2_sims_base_dir();

    NSMutableArray<NSString *> *present = [NSMutableArray array];
    NSMutableArray<NSString *> *missing = [NSMutableArray array];
    for (NSString *name in @[@"game.zip", @"game.zmi", @"Sims2EP9.exe", @"ijl15.dll"]) {
        BOOL ok = st[name].boolValue;
        NSString *path = nil;
        if (![name hasSuffix:@".exe"] && ![name hasSuffix:@".dll"]) {
            path = [baseDir stringByAppendingPathComponent:name];
            if (![fm fileExistsAtPath:path])
                path = [[baseDir stringByAppendingPathComponent:@"game"] stringByAppendingPathComponent:name];
        } else {
            path = [[baseDir stringByAppendingPathComponent:@"runtime"] stringByAppendingPathComponent:name];
        }
        if (ok && [fm fileExistsAtPath:path])
            [present addObject:[NSString stringWithFormat:@"%@ %@", name, s2_fmt_bytes(s2_dir_size(path))]];
        else
            [missing addObject:name];
    }

    NSString *zipPath = [baseDir stringByAppendingPathComponent:@"game.zip"];
    NSString *zmiPath = [baseDir stringByAppendingPathComponent:@"game.zmi"];
    if (![fm fileExistsAtPath:zipPath] || ![fm fileExistsAtPath:zmiPath]) {
        zipPath = [[baseDir stringByAppendingPathComponent:@"game"] stringByAppendingPathComponent:@"game.zip"];
        zmiPath = [[baseDir stringByAppendingPathComponent:@"game"] stringByAppendingPathComponent:@"game.zmi"];
    }
    NSArray<NSString *> *indexPacks = [fm fileExistsAtPath:zmiPath] ? s2_zmi_pack_codes(zmiPath) : @[];
    NSMutableArray<NSString *> *loose = [NSMutableArray array];
    for (NSString *code in @[@"EP1",@"EP2",@"EP3",@"EP4",@"EP5",@"EP6",@"EP7",@"EP8",@"SP1",@"SP2",@"SP4",@"SP5",@"SP6",@"SP7",@"SP8"])
        if (s2_pack_loose_dir(code)) [loose addObject:code];

    int rc = S2_IMPORT_OK;
    BOOL verified = NO;
    if ([fm fileExistsAtPath:zipPath] && [fm fileExistsAtPath:zmiPath]) {
        char err[512] = {0};
        s2_import_plan plan;
        rc = s2_import_verify(zipPath.fileSystemRepresentation, zmiPath.fileSystemRepresentation, &plan, err, sizeof err);
        verified = YES;
        s2_import_free(&plan);
    }

    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    if (!ready) {
        [lines addObject:[NSString stringWithFormat:L(@"✗ Faltam arquivos: %@", @"✗ Missing files: %@", @"✗ Faltan archivos: %@"),
                          [missing componentsJoinedByString:@", "]]];
    } else if (verified && rc != S2_IMPORT_OK) {
        [lines addObject:[NSString stringWithFormat:@"⚠ %@", s2_import_short_error(rc)]];
    } else {
        [lines addObject:L(@"✓ Pronto para jogar.", @"✓ Ready to play.", @"✓ Listo para jugar.")];
    }
    if (present.count) {
        [lines addObject:@""];
        [lines addObject:[present componentsJoinedByString:@" · "]];
    }
    [lines addObject:[NSString stringWithFormat:L(@"Packs: %@ no índice, %@ em pasta solta",
                                                @"Packs: %@ in the index, %@ as loose folders",
                                                @"Packs: %@ en el índice, %@ en carpeta suelta"),
                      indexPacks.count ? [indexPacks componentsJoinedByString:@","] : L(@"nenhum", @"none", @"ninguno"),
                      loose.count ? [loose componentsJoinedByString:@","] : L(@"nenhum", @"none", @"ninguno")]];
    [lines addObject:[NSString stringWithFormat:L(@"Livre: %@", @"Free: %@", @"Libre: %@"), s2_fmt_bytes(s2_free_disk_bytes())]];
    return [lines componentsJoinedByString:@"\n"];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self checkForUpdatesUserInitiated:NO];
}

- (void)checkForUpdatesUserInitiated:(BOOL)manual {
    if (self.updateCheckInFlight) return;
    if (!manual) {
        NSDate *snooze = [[NSUserDefaults standardUserDefaults] objectForKey:@"S2UpdateSnoozeUntil"];
        if (snooze && [snooze timeIntervalSinceNow] > 0) return;
        NSDate *last = [[NSUserDefaults standardUserDefaults] objectForKey:@"S2UpdateLastCheck"];
        if (last && -[last timeIntervalSinceNow] < 900) return;
    }
    self.updateCheckInFlight = YES;
    [[NSUserDefaults standardUserDefaults] setObject:[NSDate date] forKey:@"S2UpdateLastCheck"];

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:[NSString stringWithFormat:
            @"https://api.github.com/repos/%@/releases/latest", S2_CODEBYEL_REPO]]];
    request.timeoutInterval = 15;
    [request setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [request setValue:@"PlumbobRev-iOS" forHTTPHeaderField:@"User-Agent"];

    __weak Sims2LauncherViewController *weakSelf = self;
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        (void)response; (void)error;
        NSDictionary *release = nil;
        if (data.length) {
            id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([parsed isKindOfClass:[NSDictionary class]]) release = parsed;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            Sims2LauncherViewController *self_ = weakSelf;
            if (!self_) return;
            self_.updateCheckInFlight = NO;
            NSString *tag = [release[@"tag_name"] isKindOfClass:[NSString class]] ? release[@"tag_name"] : nil;
            NSString *page = [release[@"html_url"] isKindOfClass:[NSString class]] ? release[@"html_url"] : nil;
            NSString *current = S2CurrentVersion();
            BOOL newer = tag.length > 0 && page.length > 0 && S2VersionIsNewer(tag, current);
            if (newer) {
                NSString *skipped = [[NSUserDefaults standardUserDefaults] stringForKey:@"S2SkippedUpdateTag"];
                if (manual || ![skipped isEqualToString:tag])
                    [self_ presentUpdateNoticeWithTag:tag page:page current:current preview:NO];
                return;
            }
            if (!manual) return;
            if (!release) {
                [self_ showAlert:L(@"Não foi possível verificar", @"Could not check", @"No se pudo verificar")
                         message:L(@"Sem conexão com o GitHub. Tente de novo mais tarde.",
                                   @"No connection to GitHub. Try again later.",
                                   @"Sin conexión con GitHub. Inténtalo más tarde.")];
            } else {
                [self_ showAlert:L(@"Você está atualizado", @"You are up to date", @"Estás actualizado")
                         message:[NSString stringWithFormat:
                                  L(@"A versão mais recente publicada é %@ e você já está nela.",
                                    @"The latest published version is %@ and you are already on it.",
                                    @"La versión más reciente publicada es %@ y ya la tienes."), tag ?: @"-"]];
            }
        });
    }];
    [task resume];
}

- (void)presentUpdateNoticeWithTag:(NSString *)tag
                              page:(NSString *)page
                           current:(NSString *)current
                           preview:(BOOL)preview {
    if (self.presentedViewController) return;
    if (!preview) [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"S2UpdateSnoozeUntil"];
    S2UpdateNoticeController *notice = [[S2UpdateNoticeController alloc] init];
    notice.latestTag = tag;
    notice.currentVersion = current;
    notice.modalPresentationStyle = UIModalPresentationOverFullScreen;
    notice.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    notice.onClose = ^(BOOL openPage, BOOL skip) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        if (!preview) {
            if (skip && tag.length) {
                [defaults setObject:tag forKey:@"S2SkippedUpdateTag"];
                [defaults removeObjectForKey:@"S2UpdateSnoozeUntil"];
            } else if (!openPage) {
                /* "Not now": volta a avisar uma hora depois. */
                [defaults setObject:[NSDate dateWithTimeIntervalSinceNow:3600] forKey:@"S2UpdateSnoozeUntil"];
            }
        }
        if (openPage && page.length)
            [[UIApplication sharedApplication] openURL:[NSURL URLWithString:page] options:@{} completionHandler:nil];
    };
    [self presentViewController:notice animated:YES completion:nil];
}

- (void)onCheckUpdatesTapped {
    [self checkForUpdatesUserInitiated:YES];
}

- (void)onVersionLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    NSString *current = S2CurrentVersion();
    [self presentUpdateNoticeWithTag:S2PreviewVersion(current)
                                page:[NSString stringWithFormat:@"https://github.com/%@/releases", S2_CODEBYEL_REPO]
                             current:current
                             preview:YES];
}

- (void)updateUiScaleLabel {
    NSInteger value = [[NSUserDefaults standardUserDefaults] integerForKey:@"S2UIScalePercent"];
    if (value < 100 || value > 300) value = S2DefaultUiScale();
    self.uiScaleLabel.text = [NSString stringWithFormat:
        L(@"Tamanho da interface do jogo: %ld%% (aplica ao iniciar)",
          @"Game interface size: %ld%% (applies next game launch)",
          @"Tamaño de la interfaz del juego: %ld%% (se aplica al iniciar)"), (long)value];
}

- (void)onUiScaleChanged:(UISlider *)slider {
    NSInteger value = (NSInteger)((slider.value / 25.0f) + 0.5f) * 25;
    if (value < 100) value = 100;
    if (value > 300) value = 300;
    slider.value = (float)value;
    [[NSUserDefaults standardUserDefaults] setInteger:value forKey:@"S2UIScalePercent"];
    [self updateUiScaleLabel];
}

- (void)onUiScaleResetTapped {
    NSInteger value = S2DefaultUiScale();
    [[NSUserDefaults standardUserDefaults] setInteger:value forKey:@"S2UIScalePercent"];
    self.uiScaleSlider.value = (float)value;
    [self updateUiScaleLabel];
}

- (void)onRecheckFiles {
    [self refreshStatus];
    [self showAlert:L(@"Verificação de arquivos", @"File check", @"Verificación de archivos")
            message:[self filesReportText]];
}

- (void)showAlert:(NSString *)title message:(NSString *)msg {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)onCreateSaveProfileTapped {
    UIAlertController *prompt = [UIAlertController alertControllerWithTitle:L(@"Novo perfil de saves", @"New save profile", @"Nuevo perfil de partidas")
                                                                     message:L(@"Escolha um nome. Depois você poderá começar vazio ou copiar os saves do perfil ativo.",
                                                                               @"Choose a name. You can then start empty or copy saves from the active profile.",
                                                                               @"Elige un nombre. Después puedes empezar vacío o copiar las partidas del perfil activo.")
                                                              preferredStyle:UIAlertControllerStyleAlert];
    [prompt addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = L(@"Nome do perfil", @"Profile name", @"Nombre del perfil");
        field.returnKeyType = UIReturnKeyDone;
        field.autocapitalizationType = UITextAutocapitalizationTypeWords;
    }];
    [prompt addAction:[UIAlertAction actionWithTitle:L(@"Cancelar", @"Cancel", @"Cancelar") style:UIAlertActionStyleCancel handler:nil]];
    [prompt addAction:[UIAlertAction actionWithTitle:L(@"Continuar", @"Continue", @"Continuar") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        (void)action;
        NSString *name = [[prompt.textFields.firstObject.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] copy];
        if (name.length == 0 || name.length > 40 || [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) {
            [self showAlert:L(@"Nome inválido", @"Invalid name", @"Nombre no válido")
                    message:L(@"Use um nome de 1 a 40 caracteres, sem quebras de linha.", @"Use a name from 1 to 40 characters, without line breaks.", @"Usa un nombre de 1 a 40 caracteres, sin saltos de línea.")];
            return;
        }

        NSError *error = nil;
        NSDictionary *index = s2_load_save_profile_index(s2_sims_base_dir(), &error);
        if (!index) {
            [self showAlert:L(@"Erro nos perfis", @"Profile error", @"Error de perfiles") message:error.localizedDescription];
            return;
        }
        for (NSDictionary *profile in index[@"profiles"]) {
            if ([profile[@"name"] caseInsensitiveCompare:name] == NSOrderedSame) {
                [self showAlert:L(@"Nome já usado", @"Name already used", @"Nombre ya utilizado")
                        message:L(@"Escolha um nome diferente para cada perfil.", @"Choose a different name for each profile.", @"Elige un nombre diferente para cada perfil.")];
                return;
            }
        }

        UIAlertController *mode = [UIAlertController alertControllerWithTitle:name
                                                                       message:L(@"Como deseja iniciar este perfil?",
                                                                                 @"How would you like to start this profile?",
                                                                                 @"¿Cómo quieres iniciar este perfil?")
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [mode addAction:[UIAlertAction actionWithTitle:L(@"Começar vazio", @"Start empty", @"Empezar vacío") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            (void)a;
            [self createSaveProfileNamed:name copyActiveSaves:NO];
        }]];
        [mode addAction:[UIAlertAction actionWithTitle:L(@"Copiar saves atuais", @"Copy current saves", @"Copiar partidas actuales") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            (void)a;
            [self createSaveProfileNamed:name copyActiveSaves:YES];
        }]];
        [mode addAction:[UIAlertAction actionWithTitle:L(@"Cancelar", @"Cancel", @"Cancelar") style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:mode animated:YES completion:nil];
    }]];
    [self presentViewController:prompt animated:YES completion:nil];
}

- (void)createSaveProfileNamed:(NSString *)name copyActiveSaves:(BOOL)copyActiveSaves {
    NSString *base = s2_sims_base_dir();
    NSError *indexError = nil;
    NSDictionary *index = s2_load_save_profile_index(base, &indexError);
    if (!index) {
        [self showAlert:L(@"Erro nos perfis", @"Profile error", @"Error de perfiles") message:indexError.localizedDescription];
        return;
    }
    for (NSDictionary *profile in index[@"profiles"]) {
        if ([profile[@"name"] caseInsensitiveCompare:name] == NSOrderedSame) {
            [self showAlert:L(@"Nome já usado", @"Name already used", @"Nombre ya utilizado")
                    message:L(@"Escolha um nome diferente para cada perfil.", @"Choose a different name for each profile.", @"Elige un nombre diferente para cada perfil.")];
            return;
        }
    }

    NSError *activeError = nil;
    NSString *sourceData = copyActiveSaves ? s2_active_userdata_dir(base, &activeError) : nil;
    if (copyActiveSaves && !sourceData) {
        [self showAlert:L(@"Perfil ativo indisponível", @"Active profile unavailable", @"Perfil activo no disponible") message:activeError.localizedDescription];
        return;
    }
    if (copyActiveSaves) {
        BOOL isDirectory = NO;
        if (![[NSFileManager defaultManager] fileExistsAtPath:sourceData isDirectory:&isDirectory] || !isDirectory) {
            [self showAlert:L(@"Saves indisponíveis", @"Saves unavailable", @"Partidas no disponibles")
                    message:L(@"Não foi possível localizar a pasta de dados do perfil ativo.", @"Could not find the active profile's data folder.", @"No se encontró la carpeta de datos del perfil activo.")];
            return;
        }
    }
    unsigned long long dataSize = copyActiveSaves ? s2_dir_size(sourceData) : 0;
    if (copyActiveSaves && s2_free_disk_bytes() < dataSize + (64ULL * 1024 * 1024)) {
        [self showAlert:L(@"Espaço insuficiente", @"Not enough space", @"Sin espacio")
                message:[NSString stringWithFormat:L(@"São necessários cerca de %@ livres (disponível: %@).",
                                                     @"About %@ of free space is required (available: %@).",
                                                     @"Se necesitan unos %@ libres (disponibles: %@)."),
                         s2_fmt_bytes(dataSize + 64ULL * 1024 * 1024), s2_fmt_bytes(s2_free_disk_bytes())]];
        return;
    }

    NSString *identifier = NSUUID.UUID.UUIDString.lowercaseString;
    NSString *profilesDir = [base stringByAppendingPathComponent:S2SaveProfilesDirectory];
    NSString *stagingDir = [profilesDir stringByAppendingPathComponent:[NSString stringWithFormat:@".creating-%@", identifier]];
    NSString *profileDir = [profilesDir stringByAppendingPathComponent:identifier];
    [self showProgress:L(@"Criando perfil…", @"Creating profile…", @"Creando perfil…")
                detail:copyActiveSaves ? L(@"Copiando os saves atuais…", @"Copying current saves…", @"Copiando partidas actuales…")
                                      : L(@"Preparando perfil vazio…", @"Preparing empty profile…", @"Preparando perfil vacío…")];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSError *operationError = nil;
        NSString *cleanupPath = nil;
        BOOL movedToFinal = NO;
        BOOL success = [fm createDirectoryAtPath:profilesDir withIntermediateDirectories:YES attributes:nil error:&operationError] &&
                       [fm createDirectoryAtPath:stagingDir withIntermediateDirectories:YES attributes:nil error:&operationError];
        NSString *stagedData = [stagingDir stringByAppendingPathComponent:@"userdata"];
        if (success) {
            if (copyActiveSaves) {
                success = [fm copyItemAtPath:sourceData toPath:stagedData error:&operationError];
            } else {
                success = [fm createDirectoryAtPath:stagedData withIntermediateDirectories:YES attributes:nil error:&operationError];
            }
        }
        if (success) {
            movedToFinal = [fm moveItemAtPath:stagingDir toPath:profileDir error:&operationError];
            success = movedToFinal;
        }

        if (success) {
            NSMutableDictionary *updated = [index mutableCopy];
            NSMutableArray *profiles = [index[@"profiles"] mutableCopy];
            [profiles addObject:@{@"id": identifier, @"name": name}];
            updated[@"profiles"] = profiles;
            updated[@"activeProfileID"] = identifier;
            success = s2_write_save_profile_index(base, updated, &operationError);
        }
        if (!success) {
            NSError *cleanupError = nil;
            if ([fm fileExistsAtPath:stagingDir] && ![fm removeItemAtPath:stagingDir error:&cleanupError]) {
                operationError = cleanupError;
                cleanupPath = stagingDir;
            }
            cleanupError = nil;
            if (movedToFinal && [fm fileExistsAtPath:profileDir] && ![fm removeItemAtPath:profileDir error:&cleanupError]) {
                operationError = cleanupError;
                cleanupPath = profileDir;
            }
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            [self hideProgress];
            [self reloadUI];
            if (success) {
                [self showAlert:L(@"Perfil criado", @"Profile created", @"Perfil creado")
                        message:[NSString stringWithFormat:L(@"“%@” está ativo e será usado na próxima inicialização do jogo.",
                                                             @"“%@” is active and will be used the next time you launch the game.",
                                                             @"“%@” está activo y se usará al iniciar el juego."), name]];
            } else {
                [self showAlert:L(@"Não foi possível criar o perfil", @"Could not create profile", @"No se pudo crear el perfil")
                        message:cleanupPath
                            ? [NSString stringWithFormat:L(@"%@ Os arquivos temporários foram mantidos em %@.",
                                                           @"%@ Temporary profile files were kept at %@.",
                                                           @"%@ Los archivos temporales se conservaron en %@."),
                               operationError.localizedDescription ?: @"", cleanupPath]
                            : operationError.localizedDescription ?: L(@"A operação falhou sem concluir. Os saves atuais foram preservados.",
                                                                        @"The operation did not complete. Current saves were preserved.",
                                                                        @"La operación no se completó. Las partidas actuales se conservaron.")];
            }
        });
    });
}

- (void)onSelectSaveProfile:(UIButton *)sender {
    NSString *identifier = sender.accessibilityIdentifier;
    if (!identifier.length) return;
    NSString *base = s2_sims_base_dir();
    NSError *error = nil;
    NSDictionary *index = s2_load_save_profile_index(base, &error);
    if (!index) {
        [self showAlert:L(@"Erro nos perfis", @"Profile error", @"Error de perfiles") message:error.localizedDescription];
        return;
    }
    BOOL found = NO;
    for (NSDictionary *profile in index[@"profiles"]) {
        if ([profile[@"id"] isEqualToString:identifier]) {
            found = YES;
            break;
        }
    }
    if (!found) {
        [self showAlert:L(@"Perfil indisponível", @"Profile unavailable", @"Perfil no disponible")
                message:L(@"Esse perfil não existe mais.", @"This profile no longer exists.", @"Este perfil ya no existe.")];
        return;
    }
    NSString *profileDir = s2_save_profile_directory(base, identifier);
    if (![identifier isEqualToString:S2DefaultSaveProfileID]) {
        BOOL isDirectory = NO;
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *dataDir = [profileDir stringByAppendingPathComponent:@"userdata"];
        if (![fm fileExistsAtPath:profileDir isDirectory:&isDirectory] || !isDirectory ||
            ![fm fileExistsAtPath:dataDir isDirectory:&isDirectory] || !isDirectory) {
            [self showAlert:L(@"Perfil indisponível", @"Profile unavailable", @"Perfil no disponible")
                    message:L(@"A pasta de dados deste perfil não foi encontrada; ele não foi selecionado.", @"This profile's data folder is missing; it was not selected.", @"No se encontró la carpeta de datos de este perfil; no se seleccionó.")];
            return;
        }
    }

    NSMutableDictionary *updated = [index mutableCopy];
    updated[@"activeProfileID"] = identifier;
    if (!s2_write_save_profile_index(base, updated, &error)) {
        [self showAlert:L(@"Erro ao selecionar perfil", @"Could not select profile", @"No se pudo seleccionar el perfil")
                message:error.localizedDescription ?: L(@"Não foi possível salvar a seleção.", @"Could not save the selection.", @"No se pudo guardar la selección.")];
        return;
    }
    [self reloadUI];
}

- (void)onPlayTapped {
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleHeavy] impactOccurred];
    if (!s2_required_files_ready(nil)) {
        [self showAlert:L(@"Arquivos ausentes", @"Missing files", @"Faltan archivos")
                message:L(@"Importe game.zip, game.zmi, Sims2EP9.exe e ijl15.dll antes de iniciar para evitar que o app feche.", @"Import game.zip, game.zmi, Sims2EP9.exe and ijl15.dll first.", @"Importa game.zip, game.zmi, Sims2EP9.exe e ijl15.dll primero.")];
        return;
    }
    NSError *profileError = nil;
    if (!s2_active_userdata_dir(s2_sims_base_dir(), &profileError)) {
        [self showAlert:L(@"Perfil de saves indisponível", @"Save profile unavailable", @"Perfil de partidas no disponible")
                message:profileError.localizedDescription ?: L(@"Selecione um perfil válido antes de jogar.", @"Select a valid profile before playing.", @"Selecciona un perfil válido antes de jugar.")];
        return;
    }
    [self stopLauncherBGM];
    if (self.onPlay) self.onPlay();
}

- (void)presentPickerForMode:(S2PickerMode)mode multiple:(BOOL)multiple {
    self.pickerMode = mode;
    NSArray *types = (mode == S2PickerModeGameFiles)
        ? @[@"public.item", @"public.data", @"public.zip-archive"]
        : @[@"public.zip-archive", @"public.item"];
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:types inMode:UIDocumentPickerModeImport];
    picker.delegate = self;
    picker.allowsMultipleSelection = multiple;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)onImportTapped { [self presentPickerForMode:S2PickerModeGameFiles multiple:YES]; }
- (void)onImportPackTapped { [self presentPickerForMode:S2PickerModePackZip multiple:YES]; }
- (void)onRestoreBackupPickerTapped { [self presentPickerForMode:S2PickerModeRestoreBackup multiple:NO]; }

- (void)installPacks:(NSArray<NSURL *> *)urls {
    [self showProgress:L(@"Extraindo expansão…", @"Extracting expansion…", @"Extrayendo expansión…")
                detail:L(@"Preparando…", @"Preparing…", @"Preparando…")];
    NSMutableArray<NSNumber *> *scopedFlags = [NSMutableArray arrayWithCapacity:urls.count];
    for (NSURL *url in urls) [scopedFlags addObject:@([url startAccessingSecurityScopedResource])];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *workRoot = [s2_sims_base_dir() stringByAppendingPathComponent:[NSString stringWithFormat:@".pack-import-%@", NSUUID.UUID.UUIDString]];
        NSString *backupRoot = [workRoot stringByAppendingPathComponent:@"previous"];
        [fm createDirectoryAtPath:workRoot withIntermediateDirectories:YES attributes:nil error:nil];
        NSMutableDictionary<NSString *, NSString *> *stagedPacks = [NSMutableDictionary dictionary];
        NSInteger total = 0;
        BOOL bad = NO, noSpace = NO, incomplete = NO, duplicate = NO;
        S2PackStageResult stageResult = S2PackStageOK;
        NSString *weakDetail = nil;
        for (NSUInteger i = 0; i < urls.count; i++) {
            NSString *stage = [workRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"archive-%lu", (unsigned long)i]];
            [fm createDirectoryAtPath:stage withIntermediateDirectories:YES attributes:nil error:nil];
            NSString *code = nil, *detail = nil;
            NSInteger n = 0;
            NSString *fallbackCode = urls[i].lastPathComponent.stringByDeletingPathExtension.uppercaseString;
            S2PackStageResult staged = s2_stage_pack_archive(urls[i].path, stage, fallbackCode, &n, &code, &detail,
                ^(float frac, NSString *label) { [self updateProgress:frac detail:label]; });
            total += n;
            if (staged == S2PackStageNoSpace) { noSpace = YES; break; }
            if (staged == S2PackStageWeakContent) { weakDetail = detail; staged = S2PackStageOK; }
            if (staged != S2PackStageOK) { bad = YES; stageResult = staged; break; }
            if (stagedPacks[code]) { duplicate = YES; break; }
            stagedPacks[code] = [stage stringByAppendingPathComponent:code];
        }
        for (NSUInteger i = 0; i < urls.count; i++)
            if (scopedFlags[i].boolValue) [urls[i] stopAccessingSecurityScopedResource];

        NSMutableArray<NSDictionary *> *installed = [NSMutableArray array];
        BOOL installFailed = NO;
        if (!bad && !noSpace && !incomplete && !duplicate && stagedPacks.count > 0) {
            [fm createDirectoryAtPath:backupRoot withIntermediateDirectories:YES attributes:nil error:nil];
            NSString *gameRoot = [[s2_sims_base_dir() stringByAppendingPathComponent:@"game"] copy];
            NSArray<NSString *> *codes = [stagedPacks.allKeys sortedArrayUsingSelector:@selector(compare:)];
            for (NSString *code in codes) {
                NSString *target = [gameRoot stringByAppendingPathComponent:code];
                NSString *backup = [backupRoot stringByAppendingPathComponent:code];
                BOOL hadPrevious = [fm fileExistsAtPath:target];
                NSError *moveError = nil;
                if (hadPrevious && ![fm moveItemAtPath:target toPath:backup error:&moveError]) {
                    installFailed = YES;
                    break;
                }
                NSMutableDictionary *record = [@{
                    @"target": target,
                    @"backup": backup,
                    @"hadPrevious": @(hadPrevious),
                    @"installed": @NO,
                } mutableCopy];
                [installed addObject:record];
                moveError = nil;
                if (![fm moveItemAtPath:stagedPacks[code] toPath:target error:&moveError]) {
                    installFailed = YES;
                    break;
                }
                record[@"installed"] = @YES;
            }
        }
        BOOL recoveryNeeded = NO;
        if (installFailed) {
            for (NSDictionary *record in installed.reverseObjectEnumerator) {
                NSString *target = record[@"target"];
                NSString *backup = record[@"backup"];
                NSError *rollbackError = nil;
                if ([record[@"installed"] boolValue] && ![fm removeItemAtPath:target error:&rollbackError])
                    recoveryNeeded = YES;
                if ([record[@"hadPrevious"] boolValue] && [fm fileExistsAtPath:backup] &&
                    ![fm moveItemAtPath:backup toPath:target error:&rollbackError])
                    recoveryNeeded = YES;
            }
        } else if (!bad && !noSpace && !incomplete && !duplicate) {
            for (NSDictionary *record in installed)
                if ([record[@"hadPrevious"] boolValue]) [fm removeItemAtPath:record[@"backup"] error:nil];
        }
        if (!recoveryNeeded) [fm removeItemAtPath:workRoot error:nil];

        dispatch_async(dispatch_get_main_queue(), ^{
            [self hideProgress];
            [self reloadUI];
            NSString *msg;
            if (noSpace) msg = [NSString stringWithFormat:L(@"Espaço insuficiente! Livre: %@", @"Not enough storage! Free: %@", @"¡Espacio insuficiente! Libre: %@"), s2_fmt_bytes(s2_free_disk_bytes())];

            else if (duplicate) msg = L(@"O mesmo pack aparece em mais de um ZIP selecionado. Importe um arquivo por pack.", @"The same pack appears in multiple selected ZIPs. Import one archive per pack.", @"El mismo pack aparece en varios ZIP. Importa un archivo por pack.");
            else if (stageResult == S2PackStageNoPack) msg = L(@"Não achei a pasta da expansão no ZIP. A estrutura precisa ser EP7.zip → EP7 → TSData. (Também aceito TSData na raiz, desde que o arquivo se chame EP7.zip.)", @"Could not find the expansion folder in the ZIP. The structure must be EP7.zip → EP7 → TSData. (TSData at the root also works, as long as the file is named EP7.zip.)", @"No encontré la carpeta de la expansión en el ZIP. La estructura debe ser EP7.zip → EP7 → TSData. (También acepto TSData en la raíz, si el archivo se llama EP7.zip.)");
            else if (bad) msg = L(@"Falhou: ZIP inválido ou Zip64 não suportado.", @"Failed: invalid ZIP or unsupported Zip64.", @"Error: ZIP inválido o Zip64 no compatible.");
            else if (installFailed && recoveryNeeded) msg = [NSString stringWithFormat:L(@"Falha ao instalar e restaurar automaticamente. Os arquivos de recuperação foram mantidos em %@.", @"Installation and automatic rollback failed. Recovery files were kept at %@.", @"Falló la instalación y la restauración automática. Los archivos de recuperación se conservaron en %@."), workRoot];
            else if (installFailed) msg = L(@"Não foi possível instalar o pack. A instalação anterior foi restaurada.", @"Could not install the pack. The previous installation was restored.", @"No se pudo instalar el pack. Se restauró la instalación anterior.");
            else if (weakDetail.length > 0) msg = [NSString stringWithFormat:L(@"%ld arquivos extraídos e instalados. Aviso: não achei nenhum .package do jogo (DBPF) em %@. Se o pack não aparecer no jogo, refaça o ZIP com a pasta EPx completa (TSData dentro dela).", @"%ld files extracted and installed. Warning: no game .package (DBPF) found in %@. If the pack does not show up in the game, redo the ZIP with the whole EPx folder (TSData inside it).", @"%ld archivos extraídos e instalados. Aviso: no encontré ningún .package del juego (DBPF) en %@. Si el pack no aparece en el juego, rehaz el ZIP con la carpeta EPx completa (TSData dentro)."), (long)total, weakDetail];
            else msg = [NSString stringWithFormat:L(@"%ld arquivos extraídos; conteúdo validado e instalado.", @"%ld files extracted; content validated and installed.", @"%ld archivos extraídos; contenido validado e instalado."), (long)total];
            if (!bad && !noSpace && !duplicate && !installFailed)
                msg = [msg stringByAppendingFormat:@"\n\n%@",
                       L(@"Lembrete: packs novos só entram em partidas novas — crie um save/vizinhança novo para jogar com eles.",
                         @"Reminder: new packs only apply to new saves — create a new save/neighborhood to play with them.",
                         @"Recordatorio: los packs nuevos solo entran en partidas nuevas — crea una partida/vecindario nuevo para jugar con ellos.")];
            [self showAlert:L(@"Expansão", @"Expansion", @"Expansión") message:msg];
        });
    });
}

- (void)restoreBackupFromPath:(NSString *)zipPath scopedURL:(NSURL *)scopedURL {
    NSString *base = s2_sims_base_dir();
    NSError *profileError = nil;
    NSString *userdata = s2_active_userdata_dir(base, &profileError);
    if (!userdata) {
        [self showAlert:L(@"Perfil de saves indisponível", @"Save profile unavailable", @"Perfil de partidas no disponible")
                message:profileError.localizedDescription];
        return;
    }
    NSDictionary *profileIndex = s2_load_save_profile_index(base, nil);
    NSString *activeProfileName = s2_save_profile_name(profileIndex, profileIndex[@"activeProfileID"]);

    UIAlertController *ac = [UIAlertController alertControllerWithTitle:L(@"Restaurar backup", @"Restore backup", @"Restaurar copia")
        message:[NSString stringWithFormat:L(@"Isso substituirá os dados do perfil %@ pelo conteúdo deste .zip. Continuar?",
                                              @"This will replace profile %@'s data with this .zip. Continue?",
                                              @"Esto reemplazará los datos del perfil %@ con este .zip. ¿Continuar?"),
                 activeProfileName ?: @""]
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:L(@"Cancelar", @"Cancel", @"Cancelar") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:L(@"Restaurar", @"Restore", @"Restaurar") style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull a) {
        (void)a;
        [self showProgress:L(@"Restaurando saves…", @"Restoring saves…", @"Restaurando partidas…")
                    detail:L(@"Extraindo…", @"Extracting…", @"Extrayendo…")];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            BOOL scoped = scopedURL ? [scopedURL startAccessingSecurityScopedResource] : NO;
            NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"s2_restore_%@", NSUUID.UUID.UUIDString]];
            NSFileManager *fm = [NSFileManager defaultManager];
            NSError *operationError = nil;
            BOOL tempReady = [fm createDirectoryAtPath:tmp withIntermediateDirectories:YES attributes:nil error:&operationError];
            NSInteger n = tempReady ? s2_unzip_to_dir(zipPath, tmp, NO, ^(float frac, NSString *label) {
                [self updateProgress:frac detail:label];
            }) : -1;
            if (scoped) [scopedURL stopAccessingSecurityScopedResource];

            BOOL ok = (n > 0);
            NSString *recoveryPath = nil;
            NSString *cleanupWarning = nil;
            if (ok) {
                NSMutableArray<NSString *> *items = [NSMutableArray array];
                for (NSString *it in [fm contentsOfDirectoryAtPath:tmp error:nil]) {
                    if ([it isEqualToString:@"__MACOSX"] || [it isEqualToString:@".DS_Store"]) continue;
                    [items addObject:it];
                }
                NSString *src = tmp;
                if (items.count == 1) {
                    NSString *only = [tmp stringByAppendingPathComponent:items[0]];
                    BOOL isDir = NO;
                    if ([fm fileExistsAtPath:only isDirectory:&isDir] && isDir && [[items[0] lowercaseString] isEqualToString:@"userdata"]) {
                        src = only;
                    }
                }
                NSString *previousData = [userdata stringByAppendingFormat:@".restore-%@", NSUUID.UUID.UUIDString];
                BOOL movedOld = NO;
                if ([fm fileExistsAtPath:userdata]) {
                    movedOld = [fm moveItemAtPath:userdata toPath:previousData error:&operationError];
                    if (!movedOld) ok = NO;
                }
                if (ok) ok = [fm moveItemAtPath:src toPath:userdata error:&operationError];
                if (ok) {
                    if (movedOld && ![fm removeItemAtPath:previousData error:&operationError])
                        cleanupWarning = [NSString stringWithFormat:L(@"Os saves anteriores foram mantidos em %@.", @"Previous saves were kept at %@.", @"Las partidas anteriores se conservaron en %@."), previousData];
                } else if (movedOld) {
                    NSError *rollbackError = nil;
                    if (![fm moveItemAtPath:previousData toPath:userdata error:&rollbackError]) {
                        recoveryPath = previousData;
                        operationError = rollbackError;
                    }
                }
            }
            NSError *tempCleanupError = nil;
            if ([fm fileExistsAtPath:tmp] && ![fm removeItemAtPath:tmp error:&tempCleanupError] && ok)
                cleanupWarning = [NSString stringWithFormat:L(@"Saves restaurados, mas os arquivos temporários não puderam ser removidos: %@",
                                                              @"Saves restored, but temporary files could not be removed: %@",
                                                              @"Partidas restauradas, pero no se pudieron eliminar los archivos temporales: %@"),
                                  tmp];

            dispatch_async(dispatch_get_main_queue(), ^{
                [self hideProgress];
                [self reloadUI];
                if (n == -2) [self showAlert:L(@"Espaço insuficiente", @"Not enough space", @"Sin espacio")
                                     message:[NSString stringWithFormat:L(@"Livre agora: %@", @"Free now: %@", @"Libre: %@"), s2_fmt_bytes(s2_free_disk_bytes())]];
                else if (ok) [self showAlert:L(@"Backup restaurado", @"Backup restored", @"Copia restaurada")
                                     message:cleanupWarning ?: [NSString stringWithFormat:L(@"%ld arquivos restaurados no perfil selecionado.", @"%ld files restored to the selected profile.", @"%ld archivos restaurados en el perfil seleccionado."), (long)n]];
                else if (recoveryPath) [self showAlert:L(@"Falha ao restaurar", @"Restore failed", @"Error al restaurar")
                                               message:[NSString stringWithFormat:L(@"Não foi possível restaurar nem devolver os saves anteriores. Eles foram mantidos em %@. Erro: %@",
                                                                                   @"The restore failed and previous saves could not be put back. They were kept at %@. Error: %@",
                                                                                   @"La restauración falló y no se pudieron devolver las partidas anteriores. Se conservaron en %@. Error: %@"),
                                                        recoveryPath, operationError.localizedDescription ?: @""]];
                else [self showAlert:L(@"Erro", @"Error", @"Error")
                             message:operationError.localizedDescription ?: L(@"Backup inválido ou vazio. Os saves anteriores foram preservados.",
                                                                              @"Invalid or empty backup. Previous saves were preserved.",
                                                                              @"Copia no válida o vacía. Las partidas anteriores se conservaron.")];
            });
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    if (self.pickerMode == S2PickerModePackZip) { [self installPacks:urls]; return; }
    if (self.pickerMode == S2PickerModeRestoreBackup) {
        if (urls.firstObject) [self restoreBackupFromPath:urls.firstObject.path scopedURL:urls.firstObject];
        return;
    }
    if (urls.count == 1 && [self urlIsZipArchive:urls.firstObject]) {
        [self importGameArchive:urls.firstObject];
        return;
    }

    [self showProgress:L(@"Importando arquivos…", @"Importing files…", @"Importando archivos…")
                detail:L(@"Verificando espaço…", @"Checking storage…", @"Verificando espacio…")];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *base = s2_sims_base_dir();
        NSString *tsBin = [base stringByAppendingPathComponent:@"game/EP9/TSBin"];
        [fm createDirectoryAtPath:tsBin withIntermediateDirectories:YES attributes:nil error:nil];

        NSMutableArray<NSNumber *> *scopedFlags = [NSMutableArray arrayWithCapacity:urls.count];
        NSMutableArray<NSNumber *> *fileSizes = [NSMutableArray arrayWithCapacity:urls.count];
        unsigned long long grandTotal = 0;
        for (NSURL *url in urls) {
            BOOL s = [url startAccessingSecurityScopedResource];
            [scopedFlags addObject:@(s)];
            unsigned long long sz = s2_dir_size(url.path);
            [fileSizes addObject:@(sz)];
            grandTotal += sz;
        }

        NSMutableArray<NSString *> *copied = [NSMutableArray array];
        NSMutableArray<NSString *> *failed = [NSMutableArray array];
        BOOL noSpace = NO;
        unsigned long long doneBytes = 0;

        for (NSUInteger i = 0; i < urls.count; i++) {
            NSURL *url = urls[i];
            NSString *name = url.lastPathComponent;
            unsigned long long fsize = fileSizes[i].unsignedLongLongValue;

            if (fsize > 0 && s2_free_disk_bytes() < fsize + (64ULL * 1024 * 1024)) {
                noSpace = YES;
                [failed addObject:[NSString stringWithFormat:@"%@ (sem espaço)", name]];
                doneBytes += fsize;
                continue;
            }
            NSString *lower = name.lowercaseString;
            NSString *destDir = ([lower isEqualToString:@"sims2ep9.exe"] || [lower isEqualToString:@"ijl15.dll"]) ? tsBin : base;
            NSString *destPath = [destDir stringByAppendingPathComponent:name];
            [fm removeItemAtPath:destPath error:nil];

            [self updateProgress:(grandTotal > 0 ? (float)((double)doneBytes / (double)grandTotal) : (float)i / (float)MAX(1, urls.count))
                          detail:name];

            BOOL ok = s2_copy_file_with_progress(url.path, destPath, fsize, doneBytes, grandTotal, name, ^(float frac, NSString *detail) {
                [self updateProgress:frac detail:detail];
            });
            if (ok) [copied addObject:name];
            else [failed addObject:[NSString stringWithFormat:@"%@ (erro na cópia)", name]];
            doneBytes += fsize;
        }

        for (NSUInteger i = 0; i < urls.count; i++) {
            if (scopedFlags[i].boolValue) [urls[i] stopAccessingSecurityScopedResource];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            [self hideProgress];
            [self refreshStatus];
            NSString *msg = [NSString stringWithFormat:L(@"Importados: %@%@", @"Imported: %@%@", @"Importados: %@%@"),
                             copied.count ? [copied componentsJoinedByString:@", "] : L(@"nenhum", @"none", @"ninguno"),
                             failed.count ? [NSString stringWithFormat:@"\nFalhas: %@", [failed componentsJoinedByString:@", "]] : @""];
            if (noSpace) msg = [msg stringByAppendingFormat:L(@"\n\nEspaço livre atual: %@", @"\n\nCurrent free space: %@", @"\n\nEspacio libre actual: %@"), s2_fmt_bytes(s2_free_disk_bytes())];
            [self showAlert:L(@"Importação concluída", @"Import finished", @"Importación terminada") message:msg];
        });
    });
}

/* ---------------------------------------------------------------- game ZIP import */

- (BOOL)urlIsZipArchive:(NSURL *)url {
    if ([url.pathExtension.lowercaseString isEqualToString:@"zip"]) return YES;
    BOOL scoped = [url startAccessingSecurityScopedResource];
    FILE *f = fopen(url.path.fileSystemRepresentation, "rb");
    unsigned char magic[4] = {0};
    BOOL zip = f && fread(magic, 1, 4, f) == 4 && magic[0] == 'P' && magic[1] == 'K' && magic[2] == 3 && magic[3] == 4;
    if (f) fclose(f);
    if (scoped) [url stopAccessingSecurityScopedResource];
    return zip;
}

- (void)importGameArchive:(NSURL *)url {
    BOOL scoped = [url startAccessingSecurityScopedResource];
    NSString *path = url.path;
    [self showProgress:L(@"Analisando o ZIP…", @"Inspecting the ZIP…", @"Analizando el ZIP…") detail:url.lastPathComponent];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        char err[512] = {0};
        s2_import_plan plan;
        int rc = s2_import_scan(path.fileSystemRepresentation, &plan, err, sizeof err);
        NSString *detail = err[0] ? [NSString stringWithUTF8String:err] : @"";
        NSString *summary = rc == S2_IMPORT_OK ? s2_plan_summary_text(&plan) : nil;
        BOOL hasExe = plan.has_exe, hasDll = plan.has_dll;
        s2_import_free(&plan);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self hideProgress];
            if (rc != S2_IMPORT_OK) {
                if (scoped) [url stopAccessingSecurityScopedResource];
                [self showAlert:L(@"ZIP não reconhecido", @"Unrecognised ZIP", @"ZIP no reconocido")
                        message:s2_import_error_text(rc, detail)];
                return;
            }
            NSString *message = summary;
            if (!hasExe || !hasDll)
                message = [message stringByAppendingFormat:@"\n\n%@",
                           L(@"O Sims2EP9.exe e/ou o ijl15.dll não estão no ZIP; importe os dois juntos depois para poder jogar.",
                             @"Sims2EP9.exe and/or ijl15.dll are not in the ZIP; import both afterwards to play.",
                             @"Sims2EP9.exe y/o ijl15.dll no están en el ZIP; impórtalos después para jugar.")];
            UIAlertController *ac = [UIAlertController alertControllerWithTitle:L(@"Preparar o jogo", @"Prepare the game", @"Preparar el juego")
                                                                     message:message
                                                              preferredStyle:UIAlertControllerStyleAlert];
            [ac addAction:[UIAlertAction actionWithTitle:L(@"Cancelar", @"Cancel", @"Cancelar") style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
                (void)action;
                if (scoped) [url stopAccessingSecurityScopedResource];
            }]];
            [ac addAction:[UIAlertAction actionWithTitle:L(@"Importar", @"Import", @"Importar") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                (void)action;
                [self runGameArchiveImport:url scoped:scoped];
            }]];
            [self presentViewController:ac animated:YES completion:nil];
        });
    });
}

- (void)runGameArchiveImport:(NSURL *)url scoped:(BOOL)scoped {
    NSString *sourcePath = url.path;
    [self showProgress:L(@"Preparando o game.zip…", @"Preparing game.zip…", @"Preparando game.zip…")
                detail:L(@"Preparando…", @"Preparing…", @"Preparando…")];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *base = s2_sims_base_dir();
        NSString *zipPath = [base stringByAppendingPathComponent:@"game.zip"];
        NSString *zmiPath = [base stringByAppendingPathComponent:@"game.zmi"];
        NSString *runtime = s2_runtime_dir();
        [fm createDirectoryAtPath:runtime withIntermediateDirectories:YES attributes:nil error:nil];

        char err[512] = {0};
        int rc = S2_IMPORT_OK;
        BOOL madeCopy = NO;
        s2_import_plan plan;
        memset(&plan, 0, sizeof plan);

        NSString *previousZip = [base stringByAppendingPathComponent:@".game.zip.previous"];
        [fm removeItemAtPath:previousZip error:nil];
        if (![sourcePath isEqualToString:zipPath]) {
            if ([fm fileExistsAtPath:zipPath] && ![fm moveItemAtPath:zipPath toPath:previousZip error:nil])
                [fm removeItemAtPath:zipPath error:nil];
            NSError *moveError = nil;
            if (![fm moveItemAtPath:sourcePath toPath:zipPath error:&moveError]) {
                unsigned long long size = s2_dir_size(sourcePath);
                if (s2_free_disk_bytes() < size + (128ULL * 1024 * 1024)) {
                    rc = S2_IMPORT_ERR_NO_SPACE;
                } else if (!s2_copy_file_with_progress(sourcePath, zipPath, size, 0, size,
                                                       L(@"Cópia do ZIP", @"Copying the ZIP", @"Copia del ZIP"),
                                                       ^(float frac, NSString *detail) {
                    [self updateProgress:frac * 0.5f detail:detail];
                })) {
                    rc = S2_IMPORT_ERR_IO;
                }
                madeCopy = YES;
            }
        }
        if (scoped) [url stopAccessingSecurityScopedResource];

        if (rc == S2_IMPORT_OK)
            rc = s2_import_scan(zipPath.fileSystemRepresentation, &plan, err, sizeof err);
        if (rc == S2_IMPORT_OK && plan.has_exe) {
            NSString *dest = [runtime stringByAppendingPathComponent:@"Sims2EP9.exe"];
            [fm removeItemAtPath:dest error:nil];
            rc = s2_import_extract(zipPath.fileSystemRepresentation, &plan, "Sims2EP9.exe",
                                   dest.fileSystemRepresentation, err, sizeof err);
        }
        if (rc == S2_IMPORT_OK && plan.has_dll) {
            NSString *dest = [runtime stringByAppendingPathComponent:@"ijl15.dll"];
            [fm removeItemAtPath:dest error:nil];
            rc = s2_import_extract(zipPath.fileSystemRepresentation, &plan, "ijl15.dll",
                                   dest.fileSystemRepresentation, err, sizeof err);
        }
        if (rc == S2_IMPORT_OK)
            rc = s2_import_build(zipPath.fileSystemRepresentation, &plan, zmiPath.fileSystemRepresentation,
                                 s2_import_progress_cb, (__bridge void *)self, err, sizeof err);

        BOOL hasExe = plan.has_exe, hasDll = plan.has_dll;
        NSString *packs = s2_pack_list_text(&plan);
        NSString *detail = err[0] ? [NSString stringWithUTF8String:err] : @"";
        s2_import_free(&plan);
        if (rc != S2_IMPORT_OK) {
            if (madeCopy) [fm removeItemAtPath:zipPath error:nil];
            if (![fm fileExistsAtPath:zipPath] && [fm fileExistsAtPath:previousZip])
                [fm moveItemAtPath:previousZip toPath:zipPath error:nil];
        } else if ([fm fileExistsAtPath:previousZip]) {
            [fm removeItemAtPath:previousZip error:nil];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            [self hideProgress];
            [self refreshStatus];
            if (rc != S2_IMPORT_OK) {
                [self showAlert:L(@"Falha ao preparar o jogo", @"Could not prepare the game", @"No se pudo preparar el juego")
                        message:s2_import_error_text(rc, detail)];
                return;
            }
            NSMutableString *msg = [NSMutableString stringWithFormat:
                L(@"game.zip e game.zmi criados.\n\nPacks: %@", @"game.zip and game.zmi created.\n\nPacks: %@", @"game.zip y game.zmi creados.\n\nPacks: %@"), packs];
            if (!hasExe || !hasDll)
                [msg appendString:[NSString stringWithFormat:@"\n\n%@",
                    L(@"Atenção: importe o Sims2EP9.exe e o ijl15.dll (selecione os dois juntos) para poder jogar.",
                      @"Warning: import Sims2EP9.exe and ijl15.dll (select both together) to play.",
                      @"Aviso: importa Sims2EP9.exe e ijl15.dll (selecciona ambos) para jugar.")]];
            else
                [msg appendString:[NSString stringWithFormat:@"\n\n%@",
                    L(@"Sims2EP9.exe e ijl15.dll instalados em runtime/.",
                      @"Sims2EP9.exe and ijl15.dll installed under runtime/.",
                      @"Sims2EP9.exe e ijl15.dll instalados en runtime/.")]];
            [self showAlert:L(@"Pronto para jogar", @"Ready to play", @"Listo para jugar") message:msg];
        });
    });
}

- (void)onBackupTapped {
    NSString *base = s2_sims_base_dir();
    NSError *profileError = nil;
    NSString *userdata = s2_active_userdata_dir(base, &profileError);
    if (!userdata) {
        [self showAlert:L(@"Perfil de saves indisponível", @"Save profile unavailable", @"Perfil de partidas no disponible")
                message:profileError.localizedDescription];
        return;
    }
    unsigned long long need = s2_dir_size(userdata);
    if (s2_free_disk_bytes() < need + (64ULL * 1024 * 1024)) {
        [self showAlert:L(@"Espaço insuficiente", @"Not enough space", @"Sin espacio")
                message:[NSString stringWithFormat:L(@"Precisa de ~%@ livres (atual: %@).", @"Needs ~%@ free (current: %@).", @"Necesita ~%@ libres."), s2_fmt_bytes(need), s2_fmt_bytes(s2_free_disk_bytes())]];
        return;
    }
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd_HH-mm-ss";
    NSDictionary *profileIndex = s2_load_save_profile_index(base, nil);
    NSString *activeProfileID = profileIndex[@"activeProfileID"];
    NSString *profileName = s2_save_profile_name(profileIndex, activeProfileID) ?: @"Profile";
    NSString *profileSlug = [profileName stringByReplacingOccurrencesOfString:@"[^A-Za-z0-9_-]+"
                                                                    withString:@"_"
                                                                       options:NSRegularExpressionSearch
                                                                         range:NSMakeRange(0, profileName.length)];
    NSString *suffix = [[NSUUID.UUID.UUIDString substringToIndex:8] lowercaseString];
    NSString *fname = [NSString stringWithFormat:@"Sims2_%@_Backup_%@_%@.zip", profileSlug, [df stringFromDate:[NSDate date]], suffix];
    NSString *dest = [s2_backups_dir() stringByAppendingPathComponent:fname];

    NSURL *folderURL = [NSURL fileURLWithPath:userdata isDirectory:YES];
    NSFileCoordinator *coord = [[NSFileCoordinator alloc] init];
    __block NSError *coordErr = nil;
    __block NSError *copyErr = nil;
    __block NSURL *zipCopy = nil;
    [coord coordinateReadingItemAtURL:folderURL
                              options:NSFileCoordinatorReadingForUploading
                                error:&coordErr
                           byAccessor:^(NSURL * _Nonnull newURL) {
        NSFileManager *fm = [NSFileManager defaultManager];
        if ([fm copyItemAtURL:newURL toURL:[NSURL fileURLWithPath:dest] error:&copyErr]) {
            zipCopy = [NSURL fileURLWithPath:dest];
        }
    }];
    if (coordErr || !zipCopy) {
        NSError *error = coordErr ?: copyErr;
        [self showAlert:@"Backup" message:error.localizedDescription ?: L(@"Não foi possível gerar o arquivo de backup dos saves.", @"Could not create the save backup.", @"No se pudo crear la copia.")];
        return;
    }
    [self reloadUI];
    [self shareFileURL:zipCopy];
}

- (void)onDeleteProfileTapped:(UIButton *)sender {
    NSString *identifier = sender.accessibilityIdentifier;
    if (!identifier || [identifier isEqualToString:S2DefaultSaveProfileID]) return;
    NSString *base = s2_sims_base_dir();
    NSError *indexError = nil;
    NSDictionary *index = s2_load_save_profile_index(base, &indexError);
    if (!index) {
        [self showAlert:L(@"Perfis indisponíveis", @"Profiles unavailable", @"Perfiles no disponibles")
                message:indexError.localizedDescription];
        return;
    }
    NSString *name = s2_save_profile_name(index, identifier) ?: identifier;
    NSString *dir = s2_save_profile_directory(base, identifier);
    unsigned long long size = dir ? s2_dir_size(dir) : 0;
    BOOL isActive = [index[@"activeProfileID"] isEqualToString:identifier];
    NSString *activeNote = isActive
        ? L(@"\n\nEle é o perfil ativo: o launcher volta para o perfil Padrão.",
            @"\n\nIt is the active profile: the launcher switches back to Default.",
            @"\n\nEs el perfil activo: el launcher vuelve al perfil Predeterminado.")
        : @"";
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:L(@"Excluir perfil", @"Delete profile", @"Eliminar perfil")
        message:[NSString stringWithFormat:L(@"Isto apaga o perfil “%@” e os saves dele (%@). Não dá para desfazer.%@",
                                            @"This deletes the profile “%@” and its saves (%@). It cannot be undone.%@",
                                            @"Esto borra el perfil “%@” y sus partidas (%@). No se puede deshacer.%@"),
                  name, s2_fmt_bytes(size), activeNote]
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:L(@"Cancelar", @"Cancel", @"Cancelar") style:UIAlertActionStyleCancel handler:nil]];
    __weak Sims2LauncherViewController *weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:L(@"Excluir perfil", @"Delete profile", @"Eliminar perfil")
                                           style:UIAlertActionStyleDestructive
                                         handler:^(UIAlertAction *action) {
        (void)action;
        Sims2LauncherViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        NSMutableDictionary *updated = [index mutableCopy];
        NSMutableArray<NSDictionary *> *profiles = [NSMutableArray array];
        for (NSDictionary *profile in index[@"profiles"])
            if (![profile[@"id"] isEqualToString:identifier]) [profiles addObject:profile];
        updated[@"profiles"] = profiles;
        if (isActive) updated[@"activeProfileID"] = S2DefaultSaveProfileID;
        NSError *writeError = nil;
        if (!s2_write_save_profile_index(base, updated, &writeError)) {
            [strongSelf showAlert:L(@"Não deu para excluir", @"Could not delete", @"No se pudo eliminar")
                          message:writeError.localizedDescription];
            return;
        }
        if (dir) [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
        [strongSelf reloadUI];
        [strongSelf refreshStatus];
        [strongSelf showAlert:L(@"Perfil excluído", @"Profile deleted", @"Perfil eliminado")
                      message:[NSString stringWithFormat:L(@"“%@” foi removido e %@ foram liberados.",
                                                          @"“%@” was removed and %@ were freed.",
                                                          @"“%@” se eliminó y se liberaron %@."),
                               name, s2_fmt_bytes(size)]];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)onDeleteSaveTapped {
    NSString *base = s2_sims_base_dir();
    NSError *profileError = nil;
    NSString *userdata = s2_active_userdata_dir(base, &profileError);
    if (!userdata) {
        [self showAlert:L(@"Perfil de saves indisponível", @"Save profile unavailable", @"Perfil de partidas no disponible")
                message:profileError.localizedDescription];
        return;
    }
    NSDictionary *profileIndex = s2_load_save_profile_index(base, nil);
    NSString *profileName = s2_save_profile_name(profileIndex, profileIndex[@"activeProfileID"])
        ?: L(@"perfil ativo", @"active profile", @"perfil activo");
    unsigned long long size = s2_dir_size(userdata);
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:L(@"Excluir save", @"Delete save", @"Eliminar partida")
        message:[NSString stringWithFormat:L(@"Isto apaga as partidas de “%@” (%@): vizinhanças, lotes, famílias e Sims salvos. Não dá para desfazer.\n\nSe quiser guardar antes, toque em Cancelar e use “Fazer backup do perfil ativo”.",
                                            @"This deletes the saves of “%@” (%@): neighborhoods, lots, families and saved Sims. It cannot be undone.\n\nTo keep a copy first, tap Cancel and use “Back up active profile”.",
                                            @"Esto borra las partidas de “%@” (%@): vecindarios, solares, familias y Sims guardados. No se puede deshacer.\n\nPara guardar una copia antes, toca Cancelar y usa “Crear copia del perfil activo”."),
                  profileName, s2_fmt_bytes(size)]
        preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:L(@"Cancelar", @"Cancel", @"Cancelar") style:UIAlertActionStyleCancel handler:nil]];
    __weak Sims2LauncherViewController *weakSelf = self;
    [ac addAction:[UIAlertAction actionWithTitle:L(@"Excluir save", @"Delete save", @"Eliminar partida")
                                           style:UIAlertActionStyleDestructive
                                         handler:^(UIAlertAction *action) {
        (void)action;
        Sims2LauncherViewController *strongSelf = weakSelf;
        if (!strongSelf) return;
        NSFileManager *fm = [NSFileManager defaultManager];
        NSUInteger removed = 0;
        for (NSString *child in [fm contentsOfDirectoryAtPath:userdata error:nil]) {
            if ([child isEqualToString:@"language.txt"] || [child isEqualToString:@"disabled_packs.txt"]) continue;
            if ([fm removeItemAtPath:[userdata stringByAppendingPathComponent:child] error:nil]) removed++;
        }
        [strongSelf reloadUI];
        [strongSelf refreshStatus];
        [strongSelf showAlert:L(@"Save excluído", @"Save deleted", @"Partida eliminada")
                      message:[NSString stringWithFormat:L(@"%lu itens removidos. Liberado: %@. O próximo “Jogar” começa do zero.",
                                                          @"%lu items removed. Freed: %@. The next “Play” starts from scratch.",
                                                          @"%lu elementos eliminados. Liberado: %@. El próximo “Jugar” empieza desde cero."),
                               (unsigned long)removed, s2_fmt_bytes(size)]];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)shareFileURL:(NSURL *)url {
    UIActivityViewController *avc = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    if (avc.popoverPresentationController) {
        avc.popoverPresentationController.sourceView = self.view;
        avc.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMidY(self.view.bounds), 1, 1);
    }
    [self presentViewController:avc animated:YES completion:nil];
}

- (void)onShareBackupItem:(UIButton *)sender {
    if (sender.accessibilityIdentifier) [self shareFileURL:[NSURL fileURLWithPath:sender.accessibilityIdentifier]];
}

- (void)onRestoreBackupItem:(UIButton *)sender {
    if (sender.accessibilityIdentifier) [self restoreBackupFromPath:sender.accessibilityIdentifier scopedURL:nil];
}

- (void)onDeleteBackupItem:(UIButton *)sender {
    NSString *path = sender.accessibilityIdentifier;
    if (!path) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:L(@"Excluir backup", @"Delete backup", @"Eliminar copia")
        message:path.lastPathComponent preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:L(@"Cancelar", @"Cancel", @"Cancelar") style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:L(@"Excluir", @"Delete", @"Eliminar") style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull a) {
        (void)a;
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
        [self reloadUI];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)showBundledTextFile:(NSString *)fileName title:(NSString *)title {
    NSString *path = [[NSBundle mainBundle] pathForResource:fileName ofType:nil];
    if (!path) {
        path = [[NSBundle mainBundle] pathForResource:[fileName stringByDeletingPathExtension]
                                               ofType:[fileName pathExtension]];
    }
    NSString *content = path
        ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]
        : nil;
    if (!content.length) {
        content = L(@"Arquivo não encontrado no bundle do app. Consulte o repositório no GitHub.",
                    @"File not found in the app bundle. Check the GitHub repository.",
                    @"Archivo no encontrado en el bundle de la app. Consulta el repositorio en GitHub.");
    }

    UIViewController *vc = [[UIViewController alloc] init];
    vc.view.backgroundColor = [UIColor colorWithRed:0.06 green:0.09 blue:0.17 alpha:1.0];
    vc.title = title;

    UITextView *tv = [[UITextView alloc] initWithFrame:vc.view.bounds];
    tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tv.editable = NO;
    tv.backgroundColor = UIColor.clearColor;
    tv.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.90];
    tv.font = [UIFont monospacedSystemFontOfSize:11.5 weight:UIFontWeightRegular];
    tv.textContainerInset = UIEdgeInsetsMake(16, 16, 32, 16);
    tv.text = content;
    [vc.view addSubview:tv];

    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    nav.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    vc.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                      target:self
                                                      action:@selector(dismissLicenseModal)];
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)dismissLicenseModal {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)onViewLicenseTapped {
    [self showBundledTextFile:@"LICENSE" title:@"LICENSE"];
}

- (void)onViewThirdPartyTapped {
    [self showBundledTextFile:@"THIRD_PARTY_NOTICES.md" title:@"THIRD_PARTY_NOTICES"];
}

@end

