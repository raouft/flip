// Lists and focuses windows. The public APIs can't list windows on other Spaces or reliably move
// focus between apps, so this uses the private WindowServer calls that yabai documents (MIT).
#import "flip.h"
#import <dlfcn.h>

typedef uint32_t Conn;
extern Conn CGSMainConnectionID(void);
extern CFArrayRef CGSCopyManagedDisplaySpaces(Conn);
extern CFArrayRef CGSCopyWindowsWithOptionsAndTags(Conn, uint32_t, CFArrayRef, uint32_t, uint64_t *, uint64_t *);
extern AXUIElementRef _AXUIElementCreateWithRemoteToken(CFDataRef);

static CFTypeRef (*WindowQueryWindows)(Conn, CFArrayRef, int);
static CFTypeRef (*QueryResultCopyWindows)(CFTypeRef);
static bool (*IteratorAdvance)(CFTypeRef);
static uint32_t (*IteratorParent)(CFTypeRef), (*IteratorWindow)(CFTypeRef);
static int32_t (*IteratorLevel)(CFTypeRef), (*IteratorPid)(CFTypeRef);
static uint64_t (*IteratorTags)(CFTypeRef), (*IteratorAttributes)(CFTypeRef);
static CGError (*SetFrontWindow)(ProcessSerialNumber *, uint32_t, uint32_t);
static CGError (*PostEventRecord)(ProcessSerialNumber *, uint8_t *);

static bool load(void) {
    static bool ok;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY);
        if (!h) return;
        *(void **)&WindowQueryWindows = dlsym(h, "SLSWindowQueryWindows");
        *(void **)&QueryResultCopyWindows = dlsym(h, "SLSWindowQueryResultCopyWindows");
        *(void **)&IteratorAdvance = dlsym(h, "SLSWindowIteratorAdvance");
        *(void **)&IteratorParent = dlsym(h, "SLSWindowIteratorGetParentID");
        *(void **)&IteratorWindow = dlsym(h, "SLSWindowIteratorGetWindowID");
        *(void **)&IteratorLevel = dlsym(h, "SLSWindowIteratorGetLevel");
        *(void **)&IteratorPid = dlsym(h, "SLSWindowIteratorGetPID");
        *(void **)&IteratorTags = dlsym(h, "SLSWindowIteratorGetTags");
        *(void **)&IteratorAttributes = dlsym(h, "SLSWindowIteratorGetAttributes");
        *(void **)&SetFrontWindow = dlsym(h, "_SLPSSetFrontProcessWithOptions");
        *(void **)&PostEventRecord = dlsym(h, "SLPSPostEventRecordTo");
        ok = WindowQueryWindows && QueryResultCopyWindows && IteratorAdvance && IteratorParent && IteratorWindow &&
             IteratorLevel && IteratorPid && IteratorTags && IteratorAttributes && SetFrontWindow && PostEventRecord;
        if (!ok) fprintf(stderr, "flip: a private WindowServer call is missing on this macOS version\n");
    });
    return ok;
}

// Bit meanings are the ones yabai uses to tell real windows from helper surfaces.
static bool is_real_window(uint32_t parent, int32_t level, uint64_t attributes, uint64_t tags, bool *offscreen) {
    if (parent != 0 || level != 0) return false;
    bool document = (tags & 0x1) || ((tags & 0x2) && (tags & 0x80000000));
    if (!document) return false;
    if ((attributes & 0x2) || (tags & 0x400000000000000)) { *offscreen = false; return true; }
    *offscreen = true;
    return attributes <= 1 && ((tags & 0x1000000000000000) || (tags & 0x300000000000000));
}

static uint32_t window_id(AXUIElementRef e) {
    CGWindowID wid = 0;
    return e && _AXUIElementGetWindow(e, &wid) == kAXErrorSuccess ? wid : 0;
}

// Closed windows that an app keeps around look exactly like minimized ones to the WindowServer.
// Only the app knows the difference. An app that doesn't answer in time gets its previous answer.
// Returns how many of `out` are left.
static size_t drop_closed(FlWindow *out, size_t n) {
    static NSMutableDictionary<NSNumber *, NSSet *> *answers;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ answers = [NSMutableDictionary dictionary]; });
    NSMutableSet<NSNumber *> *pids = [NSMutableSet set];
    for (size_t i = 0; i < n; i++)
        if (out[i].state) [pids addObject:@(out[i].pid)];
    dispatch_group_t group = dispatch_group_create();
    for (NSNumber *pid in pids)
        dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
            AXUIElementRef app = AXUIElementCreateApplication(pid.intValue);
            AXUIElementSetMessagingTimeout(app, 0.5);
            CFTypeRef windows = NULL;
            if (AXUIElementCopyAttributeValue(app, kAXWindowsAttribute, &windows) == kAXErrorSuccess) {
                NSMutableSet *open = [NSMutableSet set];
                for (id e in (__bridge NSArray *)windows) [open addObject:@(window_id((__bridge AXUIElementRef)e))];
                @synchronized (answers) { answers[pid] = open; }
            }
            if (windows) CFRelease(windows);
            CFRelease(app);
        });
    dispatch_group_wait(group, dispatch_time(0, 25 * NSEC_PER_MSEC));
    size_t kept = 0;
    @synchronized (answers) {
        for (size_t i = 0; i < n; i++)
            if (!out[i].state || [answers[@(out[i].pid)] containsObject:@(out[i].wid)]) out[kept++] = out[i];
    }
    return kept;
}

// Asking every process what kind of app it is takes about 10 ms, so this runs when apps come and
// go instead of on each press.
static NSArray<NSRunningApplication *> *regular_apps;
void fl_refresh_apps(void) {
    NSMutableArray *found = [NSMutableArray array];
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications)
        if (app.activationPolicy == NSApplicationActivationPolicyRegular && ![app.bundleIdentifier isEqual:@"com.apple.finder"]) [found addObject:app];
    regular_apps = found;
}

uint64_t fl_windows(FlWindow *out, size_t cap) {
    if (!load()) return 0;
    @autoreleasepool {
        Conn cid = CGSMainConnectionID();
        NSMutableArray *spaces = [NSMutableArray array];
        for (NSDictionary *display in CFBridgingRelease(CGSCopyManagedDisplaySpaces(cid)))
            for (NSDictionary *space in display[@"Spaces"])
                if (space[@"id64"]) [spaces addObject:space[@"id64"]];
        uint64_t set = 0, clear = 0;
        NSArray *ids = CFBridgingRelease(CGSCopyWindowsWithOptionsAndTags(cid, 0, (__bridge CFArrayRef)spaces, 0x7, &set, &clear));
        if (!ids.count) return 0;
        CFTypeRef query = WindowQueryWindows(cid, (__bridge CFArrayRef)ids, 0);
        if (!query) return 0;
        CFTypeRef it = QueryResultCopyWindows(query);
        size_t n = 0;
        cap = MIN(cap, 256);
        while (it && IteratorAdvance(it) && n < cap) {
            bool offscreen;
            if (!is_real_window(IteratorParent(it), IteratorLevel(it), IteratorAttributes(it), IteratorTags(it), &offscreen)) continue;
            pid_t pid = IteratorPid(it);
            NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
            if (!app || app.activationPolicy == NSApplicationActivationPolicyProhibited) continue;
            out[n] = (FlWindow){ IteratorWindow(it), pid, app.hidden ? FlHidden : offscreen ? FlMinimized : 0, { 0 } };
            strlcpy(out[n].app, (app.localizedName ?: @"").UTF8String, sizeof out[n].app);
            n++;
        }
        if (it) CFRelease(it);
        CFRelease(query);
        n = drop_closed(out, n);
        // The query's order isn't documented, so put on-screen windows first, front to back.
        NSArray *z = CFBridgingRelease(CGWindowListCreate(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, 0));
        size_t placed = 0;
        for (id entry in z) {
            uint32_t wid = (uint32_t)(uintptr_t)(__bridge void *)entry;
            for (size_t i = placed; i < n; i++)
                if (out[i].wid == wid) {
                    FlWindow w = out[i];
                    memmove(&out[placed + 1], &out[placed], (i - placed) * sizeof w);
                    out[placed++] = w;
                    break;
                }
        }
        NSMutableSet *listed = [NSMutableSet set];
        for (size_t i = 0; i < n; i++) [listed addObject:@(out[i].pid)];
        if (!regular_apps) fl_refresh_apps();
        for (NSRunningApplication *app in regular_apps) {
            pid_t pid = app.processIdentifier;
            if (n == cap || pid <= 0 || app.terminated || [listed containsObject:@(pid)]) continue;
            out[n] = (FlWindow){ FlAppOnly | (uint32_t)pid, pid, 0, { 0 } };
            strlcpy(out[n++].app, (app.localizedName ?: @"").UTF8String, sizeof out[0].app);
        }
        return n;
    }
}

uint32_t fl_front_window(void) {
    @autoreleasepool {
        NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
        if (!front) return 0;
        AXUIElementRef app = AXUIElementCreateApplication(front.processIdentifier);
        AXUIElementSetMessagingTimeout(app, 0.1);
        CFTypeRef window = NULL;
        AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute, &window);
        uint32_t wid = window_id(window);
        if (window) CFRelease(window);
        CFRelease(app);
        if (wid) return wid;
        NSArray *z = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, 0));
        for (NSDictionary *w in z)
            if ([w[(id)kCGWindowOwnerPID] intValue] == front.processIdentifier && [w[(id)kCGWindowLayer] intValue] == 0)
                return [w[(id)kCGWindowNumber] unsignedIntValue];
        return 0;
    }
}

// kAXWindows omits windows on other Spaces. Those can still be reached by guessing the element id
// in the token that identifies them.
static AXUIElementRef copy_element(pid_t pid, uint32_t wid) {
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    AXUIElementSetMessagingTimeout(app, 0.5);
    CFTypeRef windows = NULL;
    AXUIElementRef found = NULL;
    if (AXUIElementCopyAttributeValue(app, kAXWindowsAttribute, &windows) == kAXErrorSuccess && windows)
        for (id e in (__bridge NSArray *)windows)
            if (window_id((__bridge AXUIElementRef)e) == wid) { found = (AXUIElementRef)CFRetain((__bridge CFTypeRef)e); break; }
    if (windows) CFRelease(windows);
    CFRelease(app);
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 100 * NSEC_PER_MSEC;
    for (uint64_t id = 0; !found && id < 2000 && clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < deadline; id++) {
        uint8_t token[20] = { 0 };
        uint32_t magic = 0x636f636f;
        memcpy(token, &pid, 4);
        memcpy(token + 8, &magic, 4);
        memcpy(token + 12, &id, 8);
        NSData *data = [NSData dataWithBytes:token length:sizeof token];
        AXUIElementRef e = _AXUIElementCreateWithRemoteToken((__bridge CFDataRef)data);
        if (!e) continue;
        CFTypeRef role = NULL;
        if (window_id(e) == wid && AXUIElementCopyAttributeValue(e, kAXRoleAttribute, &role) == kAXErrorSuccess &&
            CFEqual(role, kAXWindowRole)) found = (AXUIElementRef)CFRetain(e);
        if (role) CFRelease(role);
        CFRelease(e);
    }
    return found;
}

static void make_key(ProcessSerialNumber *psn, uint32_t wid) {
    uint8_t bytes[0xf8] = { [0x04] = 0xf8, [0x3a] = 0x10 };
    memcpy(bytes + 0x3c, &wid, sizeof wid);
    memset(bytes + 0x20, 0xff, 0x10);
    bytes[0x08] = 0x01;
    PostEventRecord(psn, bytes);
    bytes[0x08] = 0x02;
    PostEventRecord(psn, bytes);
}

static _Atomic uint64_t generation;
static dispatch_queue_t focus_queue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("flip.focus", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_CONCURRENT, QOS_CLASS_USER_INTERACTIVE, 0)); });
    return q;
}

// Concurrent, so an app that is slow to answer can't hold up the next switch. A newer switch
// makes older ones stop at their next step.
void fl_focus(uint32_t wid, int32_t pid) {
    if (!load()) return;
    uint64_t mine = ++generation;
    if (wid & FlAppOnly) {
        // Opening a running app is what clicking its Dock icon does, so it can make a new window.
        NSURL *url = [NSRunningApplication runningApplicationWithProcessIdentifier:pid].bundleURL;
        if (url) [NSWorkspace.sharedWorkspace openApplicationAtURL:url configuration:[NSWorkspaceOpenConfiguration configuration] completionHandler:nil];
        return;
    }
    dispatch_async(focus_queue(), ^{ @autoreleasepool {
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        if (app.hidden) [app unhide];
        ProcessSerialNumber psn;
        if (GetProcessForPID(pid, &psn) != noErr || mine != generation) return;
        SetFrontWindow(&psn, wid, 0x200);
        make_key(&psn, wid);
        AXUIElementRef e = copy_element(pid, wid);
        if (!e) { fprintf(stderr, "flip: no accessibility element for window %u\n", wid); return; }
        if (mine == generation) {
            AXUIElementSetMessagingTimeout(e, 0.5);
            AXUIElementSetAttributeValue(e, kAXMinimizedAttribute, kCFBooleanFalse);
            AXUIElementPerformAction(e, kAXRaiseAction);
        }
        CFRelease(e);
    }});
}

void fl_focus_wait(void) { dispatch_barrier_sync(focus_queue(), ^{}); }
