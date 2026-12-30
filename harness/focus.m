// End-to-end focus test. Starts throwaway apps, sends the real shortcut, and checks which window
// receives the next keystroke. Stops as soon as someone touches the keyboard or mouse.
// Usage: focus wait IDLE_SECONDS, then focus FLIP_BINARY ROUNDS test|live
#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>

// ---- the throwaway app: commands on stdin, "win"/"key" lines on stdout
@interface W : NSWindow @end
@implementation W
- (void)keyDown:(NSEvent *)e { printf("key %ld %d\n", (long)self.windowNumber, e.keyCode); fflush(stdout); }
- (BOOL)canBecomeKeyWindow { return YES; }
@end
static int app(int count, int x) {
    [NSApplication sharedApplication];
    NSApp.activationPolicy = NSApplicationActivationPolicyRegular;
    static NSMutableArray<W *> *ws; ws = [NSMutableArray array];
    for (int i = 0; i < count; i++) {
        W *w = [[W alloc] initWithContentRect:NSMakeRect(x + i * 60, 300 + i * 60, 420, 260) styleMask:15 backing:NSBackingStoreBuffered defer:NO];
        w.title = [NSString stringWithFormat:@"flip test %d.%d", x, i];
        w.releasedWhenClosed = NO;
        w.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
        [w orderFront:nil]; [ws addObject:w];
        printf("win %ld\n", (long)w.windowNumber); fflush(stdout);
    }
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        char line[64];
        while (fgets(line, sizeof line, stdin)) {
            char cmd[32]; int i = 0; sscanf(line, "%31s %d", cmd, &i); NSString *c = @(cmd);
            dispatch_async(dispatch_get_main_queue(), ^{
                if ([c isEqual:@"min"]) [ws[i] miniaturize:nil];
                if ([c isEqual:@"hide"]) [NSApp hide:nil];
                if ([c isEqual:@"full"]) [ws[i] toggleFullScreen:nil];
                if ([c isEqual:@"close"]) [ws[i] orderOut:nil];
                if ([c isEqual:@"hang"]) sleep(i);
            });
        }
        _exit(0);
    });
    [NSApp run];
    return 0;
}

// ---- the driver
typedef struct { pid_t pid; int in; uint32_t wid[4]; } App;
static App apps[3];
static _Atomic uint32_t got_key;
static const char *flip;
static double idle(void) {
    double m = 1e9;
    CGEventType t[] = { kCGEventKeyDown, kCGEventMouseMoved, kCGEventLeftMouseDown, kCGEventScrollWheel, kCGEventFlagsChanged };
    for (int i = 0; i < 5; i++) m = MIN(m, CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateHIDSystemState, t[i]));
    return m;
}
static double started;
static void cleanup(void) { for (int i = 0; i < 3; i++) if (apps[i].pid) kill(apps[i].pid, SIGKILL); }
static double now(void) { return CACurrentMediaTime(); }
static void check_user(void) {
    if (idle() < now() - started - 0.2) { printf("STOPPED: someone is using the Mac\n"); cleanup(); exit(4); }
}
static void pause_ms(int ms) { for (int t = 0; t < ms; t += 20) { usleep(20000); check_user(); } }
static App launch(const char *self, int n, int x) {
    int in[2], out[2]; pipe(in); pipe(out);
    pid_t p = fork();
    if (!p) { dup2(in[0], 0); dup2(out[1], 1); close(in[1]); close(out[0]);
        char a[8], b[8]; sprintf(a, "%d", n); sprintf(b, "%d", x); execl(self, self, "app", a, b, NULL); _exit(1); }
    close(in[0]); close(out[1]); fcntl(in[1], F_SETFD, 1); fcntl(out[0], F_SETFD, 1);
    __block App r = { p, in[1], { 0 } };
    FILE *f = fdopen(out[0], "r"); char line[64]; int got = 0;
    while (got < n && fgets(line, sizeof line, f)) if (sscanf(line, "win %u", &r.wid[got]) == 1) got++;
    dispatch_async(dispatch_get_global_queue(0, 0), ^{ char l[64]; uint32_t w; int k;
        while (fgets(l, sizeof l, f)) if (sscanf(l, "key %u %d", &w, &k) == 2 && k == kVK_F19) got_key = w; });
    return r;
}
static void tell(App a, const char *s, int i) { dprintf(a.in, "%s %d\n", s, i); }
static CGEventSourceRef src;
static void key(CGKeyCode k, bool down, CGEventFlags f) {
    CGEventRef e = CGEventCreateKeyboardEvent(src, k, down); CGEventSetFlags(e, f); CGEventPost(kCGSessionEventTap, e); CFRelease(e);
}
static CGEventFlags Hold = kCGEventFlagMaskControl | kCGEventFlagMaskAlternate;
static void hold(bool down) {
    if (Hold == kCGEventFlagMaskCommand) { key(kVK_Command, down, down ? Hold : 0); return; }
    if (Hold == kCGEventFlagMaskAlternate) { key(kVK_Option, down, down ? Hold : 0); return; }
    key(kVK_Control, down, down ? kCGEventFlagMaskControl : kCGEventFlagMaskAlternate); key(kVK_Option, down, down ? Hold : 0);
}
static void tab(bool back) { CGEventFlags f = Hold | (back ? kCGEventFlagMaskShift : 0); key(kVK_Tab, true, f); key(kVK_Tab, false, f); }
static void press(int times, int gap_ms) { hold(true); for (int i = 0; i < times; i++) { tab(false); if (gap_ms) usleep(gap_ms * 1000); } hold(false); }
static void direct(uint32_t wid) {
    pid_t p = fork(); if (!p) { char w[16]; sprintf(w, "%u", wid); execl(flip, flip, "focus", w, NULL); _exit(1); }
    waitpid(p, NULL, 0);
}
static uint32_t top_window(uint32_t wid) { // topmost normal window over the middle of `wid`
    CGRect r = CGRectNull; NSArray *l = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, 0));
    for (NSDictionary *w in l) if ([w[@"kCGWindowNumber"] unsignedIntValue] == wid) CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[@"kCGWindowBounds"], &r);
    if (CGRectIsNull(r)) return 0;
    for (NSDictionary *w in l) { CGRect q; CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[@"kCGWindowBounds"], &q);
        if ([w[@"kCGWindowLayer"] intValue] == 0 && [w[@"kCGWindowAlpha"] doubleValue] > 0 && CGRectContainsPoint(q, CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)))) return [w[@"kCGWindowNumber"] unsignedIntValue]; }
    return 0;
}
// Presses F19 until `wid` gets it. Returns ms, or -1.
static double lands(uint32_t wid, int limit_ms) {
    double t0 = now(); got_key = 0;
    while ((now() - t0) * 1000 < limit_ms) {
        check_user(); key(kVK_F19, true, 0); key(kVK_F19, false, 0);
        for (int i = 0; i < 10; i++) { usleep(1000); if (got_key == wid) { double ms = (now() - t0) * 1000;
            for (int j = 0; j < 100 && top_window(wid) != wid; j++) usleep(5000);
            return top_window(wid) == wid ? ms : -2; } }
    }
    printf("   expected %u, keystroke went to %u\n", wid, got_key);
    return -1;
}
// The switcher's panel, if it is on screen.
static bool panel_frame(CGRect *r) { @autoreleasepool {
    for (NSDictionary *w in CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, 0)))
        if ([w[@"kCGWindowLayer"] intValue] == NSPopUpMenuWindowLevel && [[w[@"kCGWindowOwnerName"] lowercaseString] isEqual:@"flip"])
            return CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[@"kCGWindowBounds"], r);
    return false;
}}
static void click(CGPoint p) {
    CGEventType t[] = { kCGEventLeftMouseDown, kCGEventLeftMouseUp };
    for (int i = 0; i < 2; i++) { CGEventRef e = CGEventCreateMouseEvent(src, t[i], p, kCGMouseButtonLeft); CGEventSetFlags(e, Hold); CGEventPost(kCGSessionEventTap, e); CFRelease(e); }
}
static void point_at(CGPoint p) { CGEventRef e = CGEventCreateMouseEvent(src, kCGEventMouseMoved, p, 0); CGEventSetFlags(e, Hold); CGEventPost(kCGSessionEventTap, e); CFRelease(e); usleep(15000); }
// Focuses a window and stays long enough to count as using it, as a click would.
static void visit(uint32_t wid) { direct(wid); lands(wid, 4000); pause_ms(300); }
static int cmp(const void *a, const void *b) { double d = *(double *)a - *(double *)b; return d < 0 ? -1 : d > 0; }
static int failures;
static void report(const char *name, double *ms, int n) {
    int bad = 0, m = 0, covered = 0; double ok[4096];
    for (int i = 0; i < n; i++) { if (ms[i] >= 0) ok[m++] = ms[i]; else { bad++; if (ms[i] == -2) covered++; } }
    qsort(ok, m, sizeof *ok, cmp); failures += bad;
    printf("%-34s %3d/%3d ok  median %6.0f ms  worst %6.0f ms%s\n", name, m, n, m ? ok[m / 2] : 0, m ? ok[m - 1] : 0, covered ? "  (some focused but covered)" : ""); fflush(stdout);
}
static bool away(double need) { @autoreleasepool {
    NSDictionary *session = CFBridgingRelease(CGSessionCopyCurrentDictionary());
    return idle() >= need && ![session[@"CGSSessionScreenIsLocked"] boolValue] && !CGDisplayIsAsleep(CGMainDisplayID());
}}
int main(int argc, char **argv) { @autoreleasepool {
    if (argc > 2 && !strcmp(argv[1], "wait")) { while (!away(atof(argv[2]))) usleep(500000); return 0; }
    if (argc > 3 && !strcmp(argv[1], "app")) return app(atoi(argv[2]), atoi(argv[3]));
    flip = argv[1]; int rounds = atoi(argv[2]);
    if (argc > 3 && !strcmp(argv[3], "live")) Hold = kCGEventFlagMaskCommand;
    if (argc > 3 && !strcmp(argv[3], "live-option")) Hold = kCGEventFlagMaskAlternate;
    started = now(); src = CGEventSourceCreate(kCGEventSourceStatePrivate);
    char self[PATH_MAX]; realpath(argv[0], self);
    apps[0] = launch(self, 2, 300); apps[1] = launch(self, 1, 700); apps[2] = launch(self, 1, 1100);
    atexit(cleanup); pause_ms(1500);
    uint32_t a = apps[0].wid[0], a2 = apps[0].wid[1], b = apps[1].wid[0], c = apps[2].wid[0], all[] = { a, a2, b, c };
    double ms[4096]; int n; CGRect r;
    #define RUN(name, count, body) for (n = 0; n < (count); n++) { body } report(name, ms, n);
    RUN("focus: any window", rounds, { static int last = -1; int k; do k = arc4random_uniform(4); while (k == last); last = k; direct(all[k]); ms[n] = lands(all[k], 1500); })
    visit(b); visit(a); pause_ms(200);
    RUN("shortcut: back and forth", rounds, { uint32_t t = n % 2 ? a : b; press(1, 0); ms[n] = lands(t, 1500); pause_ms(60); })
    visit(a2); visit(a); pause_ms(200);
    RUN("shortcut: same app, two windows", rounds, { uint32_t t = n % 2 ? a : a2; press(1, 0); ms[n] = lands(t, 1500); pause_ms(60); })
    visit(c); visit(b); visit(a); pause_ms(200);
    uint32_t order[] = { c, b, a };
    RUN("shortcut: two presses, held", rounds, { press(2, 40); ms[n] = lands(order[n % 3], 1500); pause_ms(60); })
    visit(b); visit(a); pause_ms(200);
    RUN("shortcut: four quick flips", rounds / 4, { for (int i = 0; i < 4; i++) { press(1, 0); usleep(70000); } ms[n] = lands(a, 1500); pause_ms(200); })
    visit(b); visit(a); pause_ms(200);
    RUN("shortcut: overshoot, Shift back", 10, { uint32_t t = n % 2 ? a : b; hold(true); tab(false); usleep(40000); tab(false); usleep(40000); tab(true); usleep(40000); hold(false); ms[n] = lands(t, 1500); pause_ms(60); })
    visit(b); visit(a); pause_ms(200);
    RUN("escape cancels", 10, { hold(true); tab(false); usleep(60000); key(kVK_Escape, true, Hold); key(kVK_Escape, false, Hold); usleep(20000); hold(false); pause_ms(150); ms[n] = panel_frame(&r) ? -1 : lands(a, 1500); })
    RUN("panel: absent on a quick tap", 10, { visit(b); visit(a); press(1, 0); bool seen = false; for (int i = 0; i < 30; i++) { seen |= panel_frame(&r); usleep(8000); } ms[n] = seen ? -1 : lands(b, 1500); })
    RUN("panel: time to appear when held", 10, { double t0 = now(); hold(true); tab(false); ms[n] = -1; while (now() - t0 < 1) if (panel_frame(&r)) { ms[n] = (now() - t0) * 1000; break; } usleep(150000); hold(false); pause_ms(100); if (panel_frame(&r)) ms[n] = -1; })
    RUN("panel: click the first tile", 6, { visit(b); visit(a); hold(true); tab(false); usleep(300000); ms[n] = -1;
        CGEventRef e = CGEventCreate(NULL); CGPoint home = CGEventGetLocation(e); CFRelease(e);
        if (panel_frame(&r)) for (CGFloat x = 15; x < r.size.width && panel_frame(&r); x += 40) { click(CGPointMake(r.origin.x + x, r.origin.y + 60)); usleep(40000); }
        hold(false); CGWarpMouseCursorPosition(home); pause_ms(100); if (!panel_frame(&r)) ms[n] = lands(a, 1500); })
    visit(b); visit(a);
    int few = MAX(4, rounds / 10);
    CGEventRef at = CGEventCreate(NULL); CGPoint home = CGEventGetLocation(at); CFRelease(at);
    RUN("panel: hover the first tile", 6, { visit(b); visit(a); hold(true); tab(false); usleep(250000); ms[n] = -1;
        if (panel_frame(&r)) for (CGFloat x = MIN(400, r.size.width - 15); x > 10; x -= 15) point_at(CGPointMake(r.origin.x + x, r.origin.y + 60));
        hold(false); ms[n] = lands(a, 1500); pause_ms(100); })
    // The pointer is still on the first tile.
    RUN("panel: ignore a resting pointer", 4, { visit(b); visit(a); hold(true); tab(false); usleep(250000); bool open = panel_frame(&r); hold(false); ms[n] = open ? lands(b, 1500) : -1; pause_ms(100); })
    CGWarpMouseCursorPosition(home);
    RUN("minimized window", few, { visit(b); visit(a); tell(apps[1], "min", 0); pause_ms(900); press(1, 0); ms[n] = lands(b, 2500); pause_ms(500); })
    RUN("hidden app", few, { visit(b); visit(a); tell(apps[1], "hide", 0); pause_ms(500); press(1, 0); ms[n] = lands(b, 2500); pause_ms(200); })
    visit(c); tell(apps[2], "full", 0); pause_ms(2500);
    RUN("to a full-screen Space and back", 6, { if (n % 2 == 0 && n == 0) { visit(a); pause_ms(1200); } uint32_t t = n % 2 ? a : c; press(1, 0); ms[n] = lands(t, 4000); pause_ms(1200); })
    visit(c); hold(true); tab(false); usleep(300000); ms[0] = panel_frame(&r) ? 0 : -1; key(kVK_Escape, true, Hold); key(kVK_Escape, false, Hold); usleep(20000); hold(false); report("panel: over a full-screen app", ms, 1); pause_ms(200);
    tell(apps[2], "full", 0); pause_ms(2500);
    visit(b); visit(a);
    RUN("while another app is frozen", 6, { if (n == 0) { tell(apps[2], "hang", 6); pause_ms(100); } uint32_t t = n % 2 ? a : b; press(1, 0); ms[n] = lands(t, 1500); pause_ms(60); })
    printf("%d failures in %.0f s\n", failures, now() - started);
    return failures ? 1 : 0;
}}
