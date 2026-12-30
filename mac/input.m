// Shortcuts, modifier releases and focus changes, delivered to Blood as one ordered queue.
#import "flip.h"

extern CGError CGSSetSymbolicHotKeyEnabled(uint32_t, bool);

enum { CapEvents = 256 };
static FlEvent queue[CapEvents];
static size_t queued;
static CFMachPortRef tap;
static EventHotKeyRef escape_key;
static NSMutableDictionary<NSNumber *, id> *observers;

static uint64_t now_ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

static void push(uint32_t kind, uint32_t value, uint64_t at) {
    if (queued == CapEvents) return;
    size_t i = queued++;
    while (i > 0 && queue[i - 1].at > at) { queue[i] = queue[i - 1]; i--; }
    queue[i] = (FlEvent){ kind, value, at };
    if (queued == 1)
        [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0
                                           timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:NO];
}

void fl_clicked(uint32_t wid) { push(FlClicked, wid, now_ns()); }
void fl_hovered(uint32_t wid) { push(FlHovered, wid, now_ns()); }

static uint32_t modifiers_of(CGEventFlags f) {
    return (uint32_t)(f & (kCGEventFlagMaskCommand | kCGEventFlagMaskAlternate | kCGEventFlagMaskControl));
}

uint32_t fl_modifiers(void) { return modifiers_of(CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState)); }

static CGEventRef on_flags(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *ctx) {
    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) CGEventTapEnable(tap, true);
    else push(FlModifiers, modifiers_of(CGEventGetFlags(event)), CGEventGetTimestamp(event));
    return event;
}

static OSStatus on_hotkey(EventHandlerCallRef next, EventRef event, void *ctx) {
    EventHotKeyID id;
    GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof id, NULL, &id);
    uint64_t at = (uint64_t)(GetEventTime(event) * NSEC_PER_SEC);
    if (id.id == 0) push(FlEscape, 0, at);
    else push(id.id & 1 ? FlNext : FlPrevious, id.id & ~3u, at);
    return noErr;
}

static bool hotkey(uint32_t key, uint32_t mods, uint32_t id, EventHotKeyRef *ref) {
    EventHotKeyRef unused;
    return RegisterEventHotKey(key, mods, (EventHotKeyID){ 'flip', id }, GetEventDispatcherTarget(), 0, ref ?: &unused) == noErr;
}

static uint32_t carbon(uint32_t hold) {
    return (hold & kCGEventFlagMaskCommand ? cmdKey : 0) | (hold & kCGEventFlagMaskAlternate ? optionKey : 0) |
           (hold & kCGEventFlagMaskControl ? controlKey : 0);
}

// While focus moves, macOS briefly reports the app's previous window, so ask once it settles.
static void focus_moved(void) {
    static uint64_t latest;
    uint64_t mine = ++latest;
    dispatch_after(dispatch_time(0, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (mine != latest) return;
        push(FlFocused, fl_front_window(), now_ns());
        fl_refresh_apps();
    });
}

static void on_focus_change(AXObserverRef o, AXUIElementRef e, CFStringRef name, void *ctx) {
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (front.processIdentifier == (pid_t)(intptr_t)ctx) focus_moved();
}

// Asks off the main thread, because a stuck app would otherwise delay every shortcut press.
// A launching app refuses observers until it is ready, hence the attempts.
static void observe(pid_t pid, int attempts) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        AXObserverRef o = NULL;
        if (AXObserverCreate(pid, on_focus_change, &o) != kAXErrorSuccess) return;
        AXUIElementRef app = AXUIElementCreateApplication(pid);
        AXUIElementSetMessagingTimeout(app, 1);
        AXError err = AXObserverAddNotification(o, app, kAXFocusedWindowChangedNotification, (void *)(intptr_t)pid);
        CFRelease(app);
        id observer = CFBridgingRelease(o);
        if (err == kAXErrorSuccess) {
            dispatch_async(dispatch_get_main_queue(), ^{
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource((__bridge AXObserverRef)observer), kCFRunLoopCommonModes);
                observers[@(pid)] = observer;
            });
        } else if (err == kAXErrorCannotComplete && attempts > 0) {
            dispatch_after(dispatch_time(0, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                if ([NSRunningApplication runningApplicationWithProcessIdentifier:pid]) observe(pid, attempts - 1);
            });
        }
    });
}

static void observe_app(NSRunningApplication *app) {
    if (app.activationPolicy != NSApplicationActivationPolicyProhibited && app.processIdentifier != getpid()) observe(app.processIdentifier, 10);
}

// The hotkey's id holds its modifiers, with the direction in the low bits.
static bool tab_with(uint32_t hold) {
    return hotkey(kVK_Tab, carbon(hold), hold | 1, NULL) && hotkey(kVK_Tab, carbon(hold) | shiftKey, hold | 2, NULL);
}

uint32_t fl_start(uint32_t live) {
    [NSApplication sharedApplication];
    NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
    [NSApp finishLaunching];
    fl_panel_prepare();
    EventTypeSpec pressed = { kEventClassKeyboard, kEventHotKeyPressed };
    InstallEventHandler(GetEventDispatcherTarget(), on_hotkey, 1, &pressed, NULL, NULL);
    bool ok = live ? tab_with(kCGEventFlagMaskCommand) && tab_with(kCGEventFlagMaskAlternate)
                   : tab_with(kCGEventFlagMaskControl | kCGEventFlagMaskAlternate);
    if (!ok) return 0;
    tap = CGEventTapCreate(kCGSessionEventTap, kCGHeadInsertEventTap, kCGEventTapOptionListenOnly,
                           CGEventMaskBit(kCGEventFlagsChanged), on_flags, NULL);
    if (!tap) return 0;
    CFRunLoopSourceRef source = CFMachPortCreateRunLoopSource(NULL, tap, 0);
    CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);
    CFRelease(source);

    observers = [NSMutableDictionary dictionary];
    NSNotificationCenter *nc = NSWorkspace.sharedWorkspace.notificationCenter;
    [nc addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        focus_moved();
    }];
    [nc addObserverForName:NSWorkspaceDidLaunchApplicationNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        observe_app(n.userInfo[NSWorkspaceApplicationKey]);
        fl_refresh_apps();
    }];
    [nc addObserverForName:NSWorkspaceDidTerminateApplicationNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        [observers removeObjectForKey:@([n.userInfo[NSWorkspaceApplicationKey] processIdentifier])];
    }];
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) observe_app(app);

    // Without this, App Nap can delay both shortcuts and the heartbeat.
    static id activity;
    activity = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep | NSActivityLatencyCritical reason:@"shortcuts"];
    fl_refresh_apps();
    const char *beat = getenv("FLIP_HEARTBEAT_FD");
    if (beat) {
        int fd = atoi(beat);
        NSTimer *t = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *_) { (void)!write(fd, "", 1); }];
        t.tolerance = 0.5;
    }
    return 1;
}

// Switches a macOS shortcut off. The setting outlives this process, so the worker switches it back
// on if the supervisor dies; the supervisor does the same if the worker dies.
void fl_take(uint32_t id) {
    static dispatch_source_t parent;
    if (!parent) {
        parent = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, getppid(), DISPATCH_PROC_EXIT, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
    }
    static uint32_t taken[8];
    static size_t n;
    if (n < 8) taken[n++] = id;
    if (n == 1) {
        dispatch_source_set_event_handler(parent, ^{ for (size_t i = 0; i < n; i++) fl_restore(taken[i]); _exit(3); });
        dispatch_resume(parent);
    }
    CGSSetSymbolicHotKeyEnabled(id, false);
}

void fl_listen_escape(uint32_t on, uint32_t hold) {
    if (escape_key) { UnregisterEventHotKey(escape_key); escape_key = NULL; }
    if (on) hotkey(kVK_Escape, carbon(hold), 0, &escape_key);
}

// Waits for an event; 0 means it timed out. A timeout of 0 waits forever.
uint32_t fl_next_event(FlEvent *out, uint64_t timeout_ms) {
    NSDate *until = timeout_ms ? [NSDate dateWithTimeIntervalSinceNow:timeout_ms / 1000.0] : NSDate.distantFuture;
    while (true) {
        @autoreleasepool {
            NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:queued ? NSDate.distantPast : until
                                               inMode:NSDefaultRunLoopMode dequeue:YES];
            if (e) { [NSApp sendEvent:e]; continue; }
            if (!queued) { if (timeout_ms) { out->at = now_ns(); return 0; } continue; }
            *out = queue[0];
            memmove(queue, queue + 1, --queued * sizeof *queue);
            return 1;
        }
    }
}

// Adds a phase timing to the next switch log line.
static char phases[128];
void fl_log_phase(uint32_t phase, uint64_t since) {
    size_t used = strlen(phases);
    snprintf(phases + used, sizeof phases - used, "%s %.1f ", phase ? "front" : "list", (now_ns() - since) / 1e6);
}
uint64_t fl_now_ns(void) { return now_ns(); }

void fl_log_switch(uint32_t wid, uint64_t at) {
    if (getenv("FLIP_LOG")) fprintf(stderr, "switch %u after %.1f ms: %s\n", wid, (now_ns() - at) / 1e6, phases);
    phases[0] = 0;
}
