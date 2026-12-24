// Loaded by /usr/bin/perl, which macOS still lets read the system's "Now Playing" information.
// Prints one JSON line per change and takes commands on stdin. Ends when stdin closes.
#import <CoreFoundation/CoreFoundation.h>
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <unistd.h>

static void (*getInfo)(dispatch_queue_t, void (^)(CFDictionaryRef));
static void (*getPlaying)(dispatch_queue_t, void (^)(Boolean));
static void (*getPID)(dispatch_queue_t, void (^)(int));
static Boolean (*sendCommand)(int, CFDictionaryRef);
static void (*seekTo)(double);
static NSString *lastArt, *lastLine;
static int generation;

static NSString *smallCover(NSData *d) {
    CGImageSourceRef s = CGImageSourceCreateWithData((__bridge CFDataRef)d, NULL);
    if (!s) return nil;
    CGImageRef i = CGImageSourceCreateThumbnailAtIndex(s, 0, (__bridge CFDictionaryRef)@{(id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @160});
    CFRelease(s);
    if (!i) return nil;
    NSMutableData *out = [NSMutableData data];
    CGImageDestinationRef w = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out, CFSTR("public.jpeg"), 1, NULL);
    CGImageDestinationAddImage(w, i, NULL);
    BOOL ok = CGImageDestinationFinalize(w);
    CFRelease(w); CGImageRelease(i);
    return ok ? [out base64EncodedStringWithOptions:0] : nil;
}

static void report(void) {
    int g = ++generation;
    dispatch_queue_t q = dispatch_get_main_queue();
    // Players send several changes at once. Answer the last one only.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), q, ^{
        if (g != generation) return;
        getPID(q, ^(int pid) { getPlaying(q, ^(Boolean playing) { getInfo(q, ^(CFDictionaryRef raw) {
            NSDictionary *i = (__bridge NSDictionary *)raw;
            NSString *(^str)(NSString *) = ^(NSString *k) { id v = i[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:k]]; return [v isKindOfClass:NSString.class] ? v : @""; };
            NSNumber *(^num)(NSString *) = ^(NSString *k) { id v = i[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:k]]; return [v isKindOfClass:NSNumber.class] ? v : @0; };
            NSMutableDictionary *o = [@{@"title": str(@"Title"), @"artist": str(@"Artist"), @"album": str(@"Album"), @"playing": playing ? @YES : @NO, @"pid": @(pid),
                                        @"duration": num(@"Duration"), @"elapsed": num(@"ElapsedTime")} mutableCopy];
            NSDate *t = i[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
            if ([t isKindOfClass:NSDate.class]) o[@"at"] = @(t.timeIntervalSince1970);
            NSData *art = i[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
            NSString *key = [NSString stringWithFormat:@"%@|%@|%lu", o[@"title"], o[@"artist"], (unsigned long)([art isKindOfClass:NSData.class] ? art.length : 0)];
            if (![key isEqual:lastArt]) { lastArt = key; o[@"cover"] = ([art isKindOfClass:NSData.class] ? smallCover(art) : nil) ?: @""; }
            NSData *j = [NSJSONSerialization dataWithJSONObject:o options:NSJSONWritingSortedKeys error:nil];
            NSString *line = [[NSString alloc] initWithData:j encoding:NSUTF8StringEncoding];
            if (!line || [line isEqual:lastLine]) return;
            lastLine = line;
            puts(line.UTF8String); fflush(stdout);
        }); }); });
    });
}

__attribute__((visibility("default"))) void devtools_nowplaying(void *perl, void *cv) {
    @autoreleasepool {
        void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        void (*reg)(dispatch_queue_t) = h ? dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications") : NULL;
        getInfo = h ? dlsym(h, "MRMediaRemoteGetNowPlayingInfo") : NULL;
        getPlaying = h ? dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") : NULL;
        getPID = h ? dlsym(h, "MRMediaRemoteGetNowPlayingApplicationPID") : NULL;
        sendCommand = h ? dlsym(h, "MRMediaRemoteSendCommand") : NULL;
        seekTo = h ? dlsym(h, "MRMediaRemoteSetElapsedTime") : NULL;
        if (!reg || !getInfo || !getPlaying || !getPID || !sendCommand) { puts("{\"error\":\"unavailable\"}"); fflush(stdout); return; }
        reg(dispatch_get_main_queue());
        for (NSString *n in @[@"kMRMediaRemoteNowPlayingInfoDidChangeNotification", @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification", @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification"])
            [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:nil usingBlock:^(NSNotification *x) { report(); }];
        dispatch_source_t in = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(in, ^{
            char b[128]; ssize_t n = read(0, b, sizeof b - 1);
            if (n <= 0) exit(0);
            b[n] = 0;
            for (char *p = strtok(b, "\n"); p; p = strtok(NULL, "\n")) {
                if (*p == 's' && seekTo) seekTo(atof(p + 1)); else sendCommand(atoi(p), NULL);
            }
        });
        dispatch_resume(in);
        report();
        CFRunLoopRun();
    }
}
