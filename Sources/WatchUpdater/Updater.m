#import "WatchUpdater.h"
#import <AppKit/AppKit.h>
#import <dispatch/dispatch.h>
#import <objc/runtime.h>
#include <stdlib.h>
#include <string.h>

@class SPUUpdater;
@class SUAppcastItem;

// Sparkle 2.10's public Objective-C ABI, resolved only after loading the framework.
// These declarations introduce no Sparkle class or symbol references to the linker.
@interface SPUStandardUpdaterController : NSObject
- (instancetype)initWithStartingUpdater:(BOOL)startUpdater
                       updaterDelegate:(nullable id)updaterDelegate
                    userDriverDelegate:(nullable id)userDriverDelegate;
@property (nonatomic, readonly) SPUUpdater *updater;
- (void)checkForUpdates:(nullable id)sender;
@end

@interface SPUUpdater : NSObject
@property (nonatomic) BOOL automaticallyChecksForUpdates;
@property (nonatomic) BOOL automaticallyDownloadsUpdates;
@property (nonatomic) BOOL sendsSystemProfile;
@property (nonatomic, readonly) BOOL canCheckForUpdates;
@property (nonatomic, readonly) BOOL sessionInProgress;
- (BOOL)startUpdater:(NSError * __autoreleasing _Nullable *)error;
@end

@interface SUAppcastItem : NSObject
@property (nonatomic, readonly, nullable) NSString *displayVersionString;
@end

@class AWUpdaterDelegate;

static NSBundle *gSparkleBundle;
static SPUStandardUpdaterController *gUpdaterController;
static AWUpdaterDelegate *gUpdaterDelegate;
static SPUUpdater *gUpdater;
static NSString *gState = @"unavailable";
static NSString *gMessage = @"更新服务尚未初始化。";
static NSString *gVersion;
static BOOL gEnabled;
static BOOL gPermanentlyDisabled;
static BOOL gCanCheck;
static NSError *gNoUpdateError;
static AWUpdaterStatusCallback gStatusCallback;
static void *kCanCheckContext = &kCanCheckContext;

static NSString *AWSerializeStatusLocked(void) {
    NSMutableDictionary *fields = [@{
        @"state": gState ?: @"unavailable",
        @"message": gMessage ?: @"无法读取更新状态。",
        @"can_check": @(gCanCheck)
    } mutableCopy];
    if (gVersion != nil) fields[@"version"] = gVersion;
    NSData *json = [NSJSONSerialization dataWithJSONObject:fields options:0 error:NULL];
    NSString *text = json == nil ? nil : [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    return text ?: @"{\"state\":\"error\",\"message\":\"无法序列化更新状态。\",\"can_check\":false}";
}

static void AWNotifyCallback(NSString *json) {
    AWUpdaterStatusCallback callback = NULL;
    @synchronized ([NSObject class]) {
        callback = gStatusCallback;
    }
    if (callback == NULL) return;
    if ([NSThread isMainThread]) {
        callback(json.UTF8String);
    } else {
        NSString *copy = [json copy];
        dispatch_async(dispatch_get_main_queue(), ^{
            AWUpdaterStatusCallback current = NULL;
            @synchronized ([NSObject class]) {
                current = gStatusCallback;
            }
            if (current != NULL) current(copy.UTF8String);
        });
    }
}

static void AWSetStatus(NSString *state, NSString *message, NSString * _Nullable version, BOOL canCheck) {
    NSString *json = nil;
    @synchronized ([NSObject class]) {
        gState = [state copy];
        gMessage = [message copy];
        gVersion = [version copy];
        gCanCheck = canCheck;
        json = AWSerializeStatusLocked();
    }
    AWNotifyCallback(json);
}

static BOOL AWIsEnabled(void) {
    @synchronized ([NSObject class]) {
        return gEnabled;
    }
}

@interface AWUpdaterDelegate : NSObject
@end

@implementation AWUpdaterDelegate

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context {
    if (context != kCanCheckContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    if (!AWIsEnabled() || gUpdater == nil) return;
    NSString *json = nil;
    @synchronized ([NSObject class]) {
        gCanCheck = gUpdater.canCheckForUpdates;
        json = AWSerializeStatusLocked();
    }
    AWNotifyCallback(json);
}

- (BOOL)updater:(SPUUpdater *)updater mayPerformUpdateCheck:(NSInteger)updateCheck error:(NSError * __autoreleasing _Nullable *)error {
    (void)updater;
    // SPUUpdateCheckUpdates is 0 in Sparkle 2.10. Decline background/probe checks
    // even if a preference is changed outside this bridge while it is running.
    if (AWIsEnabled() && updateCheck == 0) return YES;
    if (error != NULL) {
        *error = [NSError errorWithDomain:@"AppsWatchUpdater" code:1 userInfo:@{
            NSLocalizedDescriptionKey: @"仅支持手动检查更新。"
        }];
    }
    return NO;
}

- (BOOL)updaterShouldPromptForPermissionToCheckForUpdates:(SPUUpdater *)updater {
    (void)updater;
    return NO;
}

- (NSArray<NSString *> *)allowedSystemProfileKeysForUpdater:(SPUUpdater *)updater {
    (void)updater;
    return @[];
}

- (void)updater:(SPUUpdater *)updater didFindValidUpdate:(SUAppcastItem *)item {
    if (!AWIsEnabled()) return;
    NSString *version = item.displayVersionString;
    NSString *msg = version.length
        ? [NSString stringWithFormat:@"发现新版本 %@。", version]
        : @"发现可用更新。";
    AWSetStatus(@"available", msg, version, updater.canCheckForUpdates);
}

- (void)updaterDidNotFindUpdate:(SPUUpdater *)updater error:(NSError *)error {
    if (!AWIsEnabled()) return;
    gNoUpdateError = error;
    AWSetStatus(@"current", @"当前已是最新版本。", nil, updater.canCheckForUpdates);
}

- (BOOL)updaterShouldRelaunchApplication:(SPUUpdater *)updater {
    (void)updater;
    return AWIsEnabled();
}

- (void)updater:(SPUUpdater *)updater didAbortWithError:(NSError *)error {
    if (!AWIsEnabled() || [error isEqual:gNoUpdateError]) return;
    AWSetStatus(@"error", error.localizedDescription.length ? error.localizedDescription : @"检查更新失败。", nil, updater.canCheckForUpdates);
}

- (void)updater:(SPUUpdater *)updater didFinishUpdateCycleForUpdateCheck:(NSInteger)updateCheck error:(NSError * _Nullable)error {
    (void)updateCheck;
    if (!AWIsEnabled()) return;
    NSString *json = nil;
    @synchronized ([NSObject class]) {
        gCanCheck = updater.canCheckForUpdates;
        if (error != nil && ![error isEqual:gNoUpdateError]) {
            gState = @"error";
            gMessage = error.localizedDescription.length ? error.localizedDescription : @"检查更新失败。";
            gVersion = nil;
        } else if ([gState isEqualToString:@"checking"]) {
            gState = @"ready";
            gMessage = @"更新会话已结束，可再次检查更新。";
            gVersion = nil;
        }
        json = AWSerializeStatusLocked();
    }
    AWNotifyCallback(json);
}

@end

void aw_updater_initialize(bool enabled, AWUpdaterStatusCallback _Nullable callback) {
    @synchronized ([NSObject class]) {
        gStatusCallback = callback;
        if (!enabled || getenv("APPSWATCH_DISABLE_UPDATES") != NULL || getenv("APPSWATCH_HOME") != NULL || gPermanentlyDisabled) {
            gEnabled = NO;
            gPermanentlyDisabled = YES;
            gState = @"disabled";
            gMessage = @"测试实例中已停用更新。";
            gVersion = nil;
            gCanCheck = NO;
        }
    }
    if (gPermanentlyDisabled) {
        AWSetStatus(@"disabled", @"测试实例中已停用更新。", nil, NO);
        return;
    }
    if (![NSThread isMainThread]) {
        AWSetStatus(@"error", @"更新初始化必须在主线程执行。", nil, NO);
        return;
    }

    @synchronized ([NSObject class]) {
        gEnabled = YES;
        if (gUpdaterController != nil) {
            NSString *json = AWSerializeStatusLocked();
            AWNotifyCallback(json);
            return;
        }
    }

    NSBundle *mainBundle = NSBundle.mainBundle;
    if (![mainBundle.bundleURL.pathExtension.lowercaseString isEqualToString:@"app"]) {
        AWSetStatus(@"unavailable", @"需要通过打包后的 macOS 应用运行以支持应用内更新。", nil, NO);
        return;
    }

    id feedURL = [mainBundle objectForInfoDictionaryKey:@"SUFeedURL"];
    id publicKey = [mainBundle objectForInfoDictionaryKey:@"SUPublicEDKey"];
    if (![feedURL isKindOfClass:[NSString class]] || [feedURL length] == 0) {
        AWSetStatus(@"unavailable", @"应用 Info.plist 缺少 SUFeedURL 配置。", nil, NO);
        return;
    }
    if (![publicKey isKindOfClass:[NSString class]] || [publicKey length] == 0) {
        AWSetStatus(@"unavailable", @"应用 Info.plist 缺少 SUPublicEDKey 配置。", nil, NO);
        return;
    }

    NSString *frameworksPath = mainBundle.privateFrameworksPath;
    NSString *sparklePath = frameworksPath.length ? [frameworksPath stringByAppendingPathComponent:@"Sparkle.framework"] : nil;
    if (sparklePath == nil || ![[NSFileManager defaultManager] fileExistsAtPath:sparklePath]) {
        AWSetStatus(@"unavailable", @"当前应用未内嵌 Sparkle.framework。", nil, NO);
        return;
    }

    NSError *loadError = nil;
    NSBundle *sparkleBundle = [NSBundle bundleWithPath:sparklePath];
    if (sparkleBundle == nil || ![sparkleBundle loadAndReturnError:&loadError]) {
        NSString *detail = loadError.localizedDescription.length ? loadError.localizedDescription : @"无法加载框架。";
        AWSetStatus(@"unavailable", [NSString stringWithFormat:@"Sparkle.framework 不可用：%@", detail], nil, NO);
        return;
    }

    Class controllerClass = NSClassFromString(@"SPUStandardUpdaterController");
    if (controllerClass == Nil ||
        ![controllerClass instancesRespondToSelector:@selector(initWithStartingUpdater:updaterDelegate:userDriverDelegate:)] ||
        ![controllerClass instancesRespondToSelector:@selector(updater)] ||
        ![controllerClass instancesRespondToSelector:@selector(checkForUpdates:)]) {
        AWSetStatus(@"unavailable", @"内嵌的 Sparkle 框架缺少所需的 Sparkle 2 控制器接口。", nil, NO);
        return;
    }

    AWUpdaterDelegate *delegate = [[AWUpdaterDelegate alloc] init];
    SPUStandardUpdaterController *controller = [[controllerClass alloc] initWithStartingUpdater:NO updaterDelegate:delegate userDriverDelegate:nil];
    if (controller == nil) {
        AWSetStatus(@"unavailable", @"无法创建 Sparkle 更新控制器。", nil, NO);
        return;
    }

    SPUUpdater *updater = controller.updater;
    if (![updater respondsToSelector:@selector(startUpdater:)] ||
        ![updater respondsToSelector:@selector(setAutomaticallyChecksForUpdates:)] ||
        ![updater respondsToSelector:@selector(setAutomaticallyDownloadsUpdates:)] ||
        ![updater respondsToSelector:@selector(setSendsSystemProfile:)] ||
        ![updater respondsToSelector:@selector(canCheckForUpdates)] ||
        ![updater respondsToSelector:@selector(sessionInProgress)]) {
        AWSetStatus(@"unavailable", @"内嵌的 Sparkle 更新器接口不兼容。", nil, NO);
        return;
    }
    updater.automaticallyChecksForUpdates = NO;
    updater.automaticallyDownloadsUpdates = NO;
    updater.sendsSystemProfile = NO;

    NSError *startError = nil;
    if (![updater startUpdater:&startError]) {
        NSString *detail = startError.localizedDescription.length ? startError.localizedDescription : @"Sparkle 启动失败。";
        AWSetStatus(@"unavailable", [NSString stringWithFormat:@"Sparkle 无法启动：%@", detail], nil, NO);
        return;
    }

    [(NSObject *)updater addObserver:delegate
                          forKeyPath:@"canCheckForUpdates"
                             options:NSKeyValueObservingOptionNew
                             context:kCanCheckContext];

    @synchronized ([NSObject class]) {
        gSparkleBundle = sparkleBundle;
        gUpdaterDelegate = delegate;
        gUpdaterController = controller;
        gUpdater = updater;
    }
    AWSetStatus(@"ready", @"已就绪，可手动检查更新。", nil, updater.canCheckForUpdates);
}

void aw_updater_check(void) {
    if (![NSThread isMainThread]) {
        AWSetStatus(@"error", @"检查更新必须在主线程执行。", nil, NO);
        return;
    }

    if (!AWIsEnabled()) {
        AWSetStatus(@"disabled", @"测试实例中已停用更新。", nil, NO);
        return;
    }

    if (gUpdaterController == nil || gUpdater == nil) return;
    if (!gUpdater.canCheckForUpdates) return;

    if (!gUpdater.sessionInProgress) {
        gNoUpdateError = nil;
        AWSetStatus(@"checking", @"正在检查更新…", nil, NO);
    }

    // Menu bar apps (LSUIElement) should activate before showing Sparkle's window.
    [NSApp activateIgnoringOtherApps:YES];
    [gUpdaterController checkForUpdates:nil];
}

char * _Nonnull aw_updater_status(void) {
    @autoreleasepool {
        NSString *text = nil;
        @synchronized ([NSObject class]) {
            if (NSThread.isMainThread && gEnabled && gUpdater != nil) {
                gCanCheck = gUpdater.canCheckForUpdates;
            }
            text = AWSerializeStatusLocked();
        }
        return strdup(text.UTF8String);
    }
}
