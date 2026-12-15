// See Through Camera — macOS desktop & Nikon NX Studio export app.
//
// Receives photos from Nikon NX Studio ("打开方式 / 其他应用"), Finder,
// drag & drop, Cmd+O, or CLI argv; reads EXIF automatically and renders the
// see-through camera body watermark card with the bundled cardgen engine.
//
// Build: ./build_app.sh
// Headless test: STC_HEADLESS=1 See\ Through\ Camera.app/Contents/MacOS/see-through-camera <files...>

#import <Cocoa/Cocoa.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

/* ------------------------------------------------------------------ */
/* palette (matches see-through-camera darkroom hardware theme)        */
/* ------------------------------------------------------------------ */
static NSColor *STCColor(int rgb)
{
    return [NSColor colorWithCalibratedRed:((rgb >> 16) & 0xff) / 255.0
                                     green:((rgb >> 8) & 0xff) / 255.0
                                      blue:(rgb & 0xff) / 255.0
                                     alpha:1.0];
}
#define COL_BG      (STCColor(0x14181d))
#define COL_PANEL   (STCColor(0x1c2128))
#define COL_LINE    (STCColor(0x2a313a))
#define COL_INK     (STCColor(0xe8e6e1))
#define COL_DIM     (STCColor(0x9aa3ad))
#define COL_ERR     (STCColor(0xe2a1a1))
#define COL_OK      (STCColor(0x8fbf9f))

static NSString *const kNXSuiteName    = @"com.nikon.NkFramework.NX Studio";
static NSString *const kOpenFilesNote  = @"com.aaronyfdesign.see-through-camera.openFiles";

/* ------------------------------------------------------------------ */
/* job model                                                           */
/* ------------------------------------------------------------------ */
typedef NS_ENUM(NSInteger, STCJobState) {
    STCJobQueued,
    STCJobRendering,
    STCJobDone,
    STCJobFailed,
};

@interface STCJob : NSObject
@property (copy) NSString *sourcePath;
@property (copy) NSString *outputPath;
@property (copy) NSString *exifSummary;
@property (copy) NSString *errorText;
@property STCJobState state;
@property (strong) NSImage *preview;
@end
@implementation STCJob
@end

/* ------------------------------------------------------------------ */
/* drag-and-drop content view                                          */
/* ------------------------------------------------------------------ */
@interface STCDropView : NSView
@property (copy) void (^onFiles)(NSArray<NSString *> *paths);
@end

@implementation STCDropView
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)di
{
    NSPasteboard *pb = di.draggingPasteboard;
    if ([pb canReadObjectForClasses:@[[NSURL class]]
                            options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}]) {
        return NSDragOperationCopy;
    }
    return NSDragOperationNone;
}
- (BOOL)prepareForDragOperation:(id<NSDraggingInfo>)di { (void)di; return YES; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)di
{
    NSArray *urls = [di.draggingPasteboard readObjectsForClasses:@[[NSURL class]]
        options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (NSURL *u in urls) {
        if (u.isFileURL && u.path.length) [paths addObject:u.path];
    }
    if (paths.count == 0) return NO;
    if (self.onFiles) self.onFiles(paths);
    return YES;
}
@end

/* ------------------------------------------------------------------ */
/* bundle resources & fonts                                            */
/* ------------------------------------------------------------------ */
static NSString *ResourceRoot(void)
{
    static NSString *root;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSBundle *b = [NSBundle mainBundle];
        NSString *p = [b pathForResource:@"bin/cardgen" ofType:nil];
        if (p.length) {
            root = [b resourcePath];
        } else {
            const char *env = getenv("STC_RES");
            root = env ? [NSString stringWithUTF8String:env] : @"";
        }
    });
    return root;
}

static void RegisterBundledFonts(void)
{
    if (getenv("STC_HEADLESS")) return;
    NSString *dir = [ResourceRoot() stringByAppendingPathComponent:@"fonts"];
    for (NSString *f in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:nil]) {
        if ([[f pathExtension] caseInsensitiveCompare:@"ttf"] != NSOrderedSame) continue;
        NSURL *fontURL = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:f]];
        CFErrorRef err = NULL;
        CTFontManagerRegisterFontsForURL((__bridge CFURLRef)fontURL,
                                         kCTFontManagerScopeProcess, &err);
        if (err) CFRelease(err);
    }
}

/* ------------------------------------------------------------------ */
/* NX Studio "其他应用 / 打开方式" registration                         */
/* ------------------------------------------------------------------ */
static NSString *CurrentAppBundlePath(void)
{
    NSString *p = [[NSBundle mainBundle] bundlePath];
    if ([p hasSuffix:@".app"]) return p;
    return @"/Applications/See Through Camera.app";
}

static NSArray<NSString *> *ReadNXAppList(void)
{
    NSUserDefaults *nx = [[NSUserDefaults alloc] initWithSuiteName:kNXSuiteName];
    NSDictionary *appDict = [nx dictionaryForKey:@"Application"];
    NSData *raw = appDict[@"ApplicationList"];
    if (![raw isKindOfClass:[NSData class]] || raw.length == 0) return @[];
    NSString *text = [[NSString alloc] initWithData:raw encoding:NSUTF8StringEncoding];
    if (!text) return @[];
    NSMutableArray<NSString *> *items = [NSMutableArray array];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (line.length > 0) [items addObject:line];
    }
    return items;
}

static BOOL IsRegisteredInNXStudio(void)
{
    NSString *target = CurrentAppBundlePath();
    NSArray<NSString *> *list = ReadNXAppList();
    return [list containsObject:target];
}

static BOOL RegisterAppInNXStudio(NSString **outError)
{
    NSString *target = CurrentAppBundlePath();
    NSUserDefaults *nx = [[NSUserDefaults alloc] initWithSuiteName:kNXSuiteName];
    if (!nx) {
        if (outError) *outError = @"无法访问 NX Studio 偏好设置";
        return NO;
    }
    NSMutableDictionary *appDict = [[nx dictionaryForKey:@"Application"] mutableCopy]
                                   ?: [NSMutableDictionary dictionary];

    /* Read existing 10-slot ApplicationList and matching 10×uint32 ConversionFormat */
    NSArray<NSString *> *oldRaw = @[];
    NSData *listData = appDict[@"ApplicationList"];
    if ([listData isKindOfClass:[NSData class]] && listData.length > 0) {
        NSString *text = [[NSString alloc] initWithData:listData encoding:NSUTF8StringEncoding];
        if (text) oldRaw = [text componentsSeparatedByString:@"\n"];
    }
    uint32_t oldFormats[10] = {0};
    NSData *fmtData = appDict[@"ConversionFormat"];
    if ([fmtData isKindOfClass:[NSData class]] && fmtData.length >= sizeof(oldFormats)) {
        memcpy(oldFormats, fmtData.bytes, sizeof(oldFormats));
    }

    NSMutableArray<NSString *> *cleaned = [NSMutableArray array];
    uint32_t newFormats[10] = {0};
    for (NSUInteger i = 0; i < oldRaw.count && i < 10; i++) {
        NSString *e = oldRaw[i];
        if (e.length == 0) continue;
        if ([e isEqualToString:target]) continue;
        if ([[e lastPathComponent] isEqualToString:@"See Through Camera.app"]) continue;
        if (cleaned.count < 9) {
            newFormats[cleaned.count] = oldFormats[i];
            [cleaned addObject:e];
        }
    }
    /* Append our app with format=0 (ask / default) and zero remaining unused slots */
    newFormats[cleaned.count] = 0;
    [cleaned addObject:target];
    while (cleaned.count < 10) [cleaned addObject:@""];

    NSString *joined = [cleaned componentsJoinedByString:@"\n"];
    appDict[@"ApplicationList"] = [joined dataUsingEncoding:NSUTF8StringEncoding];
    appDict[@"ConversionFormat"] = [NSData dataWithBytes:newFormats length:sizeof(newFormats)];

    [nx setObject:appDict forKey:@"Application"];
    BOOL ok = [nx synchronize];
    if (!ok && outError) *outError = @"写入 NX Studio 偏好设置失败";
    return ok;
}

static BOOL IsNXStudioRunning(void)
{
    NSArray *apps = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"jp.co.nikon.NX-Studio"];
    return apps.count > 0;
}

static BOOL QuitNXStudioGracefully(void)
{
    NSArray<NSRunningApplication *> *apps =
        [NSRunningApplication runningApplicationsWithBundleIdentifier:@"jp.co.nikon.NX-Studio"];
    for (NSRunningApplication *app in apps) {
        [app terminate];
    }
    for (int i = 0; i < 30; i++) {
        if (!IsNXStudioRunning()) return YES;
        usleep(200000);
    }
    return !IsNXStudioRunning();
}

/* ------------------------------------------------------------------ */
/* ImageIO inspection + EXIF extraction + non-JPEG transcoding         */
/* ------------------------------------------------------------------ */
static NSDictionary *SourceProperties(NSString *path)
{
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!src) return nil;
    NSDictionary *props = @{};
    CFDictionaryRef p = CGImageSourceCopyPropertiesAtIndex(src, 0, NULL);
    if (p) props = CFBridgingRelease(p);
    CFRelease(src);
    return props;
}

static BOOL PathLooksLikeImage(NSString *path)
{
    CGImageSourceRef src = CGImageSourceCreateWithURL(
        (__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (!src) return NO;
    CFStringRef t = CGImageSourceGetType(src);
    BOOL ok = NO;
    if (t) {
        UTType *ut = [UTType typeWithIdentifier:(__bridge NSString *)t];
        ok = [ut conformsToType:UTTypeImage];
    }
    CFRelease(src);
    return ok;
}

static BOOL PathIsJPEG(NSString *path)
{
    CGImageSourceRef src = CGImageSourceCreateWithURL(
        (__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (!src) return NO;
    CFStringRef t = CGImageSourceGetType(src);
    BOOL ok = (t != NULL &&
               CFStringCompare(t, (__bridge CFStringRef)UTTypeJPEG.identifier, 0) == kCFCompareEqualTo);
    CFRelease(src);
    return ok;
}

@interface STCExifOverrides : NSObject
@property (copy) NSString *model;
@property (copy) NSString *lens;
@property double focal, fnum, expo;
@property long iso;
@property BOOL haveModel, haveLens, haveFocal, haveFnum, haveExpo, haveIso;
- (NSString *)summaryLine;
@end

@implementation STCExifOverrides
- (NSString *)summaryLine
{
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (self.haveModel) [parts addObject:self.model];
    if (self.haveFocal) [parts addObject:[NSString stringWithFormat:@"%.0fmm", self.focal]];
    if (self.haveFnum) {
        double f = self.fnum;
        if (fabs(f - round(f)) < 0.05) [parts addObject:[NSString stringWithFormat:@"f/%.0f", f]];
        else [parts addObject:[NSString stringWithFormat:@"f/%.1f", f]];
    }
    if (self.haveExpo && self.expo > 0) {
        if (self.expo < 0.5) [parts addObject:[NSString stringWithFormat:@"1/%.0fs", 1.0 / self.expo]];
        else [parts addObject:[NSString stringWithFormat:@"%.1fs", self.expo]];
    }
    if (self.haveIso) [parts addObject:[NSString stringWithFormat:@"ISO %ld", self.iso]];
    return [parts componentsJoinedByString:@" · "];
}
@end

static STCExifOverrides *ExtractExifOverrides(NSDictionary *props)
{
    STCExifOverrides *o = [STCExifOverrides new];
    if (![props isKindOfClass:[NSDictionary class]]) return o;
    NSDictionary *tiff    = props[(NSString *)kCGImagePropertyTIFFDictionary];
    NSDictionary *exif    = props[(NSString *)kCGImagePropertyExifDictionary];
    NSDictionary *exifAux = props[(NSString *)kCGImagePropertyExifAuxDictionary];

    id model = tiff[(NSString *)kCGImagePropertyTIFFModel];
    if ([model isKindOfClass:[NSString class]] && [(NSString *)model length] > 0) {
        o.model = [(NSString *)model stringByTrimmingCharactersInSet:
                   [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        o.haveModel = (o.model.length > 0);
    }

    id lens = exif[(NSString *)kCGImagePropertyExifLensModel];
    if (![lens isKindOfClass:[NSString class]] || [(NSString *)lens length] == 0) {
        lens = exifAux[(NSString *)kCGImagePropertyExifAuxLensModel];
    }
    if ([lens isKindOfClass:[NSString class]] && [(NSString *)lens length] > 0) {
        o.lens = [(NSString *)lens stringByTrimmingCharactersInSet:
                  [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        o.haveLens = (o.lens.length > 0);
    }

    id focal = exif[(NSString *)kCGImagePropertyExifFocalLength];
    if ([focal respondsToSelector:@selector(doubleValue)]) {
        o.focal = [focal doubleValue];
        if (o.focal > 0) o.haveFocal = YES;
    }
    id fnum = exif[(NSString *)kCGImagePropertyExifFNumber];
    if ([fnum respondsToSelector:@selector(doubleValue)]) {
        o.fnum = [fnum doubleValue];
        if (o.fnum > 0) o.haveFnum = YES;
    }
    id expo = exif[(NSString *)kCGImagePropertyExifExposureTime];
    if ([expo respondsToSelector:@selector(doubleValue)]) {
        o.expo = [expo doubleValue];
        if (o.expo > 0) o.haveExpo = YES;
    }

    id iso = exif[(NSString *)kCGImagePropertyExifISOSpeedRatings];
    if ([iso isKindOfClass:[NSArray class]] && [(NSArray *)iso count] > 0) {
        id first = [(NSArray *)iso firstObject];
        if ([first respondsToSelector:@selector(longValue)]) {
            o.iso = [first longValue];
            if (o.iso > 0) o.haveIso = YES;
        }
    } else if ([iso respondsToSelector:@selector(longValue)]) {
        o.iso = [iso longValue];
        if (o.iso > 0) o.haveIso = YES;
    }
    if (!o.haveIso) {
        id iso2 = exif[(NSString *)kCGImagePropertyExifISOSpeed];
        if (!iso2) iso2 = exif[(NSString *)kCGImagePropertyExifRecommendedExposureIndex];
        if ([iso2 respondsToSelector:@selector(longValue)]) {
            o.iso = [iso2 longValue];
            if (o.iso > 0) o.haveIso = YES;
        }
    }
    return o;
}

/* Decode TIFF (8/16-bit), HEIF, NEF, PNG, etc. into a high-quality temporary
 * JPEG for cardgen, preserving metadata whenever ImageIO supports it. */
static NSString *TranscodeToJPEG(NSString *src)
{
    NSURL *srcURL = [NSURL fileURLWithPath:src];
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)srcURL, NULL);
    if (!source || CGImageSourceGetCount(source) == 0) {
        if (source) CFRelease(source);
        return nil;
    }

    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"stc-%@.jpg", [NSUUID UUID].UUIDString]];
    NSURL *dstURL = [NSURL fileURLWithPath:tmp];
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL(
        (__bridge CFURLRef)dstURL, (__bridge CFStringRef)UTTypeJPEG.identifier, 1, NULL);
    if (!dest) {
        CFRelease(source);
        return nil;
    }

    NSDictionary *opts = @{(id)kCGImageDestinationLossyCompressionQuality: @0.96};
    CGImageRef img = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    if (!img) {
        CFRelease(dest);
        CFRelease(source);
        return nil;
    }
    CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(source, 0, NULL);
    NSMutableDictionary *merged = props ? [(__bridge NSDictionary *)props mutableCopy]
                                        : [NSMutableDictionary dictionary];
    merged[(id)kCGImageDestinationLossyCompressionQuality] = @0.96;
    CGImageDestinationAddImage(dest, img, (__bridge CFDictionaryRef)merged);
    if (props) CFRelease(props);
    CGImageRelease(img);
    (void)opts;

    BOOL finalized = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CFRelease(source);
    if (!finalized || ![[NSFileManager defaultManager] fileExistsAtPath:tmp]) return nil;
    return tmp;
}

/* ------------------------------------------------------------------ */
/* output path helper                                                  */
/* ------------------------------------------------------------------ */
static NSString *DeriveOutputPath(NSString *src, BOOL sameFolderAsInput)
{
    NSString *dir = sameFolderAsInput
        ? [src stringByDeletingLastPathComponent]
        : [NSHomeDirectory() stringByAppendingPathComponent:@"Pictures/See Through Camera"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *base = [[src lastPathComponent] stringByDeletingPathExtension];
    NSString *out = [dir stringByAppendingFormat:@"/%@-card.jpg", base];
    int i = 1;
    while ([[NSFileManager defaultManager] fileExistsAtPath:out]) {
        out = [dir stringByAppendingFormat:@"/%@-card-%d.jpg", base, ++i];
    }
    return out;
}

/* ------------------------------------------------------------------ */
/* cardgen runner                                                      */
/* ------------------------------------------------------------------ */
static NSString *CardgenPath(void)
{
    NSString *p = [ResourceRoot() stringByAppendingPathComponent:@"bin/cardgen"];
    if ([[NSFileManager defaultManager] isExecutableFileAtPath:p]) return p;
    return nil;
}

static NSString *RunCardgen(NSString *input, NSString *output,
                            NSString *bgMode, double scale,
                            STCExifOverrides *ov, BOOL passOverrides)
{
    NSString *bin = CardgenPath();
    if (!bin) return @"未找到渲染引擎 cardgen";

    NSMutableArray<NSString *> *args = [NSMutableArray array];
    [args addObject:input];
    [args addObject:@"-o"];
    [args addObject:output];
    [args addObject:@"--profiles"];
    [args addObject:[ResourceRoot() stringByAppendingPathComponent:@"body_profiles"]];
    [args addObject:@"--fonts"];
    [args addObject:[ResourceRoot() stringByAppendingPathComponent:@"fonts"]];
    if (bgMode.length) {
        [args addObject:@"--bg"];
        [args addObject:bgMode];
    }
    if (scale > 1.001) {
        [args addObject:@"--body-scale"];
        [args addObject:[NSString stringWithFormat:@"%.2f", scale]];
    }
    if (ov && passOverrides) {
        if (ov.haveModel) { [args addObject:@"--model"];    [args addObject:ov.model]; }
        if (ov.haveLens)  { [args addObject:@"--lens"];     [args addObject:ov.lens]; }
        if (ov.haveFocal) { [args addObject:@"--focal-mm"];
                            [args addObject:[NSString stringWithFormat:@"%g", ov.focal]]; }
        if (ov.haveFnum)  { [args addObject:@"--fnum"];
                            [args addObject:[NSString stringWithFormat:@"%g", ov.fnum]]; }
        if (ov.haveExpo)  { [args addObject:@"--expo"];
                            [args addObject:[NSString stringWithFormat:@"%g", ov.expo]]; }
        if (ov.haveIso)   { [args addObject:@"--iso"];
                            [args addObject:[NSString stringWithFormat:@"%ld", ov.iso]]; }
    }

    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:bin];
    task.arguments = args;
    NSPipe *pipe = [NSPipe pipe];
    task.standardError = pipe;
    task.standardOutput = pipe;
    @try {
        [task launch];
    } @catch (NSException *e) {
        return [NSString stringWithFormat:@"无法启动 cardgen: %@", e.reason];
    }
    [task waitUntilExit];
    NSData *errData = [pipe.fileHandleForReading readDataToEndOfFile];
    NSString *stderrText = errData.length
        ? [[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding] : nil;

    if (task.terminationStatus != 0) {
        NSString *msg = [stderrText stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        return msg.length ? msg : @"渲染失败";
    }
    if (![[NSFileManager defaultManager] fileExistsAtPath:output]) {
        return @"渲染失败：未生成输出文件";
    }
    return nil;
}

/* ------------------------------------------------------------------ */
/* app delegate                                                        */
/* ------------------------------------------------------------------ */
@interface AppDeleg : NSObject <NSApplicationDelegate, NSTableViewDataSource,
                                NSTableViewDelegate, NSWindowDelegate>
@property (strong) NSMutableArray<STCJob *> *jobs;
@property (strong) NSTableView *table;
@property (strong) NSImageView *emptyIcon;
@property (strong) NSTextField *emptyText;
@property (strong) NSSegmentedControl *bgSeg;
@property (strong) NSSlider *scaleSlider;
@property (strong) NSTextField *scaleLabel;
@property (strong) NSPopUpButton *outPopup;
@property (strong) NSButton *nxRegBtn;
@property (strong) NSWindow *window;
@property (strong) NSMutableArray<NSString *> *queueSeed;
- (void)openPanel:(id)sender;
- (void)registerNXAction:(id)sender;
@end

@implementation AppDeleg

- (instancetype)init
{
    if ((self = [super init])) {
        _jobs = [NSMutableArray array];
        _queueSeed = [NSMutableArray array];
    }
    return self;
}

- (NSString *)currentBg
{
    if (getenv("STC_BG")) return [NSString stringWithUTF8String:getenv("STC_BG")];
    if (!self.bgSeg) return @"soft";
    NSArray<NSString *> *modes = @[@"soft", @"radial", @"solid"];
    NSInteger idx = self.bgSeg.selectedSegment;
    return (idx >= 0 && idx < (NSInteger)modes.count) ? modes[idx] : @"soft";
}

- (double)currentScale
{
    if (getenv("STC_SCALE")) return atof(getenv("STC_SCALE"));
    return self.scaleSlider ? self.scaleSlider.doubleValue : 1.0;
}

- (BOOL)outputSameFolder
{
    if (getenv("STC_OUTMODE")) return atoi(getenv("STC_OUTMODE")) == 0;
    return !self.outPopup || self.outPopup.indexOfSelectedItem == 0;
}

- (void)applyPrefs
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSString *bg = [d stringForKey:@"bg"];
    NSDictionary *bgMap = @{@"soft": @0, @"radial": @1, @"solid": @2};
    NSNumber *bgIdx = bg ? bgMap[bg] : @0;
    [self.bgSeg selectSegmentWithTag:bgIdx ? bgIdx.integerValue : 0];

    double s = [d doubleForKey:@"bodyScale"];
    if (s < 1.0 || s > 1.5) s = 1.0;
    self.scaleSlider.doubleValue = s;
    self.scaleLabel.stringValue = [NSString stringWithFormat:@"%.2f×", s];

    NSInteger outMode = [d integerForKey:@"outputMode"];
    [self.outPopup selectItemAtIndex:(outMode == 1 ? 1 : 0)];
}

- (void)savePrefs
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setObject:self.currentBg forKey:@"bg"];
    [d setDouble:self.currentScale forKey:@"bodyScale"];
    [d setInteger:(self.outputSameFolder ? 0 : 1) forKey:@"outputMode"];
}

- (void)refreshNXButton
{
    if (!self.nxRegBtn) return;
    if (IsRegisteredInNXStudio()) {
        self.nxRegBtn.title = @"✓ 已注册到 NX Studio";
        self.nxRegBtn.contentTintColor = COL_OK;
    } else {
        self.nxRegBtn.title = @"注册到 NX Studio";
        self.nxRegBtn.contentTintColor = COL_INK;
    }
}

/* ---------------- UI construction ---------------------------------- */

- (NSTextField *)label:(NSString *)text font:(NSFont *)f color:(NSColor *)c
{
    NSTextField *t = [NSTextField labelWithString:text];
    t.font = f;
    t.textColor = c;
    t.backgroundColor = NSColor.clearColor;
    t.lineBreakMode = NSLineBreakByTruncatingMiddle;
    return t;
}

- (NSView *)buildControls
{
    NSView *box = [NSView new];
    box.translatesAutoresizingMaskIntoConstraints = NO;
    box.wantsLayer = YES;
    box.layer.backgroundColor = [COL_PANEL colorWithAlphaComponent:0.85].CGColor;
    box.layer.borderColor = COL_LINE.CGColor;
    box.layer.borderWidth = 1;
    box.layer.cornerRadius = 10;

    NSFont *dim = [NSFont systemFontOfSize:11];

    NSTextField *bgTitle = [self label:@"背景风格" font:dim color:COL_DIM];
    bgTitle.translatesAutoresizingMaskIntoConstraints = NO;
    self.bgSeg = [[NSSegmentedControl alloc] init];
    self.bgSeg.translatesAutoresizingMaskIntoConstraints = NO;
    self.bgSeg.segmentStyle = NSSegmentStyleRounded;
    self.bgSeg.segmentCount = 3;
    [self.bgSeg setLabel:@"柔和" forSegment:0];
    [self.bgSeg setLabel:@"径向" forSegment:1];
    [self.bgSeg setLabel:@"纯色" forSegment:2];
    self.bgSeg.trackingMode = NSSegmentSwitchTrackingSelectOne;
    [self.bgSeg setTag:0 forSegment:0];
    [self.bgSeg setTag:1 forSegment:1];
    [self.bgSeg setTag:2 forSegment:2];
    self.bgSeg.target = self;
    self.bgSeg.action = @selector(settingChanged:);
    self.bgSeg.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];

    NSTextField *scTitle = [self label:@"机身缩放" font:dim color:COL_DIM];
    scTitle.translatesAutoresizingMaskIntoConstraints = NO;
    self.scaleSlider = [[NSSlider alloc] init];
    self.scaleSlider.translatesAutoresizingMaskIntoConstraints = NO;
    self.scaleSlider.minValue = 1.0;
    self.scaleSlider.maxValue = 1.5;
    self.scaleSlider.doubleValue = 1.0;
    self.scaleSlider.target = self;
    self.scaleSlider.action = @selector(scaleChanged:);
    self.scaleSlider.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.scaleLabel = [self label:@"1.00×"
                             font:[NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular]
                            color:COL_INK];
    self.scaleLabel.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField *outTitle = [self label:@"输出目录" font:dim color:COL_DIM];
    outTitle.translatesAutoresizingMaskIntoConstraints = NO;
    self.outPopup = [[NSPopUpButton alloc] init];
    self.outPopup.translatesAutoresizingMaskIntoConstraints = NO;
    [self.outPopup addItemsWithTitles:@[@"与照片同目录", @"图片/See Through Camera"]];
    self.outPopup.target = self;
    self.outPopup.action = @selector(settingChanged:);
    self.outPopup.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];

    NSButton *rebuildBtn = [NSButton buttonWithTitle:@"重新生成"
                                              target:self
                                              action:@selector(rebuildAll:)];
    rebuildBtn.translatesAutoresizingMaskIntoConstraints = NO;
    rebuildBtn.bezelStyle = NSBezelStyleRounded;
    rebuildBtn.font = [NSFont systemFontOfSize:12];
    rebuildBtn.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];

    [box addSubview:bgTitle]; [box addSubview:self.bgSeg];
    [box addSubview:scTitle]; [box addSubview:self.scaleSlider]; [box addSubview:self.scaleLabel];
    [box addSubview:outTitle]; [box addSubview:self.outPopup];
    [box addSubview:rebuildBtn];

    [NSLayoutConstraint activateConstraints:@[
        [bgTitle.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:16],
        [bgTitle.topAnchor constraintEqualToAnchor:box.topAnchor constant:11],
        [self.bgSeg.leadingAnchor constraintEqualToAnchor:bgTitle.leadingAnchor],
        [self.bgSeg.topAnchor constraintEqualToAnchor:bgTitle.bottomAnchor constant:5],
        [self.bgSeg.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-11],

        [scTitle.leadingAnchor constraintEqualToAnchor:self.bgSeg.trailingAnchor constant:18],
        [scTitle.firstBaselineAnchor constraintEqualToAnchor:bgTitle.firstBaselineAnchor],
        [self.scaleSlider.leadingAnchor constraintEqualToAnchor:scTitle.leadingAnchor],
        [self.scaleSlider.centerYAnchor constraintEqualToAnchor:self.bgSeg.centerYAnchor],
        [self.scaleSlider.widthAnchor constraintEqualToConstant:112],
        [self.scaleLabel.leadingAnchor constraintEqualToAnchor:self.scaleSlider.trailingAnchor constant:6],
        [self.scaleLabel.centerYAnchor constraintEqualToAnchor:self.scaleSlider.centerYAnchor],
        [self.scaleLabel.widthAnchor constraintEqualToConstant:40],

        [outTitle.leadingAnchor constraintEqualToAnchor:self.scaleLabel.trailingAnchor constant:14],
        [outTitle.firstBaselineAnchor constraintEqualToAnchor:bgTitle.firstBaselineAnchor],
        [self.outPopup.leadingAnchor constraintEqualToAnchor:outTitle.leadingAnchor],
        [self.outPopup.centerYAnchor constraintEqualToAnchor:self.bgSeg.centerYAnchor],
        [self.outPopup.trailingAnchor constraintLessThanOrEqualToAnchor:rebuildBtn.leadingAnchor constant:-12],

        [rebuildBtn.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-16],
        [rebuildBtn.centerYAnchor constraintEqualToAnchor:self.bgSeg.centerYAnchor],
    ]];
    return box;
}

- (void)makeWindow
{
    NSRect frame = NSMakeRect(0, 0, 760, 560);
    self.window = [[NSWindow alloc] initWithContentRect:frame
                                              styleMask:NSWindowStyleMaskTitled |
                                                        NSWindowStyleMaskClosable |
                                                        NSWindowStyleMaskMiniaturizable |
                                                        NSWindowStyleMaskResizable
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    self.window.title = @"See Through Camera";
    self.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.window.backgroundColor = COL_BG;
    self.window.delegate = self;
    self.window.contentMinSize = NSMakeSize(640, 420);

    STCDropView *c = [[STCDropView alloc] initWithFrame:frame];
    __weak AppDeleg *weakSelf = self;
    c.onFiles = ^(NSArray<NSString *> *paths) { [weakSelf handlePaths:paths]; };
    [c registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    self.window.contentView = c;

    NSTextField *title = [self label:@"See Through Camera"
                                font:[NSFont systemFontOfSize:17 weight:NSFontWeightSemibold]
                               color:COL_INK];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    NSTextField *sub = [self label:@"自动读取 EXIF 机身水印 · 支持 Nikon NX Studio「打开方式 / 其他应用」"
                              font:[NSFont systemFontOfSize:11]
                             color:COL_DIM];
    sub.translatesAutoresizingMaskIntoConstraints = NO;

    self.nxRegBtn = [NSButton buttonWithTitle:@"注册到 NX Studio"
                                       target:self
                                       action:@selector(registerNXAction:)];
    self.nxRegBtn.translatesAutoresizingMaskIntoConstraints = NO;
    self.nxRegBtn.bezelStyle = NSBezelStyleRounded;
    self.nxRegBtn.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    self.nxRegBtn.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];

    NSImageView *hintIcon = [[NSImageView alloc] init];
    hintIcon.translatesAutoresizingMaskIntoConstraints = NO;
    hintIcon.image = [NSImage imageWithSystemSymbolName:@"camera.aperture"
                               accessibilityDescription:nil];
    hintIcon.contentTintColor = [COL_DIM colorWithAlphaComponent:0.45];
    hintIcon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:48
                                                                                   weight:NSFontWeightLight];
    self.emptyIcon = hintIcon;

    NSTextField *dropTxt = [self label:@"拖入照片、按 ⌘O 选择文件，或在 NX Studio 中点「其他应用」发送过来"
                                  font:[NSFont systemFontOfSize:12]
                                 color:COL_DIM];
    dropTxt.translatesAutoresizingMaskIntoConstraints = NO;
    self.emptyText = dropTxt;

    NSTableView *tv = [[NSTableView alloc] init];
    NSTableColumn *col0 = [[NSTableColumn alloc] initWithIdentifier:@"job"];
    col0.resizingMask = NSTableColumnAutoresizingMask;
    [tv addTableColumn:col0];
    tv.delegate = self;
    tv.dataSource = self;
    tv.headerView = nil;
    tv.backgroundColor = NSColor.clearColor;
    tv.usesAlternatingRowBackgroundColors = NO;
    tv.rowHeight = 116;
    tv.target = self;
    tv.doubleAction = @selector(openSelected:);
    self.table = tv;

    NSScrollView *scroll = [[NSScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.documentView = tv;
    scroll.hasVerticalScroller = YES;
    scroll.drawsBackground = NO;
    scroll.borderType = NSNoBorder;

    NSView *controls = [self buildControls];

    [c addSubview:title];
    [c addSubview:sub];
    [c addSubview:self.nxRegBtn];
    [c addSubview:scroll];
    [c addSubview:controls];
    [c addSubview:hintIcon];
    [c addSubview:dropTxt];

    [NSLayoutConstraint activateConstraints:@[
        [title.topAnchor constraintEqualToAnchor:c.topAnchor constant:16],
        [title.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:20],
        [sub.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:3],
        [sub.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:20],

        [self.nxRegBtn.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-20],
        [self.nxRegBtn.centerYAnchor constraintEqualToAnchor:title.bottomAnchor],

        [controls.bottomAnchor constraintEqualToAnchor:c.bottomAnchor constant:-16],
        [controls.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:20],
        [controls.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-20],

        [scroll.leadingAnchor constraintEqualToAnchor:c.leadingAnchor constant:20],
        [scroll.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-20],
        [scroll.topAnchor constraintEqualToAnchor:sub.bottomAnchor constant:14],
        [scroll.bottomAnchor constraintEqualToAnchor:controls.topAnchor constant:-12],

        [hintIcon.centerXAnchor constraintEqualToAnchor:scroll.centerXAnchor],
        [hintIcon.bottomAnchor constraintEqualToAnchor:dropTxt.topAnchor constant:-10],
        [dropTxt.centerXAnchor constraintEqualToAnchor:scroll.centerXAnchor],
        [dropTxt.centerYAnchor constraintEqualToAnchor:scroll.centerYAnchor constant:12],
    ]];

    [self applyPrefs];
    [self refreshNXButton];
}

- (void)refreshTable
{
    if (getenv("STC_HEADLESS")) return;
    [self.table reloadData];
    BOOL empty = (self.jobs.count == 0);
    self.emptyIcon.hidden = !empty;
    self.emptyText.hidden = !empty;
    if (!empty) [self.table scrollRowToVisible:(NSInteger)self.jobs.count - 1];
}

/* ---------------- lifecycle & file open hooks ---------------------- */

- (void)applicationDidFinishLaunching:(NSNotification *)n
{
    (void)n;
    [self makeWindow];
    [self.window center];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];

    [[NSDistributedNotificationCenter defaultCenter]
        addObserver:self selector:@selector(externalOpen:)
               name:kOpenFilesNote object:nil];

    if (self.queueSeed.count > 0) {
        NSArray<NSString *> *seed = [self.queueSeed copy];
        [self.queueSeed removeAllObjects];
        [self handlePaths:seed];
    }
}

- (void)applicationWillTerminate:(NSNotification *)n
{
    (void)n;
    [[NSDistributedNotificationCenter defaultCenter] removeObserver:self];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender
{
    (void)sender;
    return YES;
}

- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls
{
    (void)app;
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (NSURL *u in urls) {
        if (u.isFileURL && u.path.length) [paths addObject:u.path];
    }
    [self handlePaths:paths];
}

- (void)application:(NSApplication *)app openFiles:(NSArray<NSString *> *)filenames
{
    (void)app;
    [self handlePaths:filenames];
    [app replyToOpenOrPrint:NSApplicationDelegateReplySuccess];
}

- (void)externalOpen:(NSNotification *)note
{
    NSArray *paths = note.userInfo[@"paths"];
    if (![paths isKindOfClass:[NSArray class]]) return;
    [NSApp activateIgnoringOtherApps:YES];
    [self.window makeKeyAndOrderFront:nil];
    [self handlePaths:paths];
}

/* ---------------- file intake & render queue ----------------------- */

- (void)handlePaths:(NSArray<NSString *> *)paths
{
    if (paths.count == 0) return;
    if (!self.window && !getenv("STC_HEADLESS")) {
        [self.queueSeed addObjectsFromArray:paths];
        return;
    }

    NSMutableArray<NSString *> *accepted = [NSMutableArray array];
    for (NSString *p in paths) {
        BOOL isDir = NO;
        if (![[NSFileManager defaultManager] fileExistsAtPath:p isDirectory:&isDir]) continue;
        if (isDir || !PathLooksLikeImage(p)) continue;
        [accepted addObject:p];
    }
    if (accepted.count == 0) {
        if (!getenv("STC_HEADLESS")) {
            NSAlert *a = [[NSAlert alloc] init];
            a.messageText = @"没有可处理的图像文件";
            a.informativeText = @"收到传来的文件，但没有本应用支持的图像格式（JPEG / TIFF / NEF / HEIF / PNG）。";
            [a runModal];
        }
        return;
    }

    for (NSString *p in accepted) {
        STCJob *j = [STCJob new];
        j.sourcePath = p;
        j.state = STCJobQueued;
        [self.jobs addObject:j];
    }
    [self refreshTable];
    [self runQueue];
}

static BOOL gQueueRunning = NO;

- (void)runQueue
{
    if (gQueueRunning) return;
    NSInteger first = NSNotFound;
    for (NSInteger i = 0; i < (NSInteger)self.jobs.count; i++) {
        if (self.jobs[i].state == STCJobQueued) { first = i; break; }
    }
    if (first == NSNotFound) return;
    gQueueRunning = YES;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSInteger idx = first;
        while (idx != NSNotFound && idx < (NSInteger)self.jobs.count) {
            [self renderJob:self.jobs[idx]];
            __block NSInteger nextIdx = NSNotFound;
            if (!getenv("STC_HEADLESS")) {
                dispatch_sync(dispatch_get_main_queue(), ^{
                    [self refreshTable];
                    for (NSInteger i = 0; i < (NSInteger)self.jobs.count; i++) {
                        if (self.jobs[i].state == STCJobQueued) { nextIdx = i; break; }
                    }
                });
            } else {
                for (NSInteger i = 0; i < (NSInteger)self.jobs.count; i++) {
                    if (self.jobs[i].state == STCJobQueued) { nextIdx = i; break; }
                }
            }
            idx = nextIdx;
        }
        dispatch_async(dispatch_get_main_queue(), ^{ gQueueRunning = NO; });
    });
}

- (void)renderJob:(STCJob *)job
{
    __block NSString *bg = @"soft";
    __block double scale = 1.0;
    __block BOOL prefSameFolder = YES;
    if (getenv("STC_HEADLESS")) {
        bg = self.currentBg;
        scale = self.currentScale;
        prefSameFolder = self.outputSameFolder;
    } else {
        dispatch_sync(dispatch_get_main_queue(), ^{
            job.state = STCJobRendering;
            bg = self.currentBg;
            scale = self.currentScale;
            prefSameFolder = self.outputSameFolder;
            [self refreshTable];
        });
    }

    BOOL srcWritable = [[NSFileManager defaultManager] isWritableFileAtPath:
                        [job.sourcePath stringByDeletingLastPathComponent]];
    BOOL sameFolder = prefSameFolder && srcWritable;
    job.outputPath = DeriveOutputPath(job.sourcePath, sameFolder);

    NSDictionary *props = SourceProperties(job.sourcePath);
    STCExifOverrides *ov = ExtractExifOverrides(props);
    job.exifSummary = [ov summaryLine];

    BOOL isJPEG = PathIsJPEG(job.sourcePath);
    NSString *renderInput = job.sourcePath;
    NSString *tmp = nil;
    if (!isJPEG) {
        tmp = TranscodeToJPEG(job.sourcePath);
        if (!tmp) {
            job.state = STCJobFailed;
            job.errorText = @"无法解码该图像（RAW 格式需要 macOS 系统支持）";
            if (getenv("STC_HEADLESS")) {
                printf("FAIL %s: %s\n", job.sourcePath.UTF8String, job.errorText.UTF8String);
            }
            return;
        }
        renderInput = tmp;
    }

    job.errorText = RunCardgen(renderInput, job.outputPath, bg, scale, ov, !isJPEG);
    if (tmp) [[NSFileManager defaultManager] removeItemAtPath:tmp error:nil];

    if (job.errorText) {
        job.state = STCJobFailed;
        if (getenv("STC_HEADLESS")) {
            printf("FAIL %s: %s\n", job.sourcePath.UTF8String, job.errorText.UTF8String);
        }
    } else {
        job.state = STCJobDone;
        if (!getenv("STC_HEADLESS")) {
            job.preview = [[NSImage alloc] initWithContentsOfFile:job.outputPath];
        } else {
            printf("OK %s -> %s (%s)\n",
                   job.sourcePath.UTF8String,
                   job.outputPath.UTF8String,
                   job.exifSummary.UTF8String ?: "");
        }
    }
}

/* ---------------- user actions ------------------------------------- */

- (void)settingChanged:(id)sender { (void)sender; [self savePrefs]; }

- (void)scaleChanged:(id)sender
{
    (void)sender;
    self.scaleLabel.stringValue =
        [NSString stringWithFormat:@"%.2f×", self.scaleSlider.doubleValue];
    [self savePrefs];
}

- (void)rebuildAll:(id)sender
{
    (void)sender;
    if (self.jobs.count == 0) return;
    for (STCJob *j in self.jobs) {
        if (j.state == STCJobDone && j.outputPath) {
            [[NSFileManager defaultManager] removeItemAtPath:j.outputPath error:nil];
        }
        j.state = STCJobQueued;
        j.errorText = nil;
        j.preview = nil;
        j.outputPath = nil;
    }
    [self refreshTable];
    [self runQueue];
}

- (void)registerNXAction:(id)sender
{
    (void)sender;
    if (IsNXStudioRunning()) {
        NSAlert *ask = [[NSAlert alloc] init];
        ask.messageText = @"请先退出尼康工坊（NX Studio）";
        ask.informativeText = @"检测到尼康工坊正在运行。它在退出时会用内存中的旧配置覆盖「打开方式」列表，因此需要先退出再写入注册项。";
        [ask addButtonWithTitle:@"退出尼康工坊并注册"];
        [ask addButtonWithTitle:@"取消"];
        if ([ask runModal] != NSAlertFirstButtonReturn) return;
        if (!QuitNXStudioGracefully()) {
            NSAlert *fail = [[NSAlert alloc] init];
            fail.alertStyle = NSAlertStyleWarning;
            fail.messageText = @"未能自动退出尼康工坊";
            fail.informativeText = @"请先手动关闭尼康工坊（检查是否有未保存弹窗），然后再点击「注册到 NX Studio」。";
            [fail runModal];
            return;
        }
    }

    NSString *err = nil;
    BOOL ok = RegisterAppInNXStudio(&err);
    [self refreshNXButton];

    NSAlert *a = [[NSAlert alloc] init];
    if (ok) {
        a.messageText = @"已注册到 Nikon NX Studio";
        a.informativeText = @"已将 See Through Camera 写入尼康工坊的「打开方式 / 其他应用」列表。\n\n下次启动尼康工坊后，选中照片点击工具栏「其他应用」或「文件 → 打开方式 → See Through Camera」即可自动读取 EXIF 并导出回屏卡。";
    } else {
        a.alertStyle = NSAlertStyleWarning;
        a.messageText = @"注册失败";
        a.informativeText = err ?: @"未知错误";
    }
    [a runModal];
}

- (void)openSelected:(id)sender
{
    (void)sender;
    NSInteger i = (self.table.clickedRow >= 0) ? self.table.clickedRow : self.table.selectedRow;
    if (i < 0 || i >= (NSInteger)self.jobs.count) return;
    STCJob *j = self.jobs[i];
    if (j.state == STCJobDone && j.outputPath) {
        [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:j.outputPath]];
    }
}

- (void)btnReveal:(id)sender
{
    NSInteger i = [sender tag];
    if (i < 0 || i >= (NSInteger)self.jobs.count) return;
    STCJob *j = self.jobs[i];
    if (j.state == STCJobDone && j.outputPath) {
        [[NSWorkspace sharedWorkspace]
            activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:j.outputPath]]];
    }
}

- (void)btnOpen:(id)sender
{
    NSInteger i = [sender tag];
    if (i < 0 || i >= (NSInteger)self.jobs.count) return;
    STCJob *j = self.jobs[i];
    if (j.state == STCJobDone && j.outputPath) {
        [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:j.outputPath]];
    }
}

- (void)openPanel:(id)sender
{
    (void)sender;
    NSOpenPanel *p = [NSOpenPanel openPanel];
    p.allowsMultipleSelection = YES;
    p.canChooseDirectories = NO;
    p.allowedContentTypes = @[UTTypeImage];
    if ([p runModal] == NSModalResponseOK) {
        NSMutableArray<NSString *> *paths = [NSMutableArray array];
        for (NSURL *u in p.URLs) {
            if (u.path.length) [paths addObject:u.path];
        }
        [self handlePaths:paths];
    }
}

/* ---------------- table view --------------------------------------- */

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tv
{
    (void)tv;
    return (NSInteger)self.jobs.count;
}

- (NSView *)tableView:(NSTableView *)tv viewForTableColumn:(NSTableColumn *)c row:(NSInteger)row
{
    (void)tv; (void)c;
    STCJob *j = self.jobs[row];

    NSView *cell = [NSView new];
    cell.identifier = @"jobcell";

    NSBox *thumbBox = [[NSBox alloc] init];
    thumbBox.translatesAutoresizingMaskIntoConstraints = NO;
    thumbBox.boxType = NSBoxCustom;
    thumbBox.fillColor = [COL_PANEL colorWithAlphaComponent:0.9];
    thumbBox.borderColor = COL_LINE;
    thumbBox.borderWidth = 1;
    thumbBox.cornerRadius = 6;

    NSImageView *thumb = [[NSImageView alloc] init];
    thumb.translatesAutoresizingMaskIntoConstraints = NO;
    thumb.imageScaling = NSImageScaleProportionallyUpOrDown;
    if (j.state == STCJobDone && j.preview) {
        thumb.image = j.preview;
    } else {
        NSString *sym = (j.state == STCJobRendering) ? @"hourglass" : @"photo";
        thumb.image = [NSImage imageWithSystemSymbolName:sym accessibilityDescription:nil];
        thumb.contentTintColor = COL_DIM;
    }
    [thumbBox addSubview:thumb];
    [NSLayoutConstraint activateConstraints:@[
        [thumb.centerXAnchor constraintEqualToAnchor:thumbBox.centerXAnchor],
        [thumb.centerYAnchor constraintEqualToAnchor:thumbBox.centerYAnchor],
        [thumb.widthAnchor constraintLessThanOrEqualToAnchor:thumbBox.widthAnchor constant:-4],
        [thumb.heightAnchor constraintLessThanOrEqualToAnchor:thumbBox.heightAnchor constant:-4],
    ]];

    NSFont *mono11 = [NSFont fontWithName:@"JetBrains Mono" size:11]
                     ?: [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
    NSFont *mono10 = [NSFont fontWithName:@"JetBrains Mono" size:10]
                     ?: [NSFont monospacedSystemFontOfSize:10 weight:NSFontWeightRegular];

    NSTextField *name = [self label:j.sourcePath.lastPathComponent font:mono11 color:COL_INK];
    name.translatesAutoresizingMaskIntoConstraints = NO;

    NSString *exifText = j.exifSummary.length ? j.exifSummary
                         : ((j.state == STCJobDone || j.state == STCJobFailed) ? @"未读取到 EXIF 机型/拍摄参数" : @"读取 EXIF…");
    NSTextField *exifLbl = [self label:exifText font:mono10 color:COL_DIM];
    exifLbl.translatesAutoresizingMaskIntoConstraints = NO;

    NSString *statusText;
    NSColor *statusColor;
    switch (j.state) {
        case STCJobQueued:    statusText = @"排队中"; statusColor = COL_DIM; break;
        case STCJobRendering: statusText = @"渲染中…"; statusColor = COL_DIM; break;
        case STCJobDone:      statusText = @"已导出"; statusColor = COL_OK;  break;
        default:              statusText = [@"失败：" stringByAppendingString:(j.errorText ?: @"未知错误")];
                              statusColor = COL_ERR; break;
    }
    NSTextField *status = [self label:statusText font:[NSFont systemFontOfSize:11] color:statusColor];
    status.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField *out = [self label:(j.outputPath ?: @"") font:mono10 color:COL_DIM];
    out.translatesAutoresizingMaskIntoConstraints = NO;

    [cell addSubview:thumbBox];
    [cell addSubview:name];
    [cell addSubview:exifLbl];
    [cell addSubview:status];
    [cell addSubview:out];

    NSMutableArray<NSLayoutConstraint *> *cons = [NSMutableArray arrayWithArray:@[
        [thumbBox.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:2],
        [thumbBox.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
        [thumbBox.widthAnchor constraintEqualToConstant:152],
        [thumbBox.heightAnchor constraintEqualToConstant:98],

        [name.leadingAnchor constraintEqualToAnchor:thumbBox.trailingAnchor constant:14],
        [name.topAnchor constraintEqualToAnchor:thumbBox.topAnchor constant:10],

        [exifLbl.leadingAnchor constraintEqualToAnchor:name.leadingAnchor],
        [exifLbl.topAnchor constraintEqualToAnchor:name.bottomAnchor constant:4],

        [status.leadingAnchor constraintEqualToAnchor:name.leadingAnchor],
        [status.topAnchor constraintEqualToAnchor:exifLbl.bottomAnchor constant:6],

        [out.leadingAnchor constraintEqualToAnchor:name.leadingAnchor],
        [out.topAnchor constraintEqualToAnchor:status.bottomAnchor constant:3],
    ]];

    if (j.state == STCJobDone) {
        NSButton *reveal = [NSButton buttonWithTitle:@"在 Finder 中显示"
                                              target:self action:@selector(btnReveal:)];
        reveal.tag = row;
        reveal.translatesAutoresizingMaskIntoConstraints = NO;
        reveal.bezelStyle = NSBezelStyleRounded;
        reveal.font = [NSFont systemFontOfSize:11];
        reveal.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];

        NSButton *open = [NSButton buttonWithTitle:@"预览"
                                            target:self action:@selector(btnOpen:)];
        open.tag = row;
        open.translatesAutoresizingMaskIntoConstraints = NO;
        open.bezelStyle = NSBezelStyleRounded;
        open.font = [NSFont systemFontOfSize:11];
        open.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];

        [cell addSubview:reveal];
        [cell addSubview:open];
        [cons addObjectsFromArray:@[
            [reveal.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-4],
            [reveal.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
            [open.trailingAnchor constraintEqualToAnchor:reveal.leadingAnchor constant:-6],
            [open.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
            [name.trailingAnchor constraintLessThanOrEqualToAnchor:open.leadingAnchor constant:-12],
            [exifLbl.trailingAnchor constraintLessThanOrEqualToAnchor:open.leadingAnchor constant:-12],
            [out.trailingAnchor constraintLessThanOrEqualToAnchor:open.leadingAnchor constant:-12],
        ]];
    } else {
        [cons addObjectsFromArray:@[
            [name.trailingAnchor constraintLessThanOrEqualToAnchor:cell.trailingAnchor constant:-8],
            [exifLbl.trailingAnchor constraintLessThanOrEqualToAnchor:cell.trailingAnchor constant:-8],
            [status.trailingAnchor constraintLessThanOrEqualToAnchor:cell.trailingAnchor constant:-8],
            [out.trailingAnchor constraintLessThanOrEqualToAnchor:cell.trailingAnchor constant:-8],
        ]];
    }

    [NSLayoutConstraint activateConstraints:cons];
    return cell;
}

@end

/* ------------------------------------------------------------------ */
/* menus                                                               */
/* ------------------------------------------------------------------ */
static void InstallMenu(AppDeleg *deleg)
{
    NSMenu *main = [[NSMenu alloc] init];

    NSMenuItem *appItem = [[NSMenuItem alloc] init];
    NSMenu *appMenu = [[NSMenu alloc] init];
    [appMenu addItemWithTitle:@"关于 See Through Camera"
                       action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *regItem = [appMenu addItemWithTitle:@"注册到 Nikon NX Studio…"
                                             action:@selector(registerNXAction:)
                                      keyEquivalent:@""];
    regItem.target = deleg;
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"隐藏" action:@selector(hide:) keyEquivalent:@"h"];
    [appMenu addItemWithTitle:@"退出 See Through Camera"
                       action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = appMenu;
    [main addItem:appItem];

    NSMenuItem *fileItem = [[NSMenuItem alloc] init];
    NSMenu *fileMenu = [[NSMenu alloc] initWithTitle:@"文件"];
    NSMenuItem *openItem = [fileMenu addItemWithTitle:@"打开照片…"
                                               action:@selector(openPanel:)
                                        keyEquivalent:@"o"];
    openItem.target = deleg;
    fileItem.submenu = fileMenu;
    [main addItem:fileItem];

    NSApp.mainMenu = main;
}

/* ------------------------------------------------------------------ */
/* main                                                                */
/* ------------------------------------------------------------------ */
static NSArray<NSString *> *ArgvFiles(int argc, const char *argv[])
{
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (int i = 1; i < argc; i++) {
        NSString *a = [NSString stringWithUTF8String:argv[i]];
        if ([a hasPrefix:@"-"]) continue;
        if ([[NSFileManager defaultManager] fileExistsAtPath:a]) [out addObject:a];
    }
    return out;
}

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        /* CLI utility flag: --register-nx */
        for (int i = 1; i < argc; i++) {
            if (strcmp(argv[i], "--register-nx") == 0) {
                NSString *err = nil;
                if (RegisterAppInNXStudio(&err)) {
                    printf("Registered %s in Nikon NX Studio.\n", CurrentAppBundlePath().UTF8String);
                    return 0;
                }
                fprintf(stderr, "error: %s\n", (err ?: @"registration failed").UTF8String);
                return 1;
            }
        }

        NSArray<NSString *> *files = ArgvFiles(argc, argv);

        /* headless mode: render files and exit (used for CI / automated verification) */
        if (getenv("STC_HEADLESS")) {
            AppDeleg *d = [AppDeleg new];
            for (NSString *f in files) {
                STCJob *j = [STCJob new];
                j.sourcePath = f;
                j.state = STCJobQueued;
                [d.jobs addObject:j];
            }
            int failed = 0;
            for (STCJob *j in d.jobs) {
                [d renderJob:j];
                if (j.state == STCJobFailed) failed++;
            }
            return failed ? 1 : 0;
        }

        /* single-instance forwarding when invoked via CLI argv */
        if (files.count > 0) {
            NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
            if (bid.length) {
                for (NSRunningApplication *app in
                     [NSRunningApplication runningApplicationsWithBundleIdentifier:bid]) {
                    if (app.processIdentifier == getpid()) continue;
                    [[NSDistributedNotificationCenter defaultCenter]
                        postNotificationName:kOpenFilesNote
                                      object:nil
                                    userInfo:@{@"paths": files}
                          deliverImmediately:YES];
                    return 0;
                }
            }
        }

        AppDeleg *deleg = [[AppDeleg alloc] init];
        NSApplication *app = [NSApplication sharedApplication];
        app.delegate = deleg;
        app.activationPolicy = NSApplicationActivationPolicyRegular;
        RegisterBundledFonts();
        if (files.count) [deleg.queueSeed addObjectsFromArray:files];
        InstallMenu(deleg);
        [app run];
        return 0;
    }
}
