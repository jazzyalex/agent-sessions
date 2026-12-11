#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <sandbox.h>
#import <unistd.h>

static NSString *artifacts;
static NSPoint pointer;
static CGFloat loadingHeight;
static CGFloat readyHeight;
static NSInteger attempts;

static NSPoint fixtureMouseLocation(id receiver, SEL selector) { return pointer; }

static void later(double seconds, dispatch_block_t block) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), block);
}

static NSWindow *stripWindow(void) {
    for (NSWindow *window in NSApp.windows) {
        if ([window.identifier isEqualToString:@"QuotaStrip"] && window.visible) return window;
    }
    return nil;
}

static void hover(NSWindow *window) {
    pointer = NSMakePoint(NSMidX(window.frame), NSMaxY(window.frame) - 12);
    NSEvent *move = [NSEvent mouseEventWithType:NSEventTypeMouseMoved
                          location:[window convertPointFromScreen:pointer]
                          modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                          windowNumber:window.windowNumber context:nil eventNumber:1 clickCount:0 pressure:0];
    [NSApp postEvent:move atStart:NO];
}

static CGFloat capture(NSString *stage) {
    NSWindow *window = stripWindow();
    if (!window || !window.contentView) {
        fprintf(stderr, "No visible strip at %s\n", stage.UTF8String);
        return 0;
    }
    NSView *view = window.contentView;
    [view layoutSubtreeIfNeeded];
    [view displayIfNeeded];
    NSBitmapImageRep *rep = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:rep];
    NSData *bytes = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    NSString *path = [artifacts stringByAppendingPathComponent:[stage stringByAppendingPathExtension:@"png"]];
    if (![bytes writeToFile:path atomically:YES]) return 0;
    CGFloat height = NSHeight(window.frame);
    fprintf(stderr, "%s panel=%.0fx%.0f\n", stage.UTF8String, NSWidth(window.frame), height);
    return height;
}

static void recordLoaded(void) {
    readyHeight = capture(@"02-quota-loaded");
    [NSUserDefaults.standardUserDefaults setObject:@"[\"antigravity\"]" forKey:@"QuotaMeterHiddenProviders"];
    later(2.5, ^{
        CGFloat smallerHeight = capture(@"03-provider-hidden");
        BOOL grew = readyHeight >= loadingHeight + 12.0;
        BOOL shrank = smallerHeight <= readyHeight - 12.0 && smallerHeight > 0;
        fprintf(stderr, "load resize: %.0f -> %.0f -> %.0f, grew=%d shrank=%d\n",
                loadingHeight, readyHeight, smallerHeight, grew, shrank);
        _exit(loadingHeight > 0 && grew && shrank ? 0 : 3);
    });
}

static void awaitQuotaRequest(void) {
    NSFileManager *files = NSFileManager.defaultManager;
    if (![files fileExistsAtPath:[artifacts stringByAppendingPathComponent:@"request-started"]]) {
        if (++attempts >= 24) {
            capture(@"request-missing");
            _exit(4);
        }
        hover(stripWindow());
        later(0.25, ^{ awaitQuotaRequest(); });
        return;
    }
    loadingHeight = capture(@"01-quota-loading");
    [@"ready" writeToFile:[artifacts stringByAppendingPathComponent:@"send-quota"]
               atomically:YES encoding:NSUTF8StringEncoding error:nil];
    later(3.5, ^{ recordLoaded(); });
}

static void awaitStrip(void) {
    NSWindow *window = stripWindow();
    if (!window) {
        if (++attempts >= 32) _exit(5);
        later(0.25, ^{ awaitStrip(); });
        return;
    }
    attempts = 0;
    pointer = NSEvent.mouseLocation;
    Method location = class_getClassMethod(NSEvent.class, @selector(mouseLocation));
    method_setImplementation(location, (IMP)fixtureMouseLocation);
    hover(window);
    later(0.5, ^{ awaitQuotaRequest(); });
}

__attribute__((constructor))
static void startNotchSmoke(void) {
    const char *folder = getenv("NOTCH_QA_DIR");
    if (!folder || !getenv("CFFIXED_USER_HOME")) _exit(70);
    if (sandbox_init("(version 1)(allow default)(deny network-outbound)", 0, NULL) != 0) _exit(71);
    unsetenv("DYLD_INSERT_LIBRARIES");
    artifacts = [NSString stringWithUTF8String:folder];
    dispatch_async(dispatch_get_main_queue(), ^{
        NSDictionary *info = NSBundle.mainBundle.infoDictionary;
        fprintf(stderr, "version=%s build=%s os=%s\n",
                [info[@"CFBundleShortVersionString"] UTF8String], [info[@"CFBundleVersion"] UTF8String],
                NSProcessInfo.processInfo.operatingSystemVersionString.UTF8String);
        later(1.0, ^{ awaitStrip(); });
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 35 * NSEC_PER_SEC),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ _exit(72); });
}
