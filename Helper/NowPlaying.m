// 读取系统「正在播放」（MediaRemote 私有框架）。
// macOS 15.4 起只有 Apple 自己的进程能用它，所以这个库由 /usr/bin/perl 加载运行：
//   perl 调 np_stream：播放内容变化时往 stdout 写一行 JSON
//   perl 调 np_command：读环境变量 NP_COMMAND 发送播放控制命令
#import <Foundation/Foundation.h>
#include <dlfcn.h>

typedef void (*GetInfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*GetIsPlayingFn)(dispatch_queue_t, void (^)(Boolean));
typedef void (*GetClientFn)(dispatch_queue_t, void (^)(id));
typedef CFStringRef (*ClientBundleFn)(id);
typedef Boolean (*SendCommandFn)(int, CFDictionaryRef);

static void *framework(void) {
    static void *handle;
    if (!handle) handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
    return handle;
}

static void emit(NSDictionary *object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    if (!data) return;
    fwrite(data.bytes, 1, data.length, stdout);
    fputc('\n', stdout);
    fflush(stdout);
}

typedef void (*RegisterFn)(dispatch_queue_t);

static GetInfoFn getInfo;
static GetIsPlayingFn getIsPlaying;
static GetClientFn getClient;
static ClientBundleFn clientBundle;
static dispatch_queue_t callbackQueue;   // MediaRemote 回调用
static dispatch_queue_t workQueue;       // 读取并输出用（会等回调，不能和回调同一个队列）
static NSString *lastKey;
static BOOL refreshPending;

static void refresh(void);

/// 短时间内连续来好几个通知时只读一次
static void scheduleRefresh(void) {
    dispatch_async(workQueue, ^{
        if (refreshPending) return;
        refreshPending = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), workQueue, ^{
            refreshPending = NO;
            refresh();
        });
    });
}

// 只在播放内容变化时输出（MediaRemote 的变化通知），不再每秒轮询。
// 进度由刘海岛按时间自己推算；暂停、拖动、换歌都会触发通知。
void np_stream(void *unused1, void *unused2) {
    getInfo = (GetInfoFn)dlsym(framework(), "MRMediaRemoteGetNowPlayingInfo");
    getIsPlaying = (GetIsPlayingFn)dlsym(framework(), "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    getClient = (GetClientFn)dlsym(framework(), "MRMediaRemoteGetNowPlayingClient");
    clientBundle = (ClientBundleFn)dlsym(framework(), "MRNowPlayingClientGetBundleIdentifier");
    RegisterFn registerFn = (RegisterFn)dlsym(framework(), "MRMediaRemoteRegisterForNowPlayingNotifications");
    if (!getInfo || !getIsPlaying || !registerFn) { emit(@{@"error": @"no MediaRemote"}); exit(1); }

    callbackQueue = dispatch_queue_create("np.callback", DISPATCH_QUEUE_SERIAL);
    workQueue = dispatch_queue_create("np.work", DISPATCH_QUEUE_SERIAL);

    registerFn(dispatch_get_main_queue());
    for (NSString *name in @[
        @"kMRMediaRemoteNowPlayingInfoDidChangeNotification",
        @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
        @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
    ]) {
        [[NSNotificationCenter defaultCenter] addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            scheduleRefresh();
        }];
    }

    // 刘海岛退出时跟着退出（不再每秒写输出，靠 SIGPIPE 发现不了）
    static dispatch_source_t parentWatch;
    parentWatch = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, getppid(), DISPATCH_PROC_EXIT, workQueue);
    dispatch_source_set_event_handler(parentWatch, ^{ exit(0); });
    dispatch_resume(parentWatch);
    if (getppid() == 1) exit(0);

    // 保险：万一漏了通知，每 15 秒校准一次
    static dispatch_source_t safety;
    safety = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, workQueue);
    dispatch_source_set_timer(safety, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), 15 * NSEC_PER_SEC, 2 * NSEC_PER_SEC);
    dispatch_source_set_event_handler(safety, ^{ refresh(); });
    dispatch_resume(safety);

    dispatch_async(workQueue, ^{ refresh(); });
    CFRunLoopRun();
}

static void refresh(void) {
    {
        @autoreleasepool {
            dispatch_queue_t queue = callbackQueue;
            dispatch_semaphore_t done = dispatch_semaphore_create(0);
            __block NSDictionary *info = nil;
            __block BOOL playing = NO;
            __block NSString *bundle = @"";
            getInfo(queue, ^(CFDictionaryRef dict) {
                info = [(__bridge NSDictionary *)dict copy];
                dispatch_semaphore_signal(done);
            });
            dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
            getIsPlaying(queue, ^(Boolean value) {
                playing = value;
                dispatch_semaphore_signal(done);
            });
            dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
            if (getClient && clientBundle) {
                getClient(queue, ^(id client) {
                    if (client) {
                        CFStringRef s = clientBundle(client);
                        if (s) bundle = [(__bridge NSString *)s copy];
                    }
                    dispatch_semaphore_signal(done);
                });
                dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
            }

            NSString *title = info[@"kMRMediaRemoteNowPlayingInfoTitle"];
            if (title.length == 0) {
                lastKey = nil;
                emit(@{@"empty": @YES});
            } else {
                NSString *artist = info[@"kMRMediaRemoteNowPlayingInfoArtist"] ?: @"";
                NSString *album = info[@"kMRMediaRemoteNowPlayingInfoAlbum"] ?: @"";
                double duration = [info[@"kMRMediaRemoteNowPlayingInfoDuration"] doubleValue];
                double elapsed = [info[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] doubleValue];
                double rate = [info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] doubleValue];
                NSDate *stamp = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
                // elapsed 是 timestamp 那一刻的位置，换算到现在
                if (stamp && rate > 0) elapsed += [[NSDate date] timeIntervalSinceDate:stamp] * rate;

                NSMutableDictionary *out = [@{
                    @"title": title, @"artist": artist, @"album": album,
                    @"duration": @(duration), @"elapsed": @(elapsed),
                    @"playing": @(playing), @"bundle": bundle,
                } mutableCopy];
                NSString *key = [NSString stringWithFormat:@"%@|%@|%@|%@", bundle, title, artist, album];
                NSData *art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
                // 封面只在换歌后第一次拿到时发，省得每次都传一大串
                if (art.length > 0 && ![key isEqualToString:lastKey]) {
                    out[@"artwork"] = [art base64EncodedStringWithOptions:0];
                    lastKey = key;
                }
                emit(out);
            }
        }
    }
}

void np_command(void *unused1, void *unused2) {
    SendCommandFn send = (SendCommandFn)dlsym(framework(), "MRMediaRemoteSendCommand");
    const char *value = getenv("NP_COMMAND");
    if (send && value) send(atoi(value), NULL);
    // 给命令一点时间送出去
    usleep(200000);
    exit(0);
}
